//! TXT 目录识别（`lib/data/txt_toc.dart` 的 `scanToc` / `countChapterLikeLines`
//! / `looksLikeTocTitle`）的 Rust 实现 + C ABI。
//!
//! 为什么值得：本地 TXT 导入在 UI isolate 上同步跑 `_parseTxt`，一本 1.1MB /
//! 4.2 万行的书 `scanToc` 188ms + `countChapterLikeLines` 344ms ≈ 0.5s 卡顿
//! （3.8MB 的书接近 2s）。瓶颈是每行依次试 6~11 条 Dart RegExp；Rust 侧预编译
//! 同一组规则、一次 FFI 扫完整本，只回传命中的 `(行号, 规则下标)`。
//!
//! 语义逐条对齐 Dart VM / ECMAScript（非 unicode 正则）口径：
//!   · `raw.length > 160` 与 `TxtTocRule.match` 的长度上限都按 **UTF-16 码元**；
//!   · `trim()` 用 Dart String.trim 空白集（Unicode White_Space + U+FEFF，含
//!     U+0085），`\S` 用 ECMAScript 空白集（不含 U+0085、含 U+FEFF）；
//!   · 三条 lookahead（`节(?!课)`、`(?![0-9０-９])` 两处）与英文规则的 `\b`
//!     （ECMAScript ASCII 词边界，不是 Rust 的 Unicode `\b`）改成捕获后手工判；
//!   · `{0,140}` / `{1,70}` 等尾部长度的量词改成捕获后按 UTF-16 码元数判，
//!     避免代理对（emoji / 扩展区汉字）在 Rust 按标量计、Dart 按码元计的差异。
//!
//! 规则表与顺序和 Dart `TxtTocRules.builtin` 一致；扫描顺序是 Dart 里排序后的
//! 「卷优先 → 强规则优先 → 表内顺序」。

use regex::Regex;
use std::sync::OnceLock;

#[inline]
pub(crate) fn is_dart_trim_space(c: char) -> bool {
    matches!(
        c as u32,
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

pub(crate) fn dart_trim(s: &str) -> &str {
    let mut start: Option<usize> = None;
    let mut end = 0usize;
    for (i, c) in s.char_indices() {
        if is_dart_trim_space(c) {
            continue;
        }
        if start.is_none() {
            start = Some(i);
        }
        end = i + c.len_utf8();
    }
    match start {
        Some(a) => &s[a..end],
        None => "",
    }
}

/// ECMAScript `\s` 的空白集（Dart 非 unicode 正则）：不含 U+0085，含 U+FEFF。
#[inline]
pub(crate) fn is_js_space(c: char) -> bool {
    matches!(
        c as u32,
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
fn is_indent_char(c: char) -> bool {
    matches!(c, ' ' | '\t' | '\u{3000}')
}

#[inline]
pub(crate) fn utf16_len(s: &str) -> usize {
    s.chars().map(|c| c.len_utf16()).sum()
}

/// 只需判断是否超过上限时提前退出，避免长段落整行都数字符。
#[inline]
pub(crate) fn utf16_len_le(s: &str, limit: usize) -> bool {
    let mut n = 0usize;
    for c in s.chars() {
        n += c.len_utf16();
        if n > limit {
            return false;
        }
    }
    true
}

#[inline]
fn is_ascii_word(c: char) -> bool {
    c.is_ascii_alphanumeric() || c == '_'
}

#[inline]
fn is_full_or_half_digit(c: char) -> bool {
    c.is_ascii_digit() || ('０'..='９').contains(&c)
}

// ---------------------------------------------------------------------------
// 预编译正则（尾部和 lookahead 改成捕获后手工判，见文件头说明）
// ---------------------------------------------------------------------------

const INDENT_S: &str = r"[ \t\u{3000}]";
const DIGITS_S: &str = r"[0-9０-９零〇一二三四五六七八九十百千万两]";

fn cn_volume_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(&format!(
            r"^{INDENT_S}*(?:第{INDENT_S}*{DIGITS_S}{{1,12}}{INDENT_S}*[卷部篇集]|[卷部篇]{INDENT_S}*{DIGITS_S}{{1,12}})([^\n]*)$"
        ))
        .expect("cn_volume 正则")
    })
}

fn cn_chapter_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(&format!(
            r"^{INDENT_S}*第{INDENT_S}*{DIGITS_S}{{1,12}}{INDENT_S}*(?:([章回話话節])|节)([^\n]*)$"
        ))
        .expect("cn_chapter 正则")
    })
}

fn prologue_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(
            r"^[ \t\u{3000}]*(?:序言|序章|序幕|前言|引子|楔子|终章|终幕|尾声|尾聲|后记|後記|跋|番外)[：:、.\- \t\u{3000}]?([^\n]*)$",
        )
        .expect("prologue 正则")
    })
}

fn num_sep_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| Regex::new(r"^[0-9]{1,4}[ \t]*[~～、][ \t]*([^\n]*)$").expect("num_sep 正则"))
}

fn en_chapter_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(
            r"^(?i:[ \t]*(?:chapter|section|episode)[ \t]+(?:[0-9]+|[ivxlcdm]+))([^\n]*)$",
        )
        .expect("en_chapter 正则")
    })
}

fn en_volume_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(
            r"^(?i:[ \t]*(?:part|book|volume|vol\.)[ \t]+(?:[0-9]+|[ivxlcdm]+))([^\n]*)$",
        )
        .expect("en_volume 正则")
    })
}

fn ar_dot_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(&format!(
            r"^{INDENT_S}*[0-9０-９]{{1,6}}{INDENT_S}*[.．、:：]([^\n]*)$"
        ))
        .expect("ar_dot 正则")
    })
}

fn cn_dun_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(&format!(
            r"^{INDENT_S}*{DIGITS_S}{{1,8}}{INDENT_S}*[、．.：:]([^\n]*)$"
        ))
        .expect("cn_dun 正则")
    })
}

fn ko_chapter_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(&format!(
            r"^{INDENT_S}*제{INDENT_S}*[0-9]{{1,6}}{INDENT_S}*[장화권]([^\n]*)$"
        ))
        .expect("ko_chapter 正则")
    })
}

fn bracket_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(&format!(
            r"^{INDENT_S}*(?:【([^【】\n]*)】|\[([^\[\]\n]*)\]){INDENT_S}*$"
        ))
        .expect("bracket 正则")
    })
}

fn symbol_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(&format!(
            r"^{INDENT_S}*[◆◇★☆●○■□▲△]([^\n]*)$"
        ))
        .expect("symbol 正则")
    })
}

fn bare_number_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| Regex::new(r"^[ \t]*[0-9]{1,6}[ \t]*$").expect("bare_number 正则"))
}

fn volume_prefix_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(&format!(
            r"^{INDENT_S}*(?:第{INDENT_S}*{DIGITS_S}{{1,12}}{INDENT_S}*[卷部篇集]|[卷部篇]{INDENT_S}*{DIGITS_S}{{1,12}}){INDENT_S}*"
        ))
        .expect("quantity prefix 正则")
    })
}

// ---------------------------------------------------------------------------
// 12 条规则的命中判据（line 已 trim、非空、UTF-16 长度 ≤ 160）
// ---------------------------------------------------------------------------

fn rest_le(caps: &regex::Captures<'_>, group: usize, max: usize) -> bool {
    caps.get(group)
        .map(|m| utf16_len_le(m.as_str(), max))
        .unwrap_or(false)
}

fn m_cn_volume(line: &str) -> bool {
    match cn_volume_re().captures(line) {
        Some(c) => rest_le(&c, 1, 140),
        None => false,
    }
}

fn m_cn_chapter(line: &str) -> bool {
    let Some(c) = cn_chapter_re().captures(line) else {
        return false;
    };
    let Some(rest) = c.get(2) else { return false };
    if !utf16_len_le(rest.as_str(), 140) {
        return false;
    }
    // 节(?!课)
    if c.get(1).is_none() && rest.as_str().starts_with('课') {
        return false;
    }
    true
}

fn m_prologue(line: &str) -> bool {
    match prologue_re().captures(line) {
        Some(c) => rest_le(&c, 1, 140),
        None => false,
    }
}

fn m_num_sep(line: &str) -> bool {
    let Some(c) = num_sep_re().captures(line) else {
        return false;
    };
    let Some(rest) = c.get(1) else { return false };
    let n = utf16_len(rest.as_str());
    (1..=140).contains(&n)
}

fn ascii_boundary_ok(rest: &str) -> bool {
    match rest.chars().next() {
        None => true,
        Some(c) => !is_ascii_word(c),
    }
}

fn m_en_chapter(line: &str) -> bool {
    let Some(c) = en_chapter_re().captures(line) else {
        return false;
    };
    let Some(rest) = c.get(1) else { return false };
    utf16_len_le(rest.as_str(), 140) && ascii_boundary_ok(rest.as_str())
}

fn m_en_volume(line: &str) -> bool {
    let Some(c) = en_volume_re().captures(line) else {
        return false;
    };
    let Some(rest) = c.get(1) else { return false };
    utf16_len_le(rest.as_str(), 140) && ascii_boundary_ok(rest.as_str())
}

/// 标记后：不能紧跟数字（`(?![0-9０-９])`），跳过缩进后首字符必须是非空白
///（`\S`），且从该字符起 UTF-16 长度 1..=141（`\S[^\n]{0,140}`）。
fn marker_tail_ok(rest: &str) -> bool {
    let Some(first) = rest.chars().next() else {
        return false;
    };
    if is_full_or_half_digit(first) {
        return false;
    }
    let rem = rest.trim_start_matches(is_indent_char);
    let Some(c) = rem.chars().next() else {
        return false;
    };
    if is_js_space(c) {
        return false;
    }
    utf16_len_le(rem, 141)
}

fn m_ar_dot(line: &str) -> bool {
    match ar_dot_re().captures(line) {
        Some(c) => c.get(1).map(|m| marker_tail_ok(m.as_str())).unwrap_or(false),
        None => false,
    }
}

fn m_cn_dun(line: &str) -> bool {
    match cn_dun_re().captures(line) {
        Some(c) => c.get(1).map(|m| marker_tail_ok(m.as_str())).unwrap_or(false),
        None => false,
    }
}

fn m_ko_chapter(line: &str) -> bool {
    match ko_chapter_re().captures(line) {
        Some(c) => rest_le(&c, 1, 140),
        None => false,
    }
}

fn m_bracket(line: &str) -> bool {
    let Some(c) = bracket_re().captures(line) else {
        return false;
    };
    let inner = c.get(1).or_else(|| c.get(2));
    match inner {
        Some(m) => {
            let n = utf16_len(m.as_str());
            (1..=70).contains(&n)
        }
        None => false,
    }
}

fn m_symbol(line: &str) -> bool {
    let Some(c) = symbol_re().captures(line) else {
        return false;
    };
    let Some(rest) = c.get(1) else { return false };
    let r = rest.as_str();
    let after = r.trim_start_matches(is_indent_char);
    if after.len() == r.len() {
        return false; // 至少一个缩进（[indent]+）
    }
    let Some(ch) = after.chars().next() else {
        return false;
    };
    if is_js_space(ch) {
        return false;
    }
    utf16_len_le(after, 141)
}

fn m_bare_number(line: &str) -> bool {
    bare_number_re().is_match(line)
}

pub(crate) struct RuleDef {
    pub(crate) is_volume: bool,
    pub(crate) strong: bool,
    pub(crate) enabled_default: bool,
    pub(crate) single_line_safe: bool,
    pub(crate) matcher: fn(&str) -> bool,
}

/// 下标与 Dart `TxtTocRules.builtin` 完全一致。
pub(crate) const RULES: [RuleDef; 12] = [
    RuleDef { is_volume: true, strong: true, enabled_default: true, single_line_safe: true, matcher: m_cn_volume },
    RuleDef { is_volume: false, strong: true, enabled_default: true, single_line_safe: true, matcher: m_cn_chapter },
    RuleDef { is_volume: false, strong: true, enabled_default: true, single_line_safe: true, matcher: m_prologue },
    RuleDef { is_volume: false, strong: true, enabled_default: true, single_line_safe: true, matcher: m_num_sep },
    RuleDef { is_volume: false, strong: true, enabled_default: true, single_line_safe: true, matcher: m_en_chapter },
    RuleDef { is_volume: true, strong: true, enabled_default: true, single_line_safe: true, matcher: m_en_volume },
    RuleDef { is_volume: false, strong: false, enabled_default: true, single_line_safe: true, matcher: m_ar_dot },
    RuleDef { is_volume: false, strong: false, enabled_default: true, single_line_safe: true, matcher: m_cn_dun },
    RuleDef { is_volume: false, strong: false, enabled_default: true, single_line_safe: true, matcher: m_ko_chapter },
    RuleDef { is_volume: false, strong: false, enabled_default: true, single_line_safe: false, matcher: m_bracket },
    RuleDef { is_volume: false, strong: false, enabled_default: true, single_line_safe: false, matcher: m_symbol },
    RuleDef { is_volume: false, strong: false, enabled_default: false, single_line_safe: true, matcher: m_bare_number },
];

/// Dart `scanToc` 里 `ordered` 排序后的规则下标：卷优先、强规则优先、表内顺序。
pub(crate) const ORDERED: [usize; 12] = [0, 5, 1, 2, 3, 4, 6, 7, 8, 9, 10, 11];

/// `line` 已 trim，各规则允许的前导缩进都被 trim 掉了；首字符不在候选集里时
/// 正则必不可能命中。先在字符层面挡掉，省掉绝大多数长正文/对话行上的 6~11 次
/// 正则调用（实测 1.1MB / 4.2 万行扫描的主要开销）。
#[inline]
fn first_char_may_match(rule: usize, c: char) -> bool {
    match rule {
        0 => matches!(c, '第' | '卷' | '部' | '篇'),
        1 => c == '第',
        2 => matches!(
            c,
            '序' | '前' | '引' | '楔' | '终' | '尾' | '后' | '後' | '跋' | '番'
        ),
        3 => c.is_ascii_digit(),
        4 => matches!(c.to_ascii_lowercase(), 'c' | 's' | 'e'),
        5 => matches!(c.to_ascii_lowercase(), 'p' | 'b' | 'v'),
        6 => is_full_or_half_digit(c),
        7 => {
            is_full_or_half_digit(c)
                || matches!(
                    c,
                    '零' | '〇' | '一' | '二' | '三' | '四' | '五' | '六' | '七' | '八' | '九'
                        | '十' | '百' | '千' | '万' | '两'
                )
        }
        8 => c == '제',
        9 => matches!(c, '【' | '['),
        10 => matches!(c, '◆' | '◇' | '★' | '☆' | '●' | '○' | '■' | '□' | '▲' | '△'),
        11 => c.is_ascii_digit(),
        _ => false,
    }
}

fn strip_volume_prefix(line: &str) -> Option<&str> {
    let m = volume_prefix_re().find(line)?;
    if m.start() != 0 {
        return None;
    }
    let rest = dart_trim(&line[m.end()..]);
    if rest.is_empty() || rest == line {
        None
    } else {
        Some(rest)
    }
}

/// 单行匹配：按 [ORDERED] 里 mask 启用的规则匹配，卷命中后按同一批规则里的
/// 章规则反检剩余部分（`第五卷 207~xxx` 归章不归卷）。返回最终规则下标。
#[inline]
pub(crate) fn match_line(line: &str, mask: u32) -> Option<usize> {
    let first = line.chars().next()?;
    let mut chosen: Option<usize> = None;
    for &ri in ORDERED.iter() {
        if mask & (1u32 << ri) == 0 || !first_char_may_match(ri, first) {
            continue;
        }
        if (RULES[ri].matcher)(line) {
            chosen = Some(ri);
            break;
        }
    }
    let mut ri = chosen?;
    if RULES[ri].is_volume {
        if let Some(rest) = strip_volume_prefix(line) {
            if let Some(rest_first) = rest.chars().next() {
                for &ci in ORDERED.iter() {
                    if mask & (1u32 << ci) == 0 || RULES[ci].is_volume {
                        continue;
                    }
                    if !first_char_may_match(ci, rest_first) {
                        continue;
                    }
                    if (RULES[ci].matcher)(rest) {
                        ri = ci;
                        break;
                    }
                }
            }
        }
    }
    Some(ri)
}

/// 单遍扫描：按 [ORDERED] 里 mask 启用的规则匹配每一行；卷命中后按同一批
/// 规则里的章规则反检剩余部分（`第五卷 207~xxx` 归章不归卷）。
///
/// 返回 `(行号, 最终规则下标)` 列表，行号升序。
pub fn scan_lines(text: &str, mask: u32) -> Vec<(u32, u32)> {
    let mut out: Vec<(u32, u32)> = Vec::new();
    for (li, raw) in text.split('\n').enumerate() {
        if !utf16_len_le(raw, 160) {
            continue;
        }
        let line = dart_trim(raw);
        if line.is_empty() {
            continue;
        }
        if let Some(ri) = match_line(line, mask) {
            out.push((li as u32, ri as u32));
        }
    }
    out
}

/// 双掩码一次遍历：同一份文本按两个 mask 各扫一遍（行切分 / trim / 长度
/// 过滤只做一次）。用于 TXT 导入同时要强规则扫描与全规则（核对章数）的
/// 场景，避免 Dart 侧两次 join + UTF-8 编码整本书。
pub fn scan_lines_pair(text: &str, mask_a: u32, mask_b: u32) -> (Vec<(u32, u32)>, Vec<(u32, u32)>) {
    let mut a: Vec<(u32, u32)> = Vec::new();
    let mut b: Vec<(u32, u32)> = Vec::new();
    let same = mask_a == mask_b;
    for (li, raw) in text.split('\n').enumerate() {
        if !utf16_len_le(raw, 160) {
            continue;
        }
        let line = dart_trim(raw);
        if line.is_empty() {
            continue;
        }
        let ra = match_line(line, mask_a);
        if let Some(ri) = ra {
            a.push((li as u32, ri as u32));
        }
        if same {
            if let Some(ri) = ra {
                b.push((li as u32, ri as u32));
            }
        } else if let Some(ri) = match_line(line, mask_b) {
            b.push((li as u32, ri as u32));
        }
    }
    (a, b)
}

/// `looksLikeTocTitle`：已 trim 的单行、长度按 UTF-16 ≤ max_len，且命中任意
/// enabledByDefault 且 singleLineSafe 的规则。
pub fn looks_like_title(trimmed: &str, max_len: usize) -> bool {
    if trimmed.is_empty() || !utf16_len_le(trimmed, max_len) {
        return false;
    }
    let Some(first) = trimmed.chars().next() else {
        return false;
    };
    for (ri, r) in RULES.iter().enumerate() {
        if !r.enabled_default || !r.single_line_safe {
            continue;
        }
        if !first_char_may_match(ri, first) {
            continue;
        }
        if (r.matcher)(trimmed) {
            return true;
        }
    }
    false
}

// ---------------------------------------------------------------------------
// C ABI
// ---------------------------------------------------------------------------

fn alloc_out(len: usize) -> *mut u8 {
    let sz = if len == 0 { 1 } else { len };
    match std::alloc::Layout::from_size_align(sz, 1) {
        Ok(layout) => unsafe { std::alloc::alloc(layout) },
        Err(_) => std::ptr::null_mut(),
    }
}

/// 扫描整本 TXT（`text` 为 `lines.join('\n')`），返回小端二进制：
/// `u32 count` + count 个 `(u32 line, u32 rule_idx)`。
/// `mask` 的 bit i 对应 `TxtTocRules.builtin[i]` 是否启用。
///
/// 返回 null = 参数非法 / 非法 UTF-8（Dart 走原实现）。
///
/// # Safety
/// `(ptr,len)` 描述有效 UTF-8（`len==0` 时 `ptr` 可为空）；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_toc_scan(
    ptr: *const u8,
    len: usize,
    mask: u32,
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
    let hits = scan_lines(text, mask);
    let total = 4 + hits.len() * 8;
    let out = alloc_out(total);
    if out.is_null() {
        return std::ptr::null_mut();
    }
    let mut buf = Vec::with_capacity(total);
    buf.extend_from_slice(&(hits.len() as u32).to_le_bytes());
    for (line, rule) in hits {
        buf.extend_from_slice(&line.to_le_bytes());
        buf.extend_from_slice(&rule.to_le_bytes());
    }
    std::ptr::copy_nonoverlapping(buf.as_ptr(), out, total);
    *out_len = total;
    out
}

/// 双掩码扫描整本 TXT，返回小端二进制：
/// `u32 countA` + A 的 `(u32 line, u32 rule_idx)` + `u32 countB` + B 的 pair。
/// 一次遍历、一次 UTF-8 解码，供 TXT 导入同时算强规则目录与全规则章数核对。
///
/// 返回 null = 参数非法 / 非法 UTF-8（Dart 走原实现）。
///
/// # Safety
/// `(ptr,len)` 描述有效 UTF-8（`len==0` 时 `ptr` 可为空）；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_toc_scan2(
    ptr: *const u8,
    len: usize,
    mask_a: u32,
    mask_b: u32,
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
    let (a, b) = scan_lines_pair(text, mask_a, mask_b);
    let total = 4 + a.len() * 8 + 4 + b.len() * 8;
    let out = alloc_out(total);
    if out.is_null() {
        return std::ptr::null_mut();
    }
    let mut buf = Vec::with_capacity(total);
    buf.extend_from_slice(&(a.len() as u32).to_le_bytes());
    for (line, rule) in a {
        buf.extend_from_slice(&line.to_le_bytes());
        buf.extend_from_slice(&rule.to_le_bytes());
    }
    buf.extend_from_slice(&(b.len() as u32).to_le_bytes());
    for (line, rule) in b {
        buf.extend_from_slice(&line.to_le_bytes());
        buf.extend_from_slice(&rule.to_le_bytes());
    }
    std::ptr::copy_nonoverlapping(buf.as_ptr(), out, total);
    *out_len = total;
    out
}

/// 单行 `looksLikeTocTitle` 判定：1 = 是，0 = 否，-1 = 非法参数/非法 UTF-8。
///
/// # Safety
/// `(ptr,len)` 描述有效 UTF-8（`len==0` 时 `ptr` 可为空）。
#[no_mangle]
pub unsafe extern "C" fn han_toc_is_title(ptr: *const u8, len: usize, max_len: u32) -> i32 {
    let bytes: &[u8] = if len == 0 {
        &[]
    } else if ptr.is_null() {
        return -1;
    } else {
        std::slice::from_raw_parts(ptr, len)
    };
    let Ok(s) = std::str::from_utf8(bytes) else {
        return -1;
    };
    if looks_like_title(s, max_len as usize) {
        1
    } else {
        0
    }
}