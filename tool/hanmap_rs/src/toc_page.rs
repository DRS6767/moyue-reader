//! 目录页主路径扫描（`toc_reader.readTocFull`）的 C ABI 包装。
//!
//! 导出 `han_toc_page_plan(html_ptr, html_len, sel_ptr, sel_len, out_len)`：
//!   - 与规则引擎共用 `rule::build_doc`（htmlnorm + tl）；不支持的结构、
//!     缺 body、非简单 selector（回落 Dart 原生选择器路径）或结果含 NUL 时
//!     返回 null，由 Dart 整条回落原 `package:html` 实现。
//!   - 输出 UTF-8，NUL 分隔字段（末尾带 NUL）：
//!     `anchor_count`,
//!     每条 anchor：`id`, `in_selector("0"/"1")`, `ancestor_count`, 各祖先 id,
//!     `href`, `text`,
//!     最后 `body_id`, `html_id`。
//!   - 祖先链是直接父元素 → 根元素（不含 #document），与 Dart
//!     `anchor.parent` 向上遍历一致。

use std::slice;

use crate::rule::{toc_page_plan_dom, toc_page_plan_dom_bin};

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

/// 直接写十进制 u32 + NUL，免掉每个 id / 计数一次 `to_string()` 堆分配。
fn push_u32(bytes: &mut Vec<u8>, mut v: u32) {
    if v == 0 {
        bytes.extend_from_slice(b"0\0");
        return;
    }
    let mut buf = [0u8; 10];
    let mut at = 10usize;
    while v > 0 {
        at -= 1;
        buf[at] = b'0' + (v % 10) as u8;
        v /= 10;
    }
    bytes.extend_from_slice(&buf[at..]);
    bytes.push(0);
}

/// # Safety
/// `html_ptr/html_len`、`sel_ptr/sel_len` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_toc_page_plan(
    html_ptr: *const u8,
    html_len: usize,
    sel_ptr: *const u8,
    sel_len: usize,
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
    let sel_bytes: &[u8] = if sel_len == 0 {
        &[]
    } else if sel_ptr.is_null() {
        return std::ptr::null_mut();
    } else {
        slice::from_raw_parts(sel_ptr, sel_len)
    };
    let Ok(html) = std::str::from_utf8(html_bytes) else {
        return std::ptr::null_mut();
    };
    let Ok(sel) = std::str::from_utf8(sel_bytes) else {
        return std::ptr::null_mut();
    };
    let Some(out) = toc_page_plan_dom(html, sel) else {
        return std::ptr::null_mut();
    };
    let mut bytes: Vec<u8> = Vec::with_capacity(64 + out.anchors.len() * 96);
    push_u32(&mut bytes, out.anchors.len() as u32);
    for a in out.anchors.iter() {
        push_u32(&mut bytes, a.id);
        if a.in_selector {
            bytes.extend_from_slice(b"1\0");
        } else {
            bytes.extend_from_slice(b"0\0");
        }
        push_u32(&mut bytes, a.ancestors.len() as u32);
        for p in a.ancestors.iter() {
            push_u32(&mut bytes, *p);
        }
        if !push_field(&mut bytes, &a.href) || !push_field(&mut bytes, &a.text) {
            return std::ptr::null_mut();
        }
    }
    push_u32(&mut bytes, out.body_id);
    push_u32(&mut bytes, out.html_id);
    alloc_out(&bytes, out_len)
}

/// # Safety
/// `html_ptr/html_len`、`sel_ptr/sel_len` 描述有效内存；`out_len` 可写。
///
/// 与 `han_toc_page_plan` 同输入同回落条件，输出改为紧凑二进制（little-endian
/// u32）：`anchor_count`；每条 anchor：`id`, `flags`(bit0=in_selector),
/// `anc_count`, `anc_count × 祖先 id`, `href_len + href UTF-8`,
/// `text_len + text UTF-8`；最后 `body_id`, `html_id`。
#[no_mangle]
pub unsafe extern "C" fn han_toc_page_plan_bin(
    html_ptr: *const u8,
    html_len: usize,
    sel_ptr: *const u8,
    sel_len: usize,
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
    let sel_bytes: &[u8] = if sel_len == 0 {
        &[]
    } else if sel_ptr.is_null() {
        return std::ptr::null_mut();
    } else {
        slice::from_raw_parts(sel_ptr, sel_len)
    };
    let Ok(html) = std::str::from_utf8(html_bytes) else {
        return std::ptr::null_mut();
    };
    let Ok(sel) = std::str::from_utf8(sel_bytes) else {
        return std::ptr::null_mut();
    };
    let Some(bytes) = toc_page_plan_dom_bin(html, sel) else {
        return std::ptr::null_mut();
    };
    alloc_out(&bytes, out_len)
}