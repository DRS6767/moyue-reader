//! 批 106：AI 工具 extract_core（Dart `extractFromHtml`）的 C ABI 包装。
//!
//! 导出 `han_extract_core(html_ptr, html_len, req_ptr, req_len, out_len) -> *mut u8`：
//!   - `html_ptr/html_len`：待抽取的 HTML 原文（UTF-8，可含 NUL，按长度传）。
//!   - `req_ptr/req_len`：UTF-8 请求，NUL 分隔字段：
//!     0 attr（`text` / `html` / `href` / `src`，空串按 `text`）
//!     1 selector（原始串，Rust 侧做 Dart trim；空 = 取 root 本身）
//!     2 all（`1` / `0`）
//!     3 join（`html` 属性的连接串；空则用 `\n`）
//!     4.. 用户 strip 选择器（每项一个字段，空串忽略；默认三项由 Rust 补）
//!   - 输出二进制（小端）：
//!     `u32 matched` + `u32 kind`（0=最终文本 / 1=原始属性值列表）
//!     kind=0：`u32 len` + UTF-8 字节
//!     kind=1：`u32 count` + count ×（`u32 len` + UTF-8 字节）
//!   - 返回 null：HTML 过大/建树闸门不通过/请求非法 —— 调用方回落 Dart 实现。

use std::slice;

use crate::rule::{extract_core_dom, ExtractCoreOut};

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

fn put_u32(out: &mut Vec<u8>, v: usize) {
    out.extend_from_slice(&(v as u32).to_le_bytes());
}

fn put_str(out: &mut Vec<u8>, s: &str) {
    put_u32(out, s.len());
    out.extend_from_slice(s.as_bytes());
}

/// # Safety
/// `html_ptr/html_len` 与 `req_ptr/req_len` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_extract_core(
    html_ptr: *const u8,
    html_len: usize,
    req_ptr: *const u8,
    req_len: usize,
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
    let req_bytes: &[u8] = if req_len == 0 {
        &[]
    } else if req_ptr.is_null() {
        return std::ptr::null_mut();
    } else {
        slice::from_raw_parts(req_ptr, req_len)
    };
    let Ok(html) = std::str::from_utf8(html_bytes) else {
        return std::ptr::null_mut();
    };
    let Ok(req_str) = std::str::from_utf8(req_bytes) else {
        return std::ptr::null_mut();
    };
    let f: Vec<&str> = req_str.split('\0').collect();
    if f.len() < 4 {
        return std::ptr::null_mut();
    }
    let attr = f[0];
    let selector = f[1];
    let all = match f[2] {
        "1" => true,
        "0" => false,
        _ => return std::ptr::null_mut(),
    };
    let join = f[3];
    let strip: Vec<&str> = f[4..].to_vec();
    let Some(res) = extract_core_dom(html, selector, attr, all, join, &strip) else {
        return std::ptr::null_mut();
    };
    let mut out: Vec<u8> = Vec::new();
    match res {
        ExtractCoreOut::Final { matched, text } => {
            put_u32(&mut out, matched);
            put_u32(&mut out, 0);
            put_str(&mut out, &text);
        }
        ExtractCoreOut::RawParts { matched, parts } => {
            put_u32(&mut out, matched);
            put_u32(&mut out, 1);
            put_u32(&mut out, parts.len());
            for p in parts.iter() {
                put_str(&mut out, p);
            }
        }
    }
    alloc_out(&out, out_len)
}