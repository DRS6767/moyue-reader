//! 全书搜索的逐行匹配 —— `lib/data/book_search.dart` `_findAll` 的逐条等价实现。
//!
//! 【为什么值得搬】`searchBook` 的粗筛（`contains` + `mayContain` 位图）之后，
//! 命中章 / 繁体章要逐行做 `_findAll`：先原文 `indexOf`，不中再 `T2S.convert(line)`。
//! Dart 侧每一行都是一次 FFI：`utf8.encode` → `han_alloc` 拷贝 → `han_convert`
//! （Rust 里再 `Vec<char>` 摊平、建 String）→ `utf8.decode`，一行 3 次分配 + 1 次
//! 跨语言调用。繁体书全文搜索「每章都过 mayContain」时，3000 章 × 120 行 =
//! 36 万次 FFI，光调用与编解码就吃掉 1 秒以上。
//!
//! 搬进 Rust 后整章只过一次 FFI：Rust 内部逐行套同一套判据（原文 `find` →
//! T2S `HanMap` 转换 → 长度不变才在简体侧 `find` → 每行最多 33 条），返回
//! `(行号, UTF-16 起点, UTF-16 长度)` 三元组数组，Dart 只负责截片段与计数。
//!
//! 【与 Dart 判据逐条对齐】
//! 1. `_scan`：非重叠、从左到右；`out.length > 32` 才停 → 每行最多 33 条。
//! 2. `_findAll`：先原文搜 `query`；没有才 `T2S.convert(line)`；转换后
//!    **UTF-16 长度变了**就返回无命中（位置映射不回去，宁可漏不可错位）；
//!    转换没动过且 `folded == query` 就直接返回（省一次重复扫描）。
//! 3. 位置是 **UTF-16 码元下标**（与 Dart `String.indexOf` / `substring` 同一口径）。
//!    Rust 在 UTF-8 字节上 `find`（UTF-8 自同步，匹配点必然落在码点边界），
//!    再把前缀按 `encode_utf16().count()` 折算成 UTF-16 下标。
//! 4. 行切分 `text.split('\n')`；本地书要跳过 `trim()` 后为空的行（`skip_empty`），
//!    行号按**跳过后的列表**编号（与 `readLocalChapter` 的段落下标同一套）。
//!    `image://` 开头的图片引用行也跳过（与 Dart 循环里的 `continue` 一致），但行号照常递增。
//! 5. `trim` 用 Dart 口径（含 U+FEFF，见 htmltext.rs 的同名函数）。

use crate::convert_impl;

/// `String.trim()` 认定的空白集合（Dart 口径，与 htmltext.rs 保持一致）。
#[inline]
fn is_dart_space(c: char) -> bool {
    matches!(
        c as u32,
        0x20 | 0x09..=0x0D | 0x85 | 0xA0 | 0x1680 | 0x2000..=0x200A | 0x2028 | 0x2029 | 0x202F
            | 0x205F | 0x3000 | 0xFEFF
    )
}

fn is_blank(s: &str) -> bool {
    s.chars().all(is_dart_space)
}

/// 在一行里找 [needle] 的全部非重叠命中（UTF-16 下标），最多 33 条。
/// 与 Dart `_scan` 一致：空 needle / 无命中都返回 `None`。
fn scan(text: &str, needle: &str) -> Option<Vec<(u32, u32)>> {
    if needle.is_empty() {
        return None;
    }
    let nlen16 = needle.encode_utf16().count() as u32;
    let mut out: Vec<(u32, u32)> = Vec::new();
    let mut byte_from = 0usize;
    let mut utf16_from = 0u32; // byte_from 处的 UTF-16 下标
    loop {
        let rel = match text[byte_from..].find(needle) {
            Some(r) => r,
            None => break,
        };
        let at_byte = byte_from + rel;
        utf16_from += text[byte_from..at_byte].encode_utf16().count() as u32;
        out.push((utf16_from, nlen16));
        byte_from = at_byte + needle.len();
        utf16_from += nlen16;
        if out.len() > 32 {
            break;
        }
        if byte_from >= text.len() {
            break;
        }
    }
    if out.is_empty() {
        None
    } else {
        Some(out)
    }
}

/// Dart `_findAll(line, query, folded)` 的等价实现。
pub fn search_line(line: &str, query: &str, folded: &str) -> Option<Vec<(u32, u32)>> {
    if let Some(direct) = scan(line, query) {
        return Some(direct);
    }
    let norm_opt = convert_impl(0, line);
    let norm: &str = match &norm_opt {
        Some(s) => s.as_str(),
        None => line,
    };
    // Dart: `if (norm.length != line.length) return null;`（UTF-16 码元数）
    if norm.encode_utf16().count() != line.encode_utf16().count() {
        return None;
    }
    // Dart: `if (norm == line && folded == query) return null;`
    // 转换返回 None 即「没改动」，norm 与 line 是同一份内容。
    let unchanged = norm_opt.is_none();
    if unchanged && folded == query {
        return None;
    }
    scan(norm, folded)
}

/// 搜一段正文。返回 `(行号, 行内 UTF-16 起点, UTF-16 长度)`，按行号升序、行内从左到右。
///
/// [skip_empty] 为 true 时跳过 `trim()` 后为空的行，且行号按跳过后的列表编号
/// （本地书阅读页的段落下标口径）。
pub fn search_lines(
    text: &str,
    query: &str,
    folded: &str,
    skip_empty: bool,
) -> Vec<(u32, u32, u32)> {
    let mut out: Vec<(u32, u32, u32)> = Vec::new();
    if query.is_empty() {
        return out;
    }
    let mut line_index = 0u32;
    for line in text.split('\n') {
        if skip_empty && is_blank(line) {
            continue;
        }
        if !line.starts_with("image://") {
            if let Some(hits) = search_line(line, query, folded) {
                for (s, l) in hits {
                    out.push((line_index, s, l));
                }
            }
        }
        line_index += 1;
    }
    out
}

// ---------------------------------------------------------------------------
// C ABI（dart:ffi）
// ---------------------------------------------------------------------------

fn alloc_out(len: usize) -> *mut u8 {
    match std::alloc::Layout::from_size_align(if len == 0 { 1 } else { len }, 1) {
        Ok(layout) => unsafe { std::alloc::alloc(layout) },
        Err(_) => std::ptr::null_mut(),
    }
}

/// 整章逐行匹配。输出是每命中 12 字节的小端 u32 三元组：(行号, 起点, 长度)，均为 UTF-16 单位。
///
/// 返回 `null` = 入参不是有效 UTF-8（理论不会发生），Dart 侧回落纯 Dart 循环；
/// 返回非空指针 + `*out_len == 0` = 合法结果「这一章没有任何命中」。
///
/// # Safety
/// 所有 `(ptr,len)` 必须描述有效 UTF-8；`out_len` 必须可写。
#[no_mangle]
pub unsafe extern "C" fn han_search_text(
    text_ptr: *const u8,
    text_len: usize,
    query_ptr: *const u8,
    query_len: usize,
    folded_ptr: *const u8,
    folded_len: usize,
    skip_empty: i32,
    out_len: *mut usize,
) -> *mut u8 {
    unsafe fn s_arg<'a>(ptr: *const u8, len: usize) -> Option<&'a str> {
        if len == 0 {
            return Some("");
        }
        if ptr.is_null() {
            return None;
        }
        std::str::from_utf8(std::slice::from_raw_parts(ptr, len)).ok()
    }

    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;

    let Some(text) = (unsafe { s_arg(text_ptr, text_len) }) else {
        return std::ptr::null_mut();
    };
    let Some(query) = (unsafe { s_arg(query_ptr, query_len) }) else {
        return std::ptr::null_mut();
    };
    let Some(folded) = (unsafe { s_arg(folded_ptr, folded_len) }) else {
        return std::ptr::null_mut();
    };

    let hits = search_lines(text, query, folded, skip_empty != 0);
    let mut packed: Vec<u8> = Vec::with_capacity(hits.len() * 12);
    for (line, start, len) in hits {
        for v in [line, start, len] {
            packed.extend_from_slice(&v.to_le_bytes());
        }
    }
    let n = packed.len();
    let out = alloc_out(n);
    if out.is_null() {
        return std::ptr::null_mut();
    }
    if n > 0 {
        std::ptr::copy_nonoverlapping(packed.as_ptr(), out, n);
    }
    *out_len = n;
    out
}

/// 整章「粗筛 + 逐行匹配」一次完成：返回 `(maybe, hits)`。
///
/// `maybe` 与 Dart 侧粗筛逐条等价：
/// `raw.contains(query) || raw.contains(folded) || T2S.mayContain(raw)`。
pub fn chapter_search(
    text: &str,
    query: &str,
    folded: &str,
    skip_empty: bool,
) -> (bool, Vec<(u32, u32, u32)>) {
    if query.is_empty() {
        return (false, Vec::new());
    }
    let direct = text.contains(query) || (folded != query && text.contains(folded));
    let maybe = direct || crate::may_contain_impl(0, text);
    let hits = if maybe {
        search_lines(text, query, folded, skip_empty)
    } else {
        Vec::new()
    };
    (maybe, hits)
}

/// 整章「粗筛 + 逐行匹配」一次完成（全书搜索热路径）。
///
/// 旧链路在繁体书搜简体词时，每章要跨两次 FFI：先 `han_may_contain` 粗筛
/// （整章 UTF-8 编码 + 拷贝 + 扫一遍），命中可转字再 `han_search_text`
/// （整章再编码拷贝 + 扫一遍）。合并后一次调用只编解码一次，且粗筛为假时
/// 直接返回 `maybe = 0`，不再进逐行匹配。
///
/// 输出（小端）：
///   u32 flags（bit0 = maybe，与 Dart 侧 `contains(query) || contains(folded)
///               || mayContain(raw)` 逐条等价）
///   u32 count
///   count × 12 字节：(行号, UTF-16 起点, UTF-16 长度)
///
/// 返回非空指针时 `*out_len` 至少为 8；入参不是有效 UTF-8 返回 null。
///
/// # Safety
/// 所有 `(ptr,len)` 必须描述有效 UTF-8；`out_len` 必须可写。
#[no_mangle]
pub unsafe extern "C" fn han_search_chapter(
    text_ptr: *const u8,
    text_len: usize,
    query_ptr: *const u8,
    query_len: usize,
    folded_ptr: *const u8,
    folded_len: usize,
    skip_empty: i32,
    out_len: *mut usize,
) -> *mut u8 {
    unsafe fn s_arg<'a>(ptr: *const u8, len: usize) -> Option<&'a str> {
        if len == 0 {
            return Some("");
        }
        if ptr.is_null() {
            return None;
        }
        std::str::from_utf8(std::slice::from_raw_parts(ptr, len)).ok()
    }

    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;

    let Some(text) = (unsafe { s_arg(text_ptr, text_len) }) else {
        return std::ptr::null_mut();
    };
    let Some(query) = (unsafe { s_arg(query_ptr, query_len) }) else {
        return std::ptr::null_mut();
    };
    let Some(folded) = (unsafe { s_arg(folded_ptr, folded_len) }) else {
        return std::ptr::null_mut();
    };

    let (maybe, hits) = chapter_search(text, query, folded, skip_empty != 0);
    let n = 8 + hits.len() * 12;
    let out = alloc_out(n);
    if out.is_null() {
        return std::ptr::null_mut();
    }
    let mut packed: Vec<u8> = Vec::with_capacity(n);
    packed.extend_from_slice(&(u32::from(maybe)).to_le_bytes());
    packed.extend_from_slice(&(hits.len() as u32).to_le_bytes());
    for (line, start, len) in hits {
        for v in [line, start, len] {
            packed.extend_from_slice(&v.to_le_bytes());
        }
    }
    std::ptr::copy_nonoverlapping(packed.as_ptr(), out, n);
    *out_len = n;
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn basic_scan() {
        assert_eq!(scan("abcabc", "abc"), Some(vec![(0, 3), (3, 3)]));
        assert_eq!(scan("abc", ""), None);
        assert_eq!(scan("abc", "z"), None);
    }

    #[test]
    fn lines_basic() {
        let hits = search_lines("第一行\n第二行张三\n第三行", "张三", "张三", false);
        assert_eq!(hits, vec![(1, 3, 2)]);
    }

    #[test]
fn skip_empty_lines() {
        let hits = search_lines("甲\n\n张三\n", "张三", "张三", true);
        assert_eq!(hits, vec![(1, 0, 2)]);
    }

    #[test]
    fn chapter_probe_direct_and_maybe() {
        // 直接命中：maybe=true + 命中。
        let (maybe, hits) = chapter_search("甲\n张三\n乙", "张三", "张三", false);
        assert!(maybe);
        assert_eq!(hits, vec![(1, 0, 2)]);
        // 简体正文、查不到且无可转字：maybe=false，不逐行扫。
        let (maybe, hits) = chapter_search("简体正文没有目标", "目标甲", "目标甲", false);
        assert!(!maybe);
        assert!(hits.is_empty());
        // 繁体正文搜简体词：粗筛因可转字放行（maybe=true），但没有实际命中。
        let (maybe, hits) = chapter_search("他抬起頭看著窗外", "头顶", "头顶", false);
        assert!(maybe);
        assert!(hits.is_empty());
        // 繁体正文搜简体词且实际命中：简化后等长，命中位置能映射回原文。
        // 原文「抬起頭」中间有「起」，简繁归一后也不连续，不能误报为「抬头」。
        let (maybe, hits) = chapter_search("他抬起頭看著窗外", "抬头", "抬头", false);
        assert!(maybe);
        assert!(hits.is_empty());
        // 去掉「起」后 T2S 得「他抬头看著窗外」，等长映射保留 UTF-16 位置。
        let (maybe, hits) = chapter_search("他抬頭看著窗外", "抬头", "抬头", false);
        assert!(maybe);
        assert_eq!(hits, vec![(0, 1, 2)]);
    }
}
