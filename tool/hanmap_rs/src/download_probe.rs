//! AI 工具下载入口探测（`lib/assistant/tools/download_probe.dart`）的 Rust 预扫描。
//!
//! 原 Dart 实现在每次 `web_fetch` 都会 `package:html` 整页建 DOM，逐链接做
//! `_labelOf`（子树 text + `querySelector('img')` + 多次 `RegExp(r'\s+')` 编译），
//! 再为 `probe_downloads` 重新 `parse` 一次取标题；90KB / 600 链接页面实测 34ms。
//! 原生侧一次 `tl` 建树并完成候选提取，下载判定/URL 解析仍留在 Dart，逐字对齐：
//!   * 标题：文档顺序首个 `<title>` 的 `el.text` 做 `\s+`→空格 + Dart trim；
//!   * 元素：文档顺序所有 `a, area, button, input`，`href`/`onclick` 做 Dart trim，
//!     `download` 看属性是否存在，`label` 按 `_labelOf`（input/area 取 value+alt，
//!     其余取 `el.text`，再加首个后代 `<img>` 的 alt、title、aria-label）后 squash；
//!   * 表单：文档顺序所有 `form`，`action` 做 Dart trim，`method` 缺省为 `"get"`，
//!     `said` 按后代 `input, button, a` 文档顺序拼接 value + onclick + 非空 el.text。
//!
//! 导出 `han_download_probe(html_ptr, html_len, out_len)`，二进制（小端）：
//! `str title` + `u32 elem_count` + elem_count×(`str tag` + `str href` + `str onclick` +
//! `u8 has_download` + `str label`) + `u32 form_count` +
//! form_count×(`str action` + `str method` + `str said`)。
//! 非法 UTF-8 / build_doc 门槛未过 / 分配失败返回 null，Dart 回落原 DOM 实现。

use std::slice;

use crate::rule::download_probe_dom;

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

fn encode(out: &crate::rule::DownloadProbeOut) -> Option<Vec<u8>> {
    let mut buf: Vec<u8> = Vec::with_capacity(
        64 + out.elements.len() * 80 + out.forms.len() * 64,
    );
    if !push_str(&mut buf, &out.title) {
        return None;
    }
    if !push_u32(&mut buf, out.elements.len()) {
        return None;
    }
    for e in &out.elements {
        if !push_str(&mut buf, &e.tag)
            || !push_str(&mut buf, &e.href)
            || !push_str(&mut buf, &e.onclick)
        {
            return None;
        }
        buf.push(if e.has_download { 1 } else { 0 });
        if !push_str(&mut buf, &e.label) {
            return None;
        }
    }
    if !push_u32(&mut buf, out.forms.len()) {
        return None;
    }
    for f in &out.forms {
        if !push_str(&mut buf, &f.action)
            || !push_str(&mut buf, &f.method)
            || !push_str(&mut buf, &f.said)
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

/// C ABI：网页下载入口预扫描。
///
/// # Safety
/// `html_ptr/html_len` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_download_probe(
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
    let Some(out) = download_probe_dom(html) else {
        return std::ptr::null_mut();
    };
    let Some(bytes) = encode(&out) else {
        return std::ptr::null_mut();
    };
    alloc_out(&bytes, out_len)
}