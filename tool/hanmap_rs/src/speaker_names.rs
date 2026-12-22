//! 「候选人名识别」——`lib/tts/speaker_detect.dart` `_learnNames` 的逐条等价实现。
//!
//! 【为什么只搬这一层】
//! `detectCast` 单章 77ms，其中 **67ms 全在 `_learnNames` 的 70 个正则全文扫描**
//! （实测：正则编译只占 0.15ms，66.8ms 是扫描本身）。后面的 `_speakerOf` 十二层
//! 判定链加起来 ~8ms，而且全是「按下标切子串、比位置」的字符级逻辑 —— 搬它
//! 得让 Rust 和 Dart 的 UTF-16 下标逐一对齐，风险高、收益小。
//!
//! 所以边界划在这里：Rust 只做 `learn_names(text) -> 有序人名列表`。
//! 输入纯文本、输出纯字符串数组，**不含任何字符下标**，天然规避下标对齐问题；
//! Dart 侧拿到这份名字表后，后面的判定链一个字节都不用改，行为必然一致。
//!
//! 【`_learnNames` 的判据（照抄自 Dart）】
//! 1. 强证据：`(2~4汉字 非贪婪)(非标点 ≤4 字)(说类动词)` → +10 分。
//! 2. 称呼（陛下/将军/…）：后面紧跟说类动词 → +10 分。
//! 3. 段首 2~3 汉字 + 非汉字/特定虚词 → +1 分（辅证）。
//! 4. 过滤：`bump` 里剥主语代词/状语、去停用词、去「的」结尾、去助词结尾、
//!    去「说类动词前半截」结尾；最后只留 ≥10 分或本身是称呼的；长名吞短名。
//!
//! 【顺序敏感的细节】
//! · 第 1 条要**按 VERBS 原顺序**、每个动词单独扫全文 —— 同一处命中会重复计分
//!   （Dart 就是这样，VERBS 里「解释道」「继续说道」「开口道」各出现两次）。
//! · 最后「长名吞短名」依赖 `hits.keys` 的**插入顺序**：Dart 的 Map 是插入有序，
//!   而 std 的 HashMap 不是。这里用「Vec + 位置表」复刻。

use std::collections::{HashMap, HashSet};
use std::sync::OnceLock;

use regex::Regex;

include!("speaker_consts.rs");

/// 单字说类动词后面必须是这些字符之一，才算真的「说」。
const VERB_BOUNDARY: &str = "：:，,。！？；、“”「」\n \u{3000}";

/// `_tailIsVerbPrefix` / `_startsWithVerbStatic` 等要按「字数」比较，与 Dart
/// 的 `String.length`（UTF-16 码元）在**全 BMP 汉字**上等价；这里动词表全是
/// BMP 汉字，故用 `chars().count()` 与 Dart 长度一致。
fn stop_words() -> &'static HashSet<&'static str> {
    static S: OnceLock<HashSet<&'static str>> = OnceLock::new();
    S.get_or_init(|| STOP_WORDS.iter().copied().collect())
}

fn titles() -> &'static HashSet<&'static str> {
    static S: OnceLock<HashSet<&'static str>> = OnceLock::new();
    S.get_or_init(|| TITLES.iter().copied().collect())
}

/// 每个「≥2 字的动词」各一条预编译正则，**保持 VERBS 原顺序且含重复项**。
fn verb_res() -> &'static Vec<Regex> {
    static R: OnceLock<Vec<Regex>> = OnceLock::new();
    R.get_or_init(|| {
        let mut out = Vec::with_capacity(VERBS.len());
        for v in VERBS {
            if v.chars().count() < 2 {
                continue;
            }
            let pat = format!(
                r"([\u4e00-\u9fa5]{{2,4}}?)[^。！？；，、“”「」『」\n]{{0,4}}{}",
                regex::escape(v)
            );
            out.push(Regex::new(&pat).expect("动词正则必须能编译"));
        }
        out
    })
}

fn head_re() -> &'static Regex {
    static R: OnceLock<Regex> = OnceLock::new();
    R.get_or_init(|| {
        // Dart 原式：`([\u4e00-\u9fa5]{2,3})(?=[^\u4e00-\u9fa5]|[把被将也都就便还又却才的在正])`
        // —— 前瞻 Rust regex 不支持。改成「消费掉那个终止符」的等价写法：
        // 捕获组仍是 {2,3} 贪婪的汉字（回退行为与前顾一致，已逐例推演），
        // 终止符放进非捕获组丢弃。
        Regex::new(
            r"([\u4e00-\u9fa5]{2,3})(?:[^\u4e00-\u9fa5]|[把被将也都就便还又却才的在正])",
        )
        .expect("段首正则")
    })
}

// ---------------------------------------------------------------------------
// 插入有序的计数器（复刻 Dart Map 的 keys 顺序）
// ---------------------------------------------------------------------------

struct OrderedHits {
    keys: Vec<String>,
    values: Vec<i32>,
    index: HashMap<String, usize>,
}

impl OrderedHits {
    fn new() -> Self {
        OrderedHits {
            keys: Vec::new(),
            values: Vec::new(),
            index: HashMap::new(),
        }
    }

    fn bump(&mut self, key: &str, delta: i32) {
        if let Some(&i) = self.index.get(key) {
            self.values[i] += delta;
        } else {
            self.index.insert(key.to_string(), self.keys.len());
            self.keys.push(key.to_string());
            self.values.push(delta);
        }
    }
}

// ---------------------------------------------------------------------------
// 判据辅助
// ---------------------------------------------------------------------------

fn tail_is_verb_prefix(n: &str) -> bool {
    let chars: Vec<char> = n.chars().collect();
    let len = chars.len();
    for cut in 1..=2usize {
        if cut >= len {
            break;
        }
        let tail: String = chars[len - cut..].iter().collect();
        for v in VERBS {
            let vlen = v.chars().count();
            if vlen > cut && v.starts_with(&tail) {
                return true;
            }
        }
    }
    false
}

fn starts_with_verb_static(rest: &str) -> bool {
    let chars: Vec<char> = rest.chars().collect();
    let n = chars.len();
    for gap in 0..=4usize {
        if gap > n {
            break;
        }
        let tail: String = chars[gap..].iter().collect();
        for v in VERBS {
            if !tail.starts_with(v) {
                continue;
            }
            if v.chars().count() == 1 {
                let next = chars.get(gap + 1).copied().unwrap_or('\n');
                if !VERB_BOUNDARY.contains(next) {
                    continue;
                }
            }
            return true;
        }
        if gap < n && "。！？；，、：:“”「」『』\n \u{3000}".contains(chars[gap]) {
            break;
        }
    }
    false
}

/// `_learnNames` 里的 `bump`：剥离 → 过滤 → 计分。
fn bump(hits: &mut OrderedHits, name: &str, said: bool) {
    let mut n = name.trim().to_string();

    // 剥主语代词
    loop {
        match n.chars().next() {
            Some(c) if "他她我".contains(c) => {
                n = n[c.len_utf8()..].to_string();
            }
            _ => break,
        }
    }
    // 剥状语前缀（长的在前）
    for adv in ADVERBS {
        if n.chars().count() > adv.chars().count() && n.starts_with(adv) {
            n = n[adv.len()..].to_string();
        }
    }

    let nlen = n.chars().count();
    if nlen < 2 && !titles().contains(n.as_str()) {
        return;
    }
    if stop_words().contains(n.as_str()) {
        return;
    }
    let last = match n.chars().last() {
        Some(c) => c,
        None => return,
    };
    if last as u32 == 0x7684 {
        return;
    }
    if "了着过是在把被就都还又却才".contains(last) && nlen <= 3 {
        return;
    }
    if tail_is_verb_prefix(&n) {
        return;
    }
    hits.bump(&n, if said { 10 } else { 1 });
}

// ---------------------------------------------------------------------------
// 主函数
// ---------------------------------------------------------------------------

/// `_learnNames` 的等价实现：返回候选人名（**顺序与 Dart Map 的 keys 一致**）。
pub fn learn_names(text: &str) -> Vec<String> {
    let mut hits = OrderedHits::new();

    // 1) 强证据：名字 + 说类动词。
    for re in verb_res() {
        for cap in re.captures_iter(text) {
            if let Some(g) = cap.get(1) {
                bump(&mut hits, g.as_str(), true);
            }
        }
    }

    // 2) 称呼：后面紧跟说类动词。
    for t in TITLES {
        let mut from = 0usize;
        while from <= text.len() {
            let rel = match text[from..].find(t) {
                Some(r) => r,
                None => break,
            };
            let i = from + rel;
            from = i + t.len();
            let tail = &text[from..];
            if starts_with_verb_static(tail) {
                bump(&mut hits, t, true);
            }
        }
    }

    // 3) 段首人名（+1 辅证）。
    for line in text.split('\n') {
        let t = line.trim_start();
        if t.is_empty() {
            continue;
        }
        // 必须「从行首」起匹配（Dart `matchAsPrefix`），且取 group(1) 才是人名
        // —— 整段匹配还包含被消费掉的终止符（如「掌柜的」里的「的」）。
        if let Some(cap) = head_re().captures(t) {
            if let Some(m) = cap.get(0) {
                if m.start() == 0 {
                    bump(&mut hits, &cap[1], false);
                }
            }
        }
    }

    // 4) 只留「真说过话」的：≥10 分或本身是称呼，保持 keys 原顺序。
    let mut kept: Vec<String> = Vec::new();
    for (k, &v) in hits.keys.iter().zip(hits.values.iter()) {
        if v < 10 && !titles().contains(k.as_str()) {
            continue;
        }
        kept.push(k.clone());
    }

    // 5) 长名吞短名。
    //
    // Dart:
    //   names = hits.keys.toList()..sort((a,b)=>b.length-a.length);  // 长度降序，Dart sort 不稳定
    //   for i: for j>i: if names[i].contains(names[j]) hits.remove(names[j])
    //
    // 这里用「稳定」的长度降序（sort_by 稳定），Dart 的 List.sort 是**不稳定**的
    // 快排 —— 同长度的相对顺序可能与这里不同。但同长度且互为子串只可能相等
    // （`ab`.contains(`cd`) 为假），而相等名字在 Map 里本就只有一条，
    // 故同长度顺序不影响最终删谁。
    let mut order: Vec<usize> = (0..kept.len()).collect();
    order.sort_by(|&a, &b| kept[b].chars().count().cmp(&kept[a].chars().count()));

    let mut removed = vec![false; kept.len()];
    for oi in 0..order.len() {
        let i = order[oi];
        if removed[i] {
            continue;
        }
        for oj in (oi + 1)..order.len() {
            let j = order[oj];
            if removed[j] {
                continue;
            }
            if kept[i].contains(&kept[j]) {
                removed[j] = true;
            }
        }
    }

    let mut out = Vec::new();
    for (i, name) in kept.into_iter().enumerate() {
        if !removed[i] {
            out.push(name);
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn basic() {
        let names = learn_names("张三说道：“你好。”李四笑道：“在。”");
        assert!(names.contains(&"张三".to_string()));
        assert!(names.contains(&"李四".to_string()));
    }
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

/// 识别候选人名。返回 `\n` 分隔的 UTF-8 人名串（**顺序与 Dart Map keys 一致**）。
///
/// 返回非空指针 + `*out_len == 0` = 「这段文本没有可识别的人名」（合法结果，
/// 不是失败）；返回 null 仅表示入参不是有效 UTF-8。
///
/// # Safety
/// `(ptr,len)` 必须描述有效 UTF-8；`out_len` 必须可写。
#[no_mangle]
pub unsafe extern "C" fn han_learn_names(
    ptr: *const u8,
    len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;

    let text: &str = if len == 0 {
        ""
    } else {
        if ptr.is_null() {
            return std::ptr::null_mut();
        }
        match std::str::from_utf8(std::slice::from_raw_parts(ptr, len)) {
            Ok(t) => t,
            Err(_) => return std::ptr::null_mut(),
        }
    };

    let names = learn_names(text);
    let joined = names.join("\n");
    let src = joined.as_bytes();
    let n = src.len();
    let out = alloc_out(n);
    if out.is_null() {
        return std::ptr::null_mut();
    }
    if n > 0 {
        std::ptr::copy_nonoverlapping(src.as_ptr(), out, n);
    }
    *out_len = n;
    out
}