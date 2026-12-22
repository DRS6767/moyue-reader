//! Go 站点适配器剩余主路径的 Rust FFI 导出（批 117）。
//!
//! 一次 `tl` 建树完成原 Dart `package:html` DOM 遍历/文本清洗，输出小端二进制；
//! 任一输入非法 / 建树体检未过 / 分配失败返回 null，调用方回落 Dart 原实现：
//!   * `han_aaatxt_search(html_ptr, html_len, out_len)`：
//!     `u32 count` + count×(`str id`+`str name`+`str author`+`str intro`+`str cover`)；
//!   * `han_n17k_detail(...)`：`str name`+`str intro`+`str cover`；
//!   * `han_n17k_toc(...)`：`u32 count` + count×(`str href`+`str name`+`str volume`)；
//!   * `han_wenku8_content(...)`：`u32 count` + count×(`u8 is_image`+`str text`)；
//!   * `han_ciweimao_content(...)`：`u32 count` + count×`str text`；
//!   * `han_buguxs_page(...)`：`u8 has_box` + `u32 count` + count×`str line` +
//!     `u8 has_next` + (`has_next==1` 时 `str next_raw`)。
//! 其中 `str = u32 字节长度 + UTF-8`。

use std::slice;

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

unsafe fn read_html<'a>(html_ptr: *const u8, html_len: usize) -> Option<&'a str> {
    let bytes: &[u8] = if html_len == 0 {
        &[]
    } else if html_ptr.is_null() {
        return None;
    } else {
        slice::from_raw_parts(html_ptr, html_len)
    };
    std::str::from_utf8(bytes).ok()
}

fn encode_aaatxt(items: &[crate::rule::AaatxtSearchItem]) -> Option<Vec<u8>> {
    let mut buf: Vec<u8> = Vec::with_capacity(32 + items.len() * 96);
    if !push_u32(&mut buf, items.len()) {
        return None;
    }
    for it in items {
        if !push_str(&mut buf, &it.id)
            || !push_str(&mut buf, &it.name)
            || !push_str(&mut buf, &it.author)
            || !push_str(&mut buf, &it.intro)
            || !push_str(&mut buf, &it.cover)
        {
            return None;
        }
    }
    Some(buf)
}

fn encode_n17k_detail(d: &crate::rule::N17kDetailOut) -> Option<Vec<u8>> {
    let mut buf: Vec<u8> = Vec::with_capacity(64);
    if !push_str(&mut buf, &d.name)
        || !push_str(&mut buf, &d.intro)
        || !push_str(&mut buf, &d.cover)
    {
        return None;
    }
    Some(buf)
}

fn encode_n17k_toc(items: &[crate::rule::N17kLink]) -> Option<Vec<u8>> {
    let mut buf: Vec<u8> = Vec::with_capacity(32 + items.len() * 64);
    if !push_u32(&mut buf, items.len()) {
        return None;
    }
    for it in items {
        if !push_str(&mut buf, &it.href)
            || !push_str(&mut buf, &it.name)
            || !push_str(&mut buf, &it.volume)
        {
            return None;
        }
    }
    Some(buf)
}

fn encode_wenku8(items: &[crate::rule::ExtraContentItem]) -> Option<Vec<u8>> {
    let mut buf: Vec<u8> = Vec::with_capacity(32 + items.len() * 64);
    if !push_u32(&mut buf, items.len()) {
        return None;
    }
    for it in items {
        buf.push(if it.is_image { 1 } else { 0 });
        if !push_str(&mut buf, &it.text) {
            return None;
        }
    }
    Some(buf)
}

fn encode_ciweimao(lines: &[String]) -> Option<Vec<u8>> {
    let mut buf: Vec<u8> = Vec::with_capacity(32 + lines.len() * 64);
    if !push_u32(&mut buf, lines.len()) {
        return None;
    }
    for l in lines {
        if !push_str(&mut buf, l) {
            return None;
        }
    }
    Some(buf)
}

fn encode_buguxs(p: &crate::rule::BuguxsPageOut) -> Option<Vec<u8>> {
    let mut buf: Vec<u8> = Vec::with_capacity(64 + p.lines.len() * 64);
    buf.push(if p.has_box { 1 } else { 0 });
    if !push_u32(&mut buf, p.lines.len()) {
        return None;
    }
    for l in &p.lines {
        if !push_str(&mut buf, l) {
            return None;
        }
    }
    match &p.next_raw {
        Some(s) => {
            buf.push(1);
            if !push_str(&mut buf, s) {
                return None;
            }
        }
        None => buf.push(0),
    }
    Some(buf)
}

fn encode_n8_plan(p: &crate::rule::N8Plan) -> Option<Vec<u8>> {
    let mut buf: Vec<u8> = Vec::with_capacity(32 + p.seed.len());
    if !push_str(&mut buf, &p.seed) || !push_str(&mut buf, &p.txt_dir) {
        return None;
    }
    Some(buf)
}

fn encode_sfacg_web_toc(items: &[crate::rule::SfacgWebTocItem]) -> Option<Vec<u8>> {
    let mut buf: Vec<u8> = Vec::with_capacity(32 + items.len() * 64);
    if !push_u32(&mut buf, items.len()) {
        return None;
    }
    for it in items {
        if !push_str(&mut buf, &it.cid)
            || !push_str(&mut buf, &it.name)
            || !push_str(&mut buf, &it.volume)
        {
            return None;
        }
    }
    Some(buf)
}

fn encode_sfacg_web_page(p: &crate::rule::SfacgWebPageOut) -> Option<Vec<u8>> {
    let mut buf: Vec<u8> = Vec::with_capacity(64 + p.lines.len() * 64);
    if !push_str(&mut buf, &p.page_title) {
        return None;
    }
    buf.push(if p.has_box { 1 } else { 0 });
    if !push_u32(&mut buf, p.lines.len()) {
        return None;
    }
    for l in &p.lines {
        if !push_str(&mut buf, l) {
            return None;
        }
    }
    Some(buf)
}

/// C ABI：aaa 小说搜索页解析。
///
/// # Safety
/// `html_ptr/html_len` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_aaatxt_search(
    html_ptr: *const u8,
    html_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    let Some(html) = read_html(html_ptr, html_len) else {
        return std::ptr::null_mut();
    };
    let Some(items) = crate::rule::aaatxt_search_dom(html) else {
        return std::ptr::null_mut();
    };
    let Some(bytes) = encode_aaatxt(&items) else {
        return std::ptr::null_mut();
    };
    alloc_out(&bytes, out_len)
}

/// C ABI：17K 详情页解析。
///
/// # Safety
/// `html_ptr/html_len` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_n17k_detail(
    html_ptr: *const u8,
    html_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    let Some(html) = read_html(html_ptr, html_len) else {
        return std::ptr::null_mut();
    };
    let Some(d) = crate::rule::n17k_detail_dom(html) else {
        return std::ptr::null_mut();
    };
    let Some(bytes) = encode_n17k_detail(&d) else {
        return std::ptr::null_mut();
    };
    alloc_out(&bytes, out_len)
}

/// C ABI：17K 目录页解析。
///
/// # Safety
/// `html_ptr/html_len` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_n17k_toc(
    html_ptr: *const u8,
    html_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    let Some(html) = read_html(html_ptr, html_len) else {
        return std::ptr::null_mut();
    };
    let Some(items) = crate::rule::n17k_toc_dom(html) else {
        return std::ptr::null_mut();
    };
    let Some(bytes) = encode_n17k_toc(&items) else {
        return std::ptr::null_mut();
    };
    alloc_out(&bytes, out_len)
}

/// C ABI：文库8 正文页解析。
///
/// # Safety
/// `html_ptr/html_len` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_wenku8_content(
    html_ptr: *const u8,
    html_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    let Some(html) = read_html(html_ptr, html_len) else {
        return std::ptr::null_mut();
    };
    let Some(items) = crate::rule::wenku8_content_dom(html) else {
        return std::ptr::null_mut();
    };
    let Some(bytes) = encode_wenku8(&items) else {
        return std::ptr::null_mut();
    };
    alloc_out(&bytes, out_len)
}

/// C ABI：刺猬猫解密后正文 HTML 解析。
///
/// # Safety
/// `html_ptr/html_len` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_ciweimao_content(
    html_ptr: *const u8,
    html_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    let Some(html) = read_html(html_ptr, html_len) else {
        return std::ptr::null_mut();
    };
    let Some(lines) = crate::rule::ciweimao_content_dom(html) else {
        return std::ptr::null_mut();
    };
    let Some(bytes) = encode_ciweimao(&lines) else {
        return std::ptr::null_mut();
    };
    alloc_out(&bytes, out_len)
}

/// C ABI：布谷小说网单页正文解析。
///
/// # Safety
/// `html_ptr/html_len` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_buguxs_page(
    html_ptr: *const u8,
    html_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    let Some(html) = read_html(html_ptr, html_len) else {
        return std::ptr::null_mut();
    };
    let Some(p) = crate::rule::buguxs_page_dom(html) else {
        return std::ptr::null_mut();
    };
    let Some(bytes) = encode_buguxs(&p) else {
        return std::ptr::null_mut();
    };
    alloc_out(&bytes, out_len)
}

/// C ABI：n8novel 章节页取 seed/txtDir。
///
/// # Safety
/// `html_ptr/html_len` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_n8_plan(
    html_ptr: *const u8,
    html_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    let Some(html) = read_html(html_ptr, html_len) else {
        return std::ptr::null_mut();
    };
    let plan = crate::rule::n8_plan_from_html(html);
    let Some(bytes) = encode_n8_plan(&plan) else {
        return std::ptr::null_mut();
    };
    alloc_out(&bytes, out_len)
}

/// C ABI：n8novel 正文页解析。
///
/// # Safety
/// `html_ptr/html_len` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_n8_content(
    html_ptr: *const u8,
    html_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    let Some(html) = read_html(html_ptr, html_len) else {
        return std::ptr::null_mut();
    };
    let Some(items) = crate::rule::n8_content_dom(html) else {
        return std::ptr::null_mut();
    };
    let Some(bytes) = encode_wenku8(&items) else {
        return std::ptr::null_mut();
    };
    alloc_out(&bytes, out_len)
}

/// C ABI：SF 网页兜底目录解析。
///
/// # Safety
/// `html_ptr/html_len` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_sfacg_web_toc(
    html_ptr: *const u8,
    html_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    let Some(html) = read_html(html_ptr, html_len) else {
        return std::ptr::null_mut();
    };
    let Some(items) = crate::rule::sfacg_web_toc_dom(html) else {
        return std::ptr::null_mut();
    };
    let Some(bytes) = encode_sfacg_web_toc(&items) else {
        return std::ptr::null_mut();
    };
    alloc_out(&bytes, out_len)
}

/// C ABI：SF 网页兜底正文页解析（title + 容器段落）。
///
/// # Safety
/// `html_ptr/html_len` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_sfacg_web_page(
    html_ptr: *const u8,
    html_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    let Some(html) = read_html(html_ptr, html_len) else {
        return std::ptr::null_mut();
    };
    let Some(p) = crate::rule::sfacg_web_page_dom(html) else {
        return std::ptr::null_mut();
    };
    let Some(bytes) = encode_sfacg_web_page(&p) else {
        return std::ptr::null_mut();
    };
    alloc_out(&bytes, out_len)
}

/// C ABI：正文片段清洗（`cleanBodyLines` 无用户规则路径）。
///
/// # Safety
/// `raw_ptr/raw_len` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_clean_body_lines(
    raw_ptr: *const u8,
    raw_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    let Some(raw) = read_html(raw_ptr, raw_len) else {
        return std::ptr::null_mut();
    };
    let Some(lines) = crate::rule::clean_body_lines_dom(raw) else {
        return std::ptr::null_mut();
    };
    let Some(bytes) = encode_ciweimao(&lines) else {
        return std::ptr::null_mut();
    };
    alloc_out(&bytes, out_len)
}