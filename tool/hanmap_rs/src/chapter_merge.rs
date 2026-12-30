//! 智能合章（`chapter_merge.dart` 的 `ChapterMerger`）的 Rust 原生实现。
//!
//! 为什么值得：整本抓完拼书前要对每条目录做 `stem()`（4 条正则逐条
//! replaceAll）+ `isFragmentName()`（最多 6 条正则）+ `_continuation`
//! 判定。1000 章实测 8.2ms（桌面 Dart VM），700+ 章的盗版书正好每条都走
//! 一遍。Rust 侧一次 FFI 拿到「合并分组起点」列表，Dart 只按起点拼正文。
//!
//! 语义逐条对齐 Dart 非 unicode ECMAScript 正则：
//!   · trim 用 Dart `String.trim`（`toc_classify::dart_trim`）；
//!   · `\s` 用 JS 空白集 `JS_WS`（不含 U+0085、含 FEFF）；
//!   · `\d` = ASCII `[0-9]`；`.` / `^.*` 不跨行终止符（\n \r U+2028 U+2029）；
//!   · `{2,}` 等量词与 `$` 语义与 Dart 非 unicode 正则一致（名字已 trim，
//!     尾部不会有行终止符）。
//!
//! 原生失败 / 非 Android / 非法输入 / 输出异常时返回 null，Dart 回落原实现。

use regex::Regex;
use std::sync::OnceLock;

use crate::toc_classify::{dart_trim, JS_WS};

fn stem_page_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(&format!(
            r"[（(]{JS_WS}*[0-9]+{JS_WS}*/{JS_WS}*[0-9]+{JS_WS}*[)）]"
        ))
        .expect("stemPage")
    })
}

fn stem_volume_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(&format!(r"分卷{JS_WS}*阅读{JS_WS}*[0-9]*")).expect("stemVolume")
    })
}

fn stem_dots_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(
            r"[\t-\r \u{00A0}\u{1680}\u{2000}-\u{200A}\u{2028}\u{2029}\u{202F}\u{205F}\u{3000}\u{FEFF}…\.]{2,}",
        )
        .expect("stemDots")
    })
}

fn stem_tail_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| Regex::new(r"(续|接上|后半)$").expect("stemTail"))
}

fn continuation_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| Regex::new(r"(续|接上|后半|下篇)$").expect("continuation"))
}

fn fragment_name_res() -> &'static [Regex; 6] {
    static RE: OnceLock<[Regex; 6]> = OnceLock::new();
    RE.get_or_init(|| {
        [
            Regex::new(&format!(r"^分卷{JS_WS}*阅读{JS_WS}*[0-9]*$")).expect("f1"),
            Regex::new(&format!(
                r"^[（(]{JS_WS}*[0-9]+{JS_WS}*/{JS_WS}*[0-9]+{JS_WS}*[)）]$"
            ))
            .expect("f2"),
            Regex::new(r"^(…+|\.{3,})$").expect("f3"),
            Regex::new(r"^终幕$").expect("f4"),
            Regex::new(r"^本章未完[^\n\r\u{2028}\u{2029}]*$").expect("f5"),
            Regex::new(&format!(
                r"^[^\n\r\u{{2028}}\u{{2029}}]*[（(]{JS_WS}*[0-9]+{JS_WS}*/{JS_WS}*[0-9]+{JS_WS}*[)）]{JS_WS}*$"
            ))
            .expect("f6"),
        ]
    })
}

/// `ChapterMerger.isFragmentName`。
pub fn is_fragment_name(name: &str) -> bool {
    let n = dart_trim(name);
    if n.is_empty() {
        return false;
    }
    fragment_name_res().iter().any(|re| re.is_match(n))
}

/// `ChapterMerger.stem`。
pub fn stem(name: &str) -> String {
    let mut t = dart_trim(name).to_string();
    if t.contains('(') || t.contains('（') {
        t = stem_page_re().replace_all(&t, "").into_owned();
    }
    if t.contains("分卷") {
        t = stem_volume_re().replace_all(&t, "").into_owned();
    }
    t = stem_dots_re().replace_all(&t, "").into_owned();
    if t.ends_with('续') || t.ends_with("接上") || t.ends_with("后半") {
        t = stem_tail_re().replace_all(&t, "").into_owned();
    }
    dart_trim(&t).to_string()
}

const FRAGMENT_CHARS: i32 = 120;
const NORMAL_CHARS: i32 = 400;

/// `ChapterMerger.run` 的分组起点计算。
///
/// `body_lens[i]` = 正文 UTF-16 码元长度，null 写 -1（只用于长度判据，
/// 不搬运正文本身）。返回每个合并组的起始目录下标，严格递增且首项为 0。
pub fn merge_starts(names: &[String], body_lens: &[i32]) -> Vec<u32> {
    let n = names.len();
    if n == 0 {
        return Vec::new();
    }
    if n == 1 {
        return vec![0];
    }
    let body_len = |i: usize| -> i32 {
        let l = body_lens[i];
        if l < 0 {
            0
        } else {
            l
        }
    };
    // 全书短章占比（null / 空串不算）。
    let mut short_count = 0i64;
    for &l in body_lens.iter() {
        if l > 0 && l < FRAGMENT_CHARS {
            short_count += 1;
        }
    }
    let n_i64 = n as i64;
    let len_judging = n < 5 || short_count * 10 <= n_i64 * 3;

    let mut starts: Vec<u32> = Vec::with_capacity(n);
    starts.push(0);
    let mut chars = body_len(0);
    let mut prev_stem = stem(&names[0]);
    for i in 1..n {
        let name = &names[i];
        let size = body_len(i);
        let current = stem(name);
        let short =
            len_judging && size > 0 && size < FRAGMENT_CHARS && chars >= NORMAL_CHARS;
        let tail = len_judging
            && size < NORMAL_CHARS * 2
            && continuation_re().is_match(dart_trim(name));
        let same_stem = !current.is_empty() && current == prev_stem;
        if chars > 0
            && (is_fragment_name(name) || short || tail || same_stem)
        {
            chars += 2 + size;
            continue;
        }
        starts.push(i as u32);
        chars = size;
        prev_stem = current;
    }
    starts
}

/// 输入协议（小端）：`u32 count`，随后 count 项：
/// `u32 name_byte_len + UTF-8 name + i32 body_len`（null 写 -1）。
pub fn parse_input(data: &[u8]) -> Option<(Vec<String>, Vec<i32>)> {
    if data.len() < 4 {
        return None;
    }
    let count = u32::from_le_bytes(data[0..4].try_into().ok()?) as usize;
    if count > 200_000 {
        return None;
    }
    let mut off = 4usize;
    let mut names = Vec::with_capacity(count);
    let mut lens = Vec::with_capacity(count);
    for _ in 0..count {
        if off + 4 > data.len() {
            return None;
        }
        let n = u32::from_le_bytes(data[off..off + 4].try_into().ok()?) as usize;
        off += 4;
        if n > data.len() - off {
            return None;
        }
        let name = std::str::from_utf8(&data[off..off + n]).ok()?.to_string();
        off += n;
        if off + 4 > data.len() {
            return None;
        }
        let body_len = i32::from_le_bytes(data[off..off + 4].try_into().ok()?);
        off += 4;
        if body_len < -1 {
            return None;
        }
        names.push(name);
        lens.push(body_len);
    }
    if off != data.len() {
        return None;
    }
    Some((names, lens))
}

pub fn plan_output(starts: &[u32]) -> Vec<u8> {
    let mut out = Vec::with_capacity(4 + starts.len() * 4);
    out.extend_from_slice(&(starts.len() as u32).to_le_bytes());
    for &s in starts {
        out.extend_from_slice(&s.to_le_bytes());
    }
    out
}

/// 合章分组起点计算。失败返回 null（`out_len=0`），Dart 侧回落原实现。
///
/// # Safety
/// `ptr/len` 描述一段有效输入；`out_len` 指向可写的 `usize`。
#[no_mangle]
pub unsafe extern "C" fn han_chapter_merge(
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
    let Some((names, lens)) = parse_input(data) else {
        return std::ptr::null_mut();
    };
    if names.len() != lens.len() {
        return std::ptr::null_mut();
    }
    let starts = merge_starts(&names, &lens);
    let bytes = plan_output(&starts);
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

    fn run(names: &[&str], lens: &[i32]) -> Vec<u32> {
        let names: Vec<String> = names.iter().map(|s| s.to_string()).collect();
        merge_starts(&names, lens)
    }

    #[test]
    fn stems() {
        assert_eq!(stem("第7章 抵达（2/2）"), "第7章 抵达");
        assert_eq!(stem(" 第7章 抵达 ( 1 / 2 ) "), "第7章 抵达");
        assert_eq!(stem("分卷阅读12 第7章"), "第7章");
        assert_eq!(stem("第7章 …… 续"), "第7章");
        assert_eq!(stem("第7章..."), "第7章");
        assert!(is_fragment_name("分卷阅读 12"));
        assert!(is_fragment_name("（3/3）"));
        assert!(is_fragment_name("……"));
        assert!(is_fragment_name("..."));
        assert!(is_fragment_name("终幕"));
        assert!(is_fragment_name("本章未完待续"));
        assert!(is_fragment_name("第7章 抵达 (2/2)"));
        assert!(!is_fragment_name("第7章 终幕"));
    }

    #[test]
    fn merges_fragments_and_respects_gate_pieces() {
        let names: Vec<String> = vec![
            "第1章 起点".into(),
            "第2章 抵达".into(),
            "第2章 抵达（2/2）".into(),
            "第3章 喝茶".into(),
        ];
        let lens = vec![1000, 500, 80, 600];
        assert_eq!(merge_starts(&names, &lens), vec![0, 1, 3]);
        // 8 条以上且并掉 >35% 时由 Dart 侧全局守门退回；这里只看分组。
        let many: Vec<String> = (0..10)
            .map(|i| {
                if i % 2 == 0 {
                    format!("第{}章 甲", i)
                } else {
                    "本章未完".to_string()
                }
            })
            .collect();
        let lens = vec![500; 10];
        assert_eq!(merge_starts(&many, &lens).len(), 5);
    }

    #[test]
    fn short_after_long_and_continuation() {
        let names: Vec<String> = vec!["第1章 甲".into(), "第2章 乙".into()];
        assert_eq!(merge_starts(&names, &[500, 50]), vec![0]);
        let names: Vec<String> = vec!["第1章 甲".into(), "第2章 续".into()];
        // 「续」属于续篇标记，即使原章满 500 字也并到前章（与 Dart fallback 一致）。
        assert_eq!(merge_starts(&names, &[500, 500]), vec![0]);
        let names: Vec<String> = vec!["第1章 甲".into(), "第2章 上篇".into()];
        assert_eq!(merge_starts(&names, &[500, 500]), vec![0, 1]);
    }
}
