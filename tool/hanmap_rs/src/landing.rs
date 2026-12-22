//! 搜索落地页书页判定探针（批 121）。
//!
//! 背景：`SourceRepo.landingBook` 只从落地页读书名 / 标题 / 目录特征 / 作者 / 封面，
//! 却每次 `html_parser.parse` 整页建 DOM。实测 100KB 落地页 Dom+查询 29ms；
//! 原生一次解析 + 复用已有 CSS 引擎后由 Dart 直接判断。
//!
//! 输出（全部小端）：
//!   str h1、str title、u32 toc_like、u8 has_toc_container、str author、str cover
//! 其中 str = u32 字节长度 + UTF-8。解析失败/超限返回 null 交 Dart 回落 DOM。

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

fn encode(p: &crate::rule::LandingProbeOut) -> Option<Vec<u8>> {
    let mut out = Vec::new();
    if !push_str(&mut out, &p.h1)
        || !push_str(&mut out, &p.title)
        || !push_u32(&mut out, p.toc_like)
    {
        return None;
    }
    out.push(if p.has_toc_container { 1 } else { 0 });
    if !push_str(&mut out, &p.author) || !push_str(&mut out, &p.cover) {
        return None;
    }
    Some(out)
}

/// C ABI：输入 UTF-8 HTML；输出见模块注释；失败返回 null。
///
/// # Safety
/// `ptr`/`len` 描述一段可读内存（允许 0 长度）；`out_len` 非空可写。
#[no_mangle]
pub unsafe extern "C" fn han_landing_probe(
    ptr: *const u8,
    len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    if ptr.is_null() && len != 0 {
        return std::ptr::null_mut();
    }
    let bytes: &[u8] = if len == 0 {
        &[]
    } else {
        slice::from_raw_parts(ptr, len)
    };
    let Ok(html) = std::str::from_utf8(bytes) else {
        return std::ptr::null_mut();
    };
    let Some(probe) = crate::rule::landing_probe_dom(html) else {
        return std::ptr::null_mut();
    };
    let Some(out) = encode(&probe) else {
        return std::ptr::null_mut();
    };
    let cap = if out.is_empty() { 1 } else { out.len() };
    let op = crate::han_alloc(cap);
    if op.is_null() {
        return std::ptr::null_mut();
    }
    if !out.is_empty() {
        std::ptr::copy_nonoverlapping(out.as_ptr(), op, out.len());
    }
    *out_len = out.len();
    op
}