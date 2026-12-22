//! 导航扫描（`toc_reader.dart` 的 `readChapterPage` / `find*`）的 C ABI 包装。
//!
//! 导出 `han_page_nav_scan(html_ptr, html_len, out_len)`：
//!   - 与规则引擎共用 `rule::build_doc`（htmlnorm + tl）；不支持的结构或
//!     结果含 NUL 时返回 null，由 Dart 整条回落原 `package:html` 实现。
//!   - 输出 UTF-8，NUL 分隔字段（末尾带 NUL）：
//!     `h1`, `title`, `anchor_count`，每条 anchor `href`, `text`。
//!   - `h1/title/锚点文本` 均为 `Doc::text_of` 原始后代文本，不含注释；
//!     Dart 侧再做空白折叠、trim、长度过滤与 URL 解析，保证语义一致。

use std::slice;

use crate::rule::extract_page_nav;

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
        // SAFETY: ptr is valid for bytes.len() bytes.
        unsafe {
            std::ptr::copy_nonoverlapping(bytes.as_ptr(), ptr, bytes.len());
        }
    }
    unsafe {
        *out_len = bytes.len();
    }
    ptr
}

fn push_field(bytes: &mut Vec<u8>, s: &str) -> bool {
    if s.contains('\0') {
        return false;
    }
    bytes.extend_from_slice(s.as_bytes());
    bytes.push(0);
    true
}

/// # Safety
/// `html_ptr/html_len` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_page_nav_scan(
    html_ptr: *const u8,
    html_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    let html_bytes: &[u8] = if html_len == 0 {
        &[]
    } else if html_ptr.is_null() {
        return std::ptr::null_mut();
    } else {
        slice::from_raw_parts(html_ptr, html_len)
    };
    let Ok(html) = std::str::from_utf8(html_bytes) else {
        return std::ptr::null_mut();
    };
    let Some(out) = extract_page_nav(html) else {
        return std::ptr::null_mut();
    };
    let mut bytes: Vec<u8> = Vec::with_capacity(64 + out.anchors.len() * 32);
    if !push_field(&mut bytes, &out.h1)
        || !push_field(&mut bytes, &out.title)
        || !push_field(&mut bytes, &out.anchors.len().to_string())
    {
        return std::ptr::null_mut();
    }
    for a in out.anchors.iter() {
        if !push_field(&mut bytes, &a.href) || !push_field(&mut bytes, &a.text) {
            return std::ptr::null_mut();
        }
    }
    alloc_out(&bytes, out_len)
}