//! 页面链接提取的 C ABI（`rule::extract_page_links` 的薄封装）。
//!
//! 给 `lib/assistant/search/page_pager.dart` 的 `findContentNextPage` /
//! `findNextChapterLink` 用：这两处以前每章都要 `package:html` 整页建 DOM
//! （实测 64KB 章节页约 15ms，Android 更慢），实际只需要页面里的
//! `<a href>` / `<link rel>`。这里复用规则引擎的 htmlnorm + tl 建树，把
//! 链接记录打包回 Dart；`htmlnorm` 不支持的页面返回 null，Dart 自动回落
//! 原来的 `package:html` 实现，结果保持一致。
//!
//! 输出为小端二进制：
//!   `u32 count`
//!   count × [ `u32 kind` (0=link, 1=a), `u32 href_len` + utf8,
//!             `u32 rel_len` + utf8, `u32 text_len` + utf8 ]

use crate::rule::{
    extract_content_next_links, extract_page_links, extract_page_toc, extract_page_toc_filtered,
    extract_toc_fallback, PageLink, PageTocScan,
};

fn alloc_out(len: usize) -> *mut u8 {
    match std::alloc::Layout::from_size_align(if len == 0 { 1 } else { len }, 1) {
        Ok(layout) => unsafe { std::alloc::alloc(layout) },
        Err(_) => std::ptr::null_mut(),
    }
}

fn push_str(buf: &mut Vec<u8>, s: &str) {
    buf.extend_from_slice(&(s.len() as u32).to_le_bytes());
    buf.extend_from_slice(s.as_bytes());
}

/// 提取页面里的 `<a href>` 与 `<link rel>`。
///
/// 返回 null = 参数非法 / 非法 UTF-8 / htmlnorm 不支持此页面（走 Dart 原实现）。
///
/// # Safety
/// `(ptr,len)` 描述有效 UTF-8（`len==0` 时 `ptr` 可为空）；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_page_links(
    ptr: *const u8,
    len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    let bytes: &[u8] = if len == 0 {
        &[]
    } else if ptr.is_null() {
        return std::ptr::null_mut();
    } else {
        std::slice::from_raw_parts(ptr, len)
    };
    let Ok(text) = std::str::from_utf8(bytes) else {
        return std::ptr::null_mut();
    };
    let Some(links) = extract_page_links(text) else {
        return std::ptr::null_mut();
    };
    let mut buf: Vec<u8> = Vec::with_capacity(4 + links.len() * 24);
    buf.extend_from_slice(&(links.len() as u32).to_le_bytes());
    for l in &links {
        buf.extend_from_slice(&(if l.is_anchor { 1u32 } else { 0u32 }).to_le_bytes());
        push_str(&mut buf, &l.href);
        push_str(&mut buf, &l.rel);
        push_str(&mut buf, &l.text);
    }
    let total = buf.len();
    let out = alloc_out(total);
    if out.is_null() {
        return std::ptr::null_mut();
    }
    std::ptr::copy_nonoverlapping(buf.as_ptr(), out, total);
    *out_len = total;
    out
}

/// 目录页分页识别所需数据（`findTocPages` 用）。
///
/// 输出为小端二进制：
///   `u32 declared_count` + declared_count 个 `u32 len + utf8`
///   `u32 anchor_count` + anchor_count 组 `[href, rel, text]` 三个 len-str
///   `u32 option_count` + option_count 组 `[value, text]` 两个 len-str
///
/// 返回 null = 参数非法 / 非法 UTF-8 / htmlnorm 不支持此页面（Dart 回落原实现）。
///
/// # Safety
/// `(ptr,len)` 描述有效 UTF-8（`len==0` 时 `ptr` 可为空）；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_page_toc_scan(
    ptr: *const u8,
    len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    let bytes: &[u8] = if len == 0 {
        &[]
    } else if ptr.is_null() {
        return std::ptr::null_mut();
    } else {
        std::slice::from_raw_parts(ptr, len)
    };
    let Ok(text) = std::str::from_utf8(bytes) else {
        return std::ptr::null_mut();
    };
    let Some(scan) = extract_page_toc(text) else {
        return std::ptr::null_mut();
    };
    let mut buf: Vec<u8> = Vec::with_capacity(
        12 + scan.declared_texts.len() * 16
            + scan.anchors.len() * 24
            + scan.options.len() * 16,
    );
    buf.extend_from_slice(&(scan.declared_texts.len() as u32).to_le_bytes());
    for s in &scan.declared_texts {
        push_str(&mut buf, s);
    }
    buf.extend_from_slice(&(scan.anchors.len() as u32).to_le_bytes());
    for a in &scan.anchors {
        push_str(&mut buf, &a.href);
        push_str(&mut buf, &a.rel);
        push_str(&mut buf, &a.text);
    }
    buf.extend_from_slice(&(scan.options.len() as u32).to_le_bytes());
    for o in &scan.options {
        push_str(&mut buf, &o.value);
        push_str(&mut buf, &o.text);
    }
    let total = buf.len();
    let out = alloc_out(total);
    if out.is_null() {
        return std::ptr::null_mut();
    }
    std::ptr::copy_nonoverlapping(buf.as_ptr(), out, total);
    *out_len = total;
    out
}

/// 兜底目录选择器扫描（`toc_reader.dart` 的 `selectorFallbackToc` 用）。
///
/// 输入：`sels` = 小端 `u32 count` + count 个 `u32 len + utf8` 选择器字符串。
/// 输出：`u32 group_count` + 每组 `u32 anchor_count` + anchor_count 个
///       `[u32 href_len + utf8, u32 text_len + utf8]`。
///
/// 返回 null = 参数非法 / 非法 UTF-8 / 选择器列表畸形 / htmlnorm 不支持此页面
/// （Dart 回落原 `package:html` 实现）。
///
/// # Safety
/// `(ptr,len)`、`(sels_ptr,sels_len)` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_toc_fallback_scan(
    ptr: *const u8,
    len: usize,
    sels_ptr: *const u8,
    sels_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    let bytes: &[u8] = if len == 0 {
        &[]
    } else if ptr.is_null() {
        return std::ptr::null_mut();
    } else {
        std::slice::from_raw_parts(ptr, len)
    };
    let Ok(text) = std::str::from_utf8(bytes) else {
        return std::ptr::null_mut();
    };
    let sb: &[u8] = if sels_len == 0 {
        &[]
    } else if sels_ptr.is_null() {
        return std::ptr::null_mut();
    } else {
        std::slice::from_raw_parts(sels_ptr, sels_len)
    };
    if sb.len() < 4 {
        return std::ptr::null_mut();
    }
    let read_u32 = |off: &mut usize| -> Option<u32> {
        if *off + 4 > sb.len() {
            return None;
        }
        let v = u32::from_le_bytes([sb[*off], sb[*off + 1], sb[*off + 2], sb[*off + 3]]);
        *off += 4;
        Some(v)
    };
    let mut off = 0usize;
    let Some(count) = read_u32(&mut off) else {
        return std::ptr::null_mut();
    };
    // 每个选择器至少 4 字节长度字段，数量不可能超过剩余字节数 / 4。
    if count as usize > (sb.len() - off) / 4 {
        return std::ptr::null_mut();
    }
    let mut selectors: Vec<String> = Vec::with_capacity(count as usize);
    for _ in 0..count {
        let Some(sl) = read_u32(&mut off) else {
            return std::ptr::null_mut();
        };
        let sl = sl as usize;
        if sl > sb.len() - off {
            return std::ptr::null_mut();
        }
        let Ok(s) = std::str::from_utf8(&sb[off..off + sl]) else {
            return std::ptr::null_mut();
        };
        off += sl;
        selectors.push(s.to_string());
    }
    if off != sb.len() {
        return std::ptr::null_mut();
    }
    let Some(groups) = extract_toc_fallback(text, &selectors) else {
        return std::ptr::null_mut();
    };
    let mut total_anchors = 0usize;
    for g in &groups {
        total_anchors += g.len();
    }
    let mut buf: Vec<u8> = Vec::with_capacity(4 + groups.len() * 4 + total_anchors * 24);
    buf.extend_from_slice(&(groups.len() as u32).to_le_bytes());
    for g in &groups {
        buf.extend_from_slice(&(g.len() as u32).to_le_bytes());
        for a in g {
            push_str(&mut buf, &a.href);
            push_str(&mut buf, &a.text);
        }
    }
    let total = buf.len();
    let out = alloc_out(total);
    if out.is_null() {
        return std::ptr::null_mut();
    }
    std::ptr::copy_nonoverlapping(buf.as_ptr(), out, total);
    *out_len = total;
    out
}
fn serialize_page_links(links: &[PageLink]) -> Vec<u8> {
    let mut buf: Vec<u8> = Vec::with_capacity(4 + links.len() * 24);
    buf.extend_from_slice(&(links.len() as u32).to_le_bytes());
    for l in links {
        buf.extend_from_slice(&(if l.is_anchor { 1u32 } else { 0u32 }).to_le_bytes());
        push_str(&mut buf, &l.href);
        push_str(&mut buf, &l.rel);
        push_str(&mut buf, &l.text);
    }
    buf
}

fn serialize_toc_scan(scan: &PageTocScan) -> Vec<u8> {
    let mut buf: Vec<u8> = Vec::with_capacity(
        12 + scan.declared_texts.len() * 16
            + scan.anchors.len() * 24
            + scan.options.len() * 16,
    );
    buf.extend_from_slice(&(scan.declared_texts.len() as u32).to_le_bytes());
    for s in &scan.declared_texts {
        push_str(&mut buf, s);
    }
    buf.extend_from_slice(&(scan.anchors.len() as u32).to_le_bytes());
    for a in &scan.anchors {
        push_str(&mut buf, &a.href);
        push_str(&mut buf, &a.rel);
        push_str(&mut buf, &a.text);
    }
    buf.extend_from_slice(&(scan.options.len() as u32).to_le_bytes());
    for o in &scan.options {
        push_str(&mut buf, &o.value);
        push_str(&mut buf, &o.text);
    }
    buf
}

fn copy_out(buf: &[u8], out_len: *mut usize) -> *mut u8 {
    let total = buf.len();
    let out = alloc_out(total);
    if out.is_null() {
        return std::ptr::null_mut();
    }
    unsafe {
        std::ptr::copy_nonoverlapping(buf.as_ptr(), out, total);
        *out_len = total;
    }
    out
}

/// 正文翻页识别的预筛链接（`page_pager.dart::findContentNextPage` 用）。
/// 输出格式与 `han_page_links` 相同（count × [kind, href, rel, text]），
/// 但只包含 `<link rel=next>` 与可能参与翻页判定的候选 `<a>`（links 在前、
/// anchors 在后，均保持文档顺序）。`htmlnorm` 不支持/参数非法返回 null，
/// Dart 侧回落旧的全量链接实现。
///
/// # Safety
/// `(ptr,len)` 描述有效 UTF-8（`len==0` 时 `ptr` 可为空）；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_content_next_links(
    ptr: *const u8,
    len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    let bytes: &[u8] = if len == 0 {
        &[]
    } else if ptr.is_null() {
        return std::ptr::null_mut();
    } else {
        std::slice::from_raw_parts(ptr, len)
    };
    let Ok(text) = std::str::from_utf8(bytes) else {
        return std::ptr::null_mut();
    };
    let Some(links) = extract_content_next_links(text) else {
        return std::ptr::null_mut();
    };
    let buf = serialize_page_links(&links);
    copy_out(&buf, out_len)
}

/// 目录页分页识别的预筛数据（`page_pager.dart::findTocPages` 用）。
/// 输出格式与 `han_page_toc_scan` 相同，但 anchors/options 只保留可能命中
/// 页码组/区间组/下一页组的候选（declared_texts 仍全量）。`htmlnorm` 不支持/
/// 参数非法返回 null，Dart 侧回落旧实现。
///
/// # Safety
/// `(ptr,len)` 描述有效 UTF-8（`len==0` 时 `ptr` 可为空）；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_page_toc_filtered(
    ptr: *const u8,
    len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    let bytes: &[u8] = if len == 0 {
        &[]
    } else if ptr.is_null() {
        return std::ptr::null_mut();
    } else {
        std::slice::from_raw_parts(ptr, len)
    };
    let Ok(text) = std::str::from_utf8(bytes) else {
        return std::ptr::null_mut();
    };
    let Some(scan) = extract_page_toc_filtered(text) else {
        return std::ptr::null_mut();
    };
    let buf = serialize_toc_scan(&scan);
    copy_out(&buf, out_len)
}
