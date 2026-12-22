//! EPUB 单章抽取的 C ABI 包装。
//!
//! 导出 `han_epub_chapter(input_ptr, input_len, out_len) -> *mut u8`，输出自定义
//! 二进制（小端）：
//! ```text
//!   title_len : u32
//!   title     : [u8; title_len]（UTF-8）
//!   count     : u32
//!   repeat count:
//!     kind : u8（0 = 文本片段，1 = 图片 src）
//!     len  : u32
//!     data : [u8; len]（UTF-8）
//! ```
//! 任何无法保证与 `package:html` 一致的情况返回 null，Dart 侧回落原实现。

use std::slice;

fn push_u32(out: &mut Vec<u8>, v: usize) -> Option<()> {
    let n = u32::try_from(v).ok()?;
    out.extend_from_slice(&n.to_le_bytes());
    Some(())
}

fn serialize(ch: &crate::rule::EpubChapterRaw) -> Option<Vec<u8>> {
    let mut out = Vec::new();
    push_u32(&mut out, ch.title.len())?;
    out.extend_from_slice(ch.title.as_bytes());
    push_u32(&mut out, ch.chunks.len())?;
    for c in ch.chunks.iter() {
        match c {
            crate::rule::EpubChunk::Text(t) => {
                out.push(0);
                push_u32(&mut out, t.len())?;
                out.extend_from_slice(t.as_bytes());
            }
            crate::rule::EpubChunk::Img(s) => {
                out.push(1);
                push_u32(&mut out, s.len())?;
                out.extend_from_slice(s.as_bytes());
            }
        }
    }
    Some(out)
}

/// EPUB 章节正文抽取；失败/不保证一致返回 null。
///
/// # Safety
/// `input_ptr`/`input_len` 描述一段可读的 UTF-8 字节；`out_len` 非空可写。
#[no_mangle]
pub unsafe extern "C" fn han_epub_chapter(
    input_ptr: *const u8,
    input_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    if input_ptr.is_null() && input_len != 0 {
        return std::ptr::null_mut();
    }
    let input = if input_len == 0 {
        &[][..]
    } else {
        slice::from_raw_parts(input_ptr, input_len)
    };
    let html = match std::str::from_utf8(input) {
        Ok(s) => s,
        Err(_) => return std::ptr::null_mut(),
    };
    let raw = match crate::rule::extract_epub_chapter(html) {
        Some(v) => v,
        None => return std::ptr::null_mut(),
    };
    let out = match serialize(&raw) {
        Some(v) => v,
        None => return std::ptr::null_mut(),
    };
    let ptr = crate::han_alloc(out.len());
    if ptr.is_null() {
        return std::ptr::null_mut();
    }
    std::ptr::copy_nonoverlapping(out.as_ptr(), ptr, out.len());
    *out_len = out.len();
    ptr
}