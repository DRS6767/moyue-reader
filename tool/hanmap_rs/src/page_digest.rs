//! 页面摘要（`assistant/search/page_reader.dart::digestHtml`）的 C ABI 包装。
//!
//! 导出 `han_page_digest(html_ptr, html_len, out_len)`：
//!   - 与规则引擎共用 `rule::build_doc`（htmlnorm + tl）；不支持的结构返回 null
//!     由 Dart 回落原 `package:html` 实现。
//!   - 输出 UTF-8，NUL 分隔字段（末尾带 NUL）：
//!     `title`, `charset`, `text`, `link_count`,
//!     每个链接 `href`, `text`（原样候选，未做绝对化/去重/80 字截断）,
//!     `form_count`,
//!     每个表单 `action`, `method_present("1"/"0")`, `method_raw`, `field_count`,
//!     每个字段 `name`, `value`。
//!   - 返回 null 表示解析不支持、非 UTF-8 或结果含 NUL，调用方回落原 DOM。

use std::slice;

use crate::rule::page_digest_dom;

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
pub unsafe extern "C" fn han_page_digest(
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
    let Some(out) = page_digest_dom(html) else {
        return std::ptr::null_mut();
    };
    let mut bytes: Vec<u8> = Vec::with_capacity(256);
    if !push_field(&mut bytes, &out.title)
        || !push_field(&mut bytes, &out.charset)
        || !push_field(&mut bytes, &out.text)
    {
        return std::ptr::null_mut();
    }
    if !push_field(&mut bytes, &out.links.len().to_string()) {
        return std::ptr::null_mut();
    }
    for l in out.links.iter() {
        if !push_field(&mut bytes, &l.href) || !push_field(&mut bytes, &l.text) {
            return std::ptr::null_mut();
        }
    }
    if !push_field(&mut bytes, &out.forms.len().to_string()) {
        return std::ptr::null_mut();
    }
    for f in out.forms.iter() {
        if !push_field(&mut bytes, &f.action)
            || !push_field(&mut bytes, if f.method_present { "1" } else { "0" })
            || !push_field(&mut bytes, &f.method_raw)
            || !push_field(&mut bytes, &f.fields.len().to_string())
        {
            return std::ptr::null_mut();
        }
        for field in f.fields.iter() {
            if !push_field(&mut bytes, &field.name) || !push_field(&mut bytes, &field.value) {
                return std::ptr::null_mut();
            }
        }
    }
    alloc_out(&bytes, out_len)
}