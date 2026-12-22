//! 听书语段切分（`lib/tts/split.dart` 的 `speechRanges`）Rust 等价实现 + C ABI。
//!
//! 为什么值得搬：Dart 版为了按「字数 + 语种」切段，对整章反复做
//! `text[i]` 单字符子串、`text.substring(...).runes` 语种统计、`trim()` 判定，
//! 段落一多就是上百次临时字符串；Rust 版直接在 UTF-16 码元缓冲上跑同一套
//! 下标算法，只回传 `(start, end)` 区间，零子串分配。
//!
//! 语义对照（逐条按 Dart `split.dart` / `speech_lang.dart`）：
//!   · 下标全部是 **UTF-16 码元**（与 Dart String 下标一致）；
//!   · `String.trim()` 空白集 = Unicode White_Space + U+FEFF（含 U+0085），
//!     与 `content_split.rs` 的 `is_dart_trim_space` 同口径；
//!   · `isSpeakable` / `detectSpeechLang` 按 Unicode 运行码点（代理对合并）；
//!   · `_isEnglishPeriod` 里的 `text[i ± 1]` 在 Dart 是单码元子串，
//!     所以前后邻字符直接看相邻 UTF-16 码元；
//!   · 浮点占比判定顺序与阈值（0.5 / 0.18 / 0.28 / 0.30）逐条照抄。
//!
//! 输出二进制（小端）：`u32 count` + count × [`u32 start`, `u32 end`]。

#[derive(Clone, Copy, PartialEq, Eq)]
enum Lang {
    Zh,
    En,
    Ja,
    Ko,
}

#[derive(Clone, Copy)]
struct Piece {
    start: usize,
    end: usize,
    lang: Lang,
}

/// Dart `String.trim()` 认定的空白码元（Unicode White_Space + U+FEFF）。
#[inline]
fn is_dart_trim_space(u: u16) -> bool {
    matches!(
        u,
        0x20
            | 0x09..=0x0D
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

/// `_sentenceEnd = '。！？；…!?;\n'`
#[inline]
fn is_sentence_end(u: u16) -> bool {
    matches!(
        u,
        0x3002 | 0xFF01 | 0xFF1F | 0xFF1B | 0x2026 | 0x21 | 0x3F | 0x3B | 0x0A
    )
}

/// `_clauseEnd = '，,：:、'`
#[inline]
fn is_clause_end(u: u16) -> bool {
    matches!(u, 0xFF0C | 0x2C | 0xFF1A | 0x3A | 0x3001)
}

/// `_closingQuotes = '」』”’）】〉》'`
#[inline]
fn is_closing_quote(u: u16) -> bool {
    matches!(
        u,
        0x300D | 0x300F | 0x201D | 0x2019 | 0xFF09 | 0x3011 | 0x3009 | 0x300B
    )
}

#[inline]
fn is_latin_letter(r: u32) -> bool {
    (0x41..=0x5A).contains(&r) || (0x61..=0x7A).contains(&r)
}

fn for_each_rune(units: &[u16], mut f: impl FnMut(u32)) {
    let mut i = 0usize;
    while i < units.len() {
        let u = units[i] as u32;
        if (0xD800..=0xDBFF).contains(&u) && i + 1 < units.len() {
            let l = units[i + 1] as u32;
            if (0xDC00..=0xDFFF).contains(&l) {
                f(0x10000 + ((u - 0xD800) << 10) + (l - 0xDC00));
                i += 2;
                continue;
            }
        }
        f(u);
        i += 1;
    }
}

/// `split.dart` 的 `_isLetterRune`（用于 `isSpeakable`）。
#[inline]
fn is_letter_rune(r: u32) -> bool {
    if is_latin_letter(r) {
        return true;
    }
    (0xC0..=0x24F).contains(&r)
        || (0x370..=0x52F).contains(&r)
        || (0x590..=0x6FF).contains(&r)
        || (0x900..=0x97F).contains(&r)
        || (0xE00..=0xE7F).contains(&r)
        || (0x1E00..=0x1EFF).contains(&r)
        || (0x3040..=0x30FF).contains(&r)
        || (0x3400..=0x9FFF).contains(&r)
        || (0xAC00..=0xD7AF).contains(&r)
        || (0xF900..=0xFAFF).contains(&r)
}

fn is_speakable(units: &[u16]) -> bool {
    let mut ok = false;
    for_each_rune(units, |r| {
        if is_letter_rune(r) {
            ok = true;
        }
    });
    ok
}

#[inline]
fn is_cjk(r: u32) -> bool {
    (0x4E00..=0x9FFF).contains(&r)
        || (0x3400..=0x4DBF).contains(&r)
        || (0xF900..=0xFAFF).contains(&r)
        || (0x20000..=0x2FA1F).contains(&r)
}

#[inline]
fn is_kana(r: u32) -> bool {
    (0x3040..=0x309F).contains(&r)
        || (0x30A0..=0x30FF).contains(&r)
        || (0x31F0..=0x31FF).contains(&r)
        || (0xFF66..=0xFF9F).contains(&r)
}

#[inline]
fn is_hangul(r: u32) -> bool {
    (0xAC00..=0xD7AF).contains(&r)
        || (0x1100..=0x11FF).contains(&r)
        || (0x3130..=0x318F).contains(&r)
}

/// `speech_lang.dart` 的 `_isLatin`（排除了 0x200-0x24F 的格式控制符）。
#[inline]
fn is_latin_lang(r: u32) -> bool {
    is_latin_letter(r)
        || ((0xC0..=0x24F).contains(&r) && !(0x200..=0x24F).contains(&r))
        || (0x1E00..=0x1EFF).contains(&r)
}

#[inline]
fn is_other_letter(r: u32) -> bool {
    (0x400..=0x52F).contains(&r)
        || (0x370..=0x3FF).contains(&r)
        || (0x590..=0x5FF).contains(&r)
        || (0x600..=0x6FF).contains(&r)
        || (0x900..=0x97F).contains(&r)
        || (0xE00..=0xE7F).contains(&r)
}

/// 与 `speech_lang.dart` 的 `detectSpeechLang` 逐条一致。
fn detect_lang(units: &[u16]) -> Lang {
    let mut zh = 0i64;
    let mut en = 0i64;
    let mut ja = 0i64;
    let mut ko = 0i64;
    let mut other = 0i64;
    for_each_rune(units, |r| {
        if is_kana(r) {
            ja += 1;
        } else if is_hangul(r) {
            ko += 1;
        } else if is_cjk(r) {
            zh += 1;
        } else if is_latin_lang(r) {
            en += 1;
        } else if is_other_letter(r) {
            other += 1;
        }
    });
    let total = zh + en + ja + ko + other;
    if total == 0 {
        return Lang::Zh;
    }
    let tf = total as f64;
    if ja > 0 && (ja as f64) >= (zh as f64) * 0.5 {
        if (ja as f64) / tf >= 0.18 {
            return Lang::Ja;
        }
    }
    if ko > 0 && (ko as f64) / tf >= 0.18 {
        return Lang::Ko;
    }
    let zhf = (zh as f64) / tf;
    let enf = (en as f64) / tf;
    if zhf >= 0.28 {
        return Lang::Zh;
    }
    if enf >= 0.30 {
        return Lang::En;
    }
    if enf > zhf {
        Lang::En
    } else {
        Lang::Zh
    }
}

fn is_english_period(units: &[u16], i: usize, end: usize) -> bool {
    if i == 0 {
        return false;
    }
    if i + 1 < end {
        let next = units[i + 1] as u32;
        if is_latin_letter(next) || (0x30..=0x39).contains(&next) {
            return false;
        }
    }
    let prev = units[i - 1] as u32;
    if (0x30..=0x39).contains(&prev) {
        return false;
    }
    let mut j = i as isize - 1;
    while j >= 0 && is_latin_letter(units[j as usize] as u32) {
        j -= 1;
    }
    i as isize - 1 - j >= 3
}

#[inline]
fn is_sentence_end_at(units: &[u16], i: usize, end: usize) -> bool {
    is_sentence_end(units[i]) || (units[i] == 0x2E && is_english_period(units, i, end))
}

fn consume_quotes(units: &[u16], mut cut: usize) -> usize {
    let n = units.len();
    while cut < n
        && (is_closing_quote(units[cut]) || units[cut] == 0x20 || units[cut] == 0x0A)
    {
        cut += 1;
    }
    cut
}

fn last_sentence_break(
    units: &[u16],
    from: usize,
    end: usize,
    min_len: usize,
) -> Option<usize> {
    let total_len = units.len();
    let mut i = end as isize - 1;
    let from_i = from as isize;
    while i >= from_i {
        let ui = i as usize;
        if (ui + 1 - from) >= min_len && is_sentence_end_at(units, ui, total_len) {
            return Some(ui + 1);
        }
        i -= 1;
    }
    None
}

fn last_clause_break(units: &[u16], from: usize, end: usize, min_len: usize) -> Option<usize> {
    let mut i = end as isize - 1;
    let from_i = from as isize;
    while i >= from_i {
        let ui = i as usize;
        if (ui + 1 - from) >= min_len && is_clause_end(units[ui]) {
            return Some(ui + 1);
        }
        i -= 1;
    }
    None
}

fn push_range(units: &[u16], from: usize, to: usize, out: &mut Vec<(usize, usize)>) {
    let mut s = from;
    let mut e = to;
    while s < e && is_dart_trim_space(units[s]) {
        s += 1;
    }
    while e > s && is_dart_trim_space(units[e - 1]) {
        e -= 1;
    }
    if e > s && is_speakable(&units[s..e]) {
        out.push((s, e));
    }
}

fn length_ranges(units: &[u16], minimum: usize, maximum: usize) -> Vec<(usize, usize)> {
    let n = units.len();
    let mut out = Vec::new();
    let mut from = 0usize;
    let min_part = ((minimum as f64) * 0.6).round() as usize;
    let mut i = 0usize;
    while i < n {
        let len = i + 1 - from;
        if len >= maximum {
            let cut0 = last_sentence_break(units, from, i + 1, min_part)
                .or_else(|| last_clause_break(units, from, i + 1, min_part))
                .unwrap_or(i + 1);
            let cut = consume_quotes(units, cut0);
            let to = if cut > from { cut } else { i + 1 };
            push_range(units, from, to, &mut out);
            from = to;
            i = to - 1;
        } else if len >= minimum && is_sentence_end_at(units, i, n) {
            let cut = consume_quotes(units, i + 1);
            push_range(units, from, cut, &mut out);
            from = cut;
            i = cut - 1;
        }
        i += 1;
    }
    if from < n {
        push_range(units, from, n, &mut out);
    }
    out
}

fn trim_range(units: &[u16], from: usize, end: usize) -> Option<(usize, usize)> {
    let mut s = from;
    let mut e = end;
    while s < e && is_dart_trim_space(units[s]) {
        s += 1;
    }
    while e > s && is_dart_trim_space(units[e - 1]) {
        e -= 1;
    }
    if e > s {
        Some((s, e))
    } else {
        None
    }
}

fn sentence_slices(units: &[u16], from: usize, end: usize) -> Vec<(usize, usize)> {
    let n_all = units.len();
    let mut cuts: Vec<usize> = Vec::new();
    let mut i = from;
    while i < end {
        let ch = units[i];
        if is_sentence_end(ch) {
            let mut cut = i + 1;
            while cut < end && is_closing_quote(units[cut]) {
                cut += 1;
            }
            cuts.push(cut);
            i = cut;
            continue;
        } else if ch == 0x2E && is_english_period(units, i, n_all) {
            let mut cut = i + 1;
            while cut < end
                && (is_closing_quote(units[cut]) || units[cut] == 0x20 || units[cut] == 0x0A)
            {
                cut += 1;
            }
            cuts.push(cut);
            i = cut;
            continue;
        }
        i += 1;
    }
    if cuts.is_empty() || *cuts.last().unwrap() != end {
        cuts.push(end);
    }
    let mut out = Vec::with_capacity(cuts.len());
    let mut start = from;
    for cut in cuts {
        if cut > start {
            out.push((start, cut));
        }
        start = cut;
    }
    out
}

fn piece_of(units: &[u16], s: usize, e: usize, lang: Lang) -> Option<Piece> {
    let (ts, te) = trim_range(units, s, e)?;
    if !is_speakable(&units[ts..te]) {
        return None;
    }
    Some(Piece {
        start: ts,
        end: te,
        lang,
    })
}

fn language_ranges(units: &[u16], from: usize, end: usize, maximum: usize) -> Vec<Piece> {
    let sentences = sentence_slices(units, from, end);
    if sentences.len() < 2 {
        let lang = detect_lang(&units[from..end]);
        return match piece_of(units, from, end, lang) {
            Some(p) => vec![p],
            None => Vec::new(),
        };
    }
    let mut out = Vec::new();
    let mut run_start = sentences[0].0;
    let mut run_end = sentences[0].1;
    let mut run_lang = detect_lang(&units[run_start..run_end]);
    for &(s, e) in &sentences[1..] {
        let lang = detect_lang(&units[s..e]);
        let too_long = e - run_start > maximum;
        if lang == run_lang && !too_long {
            run_end = e;
            continue;
        }
        if let Some(p) = piece_of(units, run_start, run_end, run_lang) {
            out.push(p);
        }
        run_start = s;
        run_end = e;
        run_lang = lang;
    }
    if let Some(p) = piece_of(units, run_start, run_end, run_lang) {
        out.push(p);
    }
    out
}

/// 与 Dart `speechRanges` 完全一致的 UTF-16 区间切分。
pub fn speech_ranges_units(units: &[u16], minimum: usize, maximum: usize) -> Vec<(usize, usize)> {
    let base = length_ranges(units, minimum, maximum);
    let mut pieces: Vec<Piece> = Vec::new();
    let fragment_limit = ((minimum as f64) * 0.6).round() as usize;
    for (s, e) in base {
        for p in language_ranges(units, s, e, maximum) {
            if let Some(prev) = pieces.last().copied() {
                if p.lang == prev.lang
                    && prev.end - prev.start < fragment_limit
                    && p.end - prev.start <= maximum
                {
                    pieces.last_mut().unwrap().end = p.end;
                    continue;
                }
            }
            pieces.push(p);
        }
    }
    pieces.into_iter().map(|p| (p.start, p.end)).collect()
}

fn alloc_out(len: usize) -> *mut u8 {
    match std::alloc::Layout::from_size_align(if len == 0 { 1 } else { len }, 1) {
        Ok(layout) => unsafe { std::alloc::alloc(layout) },
        Err(_) => std::ptr::null_mut(),
    }
}

/// 听书语段切分（`speechRanges`）的 C ABI。
///
/// 输入 `(ptr,len)` 为 UTF-8 正文；`minimum` / `maximum` 同 Dart 参数
/// （必须 `minimum >= 20 && maximum >= minimum`，否则返回 null 交回 Dart）。
/// 输出小端：`u32 count` + count × [`u32 start`, `u32 end`]（UTF-16 下标）。
/// 返回 null = 参数非法 / 非法 UTF-8 / 内存不足（调用方回落原 Dart 实现）。
///
/// # Safety
/// `(ptr,len)` 描述有效 UTF-8（`len==0` 时 `ptr` 可为空）；`out_len` 可写。
#[no_mangle]
pub unsafe extern "C" fn han_speech_ranges(
    ptr: *const u8,
    len: usize,
    minimum: u32,
    maximum: u32,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    let min = minimum as usize;
    let max = maximum as usize;
    if min < 20 || max < min {
        return std::ptr::null_mut();
    }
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
    let units: Vec<u16> = text.encode_utf16().collect();
    let ranges = speech_ranges_units(&units, min, max);
    let mut buf: Vec<u8> = Vec::with_capacity(4 + ranges.len() * 8);
    buf.extend_from_slice(&(ranges.len() as u32).to_le_bytes());
    for (s, e) in ranges {
        buf.extend_from_slice(&(s as u32).to_le_bytes());
        buf.extend_from_slice(&(e as u32).to_le_bytes());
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

#[cfg(test)]
mod tests {
    use super::*;

    fn ranges(s: &str) -> Vec<(usize, usize)> {
        let units: Vec<u16> = s.encode_utf16().collect();
        speech_ranges_units(&units, 100, 180)
    }

    #[test]
    fn empty_text_has_no_ranges() {
        assert!(ranges("").is_empty());
        assert!(ranges("……——***").is_empty());
    }

    #[test]
    fn splits_english_abbrev_and_numbers() {
        let text = "Mr. Smith paid 3.14 dollars. He left.";
        let units: Vec<u16> = text.encode_utf16().collect();
        let out = speech_ranges_units(&units, 20, 25);
        assert!(!out.is_empty());
        let mut prev = 0usize;
        for &(s, e) in &out {
            assert!(s >= prev && e > s && e <= units.len());
            prev = e;
        }
    }
}