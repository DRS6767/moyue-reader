//! 汉字字形映射（繁↔简）的 Rust 实现 —— 与 `lib/core/han_map.dart` 逐条对齐。
//!
//! 算法：单遍扫描 + 词组最长匹配优先。
//!   1. 在每个码点位置，先试 `max_phrase` 到 2 字的窗口查词组表；
//!      命中即整段吐出（`键:键` 锁定条目也吐原文并跳过）；
//!   2. 全部落空才查单字表；
//!   3. 仍无命中就原样复制。
//!
//! 与 Dart 版的唯一区别只是为了跑得快：词表在进程内用 `OnceLock` 解析一次，
//! 主循环全程在 `Vec<char>`（码点）上跑，不再反复 `substring` 建临时 String。
//!
//! 导出两层：
//!   * `convert_impl` / `may_contain_impl`：纯 Rust，供单测 / wasm 验证；
//!   * `han_*`：C ABI，供 Dart 的 `dart:ffi` 调用（Android/Windows/…）。
//!
//! 词表文本直接 `include_str!` 打进来：`tables/` 下是从 Dart 数据文件导出的
//! `k:v,k:v,...` 纯文本，构建时不必读盘、运行时不必找路径。

use std::collections::{HashMap, HashSet};
use std::sync::OnceLock;

pub mod audio_concat;
pub mod biquge;
pub mod chapter_alias;
pub mod chapter_merge;
pub mod aes;
pub mod api_content;
pub mod arxiv;
pub mod chapter_verify;
pub mod content_split;
pub mod cover;
pub mod download_probe;
pub mod codec;
pub mod epub;
pub mod estimate_tokens;
pub mod export_html;
pub mod fanqie;
pub mod fanqie_markup;
pub mod landing;
pub mod go_clean;
pub mod go_extra;
pub mod go_extract;
pub mod extract_core;
pub mod js_packer;
pub mod htmlnorm;
pub mod htmltext;
pub mod jm;
pub mod manwa;
pub mod manga_scan;
pub mod markup_text;
pub mod mhg;
pub mod natural_sort;
pub mod pagelinks;
pub mod page_digest;
pub mod article;
pub mod article_quality;
pub mod article_tidy;
pub mod page_nav;
pub mod toc_page;
pub mod png;
pub mod qq_comic;
pub mod dm5;
pub mod kuaikan;
pub mod rule;
pub mod search;
pub mod shuqi;
pub mod speaker_names;
pub mod speaker_scan;
pub mod speech;
pub mod upscale;
pub mod zip;
pub mod zip_read;
pub mod textdecode;
pub mod tidy;
pub mod toc;
pub mod txt_book;
pub mod toc_classify;
pub mod wenku;

const T2S_CHARS: &str = include_str!("../tables/t2s_chars.txt");
const T2S_PHRASES: &str = include_str!("../tables/t2s_phrases.txt");
const T2S_MAX_PHRASE: usize = 10;

const S2T_CHARS: &str = include_str!("../tables/s2t_chars.txt");
const S2T_PHRASES: &str = include_str!("../tables/s2t_phrases.txt");
const S2T_MAX_PHRASE: usize = 12;

/// 一份词表 + 它的索引。
///
/// 【为什么不用 `HashMap<char, String>` / `HashMap<String, String>` 直接查】
/// 转换主循环每字一次单字查表、每个词组首字还要试若干个窗口；wasm/ARM 上
/// `std` 的 `HashMap` 是 SipHash，一次哈希几十纳秒。实测 30 字的繁体短行
/// 在 wasm 里转一次要 17µs —— 几乎全花在这堆哈希上（全文搜索 3000 章 ×
/// 120 行要 6 秒多、正常阅读每段也要转一次）。
///
/// 现在改成与 Dart `HanMap` 同思路的**直接索引**：
///   · 单字：BMP 码点直接查 `char_idx[65536]` → `char_vals[id]`；非 BMP 才走哈希。
///   · 词组：按**首字符**分桶（`phrase_bucket_idx[65536]` → `phrase_buckets[id]`），
///     桶内按词长降序排好，逐个与当前码点窗口做切片比较 —— 不再给每个候选窗口
///     建 String / 算哈希。
/// 同一首字符下的词组桶：按词长分组（长度降序），组内按码点字典序排好，
/// 查找时对每个出现的长度做一次二分。这样既保持「长词优先、命中即止」的
/// 语义，又不用逐条扫整桶（S2T 的「一」「不」这类首字桶里有上千条词组）。
struct PhraseBucket {
    /// (词长码点数, 该长度的词组；组内按 key 字典序)。`len` 降序。
    by_len: Vec<(usize, Vec<(Vec<char>, String)>)>,
}

impl PhraseBucket {
    fn new() -> Self {
        PhraseBucket { by_len: Vec::new() }
    }

    fn push(&mut self, key: Vec<char>, val: String) {
        let len = key.len();
        for (l, entries) in self.by_len.iter_mut() {
            if *l == len {
                entries.push((key, val));
                return;
            }
        }
        self.by_len.push((len, vec![(key, val)]));
    }

    fn finish(&mut self) {
        for (_, entries) in self.by_len.iter_mut() {
            entries.sort_by(|a, b| a.0.cmp(&b.0));
        }
        self.by_len.sort_by(|a, b| b.0.cmp(&a.0));
    }
}

struct HanMap {
    /// 单字表（BMP）：码点 → `char_vals` 下标 + 1（0 = 无条目）。键按首个码点取，
    /// 与 Dart `e.key.runes.first` 一致。
    char_idx: Vec<u32>,
    /// 单字表（非 BMP）：码点 → `char_vals` 下标。正常汉字表里没有，兜底用。
    char_nonbmp: HashMap<char, u32>,
    /// 单字目标串（去重后的最终值）。
    char_vals: Vec<String>,
    /// 词组桶（BMP 首字符）：首字符 → `phrase_buckets` 下标 + 1（0 = 无桶）。
    phrase_bucket_idx: Vec<u32>,
    /// 词组桶。
    phrase_buckets: Vec<PhraseBucket>,
    /// 首字符是非 BMP 的词组桶（极罕见）。
    phrase_nonbmp: HashMap<char, PhraseBucket>,
    /// 「真正会改变文本」的码点集合（非 BMP 精确判断用），用于粗筛。
    convertible: HashSet<char>,
    /// `convertible` 的 BMP 位图（64KB，一次性建好）——与 Dart `HanMap._ensureBitmap`
    /// 同一个思路：逐字 `HashSet` 查一次要做 SipHash（约 10~20ns），位图只是一次
    /// 数组索引。`may_contain` 对每章全文扫一遍、`convert` 开头也对全文扫一遍，
    /// 这条路径的常数直接决定繁简转换与全文搜索粗筛是几百毫秒还是几十毫秒。
    bmp: Vec<u8>,
    max_phrase: usize,
}

impl HanMap {
    fn build(chars_raw: &str, phrases_raw: &str, max_phrase: usize) -> Self {
        // ---- 单字表：先按 Dart `_parse` 的语义去重（后出现的覆盖先出现的） ----
        let mut chars_dedup: HashMap<char, String> = HashMap::new();
        for (k, v) in parse_pairs(chars_raw) {
            if let Some(cp) = k.chars().next() {
                chars_dedup.insert(cp, v);
            }
        }
        let mut char_idx = vec![0u32; 65536];
        let mut char_nonbmp: HashMap<char, u32> = HashMap::new();
        let mut char_vals: Vec<String> = Vec::with_capacity(chars_dedup.len());
        for (cp, v) in chars_dedup.iter() {
            let id = char_vals.len() as u32;
            char_vals.push(v.clone());
            let u = *cp as u32;
            if u <= 0xFFFF {
                char_idx[u as usize] = id + 1;
            } else {
                char_nonbmp.insert(*cp, id);
            }
        }

        // ---- 词组表 ----
        let mut phrases: HashMap<String, String> = HashMap::new();
        for (k, v) in parse_pairs(phrases_raw) {
            phrases.insert(k, v);
        }

        // 可转集合按**去重后的最终值**算（与 Dart `_ensure` 一致：先 `_parse` 去重，
        // 再遍历 `phrases.entries`）。以前遍历的是未去重的原始 pairs：若同一个词组
        // 先出现 `X:Y`（会改字）又被后面的 `X:X`（锁定）覆盖，`X` 仍会被误记进
        // `convertible`，粗筛对一个不该放行的字永久放行。
        let mut convertible: HashSet<char> = HashSet::new();
        for (k, v) in phrases.iter() {
            // 可转集合只收「真正会被改写的那一位」，不是词组首字（与 Dart 注释同义）。
            if k != v {
                let kc: Vec<char> = k.chars().collect();
                let vc: Vec<char> = v.chars().collect();
                let m = kc.len().min(vc.len());
                for i in 0..m {
                    if kc[i] != vc[i] {
                        convertible.insert(kc[i]);
                    }
                }
                for i in m..kc.len() {
                    convertible.insert(kc[i]);
                }
            }
        }

        // chars 里「值 != 原字」的码点算可转。
        for (cp, v) in chars_dedup.iter() {
            let orig = cp.to_string();
            if *v != orig {
                convertible.insert(*cp);
            }
        }

        // ---- 词组按首字符分桶（桶内再按词长分组，长词在前） ----
        let mut phrase_bucket_idx = vec![0u32; 65536];
        let mut phrase_buckets: Vec<PhraseBucket> = Vec::new();
        let mut phrase_nonbmp: HashMap<char, PhraseBucket> = HashMap::new();
        for (k, v) in phrases.into_iter() {
            let kc: Vec<char> = k.chars().collect();
            // 主循环只试长度 ≥2 的窗口；单字词组本来就不会命中，不收（等价）。
            if kc.len() < 2 {
                continue;
            }
            let first = kc[0];
            let u = first as u32;
            if u <= 0xFFFF {
                let b = phrase_bucket_idx[u as usize];
                if b == 0 {
                    let mut bucket = PhraseBucket::new();
                    bucket.push(kc, v);
                    phrase_buckets.push(bucket);
                    phrase_bucket_idx[u as usize] = phrase_buckets.len() as u32;
                } else {
                    phrase_buckets[(b - 1) as usize].push(kc, v);
                }
            } else {
                phrase_nonbmp.entry(first).or_insert_with(PhraseBucket::new).push(kc, v);
            }
        }
        for b in phrase_buckets.iter_mut() {
            b.finish();
        }
        for b in phrase_nonbmp.values_mut() {
            b.finish();
        }

        // BMP 位图：`may_contain` / `convert` 开头各扫一遍全文，这里必须 O(1)。
        let mut bmp = vec![0u8; 65536];
        for c in convertible.iter() {
            let u = *c as u32;
            if u <= 0xFFFF {
                bmp[u as usize] = 1;
            }
        }

        HanMap {
            char_idx,
            char_nonbmp,
            char_vals,
            phrase_bucket_idx,
            phrase_buckets,
            phrase_nonbmp,
            convertible,
            bmp,
            max_phrase,
        }
    }

    /// 从位置 [p] 起查词组，命中返回 (码点数, 目标串)。长词优先。
    #[inline]
    fn lookup_phrase(&self, cps: &[char], p: usize) -> Option<(usize, &String)> {
        let c0 = cps[p];
        let u0 = c0 as u32;
        let bucket: Option<&PhraseBucket> = if u0 <= 0xFFFF {
            let b = self.phrase_bucket_idx[u0 as usize];
            if b == 0 {
                None
            } else {
                Some(&self.phrase_buckets[(b - 1) as usize])
            }
        } else {
            self.phrase_nonbmp.get(&c0)
        };
        let bucket = bucket?;
        let remain = cps.len() - p;
        for (len, entries) in bucket.by_len.iter() {
            let l = *len;
            if l > self.max_phrase || l > remain {
                continue;
            }
            let target = &cps[p..p + l];
            if let Ok(i) = entries.binary_search_by(|(k, _)| k.as_slice().cmp(target)) {
                return Some((l, &entries[i].1));
            }
        }
        None
    }

    /// 单字查表。
    #[inline]
    fn lookup_char(&self, c: char) -> Option<&String> {
        let u = c as u32;
        if u <= 0xFFFF {
            let v = self.char_idx[u as usize];
            if v == 0 {
                None
            } else {
                Some(&self.char_vals[(v - 1) as usize])
            }
        } else {
            self.char_nonbmp
                .get(&c)
                .map(|id| &self.char_vals[*id as usize])
        }
    }

    /// 这段文字里有没有可能被转换的码点（粗筛，不分配）。
    ///
    /// 与 Dart `HanMap.mayContain` 同一契约：**非 BMP 字（> U+FFFF）一律返回
    /// true**，因为那张 64KB 位图只覆盖 BMP，扩展 B 区生僻字在 Dart 里会被
    /// 保守放过（"多转一次没损失，漏转才是错"）。这里必须照抄，否则同一段
    /// 含生僻字的文本，粗细筛结论会和 Dart 侧不一致。
    fn may_contain(&self, text: &str) -> bool {
        text.chars().any(|c| {
            let u = c as u32;
            u > 0xFFFF || self.bmp[u as usize] != 0
        })
    }

    /// 仅供 `convert` 快路径用的**精确**判据：非 BMP 字只有在表内算可转。
    ///
    /// 与 Dart `convert` 内联的那段粗筛等价（它会 `convertible.contains(full)`
    /// 才认定可转，不是无脑 true）。
    fn has_convertible(&self, text: &str) -> bool {
        text.chars().any(|c| {
            let u = c as u32;
            if u <= 0xFFFF {
                self.bmp[u as usize] != 0
            } else {
                self.convertible.contains(&c)
            }
        })
    }

    /// 只判断「这段文字转换后是否会变」，不构造目标串。
    ///
    /// 供繁体显示模式的逐行方向判定用：命中首个真正改字的映射即可返回，
    /// 不用为整行分配输出缓冲，也不必经 FFI 把转换结果再解码回 Dart 丢掉。
    /// 判定口径与 [`HanMap::convert`] 完全一致（词组优先、锁定条目、逐字兜底）。
    fn changed(&self, text: &str) -> bool {
        if text.is_empty() || !self.has_convertible(text) {
            return false;
        }
        let cps: Vec<char> = text.chars().collect();
        let m = cps.len();
        let mut p = 0usize;
        while p < m {
            let c0 = cps[p];
            let hit = if let Some((kl, val)) = self.lookup_phrase(&cps, p) {
                Some((kl, val))
            } else {
                self.lookup_char(c0).map(|v| (1usize, v))
            };
            if let Some((hit_cp, rep)) = hit {
                if !same_as(&cps[p..p + hit_cp], rep) {
                    return true;
                }
                p += hit_cp;
            } else {
                p += 1;
            }
        }
        false
    }

    /// 把源字形换成目标字形。整段无可转字符时返回 `None`（= Dart 的 `identical` 未变）。
    fn convert(&self, text: &str) -> Option<String> {
        if text.is_empty() {
            return None;
        }
        if !self.has_convertible(text) {
            return None;
        }

        let cps: Vec<char> = text.chars().collect();
        let m = cps.len();
        let mut out = String::with_capacity(text.len());
        let mut run = 0usize; // 尚未写出的原文起点（码点下标）
        let mut changed = false;
        let mut p = 0usize;

        while p < m {
            let mut hit_cp = 0usize;
            let mut rep: Option<&String> = None;

            // 先查词组：按首字符取桶，桶内按词长分组做二分（长词优先），
            // 命中即整段吐出（含锁定条目）。
            let c0 = cps[p];
            if let Some((kl, val)) = self.lookup_phrase(&cps, p) {
                hit_cp = kl;
                rep = Some(val);
            } else if let Some(one) = self.lookup_char(c0) {
                hit_cp = 1;
                rep = Some(one);
            }
            if hit_cp == 0 {
                p += 1;
                continue;
            }

            let from = p;
            let to = p + hit_cp;
            if run < from {
                out.extend(&cps[run..from]);
            }
            let rep = rep.unwrap();
            out.push_str(rep);
            if !changed && !same_as(&cps[from..to], rep) {
                changed = true;
            }
            p = to;
            run = to;
        }

        if run == 0 {
            return None; // 一处都没命中
        }
        if !changed {
            return None; // 只命中锁定条目，内容与原文一致
        }
        if run < m {
            out.extend(&cps[run..m]);
        }
        Some(out)
    }
}

/// 解析 `k:v,k:v,...`（首个冒号分隔，空段跳过）。
fn parse_pairs(raw: &str) -> Vec<(String, String)> {
    let mut out = Vec::new();
    for entry in raw.split(',') {
        if entry.is_empty() {
            continue;
        }
        if let Some(colon) = entry.find(':') {
            if colon == 0 || colon + 1 >= entry.len() {
                continue;
            }
            let k = &entry[..colon];
            let v = &entry[colon + 1..];
            out.push((k.to_string(), v.to_string()));
        }
    }
    out
}

/// [rep] 是否与原文 [src]（码点切片）完全相同（锁定条目即如此）。
fn same_as(src: &[char], rep: &str) -> bool {
    let mut it = rep.chars();
    for &c in src {
        if it.next() != Some(c) {
            return false;
        }
    }
    it.next().is_none()
}

static T2S: OnceLock<HanMap> = OnceLock::new();
static S2T: OnceLock<HanMap> = OnceLock::new();

fn map_for(dir: i32) -> &'static HanMap {
    if dir == 1 {
        S2T.get_or_init(|| HanMap::build(S2T_CHARS, S2T_PHRASES, S2T_MAX_PHRASE))
    } else {
        T2S.get_or_init(|| HanMap::build(T2S_CHARS, T2S_PHRASES, T2S_MAX_PHRASE))
    }
}

/// 纯 Rust 入口：`dir` 0=t2s，1=s2t。未改变时返回 `None`。
pub fn convert_impl(dir: i32, text: &str) -> Option<String> {
    map_for(dir).convert(text)
}

/// 纯 Rust 入口：是否可能含可转字符。
pub fn may_contain_impl(dir: i32, text: &str) -> bool {
    map_for(dir).may_contain(text)
}

/// 预热词表（避免首屏那次解析计入耗时）。
pub fn warm_up(dir: i32) {
    let _ = map_for(dir);
}

// ---------------------------------------------------------------------------
// C ABI（dart:ffi）
// ---------------------------------------------------------------------------

/// 分配 [len] 字节（**精确布局**，capacity 恒等于 len），供宿主写入 UTF-8 输入。
/// 返回指针，宿主用完调 [han_free]。
///
/// 注意：这里必须用 `std::alloc::alloc` 而不是 `Vec::with_capacity` ——
/// 后者 capacity 可能被分配器放大到 > len，宿主按 len 调 [han_free] 时
/// 重建的 layout 与实际不符，会触发 dealloc 崩溃（wasm 上表现为 panic）。
#[no_mangle]
pub extern "C" fn han_alloc(len: usize) -> *mut u8 {
    if len == 0 {
        return std::ptr::null_mut();
    }
    match std::alloc::Layout::from_size_align(len, 1) {
        Ok(layout) => unsafe { std::alloc::alloc(layout) },
        Err(_) => std::ptr::null_mut(),
    }
}

/// 释放 [han_alloc] 或转换结果分配的内存。
///
/// # Safety
/// `ptr`/`len` 必须来自本库的分配，且未被释放过。
#[no_mangle]
pub unsafe extern "C" fn han_free(ptr: *mut u8, len: usize) {
    if ptr.is_null() || len == 0 {
        return;
    }
    if let Ok(layout) = std::alloc::Layout::from_size_align(len, 1) {
        std::alloc::dealloc(ptr, layout);
    }
}

/// 转换。`out_len` 是输出长度（字节）写回处；返回输出缓冲指针（宿主负责 `han_free`）。
///
/// 返回 null 表示「未改变」（宿主应直接用原文，避免一次拷贝）。
///
/// # Safety
/// `ptr`/`len` 描述一段有效 UTF-8；`out_len` 指向可写的 `usize`。
#[no_mangle]
pub unsafe extern "C" fn han_convert(
    dir: i32,
    ptr: *const u8,
    len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    if ptr.is_null() && len != 0 {
        return std::ptr::null_mut();
    }
    let bytes: &[u8] = if len == 0 {
        &[]
    } else {
        std::slice::from_raw_parts(ptr, len)
    };
    let text = match std::str::from_utf8(bytes) {
        Ok(t) => t,
        Err(_) => return std::ptr::null_mut(),
    };
    match convert_impl(dir, text) {
        None => std::ptr::null_mut(),
        Some(result) => {
            let src = result.as_bytes();
            let n = src.len();
            let out = han_alloc(n);
            if out.is_null() {
                return std::ptr::null_mut();
            }
            std::ptr::copy_nonoverlapping(src.as_ptr(), out, n);
            *out_len = n;
            out
        }
    }
}

/// 粗筛：返回 1/0。用于全文搜索「这一章要不要走繁简比对」。
///
/// # Safety
/// `ptr`/`len` 描述一段有效 UTF-8。
#[no_mangle]
pub unsafe extern "C" fn han_may_contain(dir: i32, ptr: *const u8, len: usize) -> i32 {
    let bytes: &[u8] = if len == 0 {
        &[]
    } else if ptr.is_null() {
        return 0;
    } else {
        std::slice::from_raw_parts(ptr, len)
    };
    match std::str::from_utf8(bytes) {
        Ok(t) => i32::from(may_contain_impl(dir, t)),
        Err(_) => 0,
    }
}

// ---------------------------------------------------------------------------
// 批 123：整章按行目标字形（取代 Dart 侧 join → 转换 → split → 逐行比对）
// ---------------------------------------------------------------------------

/// 追加一条编辑并递增计数；下标/长度超 u32 时返回 false。
#[inline]
fn push_packed_edit(
    out: &mut Vec<u8>,
    count: &mut u32,
    index: usize,
    text: &str,
) -> bool {
    if index > u32::MAX as usize || text.len() > u32::MAX as usize || *count == u32::MAX {
        return false;
    }
    out.extend_from_slice(&(index as u32).to_le_bytes());
    out.extend_from_slice(&(text.len() as u32).to_le_bytes());
    out.extend_from_slice(text.as_bytes());
    *count += 1;
    true
}

/// 对比原文与整章转换结果，把发生变化的行（且未被跳过）写成打包编辑。
/// 任一侧行数与 `skip` 对不上返回 false（调用方回落 Dart 旧实现）。
fn append_packed_diffs(
    original: &str,
    converted: &str,
    skip: &[u8],
    out: &mut Vec<u8>,
    count: &mut u32,
) -> bool {
    let mut orig_it = original.split('\n');
    let mut conv_it = converted.split('\n');
    let mut i = 0usize;
    loop {
        let orig = orig_it.next();
        let part = conv_it.next();
        match (orig, part) {
            (None, None) => return i == skip.len(),
            (Some(o), Some(p)) => {
                if i >= skip.len() {
                    return false;
                }
                if skip[i] == 0 && p != o {
                    if !push_packed_edit(out, count, i, p) {
                        return false;
                    }
                }
                i += 1;
            }
            _ => return false,
        }
    }
}

/// 纯 Rust 入口：输入是以 `\n` 拼好的整章文本与逐行跳过掩码（非 0 = 原样保留）。
///
/// 输出直接写成打包字节：`u32 count + count × [u32 index, u32 byte_len, utf8]`。
/// 语义对齐 Dart `TextVariant.toTargetLines`：
///   - 默认简体：整章一次 T2S 转换，只回传改动行（不把整章结果解码回 Dart）；
///   - 繁体目标：先精确 `changed` 判整章是否简体侧——是则整章一次 S2T；
///     混排/繁体侧逐行走 `changed`（命中即停、不构造输出），简体行才 S2T；
///   - 无需改动返回 count=0 的 4 字节包（Dart 侧保持原列表对象）。
///
/// 词表不含 `\n`，词组不会跨行命中；含 `\n` 的异常行会让 split 行数与
/// skip 掩码长度对不上，直接返回 `None` 交由 Dart 旧实现回落。
pub fn variant_lines_packed(traditional: bool, text: &str, skip: &[u8]) -> Option<Vec<u8>> {
    if skip.is_empty() || skip.len() > 1_000_000 {
        return None;
    }
    let t2s = map_for(0);
    // 预留整章字节量 + 每条编辑 8 字节头部，避免逐条 push 触发多次扩容复制。
    let cap = text.len().saturating_add(skip.len().saturating_mul(8)).saturating_add(4);
    let mut out = Vec::with_capacity(cap.min(64 * 1024 * 1024));
    out.extend_from_slice(&[0u8; 4]);
    let mut count = 0u32;
    if !traditional {
        if let Some(converted) = t2s.convert(text) {
            if !append_packed_diffs(text, &converted, skip, &mut out, &mut count) {
                return None;
            }
        }
    } else {
        let s2t = map_for(1);
        if !t2s.changed(text) {
            // 整章都是简体侧：一次 S2T，只回传改动行。
            if let Some(converted) = s2t.convert(text) {
                if !append_packed_diffs(text, &converted, skip, &mut out, &mut count) {
                    return None;
                }
            }
        } else {
            // 混排或繁体侧：逐行方向判定；繁体行保持原文，简体行再 S2T。
            let mut orig_it = text.split('\n');
            let mut i = 0usize;
            loop {
                let line = match orig_it.next() {
                    Some(l) => l,
                    None => {
                        if i != skip.len() {
                            return None;
                        }
                        break;
                    }
                };
                if i >= skip.len() {
                    return None;
                }
                if skip[i] == 0 && !line.is_empty() && !t2s.changed(line) {
                    if let Some(new_line) = s2t.convert(line) {
                        if new_line != line
                            && !push_packed_edit(&mut out, &mut count, i, &new_line)
                        {
                            return None;
                        }
                    }
                }
                i += 1;
            }
        }
    }
    out[0..4].copy_from_slice(&count.to_le_bytes());
    Some(out)
}

/// 整章按行繁简目标字形转换。
///
/// `ptr`/`len` 为以 `\n` 拼好的整章 UTF-8；`skip_ptr`/`skip_len` 为逐行跳过掩码
/// （长度必须等于 split('\n') 后的行数）。`out_len` 写回打包输出字节数。
/// 返回 null 表示输入非法/长度对不上（宿主回落旧 Dart 实现）。
///
/// # Safety
/// 指针参数需指向有效内存；`out_len` 指向可写 `usize`。
#[no_mangle]
pub unsafe extern "C" fn han_variant_lines(
    traditional: i32,
    ptr: *const u8,
    len: usize,
    skip_ptr: *const u8,
    skip_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    *out_len = 0;
    if (ptr.is_null() && len != 0) || (skip_ptr.is_null() && skip_len != 0) {
        return std::ptr::null_mut();
    }
    let bytes: &[u8] = if len == 0 {
        &[]
    } else {
        std::slice::from_raw_parts(ptr, len)
    };
    let text = match std::str::from_utf8(bytes) {
        Ok(t) => t,
        Err(_) => return std::ptr::null_mut(),
    };
    let skip: &[u8] = if skip_len == 0 {
        &[]
    } else {
        std::slice::from_raw_parts(skip_ptr, skip_len)
    };
    let packed = match variant_lines_packed(traditional != 0, text, skip) {
        Some(p) => p,
        None => return std::ptr::null_mut(),
    };
    let n = packed.len();
    let out = han_alloc(n);
    if out.is_null() {
        return std::ptr::null_mut();
    }
    std::ptr::copy_nonoverlapping(packed.as_ptr(), out, n);
    *out_len = n;
    out
}
