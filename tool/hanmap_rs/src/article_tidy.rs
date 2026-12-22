//! 正文抽取段落清洗（`article_extractor.dart::_tidy`）的 Rust 等价实现。
//!
//! 输入协议：UTF-8 字节串，段落用 NUL (`0x00`) 分隔（与 Dart 列表逐项
//! `utf8 + 0` 对应；任一段含 NUL 时 Dart 侧不调用本函数）。
//! 输出协议：`u32 count`（LE）+ count × (`u32 len` LE + UTF-8 字节)。
//! 返回 null 表示未改变：非法 UTF-8 / 空指针 / 分配失败，由 Dart 回落原实现。
//!
//! 语义逐条对齐 Dart：
//!   - `_cleanLine`：U+00A0 / U+3000 → 空格，`[ \t]+` 折叠为单空格，Dart trim；
//!   - `applyUserCleanRules` 不在 Rust 侧实现：Dart 侧仅当 `userCleanRules`
//!     为空时才走原生；
//!   - `_keep`：空/1 码元、无 `[\u4e00-\u9fffA-Za-z0-9]`、面包屑切分、
//!     短行垃圾词、更新时间元信息、字数行、页码标记（整行 / 行尾）、
//!     短行广告词（小写包含）、短行 URL；长度一律按 UTF-16 码元（Dart
//!     `String.length`），`\s` 按 ECMAScript 空白集（不含 U+0085）；
//!   - `_tidy`：连续重复丢、重复出现超过 3 次且长度 < 30 丢。
//!
//! 性能要点：判定函数全部走 `&str` 游标不分配 `Vec<char>`；小写化仅在
//! 行内出现 ASCII 大写字母时才分配。

use std::borrow::Cow;
use std::slice;
use std::sync::OnceLock;

use aho_corasick::AhoCorasick;

#[inline]
fn is_dart_space(c: char) -> bool {
    matches!(
        c as u32,
        0x20 | 0x09..=0x0D | 0x85 | 0xA0 | 0x1680 | 0x2000..=0x200A | 0x2028 | 0x2029 | 0x202F
            | 0x205F | 0x3000 | 0xFEFF
    )
}

#[inline]
fn is_js_space(c: char) -> bool {
    matches!(
        c as u32,
        0x09..=0x0D | 0x20 | 0xA0 | 0x1680 | 0x2000..=0x200A | 0x2028 | 0x2029 | 0x202F
            | 0x205F | 0x3000 | 0xFEFF
    )
}

#[inline]
fn is_dart_trim(c: char) -> bool {
    is_dart_space(c)
}

fn trim_dart(s: &str) -> &str {
    s.trim_matches(is_dart_trim)
}

/// Dart `String.length`：UTF-16 码元数。
#[inline]
fn u16_len(s: &str) -> usize {
    let mut n = 0usize;
    for c in s.chars() {
        n += if (c as u32) >= 0x10000 { 2 } else { 1 };
    }
    n
}

/// 只读游标：按字符在 `&str` 上前进，不分配。
struct Cur<'a> {
    s: &'a str,
    i: usize,
}

impl<'a> Cur<'a> {
    #[inline]
    fn new(s: &'a str) -> Self {
        Self { s, i: 0 }
    }
    #[inline]
    fn peek(&self) -> Option<char> {
        self.s[self.i..].chars().next()
    }
    #[inline]
    fn bump(&mut self) -> Option<char> {
        let c = self.peek()?;
        self.i += c.len_utf8();
        Some(c)
    }
    #[inline]
    fn at_end(&self) -> bool {
        self.i >= self.s.len()
    }
    #[inline]
    fn eat(&mut self, c: char) -> bool {
        if self.peek() == Some(c) {
            self.i += c.len_utf8();
            true
        } else {
            false
        }
    }
    #[inline]
    fn starts_with(&self, lit: &str) -> bool {
        self.s[self.i..].starts_with(lit)
    }
    #[inline]
    fn skip(&mut self, f: impl Fn(char) -> bool) {
        while let Some(c) = self.peek() {
            if f(c) {
                self.i += c.len_utf8();
            } else {
                break;
            }
        }
    }
    #[inline]
    fn digits(&mut self) -> bool {
        let start = self.i;
        while let Some(c) = self.peek() {
            if c.is_ascii_digit() {
                self.i += 1;
            } else {
                break;
            }
        }
        self.i > start
    }
}

/// Dart `line.split(RegExp(r'\s*(?:>|›|»|→)\s*'))` 的分段数（不分配段串）。
#[inline]
fn breadcrumb_parts(line: &str) -> usize {
    let n = line.len();
    let mut parts = 1usize;
    let mut i = 0usize;
    while i < n {
        let mut j = i;
        while j < n {
            let c = line[j..].chars().next().unwrap();
            if is_js_space(c) {
                j += c.len_utf8();
            } else {
                break;
            }
        }
        if j < n {
            let c = line[j..].chars().next().unwrap();
            if matches!(c, '>' | '›' | '»' | '→') {
                let mut k = j + c.len_utf8();
                while k < n {
                    let c2 = line[k..].chars().next().unwrap();
                    if is_js_space(c2) {
                        k += c2.len_utf8();
                    } else {
                        break;
                    }
                }
                parts += 1;
                i = k;
                continue;
            }
        }
        let c = line[i..].chars().next().unwrap();
        i += c.len_utf8();
    }
    parts
}

/// 面包屑判定：`line.split(re)` 的每一段 `trim().length <= limit` 且段数达到阈值。
/// `need` = 3 时要求段数 >= 3；`need` = 2 时要求恰好 2 段。
fn breadcrumb_hit(line: &str, need: usize, limit: usize) -> bool {
    let n = line.len();
    let mut parts = 0usize;
    let mut prev = 0usize;
    let mut i = 0usize;
    let mut check = |seg: &str, ok: &mut bool| {
        if u16_len(trim_dart(seg)) > limit {
            *ok = false;
        }
        parts += 1;
    };
    let mut ok = true;
    while i < n {
        let mut j = i;
        while j < n {
            let c = line[j..].chars().next().unwrap();
            if is_js_space(c) {
                j += c.len_utf8();
            } else {
                break;
            }
        }
        if j < n {
            let c = line[j..].chars().next().unwrap();
            if matches!(c, '>' | '›' | '»' | '→') {
                let mut k = j + c.len_utf8();
                while k < n {
                    let c2 = line[k..].chars().next().unwrap();
                    if is_js_space(c2) {
                        k += c2.len_utf8();
                    } else {
                        break;
                    }
                }
                check(&line[prev..i], &mut ok);
                if !ok {
                    return false;
                }
                prev = k;
                i = k;
                continue;
            }
        }
        let c = line[i..].chars().next().unwrap();
        i += c.len_utf8();
    }
    check(&line[prev..], &mut ok);
    if !ok {
        return false;
    }
    if need == 3 {
        parts >= 3
    } else {
        parts == 2
    }
}

// ---------------- 正则等价：字数行 / 页码标记 ----------------

/// `^[\s(（]*(本章)?字数[:：\s]*\d+\s*字?[\s)）]*$`
fn is_word_count_line(line: &str) -> bool {
    let mut c = Cur::new(line);
    c.skip(|ch| is_js_space(ch) || ch == '(' || ch == '（');
    if c.starts_with("本章") {
        c.i += 6;
    }
    if !c.starts_with("字数") {
        return false;
    }
    c.i += 6;
    c.skip(|ch| is_js_space(ch) || ch == ':' || ch == '：');
    if !c.digits() {
        return false;
    }
    c.skip(is_js_space);
    c.eat('字');
    c.skip(|ch| is_js_space(ch) || ch == ')' || ch == '）');
    c.at_end()
}

/// 页码核心：`\s*第?\s*\d+\s*/\s*\d+`（`allow_di` 控制是否允许「第」），成功返回 true。
fn parse_page_digits(c: &mut Cur, allow_di: bool) -> bool {
    c.skip(is_js_space);
    if allow_di {
        c.eat('第');
    }
    c.skip(is_js_space);
    if !c.digits() {
        return false;
    }
    c.skip(is_js_space);
    if !c.eat('/') {
        return false;
    }
    c.skip(is_js_space);
    c.digits()
}

/// `^第?\s*[（(【\[]\s*\d+\s*/\s*\d+\s*[）)】\]]?\s*页?$`
fn is_page_marker_only(line: &str) -> bool {
    let mut c = Cur::new(line);
    c.eat('第');
    c.skip(is_js_space);
    match c.peek() {
        Some('（') | Some('(') | Some('【') | Some('[') => {
            c.bump();
        }
        _ => return false,
    }
    if !parse_page_digits(&mut c, false) {
        return false;
    }
    c.skip(is_js_space);
    match c.peek() {
        Some('）') | Some(')') | Some('】') | Some(']') => {
            c.bump();
        }
        _ => {}
    }
    c.skip(is_js_space);
    c.eat('页');
    c.at_end()
}

/// `[（(【\[]\s*第?\s*\d+\s*/\s*\d+\s*[）)】\]]\s*页?\s*$` 的 hasMatch。
fn has_page_marker_tail(line: &str) -> bool {
    for (idx, ch) in line.char_indices() {
        if !matches!(ch, '（' | '(' | '【' | '[') {
            continue;
        }
        let mut c = Cur {
            s: line,
            i: idx + ch.len_utf8(),
        };
        if !parse_page_digits(&mut c, true) {
            continue;
        }
        c.skip(is_js_space);
        match c.peek() {
            Some('）') | Some(')') | Some('】') | Some(']') => {
                c.bump();
            }
            _ => continue,
        }
        c.skip(is_js_space);
        c.eat('页');
        c.skip(is_js_space);
        if c.at_end() {
            return true;
        }
    }
    false
}

const JUNK_SHORT_EXACT: &[&str] = &[
    "目录", "书架", "首页", "登录", "注册", "上一页", "下一页", "章节目录", "章节列表", "推荐本书",
    "TXT下载", "下载TXT", "返回", "顶部",
];

const JUNK_HINTS_LOWER: &[&str] = &[
    "本章未完",
    "本章完",
    "点击下一页",
    "下一页继续",
    "请记住本站",
    "记住本站",
    "记住网址",
    "最新网址",
    "本站域名",
    "手机用户请",
    "手机阅读",
    "加入书签",
    "投推荐票",
    "求月票",
    "推荐票",
    "一秒记住",
    "天才一秒",
    "请收藏",
    "无弹窗",
    "全文阅读",
    "热门推荐",
    "相关推荐",
    "猜你喜欢",
    "推荐阅读",
    "返回目录",
    "章节目录",
    "上一章",
    "下一章",
    "上一篇",
    "下一篇",
    "返回书页",
    "章节报错",
    "温馨提示",
    "广告",
    "下载app",
    "打开app",
    "扫码",
    "关注公众号",
    "copyright",
    "all rights reserved",
    "笔趣阁",
    "小说网",
    "首发",
    "更新最快",
    "www.",
    "http://",
    "https://",
];

const URL_PATTERNS: &[&str] = &["www.", "http://", "https://"];
const META_PATTERNS: &[&str] = &["更新时间", "字数", "作者"];

/// 多模式词表匹配：把 `_keep` 里逐词 `contains`（最多 47 个词 × 每行）压成单趟扫描。
fn ac_short() -> &'static AhoCorasick {
    static AC: OnceLock<AhoCorasick> = OnceLock::new();
    AC.get_or_init(|| AhoCorasick::new(JUNK_SHORT_EXACT).expect("short patterns"))
}

fn ac_hints() -> &'static AhoCorasick {
    static AC: OnceLock<AhoCorasick> = OnceLock::new();
    AC.get_or_init(|| AhoCorasick::new(JUNK_HINTS_LOWER).expect("hint patterns"))
}

fn ac_url() -> &'static AhoCorasick {
    static AC: OnceLock<AhoCorasick> = OnceLock::new();
    AC.get_or_init(|| AhoCorasick::new(URL_PATTERNS).expect("url patterns"))
}

fn ac_meta() -> &'static AhoCorasick {
    static AC: OnceLock<AhoCorasick> = OnceLock::new();
    AC.get_or_init(|| AhoCorasick::new(META_PATTERNS).expect("meta patterns"))
}

/// `line.toLowerCase()`：无 ASCII 大写时零分配借用原串。
#[inline]
fn lower<'a>(line: &'a str) -> Cow<'a, str> {
    if line.bytes().any(|b| b.is_ascii_uppercase()) {
        Cow::Owned(line.to_lowercase())
    } else {
        Cow::Borrowed(line)
    }
}

/// `_keep(line)`。
fn keep(line: &str) -> bool {
    let len = u16_len(line);
    if len <= 1 {
        return false;
    }
    let has_word = line.chars().any(|c| {
        let u = c as u32;
        (0x4e00..=0x9fff).contains(&u) || c.is_ascii_alphanumeric()
    });
    if !has_word {
        return false;
    }
    if len <= 90 {
        if breadcrumb_parts(line) >= 3 && breadcrumb_hit(line, 3, 24) {
            return false;
        }
        if len <= 30 && breadcrumb_parts(line) == 2 && breadcrumb_hit(line, 2, 16) {
            return false;
        }
    }
    if len <= 6 && ac_short().is_match(line) {
        return false;
    }
    if len <= 140 && ac_meta().is_match(line) {
        let mut flags = 0u8;
        for m in ac_meta().find_iter(line) {
            flags |= 1u8 << m.pattern().as_u32();
        }
        if flags & 1 != 0 && flags & 0b110 != 0 {
            return false;
        }
    }
    if len <= 24 && is_word_count_line(line) {
        return false;
    }
    // 页码整行：首字符只能是空白 / 第 / 左括号，先做廉价预筛。
    let first = line.chars().next().unwrap_or(' ');
    if is_js_space(first) || first == '第' || matches!(first, '（' | '(' | '【' | '[') {
        if is_page_marker_only(line) {
            return false;
        }
    }
    if len <= 80
        && line.contains(|ch| matches!(ch, ')' | '）' | ']' | '】'))
        && has_page_marker_tail(line)
    {
        return false;
    }
    if len <= 90 {
        let low = lower(line);
        if len <= 45 && ac_hints().is_match(&*low) {
            return false;
        }
        if ac_url().is_match(&*low) {
            return false;
        }
    }
    true
}

#[inline]
fn fnv1a(bytes: &[u8]) -> u64 {
    let mut h: u64 = 0xcbf2_9ce4_8422_2325;
    for &b in bytes {
        h ^= b as u64;
        h = h.wrapping_mul(0x0000_0100_0000_01b3);
    }
    h
}

/// 快路径判定：无制表符、无 NBSP / U+3000、无连续空格时为 true。
#[inline]
fn clean_is_fast(raw: &str) -> bool {
    let b = raw.as_bytes();
    let n = b.len();
    let mut i = 0;
    while i < n {
        let c = b[i];
        if c == b'\t' {
            return false;
        }
        if c == b' ' && i + 1 < n && b[i + 1] == b' ' {
            return false;
        }
        if c == 0xC2 && i + 1 < n && b[i + 1] == 0xA0 {
            return false;
        }
        if c == 0xE3 && i + 2 < n && b[i + 1] == 0x80 && b[i + 2] == 0x80 {
            return false;
        }
        i += 1;
    }
    true
}

/// 按 `_cleanLine` 规则清洗一条原始段落并追加进 `arena`，返回 `(start, end)`。
#[inline]
fn clean_into(raw: &str, scratch: &mut String, arena: &mut Vec<u8>) -> (usize, usize) {
    let start = arena.len();
    // 先按 Dart trim 去掉首尾空白（U+3000 / NBSP 也在 Dart 空白集里）：缩进段
    // 大多因此直接命中快路径，不再逐字符走折叠分支。
    let raw = trim_dart(raw);
    if clean_is_fast(raw) {
        arena.extend_from_slice(raw.as_bytes());
        return (start, arena.len());
    }
    scratch.clear();
    let mut prev_sp = false;
    for ch in raw.chars() {
        let c = if ch == '\u{a0}' || ch == '\u{3000}' { ' ' } else { ch };
        if c == ' ' || c == '\t' {
            if !prev_sp {
                scratch.push(' ');
                prev_sp = true;
            }
        } else {
            scratch.push(c);
            prev_sp = false;
        }
    }
    let t = trim_dart(scratch);
    arena.extend_from_slice(t.as_bytes());
    (start, arena.len())
}

/// 清洗并编码：`u32 count`（LE）+ count × (`u32 len` LE + UTF-8)。
/// 等价 `_tidy(input)`（要求 `userCleanRules` 为空）；
/// 所有清洗结果写入单一 `arena`，去重按 FNV-1a 分桶 + 逐字节比对，零逐行分配。
fn tidy_encoded(input: &str) -> Vec<u8> {
    let lines: Vec<&str> = input.split('\0').collect();
    tidy_encoded_lines(&lines)
}

/// 批 106：给 `extract_core` 用的整行入口（`\n` 切好的行列表原样传入）。
/// 等价 Dart `_tidy(lines)`（`userCleanRules` 为空时）。
pub(crate) fn tidy_slices(lines: &[&str]) -> Vec<String> {
    let enc = tidy_encoded_lines(lines);
    let mut out: Vec<String> = Vec::new();
    if enc.len() < 4 {
        return out;
    }
    let count = u32::from_le_bytes([enc[0], enc[1], enc[2], enc[3]]) as usize;
    let mut pos = 4usize;
    out.reserve(count);
    for _ in 0..count {
        if pos + 4 > enc.len() {
            break;
        }
        let n = u32::from_le_bytes([enc[pos], enc[pos + 1], enc[pos + 2], enc[pos + 3]])
            as usize;
        pos += 4;
        if pos + n > enc.len() {
            break;
        }
        // SAFETY: tidy_encoded_lines 只写入合法 UTF-8 字节。
        let s = unsafe { std::str::from_utf8_unchecked(&enc[pos..pos + n]) };
        out.push(s.to_string());
        pos += n;
    }
    out
}

fn tidy_encoded_lines(lines: &[&str]) -> Vec<u8> {
    let lines_bound = lines.len();
    let mut arena: Vec<u8> = Vec::with_capacity(lines.len() * 32 + 16);
    let mut scratch = String::with_capacity(256);
    let mut spans: Vec<(usize, usize)> = Vec::with_capacity(lines_bound);
    let mut occ: Vec<u32> = Vec::with_capacity(lines_bound);
    // 开放寻址哈希表（容量 >= 2×行数上界，负载 <= 0.5）：槽存 spans 下标，u32::MAX 为空。
    let cap = (lines_bound * 2).next_power_of_two().max(8);
    let mask = cap - 1;
    let mut table: Vec<u32> = vec![u32::MAX; cap];
    for raw in lines.iter().copied() {
        let (start, end) = clean_into(raw, &mut scratch, &mut arena);
        {
            // SAFETY: arena 只追加来自 &str 的合法 UTF-8 字节（clean_into）。
            let line = unsafe { std::str::from_utf8_unchecked(&arena[start..end]) };
            let lb = line.as_bytes();
            if !keep(line) {
                continue;
            }
            if let Some(&(ps, pe)) = spans.last() {
                if &arena[ps..pe] == lb {
                    continue;
                }
            }
            let mut slot = (fnv1a(lb) as usize) & mask;
            let mut found = u32::MAX;
            loop {
                let idx = table[slot];
                if idx == u32::MAX {
                    break;
                }
                let (s2, e2) = spans[idx as usize];
                if &arena[s2..e2] == lb {
                    found = idx;
                    break;
                }
                slot = (slot + 1) & mask;
            }
            if found != u32::MAX {
                let o = &mut occ[found as usize];
                *o += 1;
                if *o > 3 && u16_len(line) < 30 {
                    continue;
                }
                spans.push((start, end));
            } else {
                table[slot] = spans.len() as u32;
                occ.push(1);
                spans.push((start, end));
            }
        }
    }
    let mut out = Vec::with_capacity(4 + arena.len() + spans.len() * 4);
    out.extend_from_slice(&(spans.len() as u32).to_le_bytes());
    for &(s, e) in &spans {
        let l = &arena[s..e];
        out.extend_from_slice(&(l.len() as u32).to_le_bytes());
        out.extend_from_slice(l);
    }
    out
}
fn alloc_out(len: usize) -> *mut u8 {
    let sz = if len == 0 { 1 } else { len };
    match std::alloc::Layout::from_size_align(sz, 1) {
        Ok(layout) => unsafe { std::alloc::alloc(layout) },
        Err(_) => std::ptr::null_mut(),
    }
}

/// # Safety
/// `(in_ptr, in_len)` 描述有效输入内存；`out_len` 指向可写的 `usize`。
#[no_mangle]
pub unsafe extern "C" fn han_article_tidy(
    in_ptr: *const u8,
    in_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    if in_len > 0 && in_ptr.is_null() {
        return std::ptr::null_mut();
    }
    let bytes: &[u8] = if in_len == 0 {
        &[]
    } else {
        slice::from_raw_parts(in_ptr, in_len)
    };
    let Ok(input) = std::str::from_utf8(bytes) else {
        return std::ptr::null_mut();
    };
    let encoded = tidy_encoded(input);
    let p = alloc_out(encoded.len());
    if p.is_null() {
        return std::ptr::null_mut();
    }
    std::ptr::copy_nonoverlapping(encoded.as_ptr(), p, encoded.len());
    *out_len = encoded.len();
    p
}
