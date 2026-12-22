//! 本地 TXT 整本切章的 Rust 实现（`lib/data/txt_split.dart` 的原生加速）。
//!
//! 为什么值得：TXT 导入在遇到 10MB+ / 2000+ 章的书时，`txt_toc.dart` 的
//! `analyzeToc` 只是第一段；后面还要在 Dart 里 `text.split('\n')`、逐命中
//! `trim` / 抠序号、`_quality` 全行累加长度、`_volumesCarryingBody` 拼卷正文、
//! 每章 `sublist.join('\n').trim()`、`_stripLeadingMeta` 剥元信息行。
//! Rust 侧复用 `toc.rs` 的规则匹配，一次拿到行切片数组、完成强弱两轮评分、
//! 卷/章反检、切章与元信息剥离，只回传最终章节与统计，省掉 Dart 侧整本
//! 行列表、重复 trim/join 与中间分配。
//!
//! 语义逐条对齐 `importer.dart` 原实现（Dart VM / ECMAScript 口径）：
//!   · 行切分与 Dart `text.split('\n')` 一致（末尾换行保留一个空行）；
//!   · `trim()` 用 Dart `String.trim()` 空白集（见 `toc.rs` `dart_trim`），
//!     `\s` 用 ECMAScript 空白集（`toc.rs` `is_js_space`）；
//!   · `hits/closeHits` 的字符距离按 UTF-16 码元（`lines[i].length + 1`），
//!     独立成段判据 = 上/下一行 `trim().isEmpty`（首/末行视为空）；
//!   · 元信息行正则 `^(?:作者|作\s*者|更新|更新时间|字数|字\s*数)\s*[:：]`
//!     与 token 计数 `(?:作者|更新时间|字数)\s*[:：]` 手写逐字符复刻；
//!   · 章节名 60 码元截断留在 Dart 侧做（Dart 可能截出代理项，Rust UTF-8
//!     不能表示孤立代理项）；`maxBody` 二次切块、6000 字退路与 intro 也在
//!     Dart 侧，保持与原实现逐字一致。
//!
//! 协议（小端）：
//!   u32 magic = 0x54585331 ("TXS1")
//!   u32 ok / weak / chapter_count / volume_count / headings_len
//!   u32 hits / close_hits / like_count / rule_bits / dropped / n_chapters
//!   n × (u32 name_bytes + UTF-8 name + u32 body_bytes + UTF-8 body)

use crate::toc::{dart_trim, is_js_space, match_line, utf16_len, utf16_len_le, RULES};

const MAGIC: u32 = 0x5458_5331;

#[derive(Clone, Copy)]
struct Heading {
    line: usize,
    rule: usize,
}

#[inline]
fn is_volume_rule(rule: usize) -> bool {
    RULES[rule].is_volume
}

#[inline]
fn trim_start_dart(s: &str) -> &str {
    match s.char_indices().find(|(_, c)| !crate::toc::is_dart_trim_space(*c)) {
        Some((i, _)) => &s[i..],
        None => "",
    }
}

#[inline]
fn skip_js_space(s: &str) -> &str {
    match s.char_indices().find(|(_, c)| !is_js_space(*c)) {
        Some((i, _)) => &s[i..],
        None => "",
    }
}

/// 标题行是否独立成段：上一行、下一行都为空白（首/末行视为空白）。
fn stands_alone(lines: &[&str], i: usize) -> bool {
    let before = i == 0 || dart_trim(lines[i - 1]).is_empty();
    let after = i + 1 >= lines.len() || dart_trim(lines[i + 1]).is_empty();
    before && after
}

/// 间隔评分：与 `txt_toc.dart` `_quality` 逐条一致。
fn quality(lines: &[&str], headings: &[Heading]) -> (usize, usize) {
    let chapters: Vec<&Heading> = headings
        .iter()
        .filter(|h| !is_volume_rule(h.rule))
        .collect();
    let scored: Vec<&Heading> = if chapters.len() >= 2 {
        chapters
    } else {
        headings.iter().collect()
    };
    if scored.is_empty() {
        return (0, 0);
    }
    let mut offset: usize = 0;
    let mut cursor = 0usize;
    let mut last_hit_offset: i64 = -1;
    let mut hits = 0usize;
    let mut close_hits = 0usize;
    for (i, line) in lines.iter().enumerate() {
        if cursor >= scored.len() {
            break;
        }
        if scored[cursor].line == i {
            let distance: i64 = if last_hit_offset < 0 {
                1i64 << 30
            } else {
                offset as i64 - last_hit_offset
            };
            if distance >= 100 || stands_alone(lines, i) {
                hits += 1;
            } else {
                close_hits += 1;
            }
            last_hit_offset = offset as i64;
            cursor += 1;
        }
        offset += utf16_len(line) + 1;
    }
    (hits, close_hits)
}

/// 一轮评分是否可信；通过返回 `(hits, closeHits)`。
fn eval_round(lines: &[&str], headings: &[Heading], weak: bool) -> Option<(usize, usize)> {
    let (hits, close_hits) = quality(lines, headings);
    let mut chapters = 0usize;
    let mut volumes = 0usize;
    for h in headings {
        if is_volume_rule(h.rule) {
            volumes += 1;
        } else {
            chapters += 1;
        }
    }
    let primary = if chapters >= 2 { chapters } else { volumes };
    let ok = primary >= 2
        && hits >= 2
        && hits >= close_hits * 3
        && (!weak || hits >= 8);
    if ok {
        Some((hits, close_hits))
    } else {
        None
    }
}

#[inline]
fn colon_after_ws(s: &str) -> bool {
    let r = skip_js_space(s);
    r.starts_with(':') || r.starts_with('：')
}

/// `^(?:作者|作\s*者|更新|更新时间|字数|字\s*数)\s*[:：]`
fn meta_line_matches(first: &str) -> bool {
    if let Some(r) = first.strip_prefix("作者") {
        if colon_after_ws(r) {
            return true;
        }
    }
    if let Some(r) = first.strip_prefix("作") {
        if let Some(r) = skip_js_space(r).strip_prefix("者") {
            if colon_after_ws(r) {
                return true;
            }
        }
    }
    if let Some(r) = first.strip_prefix("更新时间") {
        if colon_after_ws(r) {
            return true;
        }
    }
    if let Some(r) = first.strip_prefix("更新") {
        if colon_after_ws(r) {
            return true;
        }
    }
    if let Some(r) = first.strip_prefix("字数") {
        if colon_after_ws(r) {
            return true;
        }
    }
    if let Some(r) = first.strip_prefix("字") {
        if let Some(r) = skip_js_space(r).strip_prefix("数") {
            if colon_after_ws(r) {
                return true;
            }
        }
    }
    false
}

/// `(?:作者|更新时间|字数)\s*[:：]` 的非重叠匹配数是否 ≥ 2。
fn meta_token_count_ge2(first: &str) -> bool {
    let mut count = 0usize;
    let mut s = first;
    while !s.is_empty() {
        let mut consumed = 0usize;
        for p in ["作者", "更新时间", "字数"] {
            if let Some(r) = s.strip_prefix(p) {
                let after = skip_js_space(r);
                if after.starts_with(':') || after.starts_with('：') {
                    let colon_len = after.chars().next().unwrap().len_utf8();
                    consumed = p.len() + (r.len() - after.len()) + colon_len;
                    break;
                }
            }
        }
        if consumed > 0 {
            count += 1;
            if count >= 2 {
                return true;
            }
            s = &s[consumed..];
        } else {
            let ch = s.chars().next().unwrap();
            s = &s[ch.len_utf8()..];
        }
    }
    count >= 2
}

/// 剥掉正文开头连续的元信息行（最多 3 轮，逻辑对齐 `importer.dart`）。
fn strip_leading_meta(mut out: &str) -> &str {
    for _ in 0..3 {
        let nl = out.find('\n');
        let first_raw = match nl {
            Some(i) => &out[..i],
            None => out,
        };
        let first = dart_trim(first_raw);
        if first.is_empty() {
            if let Some(i) = nl {
                out = trim_start_dart(&out[i + 1..]);
                continue;
            }
            out = "";
            continue;
        }
        if utf16_len(first) > 120 {
            break;
        }
        if !meta_line_matches(first) {
            break;
        }
        if !meta_token_count_ge2(first) {
            break;
        }
        if let Some(i) = nl {
            out = trim_start_dart(&out[i + 1..]);
        } else {
            out = "";
        }
    }
    dart_trim(out)
}

fn promoted_volumes(lines: &[&str], headings: &[Heading]) -> Vec<usize> {
    let mut out = Vec::new();
    for i in 0..headings.len() {
        let h = headings[i];
        if !is_volume_rule(h.rule) {
            continue;
        }
        let end = if i + 1 < headings.len() {
            headings[i + 1].line
        } else {
            lines.len()
        };
        if end <= h.line + 1 || h.line + 1 > lines.len() {
            continue;
        }
        let joined = lines[h.line + 1..end].join("\n");
        let body = strip_leading_meta(dart_trim(&joined));
        if !body.is_empty() {
            out.push(h.line);
        }
    }
    out
}

fn put_u32(buf: &mut Vec<u8>, v: u32) {
    buf.extend_from_slice(&v.to_le_bytes());
}

/// 核心切章：返回协议 payload（不含内存分配）。
pub fn split_txt(text: &str, strong_mask: u32, all_mask: u32) -> Vec<u8> {
    let lines: Vec<&str> = text.split('\n').collect();
    let mut strong_heads: Vec<Heading> = Vec::new();
    let mut all_heads: Vec<Heading> = Vec::new();
    let same = strong_mask == all_mask;
    for (li, raw) in lines.iter().enumerate() {
        let raw = *raw;
        if !utf16_len_le(raw, 160) {
            continue;
        }
        let line = dart_trim(raw);
        if line.is_empty() {
            continue;
        }
        let ra = if strong_mask != 0 {
            match_line(line, strong_mask)
        } else {
            None
        };
        if let Some(ri) = ra {
            strong_heads.push(Heading {
                line: li,
                rule: ri as usize,
            });
        }
        if same {
            if let Some(ri) = ra {
                all_heads.push(Heading {
                    line: li,
                    rule: ri as usize,
                });
            }
        } else if all_mask != 0 {
            if let Some(ri) = match_line(line, all_mask) {
                all_heads.push(Heading {
                    line: li,
                    rule: ri as usize,
                });
            }
        }
    }

    let like_count = all_heads
        .iter()
        .filter(|h| !is_volume_rule(h.rule))
        .count();

    let mut chosen: Option<(&[Heading], usize, usize, bool)> = None;
    let mut skip_all = false;
    if strong_mask != 0 {
        if let Some((hits, close_hits)) = eval_round(&lines, &strong_heads, false) {
            chosen = Some((&strong_heads, hits, close_hits, false));
            if hits >= 8 {
                skip_all = true;
            }
        }
    }
    if all_mask != 0 && !skip_all {
        if let Some((hits, close_hits)) = eval_round(&lines, &all_heads, true) {
            let take = match chosen {
                None => true,
                Some((heads, _, _, _)) => all_heads.len() > heads.len(),
            };
            if take {
                chosen = Some((&all_heads, hits, close_hits, true));
            }
        }
    }

    let (heads, hits, close_hits, weak_used, ok): (&[Heading], usize, usize, bool, bool) =
        match chosen {
            Some((heads, hits, close_hits, weak_used)) => {
                (heads, hits, close_hits, weak_used, true)
            }
            None => (&[], 0, 0, false, false),
        };

    let mut chapter_count = 0usize;
    let mut volume_count = 0usize;
    let mut rule_bits = 0u32;
    for h in heads {
        if is_volume_rule(h.rule) {
            volume_count += 1;
        } else {
            chapter_count += 1;
        }
        rule_bits |= 1u32 << h.rule;
    }

    let mut names: Vec<String> = Vec::new();
    let mut bodies: Vec<String> = Vec::new();
    let mut dropped = 0usize;
    if ok {
        let promoted = promoted_volumes(&lines, heads);
        let use_n = chapter_count >= 2 || !promoted.is_empty();
        let use_heads: Vec<Heading> = heads
            .iter()
            .copied()
            .filter(|h| {
                !is_volume_rule(h.rule) || (use_n && promoted.contains(&h.line))
            })
            .collect();
        dropped += heads.len() - use_heads.len();
        if !use_heads.is_empty() {
            let head_end = use_heads[0].line;
            let head = if head_end > 0 {
                let joined = lines[0..head_end].join("\n");
                dart_trim(&joined).to_string()
            } else {
                String::new()
            };
            if utf16_len(&head) > 200 {
                names.push("前言".to_string());
                bodies.push(head);
            }
            let mut next_heading = 0usize;
            for (i, h) in use_heads.iter().enumerate() {
                while next_heading < heads.len() && heads[next_heading].line <= h.line {
                    next_heading += 1;
                }
                let end = if next_heading < heads.len() {
                    heads[next_heading].line
                } else {
                    lines.len()
                };
                let mut name = dart_trim(lines[h.line]).to_string();
                if name.is_empty() {
                    name = format!("第 {} 节", i + 1);
                }
                let body_start = h.line + 1;
                let joined = if body_start < end {
                    lines[body_start..end].join("\n")
                } else {
                    String::new()
                };
                let body = strip_leading_meta(dart_trim(&joined)).to_string();
                if body.is_empty() {
                    dropped += 1;
                    continue;
                }
                names.push(name);
                bodies.push(body);
            }
        }
    }

    let mut buf: Vec<u8> = Vec::with_capacity(48 + names.len() * 64);
    put_u32(&mut buf, MAGIC);
    put_u32(&mut buf, if ok { 1 } else { 0 });
    put_u32(&mut buf, if weak_used { 1 } else { 0 });
    put_u32(&mut buf, chapter_count as u32);
    put_u32(&mut buf, volume_count as u32);
    put_u32(&mut buf, heads.len() as u32);
    put_u32(&mut buf, hits as u32);
    put_u32(&mut buf, close_hits as u32);
    put_u32(&mut buf, like_count as u32);
    put_u32(&mut buf, rule_bits);
    put_u32(&mut buf, dropped as u32);
    put_u32(&mut buf, names.len() as u32);
    for i in 0..names.len() {
        let nb = names[i].as_bytes();
        put_u32(&mut buf, nb.len() as u32);
        buf.extend_from_slice(nb);
        let bb = bodies[i].as_bytes();
        put_u32(&mut buf, bb.len() as u32);
        buf.extend_from_slice(bb);
    }
    buf
}

fn alloc_out(len: usize) -> *mut u8 {
    let sz = if len == 0 { 1 } else { len };
    match std::alloc::Layout::from_size_align(sz, 1) {
        Ok(layout) => unsafe { std::alloc::alloc(layout) },
        Err(_) => std::ptr::null_mut(),
    }
}

/// 本地 TXT 整本切章 + 统计，输出见文件头协议。返回 null = 参数非法 / 非法 UTF-8。
///
/// # Safety
/// `(ptr,len)` 描述有效 UTF-8（`len==0` 时 `ptr` 可为空）；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_txt_split(
    ptr: *const u8,
    len: usize,
    strong_mask: u32,
    all_mask: u32,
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
    let payload = split_txt(text, strong_mask, all_mask);
    if payload.len() > u32::MAX as usize {
        return std::ptr::null_mut();
    }
    let total = payload.len();
    let out = alloc_out(total);
    if out.is_null() {
        return std::ptr::null_mut();
    }
    std::ptr::copy_nonoverlapping(payload.as_ptr(), out, total);
    *out_len = total;
    out
}