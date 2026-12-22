//! arXiv Atom 检索结果解析原生化（`ArxivSource.parseFeed`）。
//!
//! Dart 侧对每个 `<entry>` 用 5 条懒匹配正则逐个抠标签、反复实体替换与
//! 空白折叠，20 条结果的 75KB 响应实测约 10.2ms/次。这里改成手写字节扫描
//! + 复用 `regex` 只做两条 PDF 链接匹配，语义与 Dart 逐条对齐：
//!   · `xml.split('<entry>').skip(1)`，每块再取首个 `</entry>` 之前的内容；
//!   · 标签正则 `<$name[^>]*>(.*?)</$name>` 大小写不敏感、dotAll；
//!   · 实体替换顺序 `&amp; &lt; &gt; &quot; &#39;`（作者名只做前三项）；
//!   · `\s+` 按 ECMAScript 空白集折叠为单空格，再做 Dart `String.trim`；
//!   · PDF 仍用 `regex`（`[^>]*` 贪婪与 `[^"]+` 可跨 `>` 的边界语义完全一致）。
//!
//! 导出 `han_arxiv_feed`：输出 little-endian 二进制：
//!   `u32 count` + count × 6 个 `str`（`u32 字节长度 + UTF-8`）：
//!   `id, title, author, year, summary, direct_url`。
//! 任何字段无法无损表达（如 published 前 4 个 UTF-16 码元劈开代理对）时返回
//! NULL，由 Dart 回落原实现。

use regex::Regex;
use std::sync::OnceLock;

/// ECMAScript(= Dart 非 unicode 正则) `\s` 的空白集（不含 U+0085、含 FEFF）。
fn is_js_ws(c: char) -> bool {
    matches!(
        c,
        '\u{0009}'..='\u{000D}'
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

/// Dart `String.trim()` 的空白集（Unicode White_Space + FEFF，含 U+0085）。
fn is_dart_ws(c: char) -> bool {
    is_js_ws(c) || c == '\u{0085}'
}

fn trim_dart(s: &str) -> &str {
    s.trim_matches(is_dart_ws)
}

/// 等价 `s.replaceAll(RegExp(r'\s+'), ' ').trim()`。
fn collapse_ws_trim(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut in_ws = false;
    for c in s.chars() {
        if is_js_ws(c) {
            if !in_ws {
                out.push(' ');
                in_ws = true;
            }
        } else {
            out.push(c);
            in_ws = false;
        }
    }
    trim_dart(&out).to_string()
}

fn eq_ascii_ci(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    a.iter()
        .zip(b.iter())
        .all(|(x, y)| x.to_ascii_lowercase() == y.to_ascii_lowercase())
}

/// 找首个 `<$name[^>]*>(.*?)</$name>`（大小写不敏感、dotAll）的捕获与结束位置。
fn find_tag_at(s: &str, from: usize, name: &str) -> Option<(usize, usize, usize)> {
    let b = s.as_bytes();
    let n = name.len();
    let nb = name.as_bytes();
    let len = b.len();
    let mut i = from;
    while i < len {
        if b[i] == b'<' && i + 1 + n <= len && eq_ascii_ci(&b[i + 1..i + 1 + n], nb) {
            let mut j = i + 1 + n;
            let mut gt = None;
            while j < len {
                if b[j] == b'>' {
                    gt = Some(j);
                    break;
                }
                j += 1;
            }
            if let Some(gt) = gt {
                let cs = gt + 1;
                let mut k = cs;
                while k + 2 + n < len {
                    if b[k] == b'<'
                        && b[k + 1] == b'/'
                        && eq_ascii_ci(&b[k + 2..k + 2 + n], nb)
                        && b[k + 2 + n] == b'>'
                    {
                        let ce = k + 2 + n + 1;
                        return Some((cs, k, ce));
                    }
                    k += 1;
                }
            }
        }
        i += 1;
    }
    None
}

fn tag_raw<'a>(s: &'a str, name: &str) -> Option<&'a str> {
    find_tag_at(s, 0, name).map(|(cs, ce, _)| &s[cs..ce])
}

fn decode_full(raw: &str) -> String {
    raw.replace("&amp;", "&")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", "\"")
        .replace("&#39;", "'")
}

fn decode_plain(raw: &str) -> String {
    raw.replace("&amp;", "&")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
}

fn tag(s: &str, name: &str) -> String {
    match tag_raw(s, name) {
        Some(raw) => decode_full(raw),
        None => String::new(),
    }
}

fn all_tags(s: &str, name: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut pos = 0;
    while let Some((cs, ce, end)) = find_tag_at(s, pos, name) {
        out.push(decode_plain(&s[cs..ce]));
        pos = end;
    }
    out
}

fn pdf_re_a() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| Regex::new(r#"<link[^>]*title="pdf"[^>]*href="([^"]+)""#).unwrap())
}

fn pdf_re_b() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| Regex::new(r#"<link[^>]*href="([^"]+)"[^>]*title="pdf""#).unwrap())
}

fn find_pdf(entry: &str) -> Option<String> {
    let m = pdf_re_a()
        .captures(entry)
        .or_else(|| pdf_re_b().captures(entry))?;
    m.get(1).map(|x| x.as_str().to_string())
}

/// Dart `String.substring(0, 4)` 按 UTF-16 码元截断；劈开代理对时返回 None
/// 让 Dart 回退原实现（无法用 UTF-8 无损表达未配对代理码元）。
fn first4_utf16(s: &str) -> Option<String> {
    let units: Vec<u16> = s.encode_utf16().collect();
    if units.len() < 4 {
        return Some(String::new());
    }
    if (0xD800..=0xDBFF).contains(&units[3]) {
        return None;
    }
    String::from_utf16(&units[..4]).ok()
}

/// 纯 Rust 解析结果。
#[derive(Debug, Clone)]
pub struct ArxivItem {
    pub id: String,
    pub title: String,
    pub author: String,
    pub year: String,
    pub summary: String,
    pub direct_url: String,
}

/// 解析 Atom 响应；任何字段无法无损表达返回 None。
pub fn parse_feed(xml: &str) -> Option<Vec<ArxivItem>> {
    // 与 `xml.split('<entry>').skip(1)` 完全一致：记录每个 `<entry>` 出现位置，
    // 每块边界到下一个 `<entry>` 或串尾。
    let mut starts = Vec::new();
    let mut pos = 0;
    while let Some(rel) = xml[pos..].find("<entry>") {
        let st = pos + rel + "<entry>".len();
        starts.push(st);
        pos = st;
    }
    let mut out = Vec::new();
    for (idx, &start) in starts.iter().enumerate() {
        let chunk_end = if idx + 1 < starts.len() {
            starts[idx + 1] - "<entry>".len()
        } else {
            xml.len()
        };
        let entry_end = xml[start..chunk_end]
            .find("</entry>")
            .map(|r| start + r)
            .unwrap_or(chunk_end);
        let entry = &xml[start..entry_end];

        let title = collapse_ws_trim(&tag(entry, "title"));
        if title.is_empty() {
            continue;
        }
        let raw_id = trim_dart(&tag(entry, "id")).to_string();
        let arxiv_id = match raw_id.rsplit_once("/abs/") {
            Some((_, tail)) => tail.to_string(),
            None => raw_id,
        };
        let published = tag(entry, "published");
        let year = first4_utf16(&published)?;
        let author = match all_tags(entry, "name").into_iter().next() {
            Some(a) => trim_dart(&a).to_string(),
            None => String::new(),
        };
        let summary = collapse_ws_trim(&tag(entry, "summary"));
        let pdf = match find_pdf(entry) {
            Some(p) => p,
            None => continue,
        };
        let direct_url = pdf.replacen("http://", "https://", 1);
        out.push(ArxivItem {
            id: arxiv_id,
            title,
            author,
            year,
            summary,
            direct_url,
        });
    }
    Some(out)
}

fn push_str(out: &mut Vec<u8>, s: &str) -> Option<()> {
    let n = u32::try_from(s.len()).ok()?;
    out.extend_from_slice(&n.to_le_bytes());
    out.extend_from_slice(s.as_bytes());
    Some(())
}

fn encode(items: &[ArxivItem]) -> Option<Vec<u8>> {
    let count = u32::try_from(items.len()).ok()?;
    let mut out = Vec::new();
    out.extend_from_slice(&count.to_le_bytes());
    for it in items {
        push_str(&mut out, &it.id)?;
        push_str(&mut out, &it.title)?;
        push_str(&mut out, &it.author)?;
        push_str(&mut out, &it.year)?;
        push_str(&mut out, &it.summary)?;
        push_str(&mut out, &it.direct_url)?;
    }
    Some(out)
}

/// 解析 arXiv Atom 响应，输出紧凑二进制（见模块头）。
///
/// # Safety
/// `xml_ptr/xml_len` 描述有效 UTF-8 内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_arxiv_feed(
    xml_ptr: *const u8,
    xml_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    if xml_len > 0 && xml_ptr.is_null() {
        return std::ptr::null_mut();
    }
    let bytes: &[u8] = if xml_len == 0 {
        &[]
    } else {
        std::slice::from_raw_parts(xml_ptr, xml_len)
    };
    let xml = match std::str::from_utf8(bytes) {
        Ok(s) => s,
        Err(_) => return std::ptr::null_mut(),
    };
    let items = match parse_feed(xml) {
        Some(v) => v,
        None => return std::ptr::null_mut(),
    };
    let buf = match encode(&items) {
        Some(b) => b,
        None => return std::ptr::null_mut(),
    };
    let ptr = crate::han_alloc(buf.len());
    if ptr.is_null() {
        return std::ptr::null_mut();
    }
    std::ptr::copy_nonoverlapping(buf.as_ptr(), ptr, buf.len());
    *out_len = buf.len();
    ptr
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn basic_feed() {
        let xml = r#"<feed><entry>
<title>A &amp; B
   C</title><id> http://arxiv.org/abs/2401.00001v1 </id>
<published>2024-01-02T03:04:05Z</published>
<author><name> Alice &lt;X&gt; </name></author>
<summary> Hello
 world </summary>
<link title="pdf" href="http://arxiv.org/pdf/2401.00001v1"/>
</entry></feed>"#;
        let v = parse_feed(xml).unwrap();
        assert_eq!(v.len(), 1);
        assert_eq!(v[0].title, "A & B C");
        assert_eq!(v[0].id, "2401.00001v1");
        assert_eq!(v[0].year, "2024");
        assert_eq!(v[0].author, "Alice <X>");
        assert_eq!(v[0].summary, "Hello world");
        assert_eq!(v[0].direct_url, "https://arxiv.org/pdf/2401.00001v1");
    }

    #[test]
    fn empty_and_entities() {
        assert_eq!(parse_feed("").unwrap().len(), 0);
        let xml = "<entry><title>&amp;lt;</title><id>a/abs/b</id><published>2</published><summary>&quot;x&quot;</summary><link href=\"x\" title=\"pdf\"></entry>";
        let v = parse_feed(xml).unwrap();
        assert_eq!(v.len(), 1);
        assert_eq!(v[0].title, "<");
        assert_eq!(v[0].summary, "\"x\"");
        assert_eq!(v[0].direct_url, "x");
    }

    #[test]
    fn snippet_before_closing() {
        let xml = "<entry><title>t</title><id>i</id><published>2024</published><summary>s</summary><link title=\"pdf\" href=\"p\"/></entry><entry><title> </title></entry>";
        let v = parse_feed(xml).unwrap();
        assert_eq!(v.len(), 1);
    }
}