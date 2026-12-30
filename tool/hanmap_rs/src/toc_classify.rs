//! 章节目录标题分类（`toc_reader.dart` 的 `chapterOrdinal` / `isVolumeTitle`）。
//!
//! 为什么值得：目录页动辄 700~2700 条标题，`planVolumeExpansion` 过去对每条
//! 标题调用 3 次 `isVolumeTitle`（都是十几条正则），`normalizeTocOrder` /
//! `buildChapterMap` 还要逐条算 `chapterOrdinal`。Dart 侧实测 2700 条
//! `isVolumeTitle` 约 8.6ms/次、771 条 `chapterOrdinal` 约 6.7ms/次，且都在
//! 抓书主链路上同步跑。Rust 侧一次 FFI 批量算完，语义逐条对齐 Dart：
//!
//!   · 空白口径：trim 用 Dart `String.trim`（Unicode White_Space + FEFF，含
//!     U+0085）；正则里的 `\s` / `\S` 用 ECMAScript 空白集（不含 U+0085、含
//!     FEFF，见 `toc.rs` 同款口径）；
//!   · 两条 lookaround（`_subtitleArabicRe` 的 `(?<![0-9０-９])` 与
//!     `_volumeTitle` 的负向前瞻）改成手工扫描/捕获后判断；
//!   · `{0,30}` 等长度按 UTF-16 码元计，与 Dart 非 unicode 正则一致；
//!   · 中文数字解析（`chineseToInt`）逐行照搬 Dart 的 `total/section/num`
//!     累加规则。
//!
//! 原生失败 / 非 Android / 非法输入时 Dart 侧回落到原实现。

use regex::Regex;
use std::sync::OnceLock;

#[inline]
fn is_dart_trim_space(c: char) -> bool {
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

/// ECMAScript `\s`（Dart 非 unicode 正则）：不含 U+0085，含 U+FEFF。
#[inline]
fn is_js_ws(c: char) -> bool {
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

/// Rust `regex` 的字符类写法：与 [is_js_ws] 同一集合。
pub(crate) const JS_WS: &str = r"[\t-\r \u{00A0}\u{1680}\u{2000}-\u{200A}\u{2028}\u{2029}\u{202F}\u{205F}\u{3000}\u{FEFF}]";
const JS_NON_WS: &str = r"[^\t-\r \u{00A0}\u{1680}\u{2000}-\u{200A}\u{2028}\u{2029}\u{202F}\u{205F}\u{3000}\u{FEFF}]";

fn mixed_volume_chapter_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(&format!(
            r"^{JS_WS}*第{JS_WS}*([0-9０-９零一二三四五六七八九十百千两]{{1,6}}){JS_WS}*[卷部](?s:.*?)第{JS_WS}*([0-9０-９零一二三四五六七八九十百千万两]{{1,10}}){JS_WS}*[章回节话篇集]"
        ))
        .expect("mixedVolumeChapter 正则")
    })
}

fn volume_with_subtitle_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(&format!(
            r"^{JS_WS}*第{JS_WS}*([0-9０-９零一二三四五六七八九十百千两]{{1,6}}){JS_WS}*[卷部]{JS_WS}*((?s:.*))$"
        ))
        .expect("volumeWithSubtitle 正则")
    })
}

fn vol_arabic_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(&format!(
            r"第{JS_WS}*([0-9０-９]{{1,5}}){JS_WS}*[章回节卷话篇集]"
        ))
        .expect("volArabic 正则")
    })
}

fn vol_in_volume_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(&format!(
            r"第{JS_WS}*{JS_NON_WS}{{1,6}}{JS_WS}*[卷部]{JS_WS}*([0-9０-９]{{1,5}}){JS_WS}*[~～\-—–.、:：]"
        ))
        .expect("volInVolume 正则")
    })
}

fn vol_chinese_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(&format!(
            r"第{JS_WS}*([零一二三四五六七八九十百千万两]{{1,10}}){JS_WS}*[章回节卷话篇集]"
        ))
        .expect("volChinese 正则")
    })
}

fn vol_bare_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(&format!(
            r"^{JS_WS}*([0-9]{{1,5}}){JS_WS}*[~～\-—–.、:：]"
        ))
        .expect("volBare 正则")
    })
}

fn subtitle_marked_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(&format!(
            r"第?{JS_WS}*([0-9０-９零一二三四五六七八九十百千万两]{{1,12}}){JS_WS}*[章回节话篇集]"
        ))
        .expect("subtitleMarked 正则")
    })
}

fn subtitle_cn_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| Regex::new(r"[零一二三四五六七八九十百千万]{3,}").expect("subtitleCn 正则"))
}

fn word_count_paren_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(&format!(
            r"[（(]{JS_WS}*[0-9]{{1,6}}{JS_WS}*字?{JS_WS}*[)）]"
        ))
        .expect("wordCountParen 正则")
    })
}

#[inline]
fn is_full_or_half_digit(c: char) -> bool {
    c.is_ascii_digit() || ('０'..='９').contains(&c)
}

fn to_half_width(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for c in s.chars() {
        if ('０'..='９').contains(&c) {
            out.push(char::from_u32(c as u32 - 0xFF10 + 0x30).unwrap());
        } else {
            out.push(c);
        }
    }
    out
}

fn parse_half_width_i64(s: &str) -> Option<i64> {
    let h = to_half_width(s);
    if h.is_empty() || !h.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    h.parse::<i64>().ok()
}

/// `chineseToInt` 的逐行移植：只处理章节号会出现的范围。
pub fn chinese_to_int(s: &str) -> Option<i64> {
    if s.is_empty() {
        return None;
    }
    let digit = |c: char| -> Option<i64> {
        Some(match c {
            '零' => 0,
            '一' => 1,
            '二' => 2,
            '两' => 2,
            '三' => 3,
            '四' => 4,
            '五' => 5,
            '六' => 6,
            '七' => 7,
            '八' => 8,
            '九' => 9,
            _ => return None,
        })
    };
    let unit = |c: char| -> Option<i64> {
        Some(match c {
            '十' => 10,
            '百' => 100,
            '千' => 1000,
            '万' => 10000,
            _ => return None,
        })
    };
    let mut total: i64 = 0;
    let mut section: i64 = 0;
    let mut num: i64 = 0;
    for ch in s.chars() {
        if let Some(d) = digit(ch) {
            num = d;
            continue;
        }
        let u = unit(ch)?;
        if u == 10000 {
            section = (section + if num == 0 && section == 0 { 1 } else { num }) * u;
            total += section;
            section = 0;
            num = 0;
        } else {
            section += (if num == 0 { 1 } else { num }) * u;
            num = 0;
        }
    }
    Some(total + section + num)
}

/// `_subtitleArabicRe`：`(?<![0-9０-９])([0-9０-９]{3,5})(?![0-9０-９])`。
///
/// Rust `regex` 不支持 lookaround，改为按连续数字段扫描：只有长度 3~5 的
/// 完整数字段才算命中（6 位以上的段前后都被数字包着，原正则也不会命中）。
fn subtitle_arabic_number(sub: &str) -> Option<i64> {
    let chars: Vec<char> = sub.chars().collect();
    let mut i = 0usize;
    while i < chars.len() {
        if !is_full_or_half_digit(chars[i]) {
            i += 1;
            continue;
        }
        let start = i;
        while i < chars.len() && is_full_or_half_digit(chars[i]) {
            i += 1;
        }
        let run = &chars[start..i];
        if (3..=5).contains(&run.len()) {
            let s: String = run.iter().collect();
            if let Some(n) = parse_half_width_i64(&s) {
                return Some(n);
            }
        }
    }
    None
}

fn subtitle_chapter_number(sub: &str) -> Option<i64> {
    if let Some(c) = subtitle_marked_re().captures(sub) {
        let n = c.get(1)?;
        if let Some(v) = chinese_to_int(n.as_str()) {
            return Some(v);
        }
        if let Some(v) = parse_half_width_i64(n.as_str()) {
            return Some(v);
        }
    }
    if let Some(n) = subtitle_arabic_number(sub) {
        return Some(n);
    }
    if let Some(c) = subtitle_cn_re().find(sub) {
        if let Some(v) = chinese_to_int(c.as_str()) {
            if v >= 100 {
                return Some(v);
            }
        }
    }
    None
}

/// 从章节名里取序号（阿拉伯 / 全角 / 中文数字都认）。取不到返回 null。
pub fn chapter_ordinal(title: &str) -> Option<i64> {
    if let Some(mixed) = mixed_volume_chapter_re().captures(title) {
        let ch = mixed.get(2).map(|m| dart_trim(m.as_str())).unwrap_or("");
        // Dart 原实现：混排正则一旦命中就 `return chineseToInt(ch) ?? int.tryParse(...)`，
        // 解析不出来直接返回 null，不再落到后面的「第N章」正则。
        return chinese_to_int(ch).or_else(|| parse_half_width_i64(ch));
    }
    let t = dart_trim(title);
    if let Some(vs) = volume_with_subtitle_re().captures(t) {
        let sub = vs.get(2).map(|m| dart_trim(m.as_str())).unwrap_or("");
        if let Some(n) = subtitle_chapter_number(sub) {
            return Some(n);
        }
    }
    if let Some(c) = vol_arabic_re().captures(title) {
        return parse_half_width_i64(c.get(1)?.as_str());
    }
    if let Some(c) = vol_in_volume_re().captures(title) {
        return parse_half_width_i64(c.get(1)?.as_str());
    }
    if let Some(c) = vol_chinese_re().captures(title) {
        return chinese_to_int(c.get(1)?.as_str());
    }
    if let Some(c) = vol_bare_re().captures(title) {
        return parse_half_width_i64(c.get(1)?.as_str());
    }
    None
}

/// `_volumeTitle` 段尾检查：从 `start_idx`（`chars` 下标）开始匹配可选后缀。
fn volume_title_tail_ok(t: &str, chars: &[(usize, char)], start_idx: usize) -> bool {
    if start_idx >= chars.len() {
        return true;
    }
    // `\s*` 先吞掉空白；若下一字符是分隔符，先试「有分隔符」，
    // 失败再按正则回溯试「无分隔符」。
    let after_ws_idx = {
        let mut i = start_idx;
        while i < chars.len() && is_js_ws(chars[i].1) {
            i += 1;
        }
        i
    };
    let sep_char = if after_ws_idx < chars.len() {
        Some(chars[after_ws_idx].1)
    } else {
        None
    };
    let sep_ok = matches!(sep_char, Some(':' | '：' | '-' | '_' | '—' | '·'));
    let mut attempts: Vec<usize> = Vec::with_capacity(2);
    if sep_ok {
        // 有分隔符：跳过分隔符再吞空白。
        let mut i = after_ws_idx + 1;
        while i < chars.len() && is_js_ws(chars[i].1) {
            i += 1;
        }
        attempts.push(i);
        attempts.push(after_ws_idx); // 回溯：不消费分隔符
    } else {
        attempts.push(after_ws_idx);
    }
    for i in attempts {
        if i >= chars.len() {
            continue;
        }
        let p = chars[i].0;
        if negative_digit_sep(&t[p..]) {
            continue;
        }
        // \S：首字符必须不是 ECMAScript 空白。
        if is_js_ws(chars[i].1) {
            continue;
        }
        // `.` 不匹配行终止符；长度按 UTF-16 码元 1..=31。
        let mut units = 0usize;
        let mut bad = false;
        for c in t[p..].chars() {
            if matches!(c, '\n' | '\r' | '\u{2028}' | '\u{2029}') {
                bad = true;
                break;
            }
            units += c.len_utf16();
        }
        if !bad && (1..=31).contains(&units) {
            return true;
        }
    }
    false
}

/// `_volumeTitle` 的正则手工版（原正则含负向前瞻，Rust regex 不支持）。
///
/// 调用方传入已 `dart_trim` 的标题。末尾可选组：
/// `\s*[:：\-_—·]?\s*(?![0-9０-９]{1,5}\s*[~～\-—–.、:：])\S.{0,30}`
/// 其中 `.` 与 `\S` 在 Dart 非 unicode 正则里都按 UTF-16 码元算，这里同样按
/// UTF-16 长度判上限；`.` 不匹配行终止符（\n / \r / U+2028 / U+2029）。
///
/// 注意 `卷123` / `Volume123` 这种纯数字卷号的 `+` 会**回溯**：例如
/// `卷 123  123-标题` 里 `卷 12` + 尾段 `3  123-标题` 才是 Dart 原正则的命中
/// 方式。因此这里要把数字前缀的所有截断点都试一遍（至少留 1 位）。
fn volume_title_regex(t: &str) -> bool {
    let chars: Vec<(usize, char)> = t.char_indices().collect();
    let mut idx = 0usize;
    let ends: Vec<usize>;
    if idx < chars.len() && chars[idx].1 == '第' {
        idx += 1;
        while idx < chars.len() && is_js_ws(chars[idx].1) {
            idx += 1;
        }
        let start = idx;
        while idx < chars.len()
            && matches!(
                chars[idx].1,
                '0'..='9'
                    | '０'..='９'
                    | '零'
                    | '一'
                    | '二'
                    | '三'
                    | '四'
                    | '五'
                    | '六'
                    | '七'
                    | '八'
                    | '九'
                    | '十'
                    | '百'
                    | '千'
                    | '两'
            )
        {
            idx += 1;
        }
        if idx == start {
            return false;
        }
        while idx < chars.len() && is_js_ws(chars[idx].1) {
            idx += 1;
        }
        if idx >= chars.len() || !matches!(chars[idx].1, '卷' | '部') {
            return false;
        }
        idx += 1;
        ends = vec![idx];
    } else if idx < chars.len() && chars[idx].1 == '卷' {
        idx += 1;
        while idx < chars.len() && is_js_ws(chars[idx].1) {
            idx += 1;
        }
        let start = idx;
        while idx < chars.len()
            && matches!(
                chars[idx].1,
                '0'..='9'
                    | '０'..='９'
                    | '零'
                    | '一'
                    | '二'
                    | '三'
                    | '四'
                    | '五'
                    | '六'
                    | '七'
                    | '八'
                    | '九'
                    | '十'
            )
        {
            idx += 1;
        }
        if idx == start {
            return false;
        }
        ends = (start + 1..=idx).rev().collect();
    } else if t.len() >= 6 && t.as_bytes()[..6].eq_ignore_ascii_case(b"volume") {
        // 按字节比 ASCII；volume 必为 ASCII。
        idx = 6;
        while idx < chars.len() && is_js_ws(chars[idx].1) {
            idx += 1;
        }
        let start = idx;
        while idx < chars.len() && chars[idx].1.is_ascii_digit() {
            idx += 1;
        }
        if idx == start {
            return false;
        }
        ends = (start + 1..=idx).rev().collect();
    } else {
        return false;
    }

    ends.into_iter()
        .any(|end_idx| volume_title_tail_ok(t, &chars, end_idx))
}

/// `(?![0-9０-９]{1,5}\s*[~～\-—–.、:：])`：若当前位置是「1~5 位数字 + 空白 +
/// 分隔符」则命中（即后缀要判为章而不是卷）。
fn negative_digit_sep(s: &str) -> bool {
    let mut chars = s.chars().peekable();
    let mut n = 0usize;
    while let Some(&c) = chars.peek() {
        if is_full_or_half_digit(c) {
            n += 1;
            chars.next();
        } else {
            break;
        }
    }
    if n == 0 || n > 5 {
        return false;
    }
    while let Some(&c) = chars.peek() {
        if is_js_ws(c) {
            chars.next();
        } else {
            break;
        }
    }
    matches!(
        chars.next(),
        Some('~' | '～' | '-' | '—' | '–' | '.' | '、' | ':' | '：')
    )
}

fn looks_like_chapter_subtitle(t: &str) -> bool {
    if t.chars().any(|c| matches!(c, '~' | '～' | '〜' | '﹏')) {
        return true;
    }
    const HINTS: [&str; 30] = [
        "序章", "序言", "楔子", "引子", "终幕", "尾声", "尾聲", "后记", "後記", "番外",
        "外传", "外傳", "请假条", "請假條", "道歉", "声明", "聲明", "上架", "感言", "休更",
        "停更", "断更", "斷更", "完本", "完结", "完結", "新书", "新書", "推荐票", "月票",
    ];
    if HINTS.iter().any(|h| t.contains(h)) {
        return true;
    }
    if word_count_paren_re().is_match(t) {
        return true;
    }
    false
}

/// 这一条目录标题是不是「卷」而不是「章」。
pub fn is_volume_title(title: &str) -> bool {
    let t = dart_trim(title);
    if !volume_title_regex(t) {
        return false;
    }
    if let Some(mc) = mixed_volume_chapter_re().captures(t) {
        let raw_vol = mc.get(1).map(|m| dart_trim(m.as_str())).unwrap_or("");
        let raw_ch = mc.get(2).map(|m| dart_trim(m.as_str())).unwrap_or("");
        let vol = chinese_to_int(raw_vol).or_else(|| parse_half_width_i64(raw_vol));
        let ch = chinese_to_int(raw_ch).or_else(|| parse_half_width_i64(raw_ch));
        match (vol, ch) {
            (None, _) | (_, None) => return false,
            (Some(v), Some(c)) if c > v => return false,
            _ => {}
        }
    }
    if let Some(vs) = volume_with_subtitle_re().captures(t) {
        let raw_vol = vs.get(1).map(|m| dart_trim(m.as_str())).unwrap_or("");
        let sub = vs.get(2).map(|m| dart_trim(m.as_str())).unwrap_or("");
        let vol = chinese_to_int(raw_vol).or_else(|| parse_half_width_i64(raw_vol));
        if let Some(ch) = subtitle_chapter_number(sub) {
            if vol.is_none() || ch > vol.unwrap() {
                return false;
            }
        }
    }
    if looks_like_chapter_subtitle(t) {
        return false;
    }
    true
}

/// 批量分类输入协议（小端）：`u32 count`，随后 count 项 `u32 byte_len` + UTF-8。
pub fn classify_input(data: &[u8]) -> Option<Vec<(i64, u32)>> {
    if data.len() < 4 {
        return None;
    }
    let count = u32::from_le_bytes(data[0..4].try_into().ok()?) as usize;
    if count > 200_000 {
        return None;
    }
    let mut off = 4usize;
    let mut out = Vec::with_capacity(count);
    for _ in 0..count {
        if off + 4 > data.len() {
            return None;
        }
        let n = u32::from_le_bytes(data[off..off + 4].try_into().ok()?) as usize;
        off += 4;
        if n > data.len() - off {
            return None;
        }
        let title = std::str::from_utf8(&data[off..off + n]).ok()?;
        off += n;
        let ordinal = chapter_ordinal(title).unwrap_or(i64::MIN);
        let flag = if is_volume_title(title) { 1u32 } else { 0u32 };
        out.push((ordinal, flag));
    }
    if off != data.len() {
        return None;
    }
    Some(out)
}

pub fn classify_output(items: &[(i64, u32)]) -> Vec<u8> {
    let mut out = Vec::with_capacity(4 + items.len() * 12);
    out.extend_from_slice(&(items.len() as u32).to_le_bytes());
    for &(ord, flag) in items {
        out.extend_from_slice(&ord.to_le_bytes());
        out.extend_from_slice(&flag.to_le_bytes());
    }
    out
}

// ---------- 批 111：目录链路标题分类（_isChapterLink / _navWord / _ordinalOf） ----------

#[inline]
fn skip_ws_str(s: &str, mut pos: usize) -> usize {
    while pos < s.len() {
        let Some(c) = s[pos..].chars().next() else {
            break;
        };
        if is_js_ws(c) {
            pos += c.len_utf8();
        } else {
            break;
        }
    }
    pos
}

#[inline]
fn is_chapter_num_char(c: char) -> bool {
    c.is_ascii_digit()
        || ('０'..='９').contains(&c)
        || matches!(
            c,
            '零' | '一' | '二' | '三' | '四' | '五' | '六' | '七' | '八' | '九' | '十' | '百' | '千'
                | '万' | '两'
        )
}

#[inline]
fn is_chapter_mark(c: char) -> bool {
    matches!(c, '章' | '回' | '节' | '卷' | '话' | '篇' | '集')
}

#[inline]
fn is_ord_sep(c: char) -> bool {
    matches!(c, '~' | '～' | '-' | '—' | '–' | '.' | '、' | ':' | '：')
}

fn starts_with_chapter_prefix(s: &str) -> bool {
    const P: [&str; 11] = [
        "序章", "序言", "楔子", "前言", "引子", "尾声", "终章", "后记", "番外", "外传",
        "间章",
    ];
    P.iter().any(|p| s.starts_with(p))
}

fn has_chapter_ordinal_pattern(title: &str) -> bool {
    for (i, c) in title.char_indices() {
        if c != '第' {
            continue;
        }
        let mut p = skip_ws_str(title, i + c.len_utf8());
        let mut has_num = false;
        while p < title.len() {
            let Some(ch) = title[p..].chars().next() else {
                break;
            };
            if is_chapter_num_char(ch) {
                has_num = true;
                p += ch.len_utf8();
            } else {
                break;
            }
        }
        if !has_num {
            continue;
        }
        let q = skip_ws_str(title, p);
        if let Some(ch) = title[q..].chars().next() {
            if is_chapter_mark(ch) {
                return true;
            }
        }
    }
    false
}

/// `toc_reader.dart` 的 `_isChapterLink`：强章节名或纯数字章名。
pub fn is_chapter_link(title: &str) -> bool {
    let lead = skip_ws_str(title, 0);
    let s = &title[lead..];

    // 强特征 ②：序章 / 番外 ……
    if starts_with_chapter_prefix(s) {
        return true;
    }
    // 强特征 ③：`3~术魂契合度`
    let mut p = lead;
    let mut digits = 0usize;
    while digits < 6 && p < title.len() {
        let Some(ch) = title[p..].chars().next() else {
            break;
        };
        if ch.is_ascii_digit() {
            digits += 1;
            p += 1;
        } else {
            break;
        }
    }
    if (1..=5).contains(&digits) {
        let q = skip_ws_str(title, p);
        if let Some(ch) = title[q..].chars().next() {
            if is_ord_sep(ch) {
                let r = skip_ws_str(title, q + ch.len_utf8());
                if let Some(next) = title[r..].chars().next() {
                    if !is_js_ws(next) {
                        return true;
                    }
                }
            }
        }
    }
    // `_numericOnlyRe`：`^\s*[0-9０-９]{1,5}\s*$`
    let mut p = lead;
    let mut nd = 0usize;
    while p < title.len() {
        let Some(ch) = title[p..].chars().next() else {
            break;
        };
        if ch.is_ascii_digit() || ('０'..='９').contains(&ch) {
            nd += 1;
            if nd > 5 {
                break;
            }
            p += ch.len_utf8();
        } else {
            break;
        }
    }
    if (1..=5).contains(&nd) && skip_ws_str(title, p) == title.len() {
        return true;
    }
    // 强特征 ①：`第X章/回/节/卷/话/篇/集`（可出现在标题任意位置）
    has_chapter_ordinal_pattern(title)
}

/// `toc_reader.dart` 的 `_navWord`：目录容器里要排掉的翻页 / 导航链接。
pub fn is_nav_word(title: &str) -> bool {
    let lead = skip_ws_str(title, 0);
    matches!(
        &title[lead..],
        "上一页"
            | "下一页"
            | "上一頁"
            | "下一頁"
            | "首页"
            | "尾页"
            | "末页"
            | "上一章"
            | "下一章"
            | "返回目录"
            | "目录"
            | "章节目录"
            | "查看全部"
    )
}

/// `toc_reader.dart` 的 `_ordinalOf`：只认 ASCII 数字，`第N章` 优先于 `N~`。
pub fn desc_ordinal(title: &str) -> Option<i64> {
    if !title.bytes().any(|b| b.is_ascii_digit()) {
        return None;
    }
    // `_ordChapterRe = 第\s*([0-9]{1,5})\s*[章回节话]`
    for (i, c) in title.char_indices() {
        if c != '第' {
            continue;
        }
        let start = skip_ws_str(title, i + c.len_utf8());
        let mut p = start;
        while p < title.len() && title.as_bytes()[p].is_ascii_digit() && p - start < 6 {
            p += 1;
        }
        let n = p - start;
        if !(1..=5).contains(&n) {
            continue;
        }
        let q = skip_ws_str(title, p);
        if let Some(ch) = title[q..].chars().next() {
            if matches!(ch, '章' | '回' | '节' | '话') {
                if let Ok(v) = title[start..p].parse::<i64>() {
                    return Some(v);
                }
            }
        }
    }
    // `_ordBareRe = ([0-9]{1,5})\s*[~～\-—–.、:：]`
    for i in 0..title.len() {
        if !title.as_bytes()[i].is_ascii_digit() {
            continue;
        }
        let mut p = i;
        while p < title.len() && title.as_bytes()[p].is_ascii_digit() && p - i < 5 {
            p += 1;
        }
        let q = skip_ws_str(title, p);
        if let Some(ch) = title[q..].chars().next() {
            if is_ord_sep(ch) {
                if let Ok(v) = title[i..p].parse::<i64>() {
                    return Some(v);
                }
            }
        }
    }
    None
}

/// 扩展批量输出协议（小端）：`u32 count`，随后每项
/// `i64 descOrdinal`（无则 i64::MIN）+ `u32 flags`（bit0 章节链接，bit1 导航词）。
pub fn classify_ext_output(titles: &[&str]) -> Vec<u8> {
    let mut out = Vec::with_capacity(4 + titles.len() * 12);
    out.extend_from_slice(&(titles.len() as u32).to_le_bytes());
    for title in titles {
        let ord = desc_ordinal(title).unwrap_or(i64::MIN);
        let mut flags = 0u32;
        if is_chapter_link(title) {
            flags |= 1;
        }
        if is_nav_word(title) {
            flags |= 2;
        }
        out.extend_from_slice(&ord.to_le_bytes());
        out.extend_from_slice(&flags.to_le_bytes());
    }
    out
}

pub fn classify_ext_input(data: &[u8]) -> Option<Vec<u8>> {
    if data.len() < 4 {
        return None;
    }
    let count = u32::from_le_bytes(data[0..4].try_into().ok()?) as usize;
    if count > 200_000 {
        return None;
    }
    let mut off = 4usize;
    let mut titles: Vec<&str> = Vec::with_capacity(count);
    for _ in 0..count {
        if off + 4 > data.len() {
            return None;
        }
        let n = u32::from_le_bytes(data[off..off + 4].try_into().ok()?) as usize;
        off += 4;
        if n > data.len() - off {
            return None;
        }
        let title = std::str::from_utf8(&data[off..off + n]).ok()?;
        off += n;
        titles.push(title);
    }
    if off != data.len() {
        return None;
    }
    Some(classify_ext_output(&titles))
}

/// 批量分类目录标题。失败返回 null（`out_len=0`），Dart 侧回落原实现。
///
/// # Safety
/// `ptr/len` 描述一段有效输入；`out_len` 指向可写的 `usize`。
#[no_mangle]
pub unsafe extern "C" fn han_toc_classify(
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
    let data = std::slice::from_raw_parts(ptr, len);
    let Some(items) = classify_input(data) else {
        return std::ptr::null_mut();
    };
    let bytes = classify_output(&items);
    let op = crate::han_alloc(bytes.len());
    if op.is_null() {
        return std::ptr::null_mut();
    }
    std::ptr::copy_nonoverlapping(bytes.as_ptr(), op, bytes.len());
    *out_len = bytes.len();
    op
}

/// 批量分类目录标题（扩展版：descOrdinal + chapterLike / navWord）。
/// 失败返回 null（`out_len=0`），Dart 侧回落原实现。
///
/// # Safety
/// `ptr/len` 描述一段有效输入；`out_len` 指向可写的 `usize`。
#[no_mangle]
pub unsafe extern "C" fn han_toc_classify_ext(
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
    let data = std::slice::from_raw_parts(ptr, len);
    let Some(bytes) = classify_ext_input(data) else {
        return std::ptr::null_mut();
    };
    let op = crate::han_alloc(bytes.len());
    if op.is_null() {
        return std::ptr::null_mut();
    }
    std::ptr::copy_nonoverlapping(bytes.as_ptr(), op, bytes.len());
    *out_len = bytes.len();
    op
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ordinals() {
        assert_eq!(chapter_ordinal("第193章 敌友之分"), Some(193));
        assert_eq!(chapter_ordinal("第三卷 第一百九十三章 敌友之分"), Some(193));
        assert_eq!(chapter_ordinal("第五卷 207~院长的亲笔信"), Some(207));
        assert_eq!(chapter_ordinal("第四卷 风起海外 第四百八十八 宝鼎再现"), Some(488));
        assert_eq!(chapter_ordinal("番外 某天"), None);
        // 裸数字卷标只认 ASCII 半角；全角数字需带「第…章」才进入章序号分支。
        assert_eq!(chapter_ordinal("１２３、标题"), None);
        assert_eq!(chapter_ordinal("第１２３章 标题"), Some(123));
    }

    #[test]
    fn volumes() {
        assert!(is_volume_title("第一卷 龙城"));
        assert!(is_volume_title("第三卷 终章"));
        assert!(!is_volume_title("第三卷 第一百九十三章 敌友之分"));
        assert!(!is_volume_title("第五卷 207~院长的亲笔信"));
        assert!(!is_volume_title("第二卷 序章"));
        assert!(is_volume_title("第二卷 星河"));
        assert!(!is_volume_title("第12章 出发"));
    }
}
