//! 导出 HTML / EPUB 的段落渲染（`.trim()` 分行 + XML/HTML 转义 + `<p>` 包装）。
//!
//! 与 Dart `_writeParagraphs` 逐字节等价：
//! 1. 按 `\n` 分行（与 `String.split('\n')` 一致）；
//! 2. 每行两端按 Dart `String.trim()` 的空白集裁剪（含 U+0085、U+FEFF 等）；
//! 3. 空行丢弃；
//! 4. 非空行把 `& < > " '` 转成 `&amp; &lt; &gt; &quot; &#39;`，
//!    写成 `<p>...</p>\n`。
//!
//! 导出 `han_export_paragraphs(ptr,len,out_len)`：失败返回 null（非法 UTF-8 /
//! 内存不足），调用方回落 Dart 实现。修掉 300 章导出时逐行 `replaceAll`
//! 五遍 + 数万次 `StringBuffer.writeln` 的主线程耗时。

/// Dart `String.trim()` 认定的空白集合（与 go_clean.rs / speech.rs 一致）。
#[inline]
fn is_dart_space(c: char) -> bool {
    matches!(
        c as u32,
        0x20 | 0x09..=0x0D | 0x85 | 0xA0 | 0x1680 | 0x2000..=0x200A | 0x2028 | 0x2029 | 0x202F
            | 0x205F | 0x3000 | 0xFEFF
    )
}

/// 与 Dart `_escape` 相同的实体映射。
#[inline]
fn push_escaped(out: &mut String, text: &str) {
    let mut start = 0;
    for (i, b) in text.bytes().enumerate() {
        let rep = match b {
            b'&' => "&amp;",
            b'<' => "&lt;",
            b'>' => "&gt;",
            b'"' => "&quot;",
            b'\'' => "&#39;",
            _ => continue,
        };
        if i > start {
            out.push_str(&text[start..i]);
        }
        out.push_str(rep);
        start = i + 1;
    }
    if start < text.len() {
        out.push_str(&text[start..]);
    }
}

pub fn render_paragraphs(text: &str) -> String {
    let mut out = String::with_capacity(text.len() + text.len() / 8 + 16);
    for line in text.split('\n') {
        let trimmed = line.trim_matches(is_dart_space);
        if trimmed.is_empty() {
            continue;
        }
        out.push_str("<p>");
        push_escaped(&mut out, trimmed);
        out.push_str("</p>\n");
    }
    out
}

fn alloc_out(len: usize) -> *mut u8 {
    match std::alloc::Layout::from_size_align(if len == 0 { 1 } else { len }, 1) {
        Ok(layout) => unsafe { std::alloc::alloc(layout) },
        Err(_) => std::ptr::null_mut(),
    }
}

/// 导出段落渲染的 C ABI：UTF-8 进、UTF-8 出；失败返回 null。
///
/// # Safety
/// `(ptr,len)` 描述有效 UTF-8（`len==0` 时 `ptr` 可为空）；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_export_paragraphs(
    ptr: *const u8,
    len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    let bytes: &[u8] = if len == 0 {
        &[]
    } else if ptr.is_null() {
        return std::ptr::null_mut();
    } else {
        std::slice::from_raw_parts(ptr, len)
    };
    let Ok(text) = std::str::from_utf8(bytes) else {
        return std::ptr::null_mut();
    };
    let rendered = render_paragraphs(text);
    let total = rendered.len();
    let out = alloc_out(total);
    if out.is_null() {
        return std::ptr::null_mut();
    }
    if total > 0 {
        std::ptr::copy_nonoverlapping(rendered.as_ptr(), out, total);
    }
    *out_len = total;
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn wraps_and_escapes_paragraphs() {
        assert_eq!(
            render_paragraphs("  第一段 <a&b> \"引\" '单'  \r\n\n\u{3000}\u{feff}\n  第二段\t"),
            "<p>第一段 &lt;a&amp;b&gt; &quot;引&quot; &#39;单&#39;</p>\n<p>第二段</p>\n"
        );
        assert_eq!(render_paragraphs(""), "");
        assert_eq!(render_paragraphs(" \r\n\t\n\u{a0}"), "");
        assert_eq!(
            render_paragraphs("a \u{0085} b"),
            "<p>a \u{0085} b</p>\n"
        );
        assert_eq!(
            render_paragraphs("x\u{0085}y"),
            "<p>x\u{0085}y</p>\n"
        );
    }
}