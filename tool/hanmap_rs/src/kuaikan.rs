//! 快看漫画（kuaikanmanhua）Nuxt SSR 首屏载荷解析原生化（批 110）。
//!
//! 对应 Dart `lib/manga/sources/nuxt_payload.dart` + `kuaikan_comic_source.dart`：
//! - `han_kuaikan_entries(html)`：解析 `window.__NUXT__=(function(...){...})(...)`，
//!   映射参数变量后抽取 `comics:[{id,title},...]`，按 id 去重，输出
//!   `u32 count` + count×(`u32 id_len`+id + `u32 title_len`+title)。
//! - `han_kuaikan_pages(html)`：抽取 `comic_images:[{url,url1280},...]` 两类地址，
//!   按 `pageKey` 建有序 map（先 url 后 url1280，同 key 保留首次位置、后者覆盖值）；
//!   若为空再用 `https://...v3mh.com/image/c...` 兜底扫全页，输出
//!   `u32 count` + count×URL。
//!
//! 批 110 手写扫描 + 借用载荷：1325 话大载荷只做一次 HTML 切片与参数映射，
//! 不再为每条记录/每个变量分配 String（正则 + 逐条 clone 在 wasm 上约慢 3~5 倍）。
//! 语义逐条对齐 Dart（trim 用 dart_trim，`\s` 用 ECMAScript JS_WS 集合，`\d` 用
//! `[0-9]`，转义/引号/括号扫描按 UTF-16 code unit 的 ASCII 判定等价）。输入 HTML
//! 非法 UTF-8 或分配失败返回 null，Dart 侧回落原实现。

use regex::Regex;
use std::borrow::Cow;
use std::collections::{HashMap, HashSet};
use std::sync::OnceLock;

use crate::rule::is_dart_space;
use crate::toc_classify::dart_trim;

fn is_js_space(c: char) -> bool {
    is_dart_space(c) && c != '\u{85}'
}

fn skip_ws_k(s: &str, mut p: usize) -> usize {
    while p < s.len() {
        let ch = match s[p..].chars().next() {
            Some(c) => c,
            None => break,
        };
        if !is_js_space(ch) {
            break;
        }
        p += ch.len_utf8();
    }
    p
}

fn fallback_img_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(
            r#"https://[a-z0-9.-]*v3mh\.com/image/c[^"'\t\n\x0B\x0C\r \x{00A0}\x{1680}\x{2000}-\x{200A}\x{2028}\x{2029}\x{202F}\x{205F}\x{3000}\x{FEFF}]+"#,
        )
        .expect("kuaikan fallback img")
    })
}

struct NuxtPayload<'a> {
    vars: HashMap<&'a str, &'a str>,
    body: &'a str,
}

/// 按顶层逗号切分实参，直接借用原字符串（去首尾空白不分配）。
fn split_top_level<'a>(s: &'a str) -> Vec<&'a str> {
    let mut out: Vec<&'a str> = Vec::new();
    let mut depth: i64 = 0;
    let mut quote: u8 = 0;
    let mut escaped = false;
    let mut start = 0usize;
    for (idx, ch) in s.char_indices() {
        if escaped {
            escaped = false;
            continue;
        }
        if ch == '\\' {
            escaped = true;
            continue;
        }
        if quote != 0 {
            if ch as u32 == quote as u32 {
                quote = 0;
            }
            continue;
        }
        if ch == '"' || ch == '\'' {
            quote = ch as u8;
            continue;
        }
        if ch == '[' || ch == '{' || ch == '(' {
            depth += 1;
            continue;
        }
        if ch == ']' || ch == '}' || ch == ')' {
            depth -= 1;
            continue;
        }
        if ch == ',' && depth == 0 {
            out.push(dart_trim(&s[start..idx]));
            start = idx + 1;
        }
    }
    if start < s.len() {
        out.push(dart_trim(&s[start..]));
    }
    out
}

fn parse_nuxt<'a>(html: &'a str) -> Option<NuxtPayload<'a>> {
    let start = html.find("window.__NUXT__=")?;
    let end = html[start..].find("</script>").map(|i| start + i);
    let seg = &html[start..end.unwrap_or(html.len())];
    let f = seg.find("(function(")?;
    let from = f + "(function(".len();
    let p_end = from + seg[from..].find(')')?;
    let mut params: Vec<&str> = Vec::new();
    for p in seg[from..p_end].split(',') {
        let t = dart_trim(p);
        if !t.is_empty() {
            params.push(t);
        }
    }
    let a_start = seg.rfind("}(")?;
    let a_end = seg.rfind("));")?;
    if a_end <= a_start || a_start + 2 > a_end {
        return None;
    }
    let args = split_top_level(&seg[a_start + 2..a_end]);
    let mut vars: HashMap<&str, &str> = HashMap::with_capacity(params.len().min(args.len()));
    let n = params.len().min(args.len());
    for i in 0..n {
        vars.insert(params[i], args[i]);
    }
    if vars.is_empty() {
        return None;
    }
    Some(NuxtPayload {
        vars,
        body: &seg[..a_start],
    })
}

fn unescape<'a>(s: &'a str) -> Cow<'a, str> {
    if !s.contains('\\') {
        if !s.contains("&amp;") {
            return Cow::Borrowed(s);
        }
        return Cow::Owned(s.replace("&amp;", "&"));
    }
    let mut out = s.replace(r"\u002F", "/");
    out = out.replace(r"\u002f", "/");
    out = out.replace(r"\u0026", "&");
    out = out.replace(r"\/", "/");
    out = out.replace(r"\'", "'");
    out = out.replace(r#"\""#, "\"");
    out = out.replace("&amp;", "&");
    Cow::Owned(out)
}

fn value_of<'a>(vars: &HashMap<&'a str, &'a str>, token: &'a str) -> Cow<'a, str> {
    let mut raw = dart_trim(token);
    if let Some(v) = vars.get(raw) {
        raw = v;
    }
    let b = raw.as_bytes();
    if b.len() >= 2 {
        let q = b[0];
        if (q == b'"' || q == b'\'') && b[b.len() - 1] == q {
            return unescape(&raw[1..raw.len() - 1]);
        }
    }
    Cow::Borrowed(raw)
}

fn arrays_of<'a>(body: &'a str, key: &str) -> Vec<&'a str> {
    let marker = format!("{key}:[");
    let mut out: Vec<&'a str> = Vec::new();
    let mut pos = 0usize;
    while pos <= body.len() {
        let Some(rel) = body[pos..].find(&marker) else {
            break;
        };
        let i = pos + rel;
        let open = i + marker.len() - 1;
        let mut depth: i64 = 0;
        let mut quote: u8 = 0;
        let mut escaped = false;
        let mut j_end: Option<usize> = None;
        for (off, ch) in body[open..].char_indices() {
            let j = open + off;
            if escaped {
                escaped = false;
                continue;
            }
            if ch == '\\' {
                escaped = true;
                continue;
            }
            if quote != 0 {
                if ch as u32 == quote as u32 {
                    quote = 0;
                }
                continue;
            }
            if ch == '"' || ch == '\'' {
                quote = ch as u8;
                continue;
            }
            if ch == '[' {
                depth += 1;
            }
            if ch == ']' {
                depth -= 1;
                if depth == 0 {
                    j_end = Some(j);
                    break;
                }
            }
        }
        let Some(j) = j_end else {
            break;
        };
        out.push(&body[open + 1..j]);
        pos = j + 1;
    }
    out
}

/// 在 `start` 处按 `\{\s*id\s*:\s*([^,]+?)\s*,\s*title\s*:\s*([^,]+?)\s*(?:,|})`
/// 匹配一条记录。返回 (id, title, end)，end 为消费掉的终止符之后。
/// 组内剩余空白交给 value_of 的 dart_trim，与正则 `\s*` 回退结果一致。
fn match_entry_at<'a>(
    block: &'a str,
    start: usize,
    vars: &HashMap<&'a str, &'a str>,
) -> Option<(Cow<'a, str>, Cow<'a, str>, usize)> {
    if !block[start..].starts_with('{') {
        return None;
    }
    let mut p = skip_ws_k(block, start + 1);
    if !block[p..].starts_with("id") {
        return None;
    }
    p = skip_ws_k(block, p + 2);
    if !block[p..].starts_with(':') {
        return None;
    }
    let colon1 = p + 1;
    let comma = colon1 + block[colon1..].find(',')?;
    if comma == colon1 {
        return None;
    }
    let id_tok = &block[colon1..comma];
    p = skip_ws_k(block, comma + 1);
    if !block[p..].starts_with("title") {
        return None;
    }
    p = skip_ws_k(block, p + 5);
    if !block[p..].starts_with(':') {
        return None;
    }
    let colon2 = p + 1;
    let bytes = block.as_bytes();
    let mut t = colon2;
    while t < bytes.len() && bytes[t] != b',' && bytes[t] != b'}' {
        t += 1;
    }
    if t == colon2 || t >= bytes.len() {
        return None;
    }
    let title_tok = &block[colon2..t];
    Some((value_of(vars, id_tok), value_of(vars, title_tok), t + 1))
}

/// 扫描 `comics` 条目并按出现顺序回调 (id, title)；按 id 去重。
fn scan_entries<'a>(html: &'a str, mut emit: impl FnMut(&str, &str)) {
    let Some(p) = parse_nuxt(html) else {
        return;
    };
    let blocks = arrays_of(p.body, "comics");
    let mut seen: HashSet<Cow<'a, str>> = HashSet::new();
    for block in blocks {
        let mut pos = 0usize;
        while let Some(rel) = block[pos..].find('{') {
            let start = pos + rel;
            match match_entry_at(block, start, &p.vars) {
                Some((id, title, end)) => {
                    pos = end.max(start + 1);
                    if !id.is_empty() && seen.insert(id.clone()) {
                        emit(id.as_ref(), title.as_ref());
                    }
                }
                None => {
                    pos = start + 1;
                }
            }
        }
    }
}

#[cfg(test)]
fn decode_entries(html: &str) -> Vec<(String, String)> {
    let mut out = Vec::new();
    scan_entries(html, |id, title| out.push((id.to_string(), title.to_string())));
    out
}

#[cfg(test)]
fn parse_entries(html: &str) -> Vec<(String, String)> {
    decode_entries(html)
}

fn page_key(url: &str) -> String {
    let path = match url.find('?') {
        Some(i) => &url[..i],
        None => url,
    };
    path.replace(".w1280.jpg", ".jpg")
        .replace(".w640.jpg", ".jpg")
}

fn map_add(order: &mut Vec<String>, map: &mut HashMap<String, String>, u: String) {
    let k = page_key(&u);
    if !map.contains_key(&k) {
        order.push(k.clone());
    }
    map.insert(k, u);
}

/// 在一个数组块里按 `key\s*:\s*([^,}]+)` 扫描，逐条做 value_of / http 过滤 /
/// map 覆盖（关键字后 token 可为空则回退一个字符重试，与正则引擎一致）。
fn scan_url_attr<'a>(
    vars: &HashMap<&'a str, &'a str>,
    block: &'a str,
    key: &str,
    order: &mut Vec<String>,
    map: &mut HashMap<String, String>,
) {
    let bytes = block.as_bytes();
    let mut pos = 0usize;
    while let Some(rel) = block[pos..].find(key) {
        let i = pos + rel;
        let p = skip_ws_k(block, i + key.len());
        if !block[p..].starts_with(':') {
            pos = i + 1;
            continue;
        }
        let colon = p + 1;
        let mut t = colon;
        while t < bytes.len() && bytes[t] != b',' && bytes[t] != b'}' {
            t += 1;
        }
        if t == colon {
            // `url\s*:\s*([^,}]+)` 要求至少一个字符；`\s*` 无法回退时失败。
            pos = i + 1;
            continue;
        }
        let tok = &block[colon..t];
        let v = value_of(vars, tok);
        if v.starts_with("http") {
            let u = unescape(v.as_ref()).into_owned();
            map_add(order, map, u);
        }
        pos = t;
    }
}

fn collect_pages(html: &str) -> Vec<String> {
    let mut order: Vec<String> = Vec::new();
    let mut map: HashMap<String, String> = HashMap::new();
    if let Some(p) = parse_nuxt(html) {
        let blocks = arrays_of(p.body, "comic_images");
        for block in &blocks {
            scan_url_attr(&p.vars, block, "url", &mut order, &mut map);
        }
        for block in &blocks {
            scan_url_attr(&p.vars, block, "url1280", &mut order, &mut map);
        }
    }
    if order.is_empty() {
        for m in fallback_img_re().find_iter(html) {
            let u = m.as_str().replace("&amp;", "&");
            map_add(&mut order, &mut map, u);
        }
    }
    order
        .iter()
        .map(|k| map.get(k).cloned().unwrap_or_default())
        .collect()
}

#[cfg(test)]
fn parse_pages(html: &str) -> Vec<String> {
    collect_pages(html)
}

fn push_u32_out(buf: &mut Vec<u8>, v: usize) {
    buf.extend_from_slice(&(v as u32).to_le_bytes());
}

fn push_str_out(buf: &mut Vec<u8>, s: &str) {
    push_u32_out(buf, s.len());
    buf.extend_from_slice(s.as_bytes());
}

fn alloc_out(len: usize) -> *mut u8 {
    match std::alloc::Layout::from_size_align(if len == 0 { 1 } else { len }, 1) {
        Ok(layout) => unsafe { std::alloc::alloc(layout) },
        Err(_) => std::ptr::null_mut(),
    }
}

fn emit_out(buf: &[u8], out_len: *mut usize) -> *mut u8 {
    let ptr = alloc_out(buf.len());
    if ptr.is_null() {
        return ptr;
    }
    unsafe {
        std::ptr::copy_nonoverlapping(buf.as_ptr(), ptr, buf.len());
        *out_len = buf.len();
    }
    ptr
}

unsafe fn str_in<'a>(ptr: *const u8, len: usize) -> Option<&'a str> {
    if len > 0 && ptr.is_null() {
        return None;
    }
    let bytes: &[u8] = if len == 0 {
        &[]
    } else {
        std::slice::from_raw_parts(ptr, len)
    };
    std::str::from_utf8(bytes).ok()
}

/// C ABI：快看漫画目录页 `comics` 条目抽取。
/// 输出 `u32 count` + count×(`u32 id_len`+id + `u32 title_len`+title)。
/// 找不到 Nuxt 载荷时返回 count=0（与 Dart 端 entries 为空一致），不返回 null。
///
/// # Safety
/// `(html_ptr,html_len)` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_kuaikan_entries(
    html_ptr: *const u8,
    html_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    let Some(html) = str_in(html_ptr, html_len) else {
        return std::ptr::null_mut();
    };
    let mut buf: Vec<u8> = Vec::with_capacity(64);
    buf.extend_from_slice(&0u32.to_le_bytes());
    let mut count: u32 = 0;
    scan_entries(html, |id, title| {
        push_str_out(&mut buf, id);
        push_str_out(&mut buf, title);
        count += 1;
    });
    buf[0..4].copy_from_slice(&count.to_le_bytes());
    emit_out(&buf, out_len)
}

/// C ABI：快看漫画章节页 `comic_images` 最终图片地址（按 pageKey 去重、高清覆盖、
/// 空则兜底扫 `<img>`）。输出 `u32 count` + count×(`u32 len`+URL)。
///
/// # Safety
/// `(html_ptr,html_len)` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_kuaikan_pages(
    html_ptr: *const u8,
    html_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    let Some(html) = str_in(html_ptr, html_len) else {
        return std::ptr::null_mut();
    };
    let items = collect_pages(html);
    let mut buf: Vec<u8> = Vec::with_capacity(8 + items.len() * 96);
    push_u32_out(&mut buf, items.len());
    for u in &items {
        push_str_out(&mut buf, u);
    }
    emit_out(&buf, out_len)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn nuxt_basic() {
        // Nuxt2 实际压缩载荷为 (function(...){...}(args))，函数体闭括号后直接跟实参调用括号。
        let html = r#"<script>window.__NUXT__=(function(a,b,c){return {data:{comics:[{id:a,title:b},{id:c,title:"第二话"},{id:a,title:"重复"}]}}}(11,"第\u002F1话",12));</script>"#;
        let got = parse_entries(html);
        assert_eq!(
            got,
            vec![
                ("11".to_string(), "第/1话".to_string()),
                ("12".to_string(), "第二话".to_string())
            ]
        );
    }

    #[test]
    fn pages_merge_and_fallback() {
        // 修正夹具为合法且可解析的 (function(...){...}(args)) 形态（旧样本多一层 ) 且括号不配对）。
        let html = r#"<script>window.__NUXT__=(function(a){return {comic_images:[{url:"https:\u002F\u002Fimg/a.w640.jpg?x=1",url1280:a},{url:"https://img/b.w640.jpg"}]}}(  "https://img/a.w1280.jpg?y=2"  ));</script>"#;
        let got = parse_pages(html);
        assert_eq!(
            got,
            vec![
                "https://img/a.w1280.jpg?y=2".to_string(),
                "https://img/b.w640.jpg".to_string()
            ]
        );
        let fb = r#"<img src="https://x.v3mh.com/image/c123.jpg?a=1&amp;b=2"><img src='https://y.v3mh.com/image/c9.jpg'>"#;
        assert_eq!(
            parse_pages(fb),
            vec![
                "https://x.v3mh.com/image/c123.jpg?a=1&b=2".to_string(),
                "https://y.v3mh.com/image/c9.jpg".to_string()
            ]
        );
    }
}
