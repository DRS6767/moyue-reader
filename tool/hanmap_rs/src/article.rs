//! 文章正文抽取（`assistant/search/article_extractor.dart::extractArticle`）的
//! C ABI 包装。
//!
//! 导出 `han_article_plan(html_ptr, html_len, out_len)`：
//!   - 与规则引擎共用 `rule::build_doc`（htmlnorm + tl）；不支持的结构返回 null
//!     由 Dart 回落原 `package:html` 实现。
//!   - 输出 UTF-8，NUL 分隔字段（末尾带 NUL）：
//!     `doc_title`, `more("1"/"0")`, `candidate_count`,
//!     每个候选 `raw`, `score`, `tag`, `id`, `class`, `h1`, `para_count`, 每个段落,
//!     `body_raw`, `body_h1`, `body_para_count`, 每个段落。
//!   - 返回 null 表示解析不支持、非 UTF-8 或结果含 NUL，调用方回落原 DOM。

use std::slice;

use crate::rule::article_plan_dom;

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

fn push_le_u32(bytes: &mut Vec<u8>, v: u32) {
    bytes.extend_from_slice(&v.to_le_bytes());
}

/// 紧致二进制字符串字段：u32 字节长度 + UTF-8 原文；含 NUL 或超长返回 false
/// （整次返回 null 由 Dart 回落 DOM，与旧文本协议拒绝字段内 NUL 一致）。
fn push_bin_str(bytes: &mut Vec<u8>, s: &str) -> bool {
    let b = s.as_bytes();
    if b.contains(&0) || b.len() > u32::MAX as usize {
        return false;
    }
    push_le_u32(bytes, b.len() as u32);
    bytes.extend_from_slice(b);
    true
}

fn push_bin_strs(bytes: &mut Vec<u8>, list: &[String]) -> bool {
    push_le_u32(bytes, list.len() as u32);
    for s in list.iter() {
        if !push_bin_str(bytes, s) {
            return false;
        }
    }
    true
}

/// # Safety
/// `html_ptr/html_len` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_article_plan(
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
    let Some(out) = article_plan_dom(html) else {
        return std::ptr::null_mut();
    };
    let mut bytes: Vec<u8> = Vec::with_capacity(512);
    if !push_field(&mut bytes, &out.doc_title)
        || !push_field(&mut bytes, if out.more { "1" } else { "0" })
        || !push_field(&mut bytes, &out.candidates.len().to_string())
    {
        return std::ptr::null_mut();
    }
    for c in out.candidates.iter() {
        if !c.score.is_finite() {
            return std::ptr::null_mut();
        }
        if !push_field(&mut bytes, &c.raw.to_string())
            || !push_field(&mut bytes, &format!("{:?}", c.score))
            || !push_field(&mut bytes, &c.tag)
            || !push_field(&mut bytes, &c.id)
            || !push_field(&mut bytes, &c.class)
            || !push_field(&mut bytes, &c.h1)
            || !push_field(&mut bytes, &c.paragraphs.len().to_string())
        {
            return std::ptr::null_mut();
        }
        for p in c.paragraphs.iter() {
            if !push_field(&mut bytes, p) {
                return std::ptr::null_mut();
            }
        }
    }
    if !push_field(&mut bytes, &out.body_raw.to_string())
        || !push_field(&mut bytes, &out.body_h1)
        || !push_field(&mut bytes, &out.body_paragraphs.len().to_string())
    {
        return std::ptr::null_mut();
    }
    for p in out.body_paragraphs.iter() {
        if !push_field(&mut bytes, p) {
            return std::ptr::null_mut();
        }
    }
    alloc_out(&bytes, out_len)
}

/// # Safety
/// `html_ptr/html_len` 描述有效内存；`out_len` 可写。
///
/// 与 `han_article_plan` 同输入同回落条件，输出紧凑二进制（little-endian）：
///   `str doc_title`，`u8 more`，`u32 cand_count`；
///   每候选：`u32 raw`，`f64 score`，`str tag`，`str id`，`str class`，
///   `str h1`，`u32 para_count + 每段 str`；
///   最后 `u32 body_raw`，`str body_h1`，`u32 body_para_count + 每段 str`。
/// 其中 `str = u32 字节长度 + UTF-8`。score 非有限或任意字段含 NUL 返回 null。
#[no_mangle]
pub unsafe extern "C" fn han_article_plan_bin(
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
    let Some(out) = article_plan_dom(html) else {
        return std::ptr::null_mut();
    };
    let mut bytes: Vec<u8> = Vec::with_capacity(512);
    if !push_bin_str(&mut bytes, &out.doc_title) {
        return std::ptr::null_mut();
    }
    bytes.push(if out.more { 1 } else { 0 });
    push_le_u32(&mut bytes, out.candidates.len() as u32);
    for c in out.candidates.iter() {
        if !c.score.is_finite() || c.raw > u32::MAX as usize {
            return std::ptr::null_mut();
        }
        push_le_u32(&mut bytes, c.raw as u32);
        bytes.extend_from_slice(&c.score.to_le_bytes());
        if !push_bin_str(&mut bytes, &c.tag)
            || !push_bin_str(&mut bytes, &c.id)
            || !push_bin_str(&mut bytes, &c.class)
            || !push_bin_str(&mut bytes, &c.h1)
            || !push_bin_strs(&mut bytes, &c.paragraphs)
        {
            return std::ptr::null_mut();
        }
    }
    if out.body_raw > u32::MAX as usize {
        return std::ptr::null_mut();
    }
    push_le_u32(&mut bytes, out.body_raw as u32);
    if !push_bin_str(&mut bytes, &out.body_h1)
        || !push_bin_strs(&mut bytes, &out.body_paragraphs)
    {
        return std::ptr::null_mut();
    }
    alloc_out(&bytes, out_len)
}