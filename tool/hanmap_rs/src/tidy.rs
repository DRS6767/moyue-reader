//! 正文抽取的「行清洗 / 去广告 / 去重」Rust 实现（批 83）。
//!
//! Dart 侧对应 `assistant/search/article_extractor.dart` 的 `_tidy`（在
//! `userCleanRules` 为空时走原生）。`extractArticle` 原生计划返回候选容器后，
//! 每个候选的每行都要过：空白折叠 → 短行广告词 / 网址 / 字数标注 / 页码标记 /
//! 面包屑过滤 → 连续重复丢弃 → 短行出现超过 3 次丢弃。
//!
//! 与 Dart `_cleanLine` / `_keep` / `_tidy` 逐条对齐（UTF-16 码元长度、Dart
//! `trim` 空白集 vs ECMAScript `\s` 空白集区分、ASCII 小写后的广告词包含）。
//! 不变式：输入/输出均以 `\n` 分隔行，空输入/空输出返回空串；含 NUL 或非法
//! UTF-8 返回 null，由 Dart 回落原实现。

use std::collections::HashMap;
use std::slice;

const JUNK_SHORT: &[&str] = &[
    "目录",
    "书架",
    "首页",
    "登录",
    "注册",
    "上一页",
    "下一页",
    "章节目录",
    "章节列表",
    "推荐本书",
    "TXT下载",
    "下载TXT",
    "返回",
    "顶部",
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

fn u16_len(s: &str) -> usize {
    s.chars().map(|c| c.len_utf16()).sum()
}

/// Dart `String.trim()` 的空白集（含 U+0085 / U+FEFF）。
fn is_dart_ws(c: char) -> bool {
    let u = c as u32;
    matches!(
        u,
        0x09..=0x0D
            | 0x20
            | 0x85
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

/// ECMAScript `\s` 空白集（不含 U+0085）。
fn is_js_ws(c: char) -> bool {
    let u = c as u32;
    matches!(
        u,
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

fn dart_trim(s: &str) -> &str {
    s.trim_matches(is_dart_ws)
}

fn ascii_lower(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for c in s.chars() {
        if c.is_ascii_uppercase() {
            out.push(c.to_ascii_lowercase());
        } else {
            out.push(c);
        }
    }
    out
}

/// `_cleanLine`：NBSP / 全角空格 → 普通空格 → 折叠 `[ \t]+` → Dart trim。
fn clean_line(raw: &str) -> String {
    let mut replaced = String::with_capacity(raw.len());
    for c in raw.chars() {
        match c {
            '\u{00A0}' | '\u{3000}' => replaced.push(' '),
            _ => replaced.push(c),
        }
    }
    let mut out = String::with_capacity(replaced.len());
    let mut in_space = false;
    for c in replaced.chars() {
        if c == ' ' || c == '\t' {
            if !in_space {
                out.push(' ');
                in_space = true;
            }
        } else {
            out.push(c);
            in_space = false;
        }
    }
    dart_trim(&out).to_string()
}

fn consume_lit(cs: &[char], i: &mut usize, lit: &str) -> bool {
    let mut k = *i;
    for want in lit.chars() {
        if k >= cs.len() || cs[k] != want {
            return false;
        }
        k += 1;
    }
    *i = k;
    true
}

fn skip_js_ws(cs: &[char], i: &mut usize) {
    while *i < cs.len() && is_js_ws(cs[*i]) {
        *i += 1;
    }
}

fn skip_digits(cs: &[char], i: &mut usize) -> bool {
    let start = *i;
    while *i < cs.len() && cs[*i].is_ascii_digit() {
        *i += 1;
    }
    *i > start
}

fn is_open_marker(c: char) -> bool {
    matches!(c, '（' | '(' | '【' | '[')
}

fn is_close_marker(c: char) -> bool {
    matches!(c, '）' | ')' | '】' | ']')
}

/// `^[\s(（]*(本章)?字数[:：\s]*\d+\s*字?[\s)）]*$`
fn matches_word_count_line(s: &str) -> bool {
    let cs: Vec<char> = s.chars().collect();
    let mut i = 0usize;
    while i < cs.len() && (is_js_ws(cs[i]) || cs[i] == '(' || cs[i] == '（') {
        i += 1;
    }
    if i >= cs.len() {
        return false;
    }
    let before = i;
    if !consume_lit(&cs, &mut i, "本章") {
        i = before;
    }
    if !consume_lit(&cs, &mut i, "字数") {
        return false;
    }
    while i < cs.len() && (cs[i] == ':' || cs[i] == '：' || is_js_ws(cs[i])) {
        i += 1;
    }
    if !skip_digits(&cs, &mut i) {
        return false;
    }
    skip_js_ws(&cs, &mut i);
    if i < cs.len() && cs[i] == '字' {
        i += 1;
    }
    while i < cs.len() && (is_js_ws(cs[i]) || cs[i] == ')' || cs[i] == '）') {
        i += 1;
    }
    i == cs.len()
}

/// `^第?\s*[（(【\[]\s*\d+\s*/\s*\d+\s*[）)】\]]?\s*页?$`
fn matches_page_only(s: &str) -> bool {
    let cs: Vec<char> = s.chars().collect();
    let mut i = 0usize;
    if i < cs.len() && cs[i] == '第' {
        i += 1;
    }
    skip_js_ws(&cs, &mut i);
    if i >= cs.len() || !is_open_marker(cs[i]) {
        return false;
    }
    i += 1;
    skip_js_ws(&cs, &mut i);
    if !skip_digits(&cs, &mut i) {
        return false;
    }
    skip_js_ws(&cs, &mut i);
    if i >= cs.len() || cs[i] != '/' {
        return false;
    }
    i += 1;
    skip_js_ws(&cs, &mut i);
    if !skip_digits(&cs, &mut i) {
        return false;
    }
    skip_js_ws(&cs, &mut i);
    if i < cs.len() && is_close_marker(cs[i]) {
        i += 1;
    }
    skip_js_ws(&cs, &mut i);
    if i < cs.len() && cs[i] == '页' {
        i += 1;
    }
    skip_js_ws(&cs, &mut i);
    i == cs.len()
}

/// 从开括号位置起匹配 `[（(【\[]\s*第?\s*\d+\s*/\s*\d+\s*[）)】\]]\s*页?\s*$`。
fn matches_page_tail_at(cs: &[char], start: usize) -> bool {
    if start >= cs.len() || !is_open_marker(cs[start]) {
        return false;
    }
    let mut i = start + 1;
    skip_js_ws(cs, &mut i);
    if i < cs.len() && cs[i] == '第' {
        i += 1;
    }
    skip_js_ws(cs, &mut i);
    if !skip_digits(cs, &mut i) {
        return false;
    }
    skip_js_ws(cs, &mut i);
    if i >= cs.len() || cs[i] != '/' {
        return false;
    }
    i += 1;
    skip_js_ws(cs, &mut i);
    if !skip_digits(cs, &mut i) {
        return false;
    }
    skip_js_ws(cs, &mut i);
    if i >= cs.len() || !is_close_marker(cs[i]) {
        return false;
    }
    i += 1;
    skip_js_ws(cs, &mut i);
    if i < cs.len() && cs[i] == '页' {
        i += 1;
    }
    skip_js_ws(cs, &mut i);
    i == cs.len()
}

fn has_page_tail(s: &str) -> bool {
    let cs: Vec<char> = s.chars().collect();
    for (i, c) in cs.iter().enumerate() {
        if is_open_marker(*c) && matches_page_tail_at(&cs, i) {
            return true;
        }
    }
    false
}

/// 与 `_keep(line)` 等价。
fn keep_line(line: &str) -> bool {
    let n16 = u16_len(line);
    if line.is_empty() || n16 <= 1 {
        return false;
    }
    // `_kHasWordCharRe`：[\u4e00-\u9fffA-Za-z0-9]
    if !line.chars().any(|c| {
        c.is_ascii_alphanumeric() || ('\u{4e00}'..='\u{9fff}').contains(&c)
    }) {
        return false;
    }
    // 面包屑拆分：正则只额外吞掉 \s*，而后续每段都会 trim，故按分隔符
    // 直接拆分与 Dart `line.split(RegExp)` 的段数、trim 后长度完全一致。
    if n16 <= 90 {
        let parts: Vec<&str> = line
            .split(|c| matches!(c, '>' | '›' | '»' | '→'))
            .collect();
        let all_le = |limit: usize| {
            parts
                .iter()
                .all(|p| u16_len(dart_trim(p)) <= limit)
        };
        if parts.len() >= 3 && all_le(24) {
            return false;
        }
        if parts.len() == 2 && n16 <= 30 && all_le(16) {
            return false;
        }
    }
    if n16 <= 6 {
        for w in JUNK_SHORT {
            if line.contains(w) {
                return false;
            }
        }
    }
    if n16 <= 140
        && line.contains("更新时间")
        && (line.contains("字数") || line.contains("作者"))
    {
        return false;
    }
    if n16 <= 24 && matches_word_count_line(line) {
        return false;
    }
    if matches_page_only(line) {
        return false;
    }
    if n16 <= 80 && has_page_tail(line) {
        return false;
    }
    if n16 <= 45 {
        let low = ascii_lower(line);
        for w in JUNK_HINTS_LOWER {
            if low.contains(w) {
                return false;
            }
        }
    }
    if n16 <= 90 {
        let low = ascii_lower(line);
        if low.contains("www.") || low.contains("http://") || low.contains("https://") {
            return false;
        }
    }
    true
}

/// 纯 Rust 入口：`\n` 分隔的原始行 → 清洗去重后的 `\n` 分隔行。
pub fn tidy_lines_impl(input: &str) -> Option<String> {
    if input.contains('\0') {
        return None;
    }
    if input.is_empty() {
        return Some(String::new());
    }
    let mut out: Vec<String> = Vec::new();
    let mut seen: HashMap<String, u32> = HashMap::new();
    for raw in input.split('\n') {
        let line = clean_line(raw);
        if !keep_line(&line) {
            continue;
        }
        if out.last().map(|x| x == &line).unwrap_or(false) {
            continue;
        }
        let c = seen.entry(line.clone()).or_insert(0);
        *c += 1;
        if *c > 3 && u16_len(&line) < 30 {
            continue;
        }
        out.push(line);
    }
    Some(out.join("\n"))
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

/// # Safety
/// `ptr/len` 描述有效内存；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_tidy_lines(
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
        slice::from_raw_parts(ptr, len)
    };
    let Ok(input) = std::str::from_utf8(bytes) else {
        return std::ptr::null_mut();
    };
    let Some(out) = tidy_lines_impl(input) else {
        return std::ptr::null_mut();
    };
    if out.contains('\0') {
        return std::ptr::null_mut();
    }
    alloc_out(out.as_bytes(), out_len)
}