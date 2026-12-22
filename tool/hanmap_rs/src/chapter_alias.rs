//! 章级别名 + 整本逐章映射的 Rust 内核。
//!
//! 与 Dart `chapter_alias.dart` 的 `cleanChapterTitle` / `_aliasHitCleaned` /
//! `buildChapterMap` 等价。章号识别（`chapterOrdinal`）仍由 Dart 预计算后传入，
//! 避免在 Rust 再复刻一套中文数字与多形态正则。
//!
//! 输入协议（小端）：
//!   `u32 mine_count, u32 auth_count, i32 window`，
//!   随后 mine_count 项：`i64 ordinal`（无章号传 `i64::MIN`）, `u32 byte_len`, UTF-8 标题；
//!   随后 auth_count 项：`u32 byte_len`, UTF-8 标题。
//!
//! 输出协议（小端）：
//!   `u32 pair_count, u32 unmapped_count`,
//!   pair_count × (`u32 i, u32 j`)，unmapped_count × `u32 i`。
//! 映射对按 Dart Map 的插入顺序输出：先第一轮章号命中的（i 升序），再第二轮标题命中的
//! （pending 顺序，即 i 升序）；unmapped 为第二轮未命中的 i 升序。
//!
//! 非法输入 / 超限返回 null，由 Dart 走原实现。

use std::slice;

const NO_ORD: i64 = i64::MIN;

#[inline]
fn is_js_ws(c: u16) -> bool {
    matches!(
        c,
        0x09..=0x0D
            | 0x20
            | 0xA0
            | 0x1680
            | 0x2000..=0x200A
            | 0x2028
            | 0x2029
            | 0x202F
            | 0x205F
            | 0x3000
            | 0xFEFF
    )
}

#[inline]
fn is_dart_ws(c: u16) -> bool {
    is_js_ws(c) || c == 0x85
}

#[inline]
fn is_note_open(c: u16) -> bool {
    matches!(c, 0xFF08 | 0x3010 | 0x28 | 0x5B)
}

#[inline]
fn is_note_close(c: u16) -> bool {
    matches!(c, 0xFF09 | 0x3011 | 0x29 | 0x5D)
}

#[inline]
fn is_numeral(c: u16) -> bool {
    if c >= 0x30 && c <= 0x39 || c >= 0xFF10 && c <= 0xFF19 {
        return true;
    }
    matches!(
        c,
        0x96F6 // 零
            | 0x4E00 // 一
            | 0x4E8C // 二
            | 0x4E09 // 三
            | 0x56DB // 四
            | 0x4E94 // 五
            | 0x516D // 六
            | 0x4E03 // 七
            | 0x516B // 八
            | 0x4E5D // 九
            | 0x5341 // 十
            | 0x767E // 百
            | 0x5343 // 千
            | 0x4E07 // 万
            | 0x4E24 // 两
    )
}

#[inline]
fn is_ordinal_suffix(c: u16) -> bool {
    matches!(
        c,
        0x7AE0 // 章
            | 0x56DE // 回
            | 0x8282 // 节
            | 0x5377 // 卷
            | 0x8BDD // 话
            | 0x7BC7 // 篇
            | 0x96C6 // 集
    )
}

#[inline]
fn is_ordinal_sep(c: u16) -> bool {
    matches!(
        c,
        0x3001 // 、
            | 0x2C // ,
            | 0xFF0C // ，
            | 0x2E // .
            | 0x3002 // 。
            | 0x3A // :
            | 0xFF1A // ：
            | 0x2D // -
            | 0x2014 // —
    )
}

#[inline]
fn is_bare_sep(c: u16) -> bool {
    is_ordinal_sep(c) || c == 0x7E || c == 0xFF5E // ~ ～
}

#[inline]
fn is_decoration(c: u16) -> bool {
    if is_js_ws(c) {
        return true;
    }
    matches!(
        c,
        0x2022 // •
            | 0xB7 // ·
            | 0x3001 // 、
            | 0x2C // ,
            | 0xFF0C // ，
            | 0x3B // ;
            | 0xFF1B // ；
            | 0x3A // :
            | 0xFF1A // ：
            | 0x2D // -
            | 0x2014 // —
            | 0x5F // _
            | 0x7E // ~
            | 0xFF5E // ～
            | 0x5C // \
            | 0x2F // /
            | 0x7C // |
            | 0x2A // *
            | 0x23 // #
            | 0x3D // =
            | 0x2B // +
            | 0x22 // "
            | 0x201C // “
            | 0x201D // ”
            | 0x2018 // ‘
            | 0x2019 // ’
            | 0x300C // 「
            | 0x300D // 」
            | 0x300E // 『
            | 0x300F // 』
            | 0x300A // 《
            | 0x300B // 》
            | 0x3C // <
            | 0x3E // >
    )
}

#[inline]
fn is_bracket_char(c: u16) -> bool {
    matches!(c, 0xFF08 | 0xFF09 | 0x28 | 0x29 | 0x5B | 0x5D | 0x3010 | 0x3011)
}

fn clean_title(s: &[u16]) -> Vec<u16> {
    // 1. replaceAll(_kNoteInBrackets, '')
    let mut t1 = Vec::with_capacity(s.len());
    let mut i = 0usize;
    while i < s.len() {
        if is_note_open(s[i]) {
            let limit = (i + 42).min(s.len());
            let mut j = i + 1;
            let mut close: Option<usize> = None;
            while j < limit {
                if is_note_close(s[j]) {
                    close = Some(j);
                    break;
                }
                j += 1;
            }
            if let Some(c) = close {
                i = c + 1;
                continue;
            }
        }
        t1.push(s[i]);
        i += 1;
    }

    // 2. replaceFirst(_kLeadingOrdinal, '')
    let mut start_after_leading = 0usize;
    {
        let mut p = 0usize;
        while p < t1.len() && is_js_ws(t1[p]) {
            p += 1;
        }
        if p < t1.len() && t1[p] == 0x7B2C {
            // 第
            let mut q = p + 1;
            while q < t1.len() && is_js_ws(t1[q]) {
                q += 1;
            }
            let num_start = q;
            let mut n = 0usize;
            while q < t1.len() && n < 12 && is_numeral(t1[q]) {
                q += 1;
                n += 1;
            }
            if n >= 1 {
                while q < t1.len() && is_js_ws(t1[q]) {
                    q += 1;
                }
                if q < t1.len() && is_ordinal_suffix(t1[q]) {
                    q += 1;
                    while q < t1.len() && (is_js_ws(t1[q]) || is_ordinal_sep(t1[q])) {
                        q += 1;
                    }
                    start_after_leading = q;
                }
            }
            let _ = num_start;
        }
    }
    let mut t2: Vec<u16> = t1[start_after_leading..].to_vec();

    // 3. replaceFirst(_kBareOrdinal, '')
    let mut start_after_bare = 0usize;
    {
        let mut p = 0usize;
        while p < t2.len() && is_js_ws(t2[p]) {
            p += 1;
        }
        let q0 = p;
        let mut q = p;
        while q < t2.len() && t2[q] >= 0x30 && t2[q] <= 0x39 {
            q += 1;
        }
        let digits = q - q0;
        if digits >= 1 && digits <= 6 && q < t2.len() && (is_js_ws(t2[q]) || is_bare_sep(t2[q])) {
            while q < t2.len() && (is_js_ws(t2[q]) || is_bare_sep(t2[q])) {
                q += 1;
            }
            start_after_bare = q;
        }
    }

    // 4. 去装饰标点  5. 去括号残留  6. trim
    let mut out = Vec::with_capacity(t2.len() - start_after_bare);
    for &c in &t2[start_after_bare..] {
        if is_decoration(c) || is_bracket_char(c) {
            continue;
        }
        out.push(c);
    }
    let mut a = 0usize;
    let mut b = out.len();
    while a < b && is_dart_ws(out[a]) {
        a += 1;
    }
    while b > a && is_dart_ws(out[b - 1]) {
        b -= 1;
    }
    out[a..b].to_vec()
}

fn contains_subslice(hay: &[u16], needle: &[u16]) -> bool {
    if needle.is_empty() {
        return true;
    }
    if needle.len() > hay.len() {
        return false;
    }
    let last = hay.len() - needle.len();
    for i in 0..=last {
        if hay[i..i + needle.len()] == *needle {
            return true;
        }
    }
    false
}

fn alias_hit_cleaned(x: &[u16], y: &[u16]) -> bool {
    if x.is_empty() || y.is_empty() {
        return false;
    }
    if x == y {
        return true;
    }
    let (short, long) = if x.len() <= y.len() { (x, y) } else { (y, x) };
    if short.len() >= 2 && contains_subslice(long, short) {
        if short.len() * 2 >= long.len() || long.len() - short.len() <= 2 {
            return true;
        }
    }
    if short.len() < 3 {
        return false;
    }
    let mut same = 0usize;
    for &c in short {
        if long.contains(&c) {
            same += 1;
        }
    }
    same * 5 >= short.len() * 4 && long.len() <= short.len() * 3
}

fn parse_utf16(data: &[u8], off: &mut usize) -> Option<Vec<u16>> {
    if *off + 4 > data.len() {
        return None;
    }
    let len = u32::from_le_bytes([
        data[*off],
        data[*off + 1],
        data[*off + 2],
        data[*off + 3],
    ]) as usize;
    *off += 4;
    if (*off).checked_add(len)? > data.len() {
        return None;
    }
    let s = std::str::from_utf8(&data[*off..*off + len]).ok()?;
    *off += len;
    Some(s.encode_utf16().collect())
}

fn build_map_impl(data: &[u8]) -> Option<Vec<u8>> {
    let mut off = 0usize;
    if data.len() < 12 {
        return None;
    }
    let mine_len = u32::from_le_bytes(data[0..4].try_into().ok()?) as usize;
    let auth_len = u32::from_le_bytes(data[4..8].try_into().ok()?) as usize;
    let window = i32::from_le_bytes(data[8..12].try_into().ok()?);
    off += 12;
    if mine_len > 200_000 || auth_len > 200_000 || window > 10_000 {
        return None;
    }
    let mut mine_titles: Vec<Vec<u16>> = Vec::with_capacity(mine_len);
    let mut ords: Vec<i64> = Vec::with_capacity(mine_len);
    for _ in 0..mine_len {
        if off + 8 > data.len() {
            return None;
        }
        let ord = i64::from_le_bytes(data[off..off + 8].try_into().ok()?);
        off += 8;
        let title = parse_utf16(data, &mut off)?;
        ords.push(ord);
        mine_titles.push(title);
    }
    let mut auth_titles: Vec<Vec<u16>> = Vec::with_capacity(auth_len);
    for _ in 0..auth_len {
        auth_titles.push(parse_utf16(data, &mut off)?);
    }
    if off != data.len() {
        return None;
    }

    let mine_clean: Vec<Vec<u16>> = mine_titles.iter().map(|t| clean_title(t)).collect();
    let auth_clean: Vec<Vec<u16>> = auth_titles.iter().map(|t| clean_title(t)).collect();

    let mut used = vec![false; auth_len];
    let mut pair_of: Vec<Option<u32>> = vec![None; mine_len];
    let mut pending: Vec<u32> = Vec::new();
    let mut first_pairs: Vec<(u32, u32)> = Vec::new();
    let mut second_pairs: Vec<(u32, u32)> = Vec::new();
    let mut unmapped: Vec<u32> = Vec::new();

    const OFFSETS: [i64; 9] = [0, -1, 1, -2, 2, -3, 3, -4, 4];
    for i in 0..mine_len {
        let ord = ords[i];
        if ord == NO_ORD {
            pending.push(i as u32);
            continue;
        }
        let mut hit: Option<u32> = None;
        for d in OFFSETS {
            let Some(j) = ord.checked_sub(1).and_then(|v| v.checked_add(d)) else {
                continue;
            };
            if j < 0 || j >= auth_len as i64 {
                continue;
            }
            let ju = j as usize;
            if used[ju] {
                continue;
            }
            if alias_hit_cleaned(&mine_clean[i], &auth_clean[ju]) {
                hit = Some(ju as u32);
                break;
            }
        }
        if let Some(j) = hit {
            pair_of[i] = Some(j);
            used[j as usize] = true;
            first_pairs.push((i as u32, j));
        } else {
            pending.push(i as u32);
        }
    }

    let guess_index = |i: usize, pair_of: &[Option<u32>]| -> i64 {
        for d in 1..=8usize {
            if i >= d {
                if let Some(prev) = pair_of[i - d] {
                    let v = (prev as i64) + (d as i64);
                    let hi = auth_len.saturating_sub(1) as i64;
                    return v.clamp(0, hi);
                }
            }
        }
        for d in 1..=8usize {
            if i + d < mine_len {
                if let Some(next) = pair_of[i + d] {
                    let v = (next as i64) - (d as i64);
                    let hi = auth_len.saturating_sub(1) as i64;
                    return v.clamp(0, hi);
                }
            }
        }
        let denom = if mine_len == 0 { 1 } else { mine_len } as f64;
        let prod = ((i as f64) / denom) * (auth_len as f64);
        let r = prod.round() as i64;
        let hi = if auth_len == 0 { 0 } else { auth_len as i64 - 1 };
        r.clamp(0, hi)
    };

    for &i_u in &pending {
        let i = i_u as usize;
        let guess = guess_index(i, &pair_of);
        let mut hit: Option<u32> = None;
        let mut d: i64 = 0;
        while d <= window as i64 {
            for j in [guess + d, guess - d] {
                if j < 0 || j >= auth_len as i64 {
                    continue;
                }
                let ju = j as usize;
                if used[ju] {
                    continue;
                }
                if alias_hit_cleaned(&mine_clean[i], &auth_clean[ju]) {
                    hit = Some(ju as u32);
                    break;
                }
            }
            if hit.is_some() {
                break;
            }
            d += 1;
        }
        if let Some(j) = hit {
            pair_of[i] = Some(j);
            used[j as usize] = true;
            second_pairs.push((i_u, j));
        } else {
            unmapped.push(i_u);
        }
    }

    let pair_count = first_pairs.len() + second_pairs.len();
    let out_len = 8usize
        .checked_add(pair_count.checked_mul(8)?)?
        .checked_add(unmapped.len().checked_mul(4)?)?;
    let mut out = Vec::with_capacity(out_len);
    out.extend_from_slice(&(pair_count as u32).to_le_bytes());
    out.extend_from_slice(&(unmapped.len() as u32).to_le_bytes());
    for (i, j) in first_pairs.iter().chain(second_pairs.iter()) {
        out.extend_from_slice(&i.to_le_bytes());
        out.extend_from_slice(&j.to_le_bytes());
    }
    for i in &unmapped {
        out.extend_from_slice(&i.to_le_bytes());
    }
    Some(out)
}

/// 整本逐章映射。失败返回 null（`out_len=0`），调用方回落 Dart。
///
/// # Safety
/// `ptr/len` 描述一段有效输入；`out_len` 指向可写的 `usize`。
#[no_mangle]
pub unsafe extern "C" fn han_chapter_map(
    ptr: *const u8,
    len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    if ptr.is_null() || len == 0 {
        return std::ptr::null_mut();
    }
    let data = slice::from_raw_parts(ptr, len);
    let Some(bytes) = build_map_impl(data) else {
        return std::ptr::null_mut();
    };
    let out = crate::han_alloc(bytes.len());
    if out.is_null() {
        return std::ptr::null_mut();
    }
    std::ptr::copy_nonoverlapping(bytes.as_ptr(), out, bytes.len());
    *out_len = bytes.len();
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn u16s(s: &str) -> Vec<u16> {
        s.encode_utf16().collect()
    }

    #[test]
    fn clean_and_alias() {
        assert_eq!(
            String::from_utf16(&clean_title(&u16s("第123章 风起云涌（6万月票加更）"))).unwrap(),
            "风起云涌"
        );
        assert!(alias_hit_cleaned(
            &clean_title(&u16s("第12章 教廷的反应")),
            &clean_title(&u16s("第12章 教廷反应"))
        ));
    }
}