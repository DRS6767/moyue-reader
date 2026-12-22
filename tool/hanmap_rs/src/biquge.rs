//! Go 站点适配器：笔趣阁 345（xbiquge345）搜索页解析的 Rust 实现。
//!
//! 与 Dart `_biquge345Search`（`lib/data/go_site_adapters.dart`）等价：
//! 遍历所有 class 含 token `search` 的元素，取其直接 `<li>` 子元素（跳过 `li.fen`），
//! 在 `.name` 祖先下的 `<a>` 中找首个非空书名（修掉旧实现首个空链接触发空书名并
//! 占用去重 id 的 bug），用 `/book/(\d+)` 提取 id 并按首次出现去重，再从 `.zuo` /
//! `.jie` 祖先下最后一个 `<a>` 的 `goTextClean` 文本取作者与最新章节。
//!
//! 导出 `han_biquge345_search(html_ptr, html_len, out_len)`：UTF-8 进，二进制（小端）出：
//! `u32 count` + count×(`str id` + `str name` + `str author` + `str latest`)，
//! 其中 `str = u32 字节长度 + UTF-8`。非法 UTF-8 / build_doc 门槛未过 / 分配失败返回 null，
//! 调用方回落 Dart DOM 实现。

use std::slice;

use crate::rule::biquge345_search_dom;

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

fn encode(items: &[crate::rule::Biquge345Item]) -> Option<Vec<u8>> {
    let mut buf: Vec<u8> = Vec::with_capacity(64 + items.len() * 64);
    if !push_u32(&mut buf, items.len()) {
        return None;
    }
    for it in items {
        if !push_str(&mut buf, &it.id)
            || !push_str(&mut buf, &it.name)
            || !push_str(&mut buf, &it.author)
            || !push_str(&mut buf, &it.latest)
        {
            return None;
        }
    }
    Some(buf)
}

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
        unsafe {
            std::ptr::copy_nonoverlapping(bytes.as_ptr(), ptr, bytes.len());
        }
    }
    unsafe {
        *out_len = bytes.len();
    }
    ptr
}

/// C ABI：笔趣阁 345 搜索结果页解析。
///
/// # Safety
/// `html_ptr/html_len` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_biquge345_search(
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
    let Some(items) = biquge345_search_dom(html) else {
        return std::ptr::null_mut();
    };
    let Some(bytes) = encode(&items) else {
        return std::ptr::null_mut();
    };
    alloc_out(&bytes, out_len)
}