//! 番茄正文 markup → 段落列表的 Rust 原生实现（批 121）。
//!
//! 对齐 `lib/data/fanqie_crypto.dart` 的 `FqBookCrypto.markupToText`：
//!   * 非重叠匹配 `<p\b[^>]*>([\s\S]*?)</p>`，逐段去标签、解实体、trim；
//!   * 一段都没有时退化为整篇去标签 + 解实体 + trim + 按 `\n+` 切段、丢空段。
//!
//! 实体正则 `&(?:#(\d{1,7})|#x([0-9a-f]{1,6})|([a-z]{2,8}));`（忽略大小写），
//! 数值码点若落在 UTF-16 代理区（Rust String 无法表示孤立代理）直接返回 None，
//! 由 Dart 回落原实现，保证不产出与 Dart 不同的字符串。
//!
//! 输出：`u32 段数 + 每段 (u32 字节长度 + UTF-8)`；失败返回 null。

use std::slice;

#[inline]
fn is_dart_space(c: char) -> bool {
    matches!(
        c as u32,
        0x09..=0x0D
            | 0x20
            | 0x85
            | 0xA0
            | 0x1680
            | 0x2000..=0x200A
            | 0x2028
            | 0x2029
            | 0x202F
            | 0x205F
            | 0x3000
            | 0xFEFF
    )
}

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

/// `String.replaceAll(RegExp(r'<[^>]+>'), '')`。
fn strip_tags(s: &str) -> String {
    let b = s.as_bytes();
    let n = b.len();
    let mut out = String::with_capacity(n);
    let mut last = 0usize;
    let mut i = 0usize;
    while i < n {
        if b[i] != b'<' {
            i += 1;
            continue;
        }
        // `<[^>]+>`：`<` 后至少一个非 `>` 字符，再跟 `>`。
        let mut j = i + 1;
        while j < n && b[j] != b'>' {
            j += 1;
        }
        if j > i + 1 && j < n && b[j] == b'>' {
            out.push_str(&s[last..i]);
            i = j + 1;
            last = i;
        } else {
            i += 1;
        }
    }
    if last == 0 {
        return s.to_string();
    }
    out.push_str(&s[last..]);
    out
}

fn named_entity(name_lower: &str) -> Option<&'static str> {
    Some(match name_lower {
        "amp" => "&",
        "lt" => "<",
        "gt" => ">",
        "quot" => "\"",
        "apos" => "'",
        "nbsp" => " ",
        "ldquo" => "“",
        "rdquo" => "”",
        "lsquo" => "‘",
        "rsquo" => "’",
        "hellip" => "…",
        "mdash" => "—",
        "ndash" => "–",
        "middot" => "·",
        _ => return None,
    })
}

fn push_code_point(out: &mut String, code: u32) -> bool {
    if code == 0 || code > 0x10FFFF {
        return false;
    }
    if (0xD800..=0xDFFF).contains(&code) {
        // 孤立代理无法放进 UTF-8/Rust String，交给 Dart 原实现。
        return true;
    }
    match char::from_u32(code) {
        Some(c) => {
            out.push(c);
            false
        }
        None => true,
    }
}

/// `FqBookCrypto.decodeEntities`；遇到孤立代理返回 None。
fn decode_entities(s: &str) -> Option<String> {
    let b = s.as_bytes();
    let n = b.len();
    let mut out = String::with_capacity(n);
    let mut last = 0usize;
    let mut i = 0usize;
    while i < n {
        if b[i] != b'&' {
            i += 1;
            continue;
        }
        // 依次尝试：十进制、十六进制、命名。全部不匹配则保留 `&`。
        let mut matched_end = 0usize;
        let mut replacement: Option<String> = None;
        let mut surrogate_fallback = false;

        if i + 1 < n && b[i + 1] == b'#' {
            // #(\d{1,7}); 或 #x([0-9a-f]{1,6});
            if i + 2 < n && (b[i + 2] == b'x' || b[i + 2] == b'X') {
                let start = i + 3;
                let mut j = start;
                while j < n && (b[j] as char).is_ascii_hexdigit() && j - start < 7 {
                    j += 1;
                }
                let cnt = j - start;
                if (1..=6).contains(&cnt) && j < n && b[j] == b';' {
                    let hex = &s[start..j];
                    if let Ok(code) = u32::from_str_radix(hex, 16) {
                        let mut rep = String::new();
                        if push_code_point(&mut rep, code) {
                            surrogate_fallback = true;
                        } else if code > 0 && code <= 0x10FFFF {
                            replacement = Some(rep);
                        }
                        matched_end = j + 1;
                    }
                }
            } else {
                let start = i + 2;
                let mut j = start;
                while j < n && b[j].is_ascii_digit() && j - start < 8 {
                    j += 1;
                }
                let cnt = j - start;
                if (1..=7).contains(&cnt) && j < n && b[j] == b';' {
                    if let Ok(code) = s[start..j].parse::<u32>() {
                        let mut rep = String::new();
                        if push_code_point(&mut rep, code) {
                            surrogate_fallback = true;
                        } else if code > 0 && code <= 0x10FFFF {
                            replacement = Some(rep);
                        }
                        matched_end = j + 1;
                    }
                }
            }
        } else {
            // ([a-z]{2,8}); 忽略大小写，范围为 ASCII 字母。
            let start = i + 1;
            let mut j = start;
            while j < n && b[j].is_ascii_alphabetic() && j - start < 9 {
                j += 1;
            }
            let cnt = j - start;
            if (2..=8).contains(&cnt) && j < n && b[j] == b';' {
                let raw = &s[start..j];
                let lower = raw.to_ascii_lowercase();
                matched_end = j + 1;
                if let Some(v) = named_entity(&lower) {
                    replacement = Some(v.to_string());
                }
            }
        }

        if matched_end > 0 {
            if surrogate_fallback {
                return None;
            }
            out.push_str(&s[last..i]);
            if let Some(rep) = replacement {
                out.push_str(&rep);
            } else {
                out.push_str(&s[i..matched_end]);
            }
            i = matched_end;
            last = i;
        } else {
            i += 1;
        }
    }
    if last == 0 {
        return Some(s.to_string());
    }
    out.push_str(&s[last..]);
    Some(out)
}

fn process_paragraph(raw: &str) -> Option<String> {
    let stripped = strip_tags(raw);
    let decoded = decode_entities(&stripped)?;
    Some(dart_trim(&decoded).to_string())
}

fn split_newline_runs(s: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut start = 0usize;
    let b = s.as_bytes();
    let mut i = 0usize;
    while i < b.len() {
        if b[i] == b'\n' {
            if i > start {
                out.push(s[start..i].to_string());
            }
            while i < b.len() && b[i] == b'\n' {
                i += 1;
            }
            start = i;
        } else {
            i += 1;
        }
    }
    if start < b.len() {
        out.push(s[start..].to_string());
    }
    out
}

#[inline]
fn is_word_byte(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b == b'_'
}

/// `FqBookCrypto.markupToText`；孤立代理等无法逐字对齐的情形返回 None。
pub fn markup_to_text(markup: &str) -> Option<Vec<String>> {
    let b = markup.as_bytes();
    let n = b.len();
    let mut out: Vec<String> = Vec::new();
    let mut scan = 0usize;
    while scan + 2 <= n {
        // 找 `<p`，且 p 后是 ASCII 单词边界（与 Dart `\b` 一致）。
        let Some(rel) = memchr::memchr(b'<', &b[scan..]) else {
            break;
        };
        let i = scan + rel;
        if i + 1 >= n || b[i + 1] != b'p' {
            scan = i + 1;
            continue;
        }
        let after_p = i + 2;
        if after_p < n && is_word_byte(b[after_p]) {
            scan = i + 1;
            continue;
        }
        if after_p >= n {
            break;
        }
        // `[^>]*>`：找标签闭合 `>`。
        let Some(gt_rel) = memchr::memchr(b'>', &b[after_p..]) else {
            scan = i + 1;
            continue;
        };
        let content_start = after_p + gt_rel + 1;
        // `([\s\S]*?)</p>`：取最近的小写 `</p>`。
        let Some(close_rel) = find_close_p(&b[content_start..]) else {
            // 后面没有任何 `</p>`，之后的 `<p` 也不可能成功匹配。
            break;
        };
        let close = content_start + close_rel;
        let raw = &markup[content_start..close];
        let para = process_paragraph(raw)?;
        if !para.is_empty() {
            out.push(para);
        }
        scan = close + 4;
    }
    if !out.is_empty() {
        return Some(out);
    }

    // 兜底：整篇去标签 + 解实体 + trim + 按 \n+ 切段、丢空段。
    let stripped = strip_tags(markup);
    let decoded = decode_entities(&stripped)?;
    let text = dart_trim(&decoded);
    if text.is_empty() {
        return Some(out);
    }
    Some(split_newline_runs(text))
}

fn find_close_p(b: &[u8]) -> Option<usize> {
    if b.len() < 4 {
        return None;
    }
    let mut i = 0usize;
    while i + 4 <= b.len() {
        let rel = memchr::memchr(b'<', &b[i..b.len() - 2])?;
        let pos = i + rel;
        if pos + 4 <= b.len()
            && b[pos + 1] == b'/'
            && b[pos + 2] == b'p'
            && b[pos + 3] == b'>'
        {
            return Some(pos);
        }
        i = pos + 1;
    }
    None
}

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

/// C ABI：输入 UTF-8 markup；输出见模块注释；失败返回 null。
///
/// # Safety
/// `ptr`/`len` 描述一段可读内存（允许 0 长度）；`out_len` 非空可写。
#[no_mangle]
pub unsafe extern "C" fn han_fanqie_markup(
    ptr: *const u8,
    len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    if ptr.is_null() && len != 0 {
        return std::ptr::null_mut();
    }
    let bytes: &[u8] = if len == 0 {
        &[]
    } else {
        slice::from_raw_parts(ptr, len)
    };
    let Ok(markup) = std::str::from_utf8(bytes) else {
        return std::ptr::null_mut();
    };
    let Some(paras) = markup_to_text(markup) else {
        return std::ptr::null_mut();
    };
    let mut out = Vec::new();
    if !push_u32(&mut out, paras.len()) {
        return std::ptr::null_mut();
    }
    for p in &paras {
        if !push_str(&mut out, p) {
            return std::ptr::null_mut();
        }
    }
    let cap = if out.is_empty() { 1 } else { out.len() };
    let op = crate::han_alloc(cap);
    if op.is_null() {
        return std::ptr::null_mut();
    }
    if !out.is_empty() {
        std::ptr::copy_nonoverlapping(out.as_ptr(), op, out.len());
    }
    *out_len = out.len();
    op
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn basic_paragraphs_and_entities() {
        let s = "<p>你好&nbsp;世界&#x4E2D;&amp;&lt;x&gt;</p>\n<p class=\"a\">第二段&hellip;&#20320;</p>";
        let out = markup_to_text(s).unwrap();
        assert_eq!(out, vec!["你好 世界中&<x>", "第二段…你"]);
    }

    #[test]
    fn fallback_strips_tags_and_splits_lines() {
        let s = "<div>第一行<br>第二行</div>\n\n\n第三行";
        let out = markup_to_text(s).unwrap();
        // fallback 只剥标签，不把 <br> 改写成换行；文本按 \n+ 切为两段。
        assert_eq!(out, vec!["第一行第二行", "第三行"]);
    }

    #[test]
    fn unknown_entity_kept_and_bad_entity_kept() {
        let s = "<p>&unknown; &amp &a; &#12345678; &#0;</p>";
        let out = markup_to_text(s).unwrap();
        assert_eq!(out, vec!["&unknown; &amp &a; &#12345678; &#0;"]);
    }

    #[test]
    fn empty_paragraphs_are_dropped() {
        assert_eq!(
            markup_to_text("<p></p><p> </p><p>有效</p>").unwrap(),
            vec!["有效"]
        );
        assert_eq!(
            markup_to_text("<p></p><p> </p>").unwrap(),
            Vec::<String>::new()
        );
    }

    #[test]
    fn surrogate_entity_falls_back() {
        assert!(decode_entities("&#55296;").is_none());
        assert!(markup_to_text("<p>&#55296;</p>").is_none());
    }

    #[test]
    fn paragraph_boundary_rules() {
        // `<p-custom>` 在 Dart 的 `<p\b` 里算匹配（- 是非单词字符），
        // 而 `</p-custom>` 不是 `</p>`，于是惰性匹配会一直吃到后面 `<p>ok</p>`
        // 的 `</p>` —— 内容跨过两个标签，去标签后拼成 `dotok`。
        let s = "<pre>x</pre><p-custom>dot</p-custom><p>ok</p><p>tail";
        let out = markup_to_text(s).unwrap();
        assert_eq!(out, vec!["dotok"]);
        // 没有后续 `</p>` 时段落正则一笔都不匹配，走整篇去标签兜底。
        let out2 = markup_to_text("<p-custom>dot</p-custom>").unwrap();
        assert_eq!(out2, vec!["dot"]);
    }
}
