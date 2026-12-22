//! Go 站点适配器 `goClean` 的 Rust 实现（长文本走原生，短文本/异常回落 Dart）。
//!
//! 与 Dart `goClean` 逐条等价：
//! 1. `\u00a0` → 空格，删除所有 `\r`；
//! 2. 按 `\n` 分行，每行先按 Dart `String.trim` 的空白集裁两端
//!    （含 U+0085、U+FEFF 等，`is_dart_space`）；
//! 3. 行内把 ECMAScript `\s+`（`is_js_space`，不含 U+0085）折叠成一个空格；
//! 4. 丢弃空行，非空行用 `\n` 拼接。
//!
//! 导出 `han_go_clean(ptr,len,out_len)`：失败返回 null（非法 UTF-8 / 内存不足），
//! 调用方回落 Dart 实现。

/// Dart `String.trim()` 认定的空白集合（与 speech.rs / htmltext.rs 一致）。
#[inline]
fn is_dart_space(c: char) -> bool {
    matches!(
        c as u32,
        0x20 | 0x09..=0x0D | 0x85 | 0xA0 | 0x1680 | 0x2000..=0x200A | 0x2028 | 0x2029 | 0x202F
            | 0x205F | 0x3000 | 0xFEFF
    )
}

/// ECMAScript `\s` 空白集合（Dart RegExp 实测：不含 U+0085）。
#[inline]
fn is_js_space(c: char) -> bool {
    matches!(
        c as u32,
        0x20 | 0x09..=0x0D | 0xA0 | 0x1680 | 0x2000..=0x200A | 0x2028 | 0x2029 | 0x202F | 0x205F
            | 0x3000 | 0xFEFF
    )
}

pub fn go_clean_str(value: &str) -> String {
    if value.is_empty() {
        return String::new();
    }
    let mut norm = String::with_capacity(value.len());
    for ch in value.chars() {
        match ch {
            '\r' => {}
            '\u{00A0}' => norm.push(' '),
            _ => norm.push(ch),
        }
    }
    let mut out = String::with_capacity(norm.len());
    for line in norm.split('\n') {
        let trimmed = line.trim_matches(is_dart_space);
        if trimmed.is_empty() {
            continue;
        }
        if !out.is_empty() {
            out.push('\n');
        }
        let mut in_space = false;
        for ch in trimmed.chars() {
            if is_js_space(ch) {
                if !in_space {
                    out.push(' ');
                    in_space = true;
                }
            } else {
                out.push(ch);
                in_space = false;
            }
        }
    }
    out
}

fn alloc_out(len: usize) -> *mut u8 {
    match std::alloc::Layout::from_size_align(if len == 0 { 1 } else { len }, 1) {
        Ok(layout) => unsafe { std::alloc::alloc(layout) },
        Err(_) => std::ptr::null_mut(),
    }
}

/// `goClean` 的 C ABI：UTF-8 进、UTF-8 出；失败返回 null。
///
/// # Safety
/// `(ptr,len)` 描述有效 UTF-8（`len==0` 时 `ptr` 可为空）；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_go_clean(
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
    let cleaned = go_clean_str(text);
    let total = cleaned.len();
    let out = alloc_out(total);
    if out.is_null() {
        return std::ptr::null_mut();
    }
    if total > 0 {
        std::ptr::copy_nonoverlapping(cleaned.as_ptr(), out, total);
    }
    *out_len = total;
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn folds_whitespace_and_keeps_nel_inside_line() {
        assert_eq!(
            go_clean_str("  第一行\u{00a0}\u{00a0}内容 \r\n\t\n  第二行\t  another   "),
            "第一行 内容\n第二行 another"
        );
        assert_eq!(go_clean_str("a \u{0085} b"), "a \u{0085} b");
        assert_eq!(go_clean_str("\u{0085}\u{feff} x \u{3000}\u{3000}y \u{0085}"), "x y");
        assert_eq!(go_clean_str(""), "");
        assert_eq!(go_clean_str(" \r\n\u{a0}\n\t "), "");
    }
}