//! 漫画章节页整页扫描的 Rust 原生实现（批 120）。
//!
//! 覆盖 3 条剩余整页 Dart 正则热点：
//!   * `han_comicabc_big`：ComicABC 页面里找最长的、含 `.length-47-\w+\*6`
//!     标记的字符串字面量（旧实现走 `allMatches` + 标记扫描，整页可达 20ms+）；
//!   * `han_mangakatana_pages`：MangaKatana 章节页 `data-src', varName` +
//!     `var varName=['...',...]` 取单引号字面量并还原 `\'` / `\\`；
//!   * `han_manhuaren_images`：漫画人章节页取 `eval(function(p,a,c,k,e,d)` 脚本、
//!     base62 packer 展开、取 `var newImgs=[...]` 并过滤出 http(s) 图片地址。
//!
//! （漫画柜 packer 头扫描实测 wasm+FFI 慢于 Dart RegExp，未启用原生。）
//! 约定：string = `u32 小端字节长度 + UTF-8`；失败返回 null 由 Dart 回落原实现。
//! 正则语义（含 Unicode `\s`、UTF-16 长度、非重叠匹配）均按 Dart RegExp 对齐。

use std::slice;

use crate::rule::{is_dart_space, is_regex_ws};

fn push_u32(buf: &mut Vec<u8>, v: usize) -> bool {
    let Ok(v32) = u32::try_from(v) else {
        return false;
    };
    buf.extend_from_slice(&v32.to_le_bytes());
    true
}

fn push_str(buf: &mut Vec<u8>, s: &str) -> bool {
    if !push_u32(buf, s.len()) {
        return false;
    }
    buf.extend_from_slice(s.as_bytes());
    true
}

fn alloc_out(bytes: &[u8], out_len: *mut usize) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    unsafe {
        *out_len = 0;
    }
    let cap = if bytes.is_empty() { 1 } else { bytes.len() };
    let ptr = crate::han_alloc(cap);
    if ptr.is_null() {
        return std::ptr::null_mut();
    }
    if !bytes.is_empty() {
        unsafe {
            std::ptr::copy_nonoverlapping(bytes.as_ptr(), ptr, bytes.len());
        }
    }
    unsafe {
        *out_len = bytes.len();
    }
    ptr
}

unsafe fn read_html<'a>(html_ptr: *const u8, html_len: usize) -> Option<&'a str> {
    let bytes: &[u8] = if html_len == 0 {
        &[]
    } else if html_ptr.is_null() {
        return None;
    } else {
        slice::from_raw_parts(html_ptr, html_len)
    };
    std::str::from_utf8(bytes).ok()
}

/// ASCII 模式串查找：首字节走 memchr（批量 `var` 扫描时避免每次构造 Pattern 的开销）。
fn find_bytes_from(s: &str, start: usize, needle: &[u8]) -> Option<usize> {
    let b = s.as_bytes();
    if start > b.len() || needle.is_empty() || b.len() - start < needle.len() {
        return None;
    }
    let last_start = b.len() - needle.len();
    let first = needle[0];
    let mut i = start;
    while i <= last_start {
        let pos = i + memchr::memchr(first, &b[i..=last_start])?;
        if &b[pos..pos + needle.len()] == needle {
            return Some(pos);
        }
        i = pos + 1;
    }
    None
}

fn rfind_bytes(s: &str, needle: &[u8]) -> Option<usize> {
    let b = s.as_bytes();
    if needle.is_empty() || b.len() < needle.len() {
        return None;
    }
    let first = needle[0];
    let mut end = b.len();
    while end >= needle.len() {
        let pos = memchr::memrchr(first, &b[..end])?;
        if pos + needle.len() <= b.len() && &b[pos..pos + needle.len()] == needle {
            return Some(pos);
        }
        if pos == 0 {
            break;
        }
        end = pos;
    }
    None
}

#[inline]
fn skip_regex_ws(s: &str, mut i: usize) -> usize {
    let b = s.as_bytes();
    while i < s.len() {
        let c = b[i];
        if c < 0x80 {
            if c == b' ' || (0x09..=0x0D).contains(&c) {
                i += 1;
            } else {
                break;
            }
        } else {
            let ch = s[i..].chars().next().unwrap();
            if is_regex_ws(ch) {
                i += ch.len_utf8();
            } else {
                break;
            }
        }
    }
    i
}

fn is_word_byte(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b == b'_'
}

/// Dart `String.trim()`：Unicode White_Space + U+FEFF（与 `rule::is_dart_space` 一致）。
fn dart_trim(s: &str) -> &str {
    let mut start = 0usize;
    let mut end = s.len();
    while start < end {
        let ch = s[start..].chars().next().unwrap();
        if !is_dart_space(ch) {
            break;
        }
        start += ch.len_utf8();
    }
    while end > start {
        let ch = s[start..end].chars().next_back().unwrap();
        if !is_dart_space(ch) {
            break;
        }
        end -= ch.len_utf8();
    }
    &s[start..end]
}

/// ASCII 模式串的 `String.replaceAll`（模式/替换都是 ASCII，不会切进多字节字符）。
fn replace_all_ascii(s: &str, pat: &[u8], rep: &[u8]) -> String {
    if pat.is_empty() {
        return s.to_string();
    }
    let b = s.as_bytes();
    let mut out: Vec<u8> = Vec::with_capacity(b.len());
    let mut i = 0usize;
    while i < b.len() {
        if i + pat.len() <= b.len() && &b[i..i + pat.len()] == pat {
            out.extend_from_slice(rep);
            i += pat.len();
        } else {
            out.push(b[i]);
            i += 1;
        }
    }
    String::from_utf8(out).unwrap_or_else(|_| s.to_string())
}

// ---------------------------------------------------------------------------
// 1) ComicABC: findBigString
// ---------------------------------------------------------------------------

/// `_kBigMarkerRe = RegExp(r'\.length-47-\w+\*6')`（`\w` 为 ASCII）。
fn has_big_marker(s: &str) -> bool {
    let b = s.as_bytes();
    let needle = b".length-47-";
    let mut from = 0usize;
    loop {
        let Some(pos) = find_bytes_from(s, from, needle) else {
            return false;
        };
        let mut i = pos + needle.len();
        let word_start = i;
        while i < b.len() && is_word_byte(b[i]) {
            i += 1;
        }
        if i > word_start && b[i..].starts_with(b"*6") {
            return true;
        }
        from = pos + 1;
        if from >= b.len() {
            return false;
        }
    }
}

/// 对应 Dart：
/// `RegExp(r"'([^']{1000,})'|\"([^\"]{1000,})\"")` 的 `allMatches` + 最长且含标记。
pub fn comicabc_find_big(html: &str) -> Option<String> {
    struct Q {
        byte: usize,
        u16pos: usize,
        kind: u8,
    }
    let mut quotes: Vec<Q> = Vec::new();
    let mut u16pos = 0usize;
    for (i, ch) in html.char_indices() {
        if ch == '\'' || ch == '"' {
            quotes.push(Q {
                byte: i,
                u16pos,
                kind: ch as u8,
            });
        }
        u16pos += ch.len_utf16();
    }
    if quotes.is_empty() {
        return None;
    }
    let mut next_same: Vec<Option<usize>> = vec![None; quotes.len()];
    let mut last_single: Option<usize> = None;
    let mut last_double: Option<usize> = None;
    for idx in (0..quotes.len()).rev() {
        if quotes[idx].kind == b'\'' {
            next_same[idx] = last_single;
            last_single = Some(idx);
        } else {
            next_same[idx] = last_double;
            last_double = Some(idx);
        }
    }
    let mut best: Option<(usize, String)> = None; // (utf16_len, content)
    let mut idx = 0usize;
    while idx < quotes.len() {
        let Some(j) = next_same[idx] else {
            idx += 1;
            continue;
        };
        // 内容长度 = 闭合引号 UTF-16 起点 - 开启引号后一位
        let content_u16 = quotes[j].u16pos.saturating_sub(quotes[idx].u16pos + 1);
        if content_u16 < 1000 {
            idx += 1;
            continue;
        }
        // 正则命中（>=1000）后 lastIndex 跳到闭合引号之后，无视是否含标记。
        let content = &html[quotes[idx].byte + 1..quotes[j].byte];
        if has_big_marker(content) {
            if best.as_ref().map_or(true, |(len, _)| content_u16 > *len) {
                best = Some((content_u16, content.to_string()));
            }
        }
        idx = j + 1;
    }
    best.map(|(_, s)| s)
}

// ---------------------------------------------------------------------------
// 2) MangaKatana: data-src 变量名 + var 数组字面量
// ---------------------------------------------------------------------------

fn mangakatana_var_name(html: &str) -> Option<&str> {
    let b = html.as_bytes();
    let mut from = 0usize;
    while let Some(pos) = find_bytes_from(html, from, b"data-src") {
        let mut i = pos + b"data-src".len();
        i = skip_regex_ws(html, i);
        if i < b.len() && (b[i] == b'\'' || b[i] == b'"') {
            i += 1;
            if i < b.len() && b[i] == b',' {
                i += 1;
                i = skip_regex_ws(html, i);
                let start = i;
                while i < b.len() && is_word_byte(b[i]) {
                    i += 1;
                }
                if i > start {
                    return Some(&html[start..i]);
                }
            }
        }
        from = pos + 1;
    }
    None
}

fn find_mangakatana_body<'a>(html: &'a str, name: &str) -> Option<&'a str> {
    let b = html.as_bytes();
    let name_b = name.as_bytes();
    let mut from = 0usize;
    while let Some(pos) = find_bytes_from(html, from, b"var") {
        let mut i = pos + 3;
        let after_var = skip_regex_ws(html, i);
        if after_var == i {
            from = pos + 1;
            continue;
        }
        i = after_var;
        if i + name_b.len() <= b.len() && &b[i..i + name_b.len()] == name_b {
            i += name_b.len();
            i = skip_regex_ws(html, i);
            if i < b.len() && b[i] == b'=' {
                i += 1;
                i = skip_regex_ws(html, i);
                if i < b.len() && b[i] == b'[' {
                    let open = i + 1;
                    if let Some(close_rel) = find_bytes_from(html, open, b"]") {
                        return Some(&html[open..close_rel]);
                    }
                }
            }
        }
        from = pos + 1;
    }
    None
}

fn is_js_line_term(ch: char) -> bool {
    matches!(ch as u32, 0x0A | 0x0D | 0x2028 | 0x2029)
}

/// 对应 `_kLiteralRe = RegExp(r"'((?:\\.|[^'\\])*)'")` 的 `allMatches`。
fn mangakatana_literals(body: &str) -> Vec<&str> {
    let b = body.as_bytes();
    let mut out: Vec<&str> = Vec::new();
    let mut from = 0usize;
    while let Some(q) = find_bytes_from(body, from, b"'") {
        let mut i = q + 1;
        let mut matched_end: Option<usize> = None;
        while i < b.len() {
            let c = b[i];
            if c == b'\'' {
                out.push(&body[q + 1..i]);
                matched_end = Some(i + 1);
                break;
            }
            if c == b'\\' {
                if i + 1 >= b.len() {
                    break;
                }
                let ch = body[i + 1..].chars().next().unwrap();
                if is_js_line_term(ch) {
                    break;
                }
                i += 1 + ch.len_utf8();
            } else {
                i += 1;
            }
        }
        from = matched_end.unwrap_or(q + 1);
    }
    out
}

/// `MangakatanaComicSource.parsePages` 的单引号字面量提取 + JS 反转义结果（未做 absoluteUrl/去重）。
pub fn mangakatana_pages(html: &str) -> Vec<String> {
    let Some(name) = mangakatana_var_name(html) else {
        return Vec::new();
    };
    let Some(body) = find_mangakatana_body(html, name) else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for raw in mangakatana_literals(body) {
        let once = replace_all_ascii(raw, b"\\'", b"'");
        let twice = replace_all_ascii(&once, b"\\\\", b"\\");
        out.push(twice);
    }
    out
}

// ---------------------------------------------------------------------------
// 3) Manhuaren: unpackImages 全链路
// ---------------------------------------------------------------------------

struct PackerTail<'a> {
    p: &'a str,
    a: &'a str,
    c: &'a str,
    dict: &'a str,
}

fn manhuaren_try_tail_at<'a>(
    script: &'a str,
    sp: usize,
    q1: usize,
    last_end: usize,
) -> Option<PackerTail<'a>> {
    let b = script.as_bytes();
    let mut i = q1 + 1;
    if i >= b.len() || b[i] != b',' {
        return None;
    }
    i += 1;
    i = skip_regex_ws(script, i);
    let a1 = i;
    while i < b.len() && b[i].is_ascii_digit() {
        i += 1;
    }
    if i == a1 {
        return None;
    }
    let a = &script[a1..i];
    i = skip_regex_ws(script, i);
    if i >= b.len() || b[i] != b',' {
        return None;
    }
    i += 1;
    i = skip_regex_ws(script, i);
    let c1 = i;
    while i < b.len() && b[i].is_ascii_digit() {
        i += 1;
    }
    if i == c1 {
        return None;
    }
    let c = &script[c1..i];
    i = skip_regex_ws(script, i);
    if i >= b.len() || b[i] != b',' {
        return None;
    }
    i += 1;
    i = skip_regex_ws(script, i);
    if i >= b.len() || b[i] != b'\'' {
        return None;
    }
    let dict_start = i + 1;
    if dict_start > last_end {
        return None;
    }
    let end_marker = b"'.split('|')";
    let epos = find_bytes_from(script, dict_start, end_marker)?;
    let dict = &script[dict_start..epos];
    Some(PackerTail {
        p: &script[sp + 3..q1],
        a,
        c,
        dict,
    })
}

/// `_kPackerTailRe`（dotAll）：`\}\('(.*?)',\s*(\d+)\s*,\s*(\d+)\s*,\s*'(.*?)'\.split\('\|'\)`。
fn manhuaren_tail<'a>(script: &'a str) -> Option<PackerTail<'a>> {
    let end_marker = b"'.split('|')";
    let last_end = rfind_bytes(script, end_marker)?;
    let mut from = 0usize;
    while let Some(sp) = find_bytes_from(script, from, b"}('") {
        let mut q = sp + 3;
        while q <= last_end {
            let Some(q1) = find_bytes_from(script, q, b"'") else {
                break;
            };
            if q1 > last_end {
                break;
            }
            if let Some(tail) = manhuaren_try_tail_at(script, sp, q1, last_end) {
                return Some(tail);
            }
            q = q1 + 1;
        }
        from = sp + 1;
    }
    None
}

/// `_kNewImgsRe = RegExp(r'''var\s+newImgs\s*=\s*\[([\s\S]*?)\]''')` 首个命中的数组体。
fn manhuaren_new_imgs(js: &str) -> Option<&str> {
    let b = js.as_bytes();
    let mut from = 0usize;
    while let Some(pos) = find_bytes_from(js, from, b"var") {
        let mut i = pos + 3;
        let after_ws = skip_regex_ws(js, i);
        if after_ws == i {
            from = pos + 1;
            continue;
        }
        i = after_ws;
        if js[i..].starts_with("newImgs") {
            i += "newImgs".len();
            i = skip_regex_ws(js, i);
            if i < b.len() && b[i] == b'=' {
                i += 1;
                i = skip_regex_ws(js, i);
                if i < b.len() && b[i] == b'[' {
                    let open = i + 1;
                    if let Some(close) = find_bytes_from(js, open, b"]") {
                        return Some(&js[open..close]);
                    }
                }
            }
        }
        from = pos + 1;
    }
    None
}

/// 对应 `_kQuotedRe = RegExp(r'''['"]([^'"]+)['"]''')` 的 `allMatches`。
fn manhuaren_quoted_bodies(arr: &str) -> Vec<&str> {
    let b = arr.as_bytes();
    let mut qpos: Vec<usize> = Vec::new();
    let mut i = 0usize;
    while i < b.len() {
        if b[i] == b'\'' || b[i] == b'"' {
            qpos.push(i);
        }
        i += 1;
    }
    let mut out: Vec<&str> = Vec::new();
    let mut idx = 0usize;
    while idx + 1 < qpos.len() {
        let open = qpos[idx];
        let close = qpos[idx + 1];
        if close > open + 1 {
            out.push(&arr[open + 1..close]);
            idx += 2;
        } else {
            idx += 1;
        }
    }
    out
}

/// 漫画人 `unpackImages` 的整条原生实现。
/// 返回 `None` 表示「输入符合但 packer a/c 参数超出原生展开范围 / 脚本无法解包」，
/// 交给 Dart 原实现回落；成功（含页面里没有脚本 / 没有 newImgs）返回 `Some(vec)`。
pub fn manhuaren_images(page_html: &str) -> Option<Vec<String>> {
    const EVAL_MARK: &str = "eval(function(p,a,c,k,e,d)";
    let Some(start) = page_html.find(EVAL_MARK) else {
        return Some(Vec::new());
    };
    let rest = &page_html[start..];
    let script_end = rest.find("</script>").unwrap_or(rest.len());
    let script = &rest[..script_end];
    let Some(tail) = manhuaren_tail(script) else {
        return Some(Vec::new());
    };
    let p = replace_all_ascii(tail.p, b"\\'", b"'");
    let p = replace_all_ascii(&p, b"\\\"", b"\"");
    let a = tail.a.parse::<i64>().unwrap_or(0);
    let c = tail.c.parse::<i64>().unwrap_or(0);
    if a < 2 || c <= 0 || c > 4096 || a > 62 {
        return None;
    }
    let js = crate::js_packer::expand_manhuaren_packer(&p, tail.dict, a, c)?;
    let Some(arr) = manhuaren_new_imgs(&js) else {
        return Some(Vec::new());
    };
    let mut out: Vec<String> = Vec::new();
    let mut seen: std::collections::HashSet<String> = std::collections::HashSet::new();
    for raw in manhuaren_quoted_bodies(arr) {
        let u0 = replace_all_ascii(raw, b"\\/", b"/");
        let u = dart_trim(&u0);
        if !u.starts_with("http") {
            continue;
        }
        if seen.insert(u.to_string()) {
            out.push(u.to_string());
        }
    }
    Some(out)
}

fn encode_str_list(items: &[String]) -> Option<Vec<u8>> {
    let mut buf: Vec<u8> = Vec::with_capacity(16 + items.len() * 64);
    if !push_u32(&mut buf, items.len()) {
        return None;
    }
    for it in items {
        if !push_str(&mut buf, it) {
            return None;
        }
    }
    Some(buf)
}

/// C ABI：ComicABC `findBigString`。`u8 found` [+ `str best`]。
///
/// # Safety
/// `html_ptr/html_len` 描述有效 UTF-8；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_comicabc_big(
    html_ptr: *const u8,
    html_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    let Some(html) = read_html(html_ptr, html_len) else {
        return std::ptr::null_mut();
    };
    let mut buf: Vec<u8> = Vec::with_capacity(1100);
    match comicabc_find_big(html) {
        Some(s) => {
            buf.push(1);
            if !push_str(&mut buf, &s) {
                return std::ptr::null_mut();
            }
        }
        None => buf.push(0),
    }
    alloc_out(&buf, out_len)
}

/// C ABI：MangaKatana 单引号字面量数组（已做 `\'`/`\\` 还原，未做 absoluteUrl/去重）。
/// `u32 count` + count×`str rawUrl`。
///
/// # Safety
/// `html_ptr/html_len` 描述有效 UTF-8；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_mangakatana_pages(
    html_ptr: *const u8,
    html_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    let Some(html) = read_html(html_ptr, html_len) else {
        return std::ptr::null_mut();
    };
    let items = mangakatana_pages(html);
    let Some(bytes) = encode_str_list(&items) else {
        return std::ptr::null_mut();
    };
    alloc_out(&bytes, out_len)
}

/// C ABI：漫画人 `unpackImages`。`u32 count` + count×`str url`；
/// 返回 null 表示让 Dart 回落原实现（参数异常 / 解包失败 / 内存失败）。
///
/// # Safety
/// `html_ptr/html_len` 描述有效 UTF-8；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_manhuaren_images(
    html_ptr: *const u8,
    html_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    let Some(html) = read_html(html_ptr, html_len) else {
        return std::ptr::null_mut();
    };
    let Some(items) = manhuaren_images(html) else {
        return std::ptr::null_mut();
    };
    let Some(bytes) = encode_str_list(&items) else {
        return std::ptr::null_mut();
    };
    alloc_out(&bytes, out_len)
}