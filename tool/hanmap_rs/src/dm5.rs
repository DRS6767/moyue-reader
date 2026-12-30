//! 动漫屋（dm5.com）/ 极速漫画（1kkk.com）HTML 解析的 Rust 实现（批 109）。
//!
//! 覆盖两个同源站点的 HTML 正则热路径：
//! - 搜索结果页（dm5 / 1kkk 主匹配）；
//! - 详情页目录（`#chapterlistload` 里 1300+ 话的章节扫描）与 meta 简介。
//!
//! 章节页取图参数（6 个小正则）实测 wasm 反而慢于 Dart 原生正则，未接入。
//!
//! 原正则全部 `caseSensitive: false`，这里按字节手工扫描模拟 Dart RegExp 的
//! 贪婪 / 回溯与 ECMAScript `\s` 集合，返回原始捕获；`MangaSource.plain`、去重、
//! 兜底章节名等装配逻辑仍留在 Dart。解析失败或语义无法保证时 Dart 侧回落原正则实现。

#[inline]
fn find_byte(b: &[u8], c: u8, from: usize) -> Option<usize> {
    if from >= b.len() {
        return None;
    }
    b[from..].iter().position(|&x| x == c).map(|i| i + from)
}

fn find_sub(b: &[u8], needle: &[u8], from: usize) -> Option<usize> {
    let n = needle.len();
    if n == 0 || from >= b.len() || b.len() - from < n {
        return None;
    }
    let first = needle[0];
    let rest = &needle[1..];
    let last = b.len() - n;
    let mut i = from;
    while i <= last {
        if b[i] == first && &b[i + 1..i + n] == rest {
            return Some(i);
        }
        i += 1;
    }
    None
}

fn find_ci(b: &[u8], needle: &[u8], from: usize) -> Option<usize> {
    let n = needle.len();
    if n == 0 || from >= b.len() || b.len() - from < n {
        return None;
    }
    let first = needle[0].to_ascii_lowercase();
    let last = b.len() - n;
    let mut i = from;
    while i <= last {
        if b[i].to_ascii_lowercase() == first {
            let mut ok = true;
            for k in 1..n {
                if !b[i + k].eq_ignore_ascii_case(&needle[k]) {
                    ok = false;
                    break;
                }
            }
            if ok {
                return Some(i);
            }
        }
        i += 1;
    }
    None
}

#[inline]
fn starts_ci(b: &[u8], at: usize, needle: &[u8]) -> bool {
    if at > b.len() || b.len() - at < needle.len() {
        return false;
    }
    for (k, &c) in needle.iter().enumerate() {
        if !b[at + k].eq_ignore_ascii_case(&c) {
            return false;
        }
    }
    true
}

/// ECMAScript `\s` 字符集（含 U+FEFF，不含 U+0085）。
fn is_js_ws(c: char) -> bool {
    matches!(
        c,
        '\u{0009}'
            | '\u{000A}'
            | '\u{000B}'
            | '\u{000C}'
            | '\u{000D}'
            | ' '
            | '\u{00A0}'
            | '\u{1680}'
            | '\u{2000}'..='\u{200A}'
            | '\u{2028}'
            | '\u{2029}'
            | '\u{202F}'
            | '\u{205F}'
            | '\u{3000}'
            | '\u{FEFF}'
    )
}

fn char_at(b: &[u8], i: usize) -> Option<(char, usize)> {
    let &c0 = b.get(i)?;
    if c0 < 0x80 {
        return Some((c0 as char, 1));
    }
    // 只切一个字符长度再解码，避免对剩余整页做 UTF-8 校验（否则 O(n²)）。
    let n = if c0 >= 0xF0 {
        4
    } else if c0 >= 0xE0 {
        3
    } else if c0 >= 0xC0 {
        2
    } else {
        return None;
    };
    let slice = b.get(i..i + n)?;
    let c = std::str::from_utf8(slice).ok()?.chars().next()?;
    Some((c, n))
}

/// 模拟 `\s*`，返回跳过空白后的字节位置。
fn skip_ws(b: &[u8], mut i: usize) -> usize {
    while let Some((c, n)) = char_at(b, i) {
        if is_js_ws(c) {
            i += n;
        } else {
            break;
        }
    }
    i
}

/// 模拟 `\s+`。
fn skip_ws1(b: &[u8], i: usize) -> Option<usize> {
    let (c, n) = char_at(b, i)?;
    if !is_js_ws(c) {
        return None;
    }
    Some(skip_ws(b, i + n))
}

#[inline]
fn s(b: &[u8]) -> &str {
    std::str::from_utf8(b).unwrap_or("")
}

fn scan_digits(b: &[u8], at: usize) -> (usize, usize) {
    let mut i = at;
    while i < b.len() && b[i].is_ascii_digit() {
        i += 1;
    }
    (at, i)
}

/// `<meta\s+name="description"\s+content="([^"]*)"`（两个站点原正则都忽略了大小写）。
fn parse_meta_desc<'a>(html: &'a str) -> &'a str {
    let b = html.as_bytes();
    let mut from = 0usize;
    while let Some(p) = find_ci(b, b"<meta", from) {
        if let Some(a) = skip_ws1(b, p + 5) {
            if starts_ci(b, a, b"name=\"description\"") {
                let q1 = a + b"name=\"description\"".len();
                if let Some(c) = skip_ws1(b, q1) {
                    if starts_ci(b, c, b"content=\"") {
                        let v0 = c + 9;
                        if let Some(q2) = find_byte(b, b'"', v0) {
                            return s(&b[v0..q2]);
                        }
                    }
                }
            }
        }
        from = p + 1;
    }
    ""
}

/// 搜索结果页通用：`<a\s+href="..."\s+title="([^"]+)"`（大小写不敏感）。
pub struct Dm5SearchRaw<'a> {
    pub path: &'a str,
    pub title: &'a str,
}

pub fn parse_dm5_search_raw<'a>(html: &'a str) -> Vec<Dm5SearchRaw<'a>> {
    let b = html.as_bytes();
    let mut out = Vec::new();
    let mut pos = 0usize;
    while let Some(p) = find_ci(b, b"<a", pos) {
        let mut failed = true;
        if let Some(a) = skip_ws1(b, p + 2) {
            if starts_ci(b, a, b"href=\"") {
                let path_start = a + 6;
                if starts_ci(b, path_start, b"/manhua-") {
                    let pref_end = path_start + 8;
                    if let Some(q) = find_byte(b, b'"', pref_end) {
                        // `[^"]+` 至少 1 字符，再匹配字面 `/` 与 `"`：内容必须以 `/` 结尾且长度 >= 1。
                        if q >= pref_end + 2 && b[q - 1] == b'/' {
                            if let Some(w) = skip_ws1(b, q + 1) {
                                if starts_ci(b, w, b"title=\"") {
                                    let t0 = w + 7;
                                    if let Some(q2) = find_byte(b, b'"', t0) {
                                        if q2 > t0 {
                                            out.push(Dm5SearchRaw {
                                                path: s(&b[path_start..q]),
                                                title: s(&b[t0..q2]),
                                            });
                                            pos = q2 + 1;
                                            failed = false;
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        if failed {
            pos = p + 1;
        }
    }
    out
}

pub struct KkkSearchRaw<'a> {
    pub id: &'a str,
    pub title: &'a str,
}

/// 极速漫画主搜索正则：`<a\s+href="(/manhua(\d+)/)"\s+title="([^"]+)"`。
pub fn parse_kkk_search_raw<'a>(html: &'a str) -> Vec<KkkSearchRaw<'a>> {
    let b = html.as_bytes();
    let mut out = Vec::new();
    let mut pos = 0usize;
    while let Some(p) = find_ci(b, b"<a", pos) {
        let mut failed = true;
        if let Some(a) = skip_ws1(b, p + 2) {
            if starts_ci(b, a, b"href=\"") {
                let h0 = a + 6;
                if starts_ci(b, h0, b"/manhua") {
                    let d0 = h0 + 7;
                    let (_, d1) = scan_digits(b, d0);
                    if d1 > d0 && b.get(d1) == Some(&b'/') && b.get(d1 + 1) == Some(&b'"') {
                        if let Some(w) = skip_ws1(b, d1 + 2) {
                            if starts_ci(b, w, b"title=\"") {
                                let t0 = w + 7;
                                if let Some(q2) = find_byte(b, b'"', t0) {
                                    if q2 > t0 {
                                        out.push(KkkSearchRaw {
                                            id: s(&b[d0..d1]),
                                            title: s(&b[t0..q2]),
                                        });
                                        pos = q2 + 1;
                                        failed = false;
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        if failed {
            pos = p + 1;
        }
    }
    out
}

/// 与 Dart `parseDetail` 相同的章节范围：从 `id="chapterlistload"`（找不到则全文）
/// 到其后的第一个 `</ul>`（找不到则到文末）。
fn chapter_scope(html: &str) -> &[u8] {
    let b = html.as_bytes();
    match find_sub(b, b"id=\"chapterlistload\"", 0) {
        Some(start) => match find_sub(b, b"</ul>", start) {
            Some(end) => &b[start..end],
            None => &b[start..],
        },
        None => b,
    }
}

pub struct Dm5ChapterRaw<'a> {
    pub cid: &'a str,
    pub raw: &'a str,
}

pub struct Dm5DetailRaw<'a> {
    pub desc: &'a str,
    pub chapters: Vec<Dm5ChapterRaw<'a>>,
}

/// 动漫屋目录：`<a\s+href="/m(\d+)/"[^>]*>([\s\S]*?)</a>`（大小写不敏感）。
pub fn parse_dm5_detail_raw<'a>(html: &'a str) -> Dm5DetailRaw<'a> {
    let desc = parse_meta_desc(html);
    let scope = chapter_scope(html);
    let b = scope;
    let mut chapters = Vec::new();
    let mut pos = 0usize;
    while let Some(p) = find_ci(b, b"<a", pos) {
        let mut failed = true;
        if let Some(a) = skip_ws1(b, p + 2) {
            if starts_ci(b, a, b"href=\"/m") {
                let d0 = a + 8;
                let (_, d1) = scan_digits(b, d0);
                if d1 > d0 && b.get(d1) == Some(&b'/') && b.get(d1 + 1) == Some(&b'"') {
                    if let Some(gt) = find_byte(b, b'>', d1 + 2) {
                        let c0 = gt + 1;
                        let mut cpos = c0;
                        while let Some(lt) = find_ci(b, b"</a", cpos) {
                            if b.get(lt + 3) == Some(&b'>') {
                                chapters.push(Dm5ChapterRaw {
                                    cid: s(&b[d0..d1]),
                                    raw: s(&b[c0..lt]),
                                });
                                pos = lt + 4;
                                failed = false;
                                break;
                            }
                            cpos = lt + 1;
                        }
                    }
                }
            }
        }
        if failed {
            pos = p + 1;
        }
    }
    Dm5DetailRaw { desc, chapters }
}

pub struct KkkChapterRaw<'a> {
    pub num: &'a str,
    pub cid: &'a str,
    pub title: &'a str,
}

pub struct KkkDetailRaw<'a> {
    pub desc: &'a str,
    pub chapters: Vec<KkkChapterRaw<'a>>,
}

/// 极速漫画目录：`href="/ch(\d+)-(\d+)/"[^>]*title="([^"]*)"`（大小写不敏感）。
pub fn parse_kkk_detail_raw<'a>(html: &'a str) -> KkkDetailRaw<'a> {
    let desc = parse_meta_desc(html);
    let scope = chapter_scope(html);
    let b = scope;
    let mut chapters = Vec::new();
    let mut pos = 0usize;
    while let Some(hp) = find_ci(b, b"href=\"", pos) {
        let mut failed = true;
        let h0 = hp + 6;
        if starts_ci(b, h0, b"/ch") {
            let (n0, n1) = scan_digits(b, h0 + 3);
            if n1 > n0 && b.get(n1) == Some(&b'-') {
                let (c0, c1) = scan_digits(b, n1 + 1);
                if c1 > c0 && b.get(c1) == Some(&b'/') && b.get(c1 + 1) == Some(&b'"') {
                    let after_q = c1 + 2;
                    let seg_end = find_byte(b, b'>', after_q).unwrap_or(b.len());
                    // `[^>]*title="..."`：`[^>]*` 贪婪匹配到标签内最后一个可用的 `title="`。
                    let mut cands: Vec<usize> = Vec::new();
                    let mut cf = after_q;
                    while let Some(t) = find_ci(&b[..seg_end], b"title=\"", cf) {
                        cands.push(t);
                        cf = t + 1;
                    }
                    for &t in cands.iter().rev() {
                        let v0 = t + 7;
                        if let Some(q2) = find_byte(b, b'"', v0) {
                            chapters.push(KkkChapterRaw {
                                num: s(&b[n0..n1]),
                                cid: s(&b[c0..c1]),
                                title: s(&b[v0..q2]),
                            });
                            pos = q2 + 1;
                            failed = false;
                            break;
                        }
                    }
                }
            }
        }
        if failed {
            pos = hp + 1;
        }
    }
    KkkDetailRaw { desc, chapters }
}

// ---------- C ABI ----------

fn push_u32(buf: &mut Vec<u8>, v: u32) {
    buf.extend_from_slice(&v.to_le_bytes());
}

fn push_str(buf: &mut Vec<u8>, s: &str) {
    push_u32(buf, s.len() as u32);
    buf.extend_from_slice(s.as_bytes());
}

fn alloc_out(len: usize) -> *mut u8 {
    match std::alloc::Layout::from_size_align(if len == 0 { 1 } else { len }, 1) {
        Ok(layout) => unsafe { std::alloc::alloc(layout) },
        Err(_) => std::ptr::null_mut(),
    }
}

fn write_buf_to_ffi(buf: &[u8], out_len: *mut usize) -> *mut u8 {
    let total = buf.len();
    let out = alloc_out(total);
    if out.is_null() {
        return std::ptr::null_mut();
    }
    if total > 0 {
        unsafe {
            std::ptr::copy_nonoverlapping(buf.as_ptr(), out, total);
        }
    }
    unsafe {
        *out_len = total;
    }
    out
}

unsafe fn html_from_ffi<'a>(ptr: *const u8, len: usize, out_len: *mut usize) -> Option<&'a str> {
    if out_len.is_null() {
        return None;
    }
    *out_len = 0;
    if ptr.is_null() {
        return None;
    }
    std::str::from_utf8(std::slice::from_raw_parts(ptr, len)).ok()
}

/// C ABI：动漫屋搜索页 → count × (path,title)。
///
/// # Safety
/// `(html_ptr,html_len)` 描述有效 UTF-8；`out_len` 可写；返回指针由 `han_free` 释放。
#[no_mangle]
pub unsafe extern "C" fn han_dm5_search(
    html_ptr: *const u8,
    html_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    let Some(html) = html_from_ffi(html_ptr, html_len, out_len) else {
        return std::ptr::null_mut();
    };
    let entries = parse_dm5_search_raw(html);
    let mut buf = Vec::with_capacity(4 + entries.len() * 64);
    push_u32(&mut buf, entries.len() as u32);
    for e in &entries {
        push_str(&mut buf, e.path);
        push_str(&mut buf, e.title);
    }
    write_buf_to_ffi(&buf, out_len)
}

/// C ABI：极速漫画主搜索结果 → count × (id,title)。
///
/// # Safety
/// 同 [han_dm5_search]。
#[no_mangle]
pub unsafe extern "C" fn han_kkk_search(
    html_ptr: *const u8,
    html_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    let Some(html) = html_from_ffi(html_ptr, html_len, out_len) else {
        return std::ptr::null_mut();
    };
    let entries = parse_kkk_search_raw(html);
    let mut buf = Vec::with_capacity(4 + entries.len() * 64);
    push_u32(&mut buf, entries.len() as u32);
    for e in &entries {
        push_str(&mut buf, e.id);
        push_str(&mut buf, e.title);
    }
    write_buf_to_ffi(&buf, out_len)
}

/// C ABI：动漫屋详情页 → desc + count × (cid, raw_inner_html)。
///
/// # Safety
/// 同 [han_dm5_search]。
#[no_mangle]
pub unsafe extern "C" fn han_dm5_detail(
    html_ptr: *const u8,
    html_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    let Some(html) = html_from_ffi(html_ptr, html_len, out_len) else {
        return std::ptr::null_mut();
    };
    let d = parse_dm5_detail_raw(html);
    let mut buf = Vec::with_capacity(64 + d.chapters.len() * 64);
    push_str(&mut buf, d.desc);
    push_u32(&mut buf, d.chapters.len() as u32);
    for e in &d.chapters {
        push_str(&mut buf, e.cid);
        push_str(&mut buf, e.raw);
    }
    write_buf_to_ffi(&buf, out_len)
}

/// C ABI：极速漫画详情页 → desc + count × (num, cid, title)。
///
/// # Safety
/// 同 [han_dm5_search]。
#[no_mangle]
pub unsafe extern "C" fn han_kkk_detail(
    html_ptr: *const u8,
    html_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    let Some(html) = html_from_ffi(html_ptr, html_len, out_len) else {
        return std::ptr::null_mut();
    };
    let d = parse_kkk_detail_raw(html);
    let mut buf = Vec::with_capacity(64 + d.chapters.len() * 64);
    push_str(&mut buf, d.desc);
    push_u32(&mut buf, d.chapters.len() as u32);
    for e in &d.chapters {
        push_str(&mut buf, e.num);
        push_str(&mut buf, e.cid);
        push_str(&mut buf, e.title);
    }
    write_buf_to_ffi(&buf, out_len)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dm5_search_and_detail() {
        let html = r#"<div><a href="/manhua-123/" title="航海王"></a></div>"#;
        let r = parse_dm5_search_raw(html);
        assert_eq!(r.len(), 1);
        assert_eq!(r[0].path, "/manhua-123/");
        assert_eq!(r[0].title, "航海王");

        let detail = r#"<meta name="Description" content="简介"><div id="chapterlistload"><a href="/m100/" class="x">第1话</a><a href="/m101/"><b>第2话</b></a></div></ul>"#;
        let d = parse_dm5_detail_raw(detail);
        assert_eq!(d.desc, "简介");
        assert_eq!(d.chapters.len(), 2);
        assert_eq!(d.chapters[0].cid, "100");
        assert_eq!(d.chapters[0].raw, "第1话");
        assert_eq!(d.chapters[1].raw, "<b>第2话</b>");
    }

    #[test]
    fn kkk_primary_and_detail() {
        let html = r#"<a HREF="/manhua42/" TITLE="测试"></a>"#;
        let r = parse_kkk_search_raw(html);
        assert_eq!(r.len(), 1);
        assert_eq!(r[0].id, "42");
        assert_eq!(r[0].title, "测试");

        // 极速漫画规则按 DOM 顺序要求 href 在前、title 在后（title 可带其他属性在 href 之后）。
        let detail = r#"<meta name="description" content="d"><ul id="chapterlistload"><a href="/ch12-345/" title="旧">x</a></ul>"#;
        let d = parse_kkk_detail_raw(detail);
        assert_eq!(d.desc, "d");
        assert_eq!(d.chapters.len(), 1);
        assert_eq!(d.chapters[0].num, "12");
        assert_eq!(d.chapters[0].cid, "345");
        assert_eq!(d.chapters[0].title, "旧");
    }

    }
