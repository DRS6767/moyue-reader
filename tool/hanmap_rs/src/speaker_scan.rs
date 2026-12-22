//! 多角色朗读「判定链」Rust 化（批 81）。
//!
//! 对应 `lib/tts/speaker_detect.dart` 的 `_Scanner`：`_learnNames` 已由
//! `speaker_names.rs` 的 `han_learn_names` 提供，本模块只搬剩下的逐段扫描
//! （`_splitQuotes` / 子句扫描 / L0-L4 判定 / 交替换人），输出与 Dart
//! `detectCast(text).marks` **逐字段一致**的区间结果。
//!
//! 关键对齐点：
//! - Dart `String` 是 UTF-16，所有 `start/end` 都是 **UTF-16 码元下标**。
//!   这里把输入 UTF-8 解码成 `Vec<u16>`，全程在码元上操作，emoji/代理对
//!   不会错位；输出的也是 UTF-16 偏移，Dart 侧直接 `text.substring`。
//! - 词表（说类动词）复用 `speaker_consts.rs`，与 `speaker_names.rs` 同源。
//! - 非法 UTF-8 / 输入格式错 / 内部异常一律返回空指针，由 Dart 侧回落原实现。
//!
//! C ABI：`han_speaker_scan(text, text_len, names, names_len, out_len)`
//!   - `names`：NUL 分隔的 UTF-8 人名（顺序即 Dart `_lexicon.keys` 顺序）。
//!   - 输出：`u32 count` + `count * 16` 字节，每条
//!     `u32 start, u32 end, u32 flags(bit0=isDialog), u32 speaker_idx`
//!     （`speaker_idx == 0xFFFFFFFF` 表示未认出；否则是 names 下标）。

// 与 speaker_names.rs 共用同一份词表（include! 进本模块，各自一份静态副本）。
include!("speaker_consts.rs");

use std::collections::HashMap;
use std::ptr;

// ---------------------------------------------------------------------------
// 码元级小工具（与 Dart 侧逐字对齐）
// ---------------------------------------------------------------------------

/// Dart `String.trim` / 文件内 `_isTrimUnit` 的空白集合（含 U+0085、U+FEFF）。
#[inline]
fn is_trim_unit(u: u16) -> bool {
    u == 0x20
        || (0x09..=0x0D).contains(&u)
        || u == 0x85
        || u == 0xA0
        || u == 0x1680
        || (0x2000..=0x200A).contains(&u)
        || u == 0x2028
        || u == 0x2029
        || u == 0x202F
        || u == 0x205F
        || u == 0x3000
        || u == 0xFEFF
}

/// ECMAScript `\s` 集合（**不含** U+0085，与 Dart RegExp 一致），用于章节标题正则。
#[inline]
fn is_ecma_ws(u: u16) -> bool {
    u == 0x20
        || (0x09..=0x0D).contains(&u)
        || u == 0xA0
        || u == 0x1680
        || (0x2000..=0x200A).contains(&u)
        || u == 0x2028
        || u == 0x2029
        || u == 0x202F
        || u == 0x205F
        || u == 0x3000
        || u == 0xFEFF
}

/// 返回 trim 后的 `[a, b)`。
#[inline]
fn trim_span(s: &[u16]) -> (usize, usize) {
    let mut a = 0;
    let mut b = s.len();
    while a < b && is_trim_unit(s[a]) {
        a += 1;
    }
    while b > a && is_trim_unit(s[b - 1]) {
        b -= 1;
    }
    (a, b)
}

#[inline]
fn is_blank(s: &[u16]) -> bool {
    let (a, b) = trim_span(s);
    a == b
}

/// 码元序列查找（等价 Dart `String.indexOf(pattern, from)`，允许代理对）。
fn index_of(hay: &[u16], needle: &[u16], from: usize) -> Option<usize> {
    if needle.is_empty() {
        return Some(from.min(hay.len()));
    }
    if from > hay.len() || needle.len() > hay.len() - from {
        return None;
    }
    let mut i = from;
    while i + needle.len() <= hay.len() {
        if &hay[i..i + needle.len()] == needle {
            return Some(i);
        }
        i += 1;
    }
    None
}

#[inline]
fn starts_with_at(s: &[u16], p: &[u16], at: usize) -> bool {
    match at.checked_add(p.len()) {
        Some(e) => e <= s.len() && &s[at..e] == p,
        None => false,
    }
}

fn ends_with(s: &[u16], p: &[u16]) -> bool {
    p.len() <= s.len() && &s[s.len() - p.len()..] == p
}

/// 把 Rust `&str` 字面量转成 UTF-16 码元表（避免手抄码点出错）。
fn u16s(lit: &str) -> Vec<u16> {
    lit.encode_utf16().collect()
}

// ---------------------------------------------------------------------------
// 标点集合（字符串逐字复制自 speaker_detect.dart，运行时转码元）
// ---------------------------------------------------------------------------

struct Sets {
    /// 说类动词的 UTF-16 码元表，只在 `Sets::new` 转一次；
    /// 绝不能在 `starts_with_verb`/`ends_with_verb` 热循环里逐个 `u16s()` 重分配。
    verbs: Vec<Vec<u16>>,
    verb_boundary: Vec<u16>,
    verb_break: Vec<u16>,
    clause_break: Vec<u16>,
    clause_tail_trim: Vec<u16>,
    sentence_tail_trim: Vec<u16>,
    sentence_break: Vec<u16>,
    noise: Vec<u16>,
    answers: Vec<Vec<u16>>,
    pronouns_f: Vec<Vec<u16>>,
    pronouns_m: Vec<Vec<u16>>,
}

impl Sets {
    fn new() -> Self {
        Self {
            // 说类动词只转码一次（VERBS 来自 include! 的 speaker_consts.rs）。
            verbs: VERBS.iter().map(|v| u16s(v)).collect(),
            // _verbBoundary = '：:，,。！？；、“”「」\n 　'
            verb_boundary: u16s("：:，,。！？；、“”「」\n\u{3000}"),
            // _verbBreakUnits = '。！？；，、：:“”「」『』\n 　'
            verb_break: u16s("。！？；，、：:“”「」『』\n\u{3000}"),
            // _clauseBreakUnits = '，。！？；：'
            clause_break: u16s("，。！？；："),
            // _clauseTailTrimUnits = '：:，,；; 　\n“”「」'
            clause_tail_trim: u16s("：:，,；; \u{3000}\n“”「」"),
            // _sentenceTailTrimUnits = ' 　\n'
            sentence_tail_trim: u16s(" \u{3000}\n"),
            // _sentenceBreakUnits = '。！？；'
            sentence_break: u16s("。！？；"),
            // _noiseChars
            noise: u16s("啊哦嗯哈呵嘿唉哎咦呀哇哦噢嗯哼唧吧呢哪"),
            answers: [
                "是", "好", "嗯", "对", "行", "知道了", "明白了", "不知道", "没有", "不是",
                "不错", "也许", "走吧", "去吧", "来吧", "很好", "当然", "真的", "当然啦",
                "多谢", "谢谢", "不敢", "正是", "自然", "确实", "怎么了", "什么",
            ]
            .iter()
            .map(|s| u16s(s))
            .collect(),
            pronouns_f: ["她们", "她"].iter().map(|s| u16s(s)).collect(),
            pronouns_m: ["他们", "他"].iter().map(|s| u16s(s)).collect(),
        }
    }

    #[inline]
    fn contains(hay: &[u16], u: u16) -> bool {
        hay.contains(&u)
    }
}

// ---------------------------------------------------------------------------
// 数据结构
// ---------------------------------------------------------------------------

struct Seg {
    is_dialog: bool,
    start: usize,
    end: usize,
}

struct Mark {
    start: u32,
    end: u32,
    is_dialog: bool,
    speaker: Option<Vec<u16>>,
}

struct Scan {
    text: Vec<u16>,
    names: Vec<Vec<u16>>,
    name_index: HashMap<Vec<u16>, u32>,
    sets: Sets,

    last_actor: Option<Vec<u16>>,
    actor_age: i32,
    last_speaker: Option<Vec<u16>>,
    last_para_all_dialog: bool,
    turn_a: Option<Vec<u16>>,
    turn_b: Option<Vec<u16>>,
    para_prev: Option<Vec<u16>>,

    out: Vec<Mark>,
    /// `_nameHits`：保留首次插入顺序（`_otherThan` 按 keys 顺序取）。
    name_hits: Vec<(Vec<u16>, i32)>,
}

impl Scan {
    fn new(text: Vec<u16>, names: Vec<Vec<u16>>) -> Self {
        let mut name_index = HashMap::new();
        for (i, n) in names.iter().enumerate() {
            name_index.insert(n.clone(), i as u32);
        }
        Self {
            text,
            names,
            name_index,
            sets: Sets::new(),
            last_actor: None,
            actor_age: 99,
            last_speaker: None,
            last_para_all_dialog: false,
            turn_a: None,
            turn_b: None,
            para_prev: None,
            out: Vec::new(),
            name_hits: Vec::new(),
        }
    }

    // ---- 主流程：对应 _Scanner.run() ----

    fn run(&mut self) {
        let n = self.text.len();
        let mut p_start = 0usize;
        while p_start <= n {
            let base = p_start;
            let mut p_end = None;
            for i in base..n {
                if self.text[i] == 0x0A {
                    p_end = Some(i);
                    break;
                }
            }
            let p_end = p_end.unwrap_or(n);
            let para: Vec<u16> = self.text[base..p_end].to_vec();
            p_start = p_end + 1;
            if is_blank(&para) {
                if p_end >= n {
                    break;
                }
                continue;
            }
            self.para(&para, base);
            if p_end >= n {
                break;
            }
        }
    }

    // ---- 对应 _Scanner._para() ----

    fn para(&mut self, para: &[u16], base: usize) {
        self.para_prev = None;
        if self.actor_age < 99 {
            self.actor_age += 1;
        }
        if self.is_chapter_head(para) {
            return;
        }

        let segs = self.split_quotes(para);
        let has_dialog = segs.iter().any(|s| s.is_dialog);
        if !has_dialog {
            self.walk_narration(para);
            self.last_para_all_dialog = false;
            return;
        }

        // said = 所有非对白片段拼接（片段已 trim）。
        let mut said: Vec<u16> = Vec::new();
        for s in &segs {
            if !s.is_dialog {
                said.extend_from_slice(&para[s.start..s.end]);
            }
        }
        let first = self.first_subject(&said);
        if let Some(f) = first {
            self.last_actor = Some(f);
            self.actor_age = 0;
            // Dart 里 _gender 恒为空串，f/m 分支永不命中，故不搬 _lastF/_lastM。
        } else {
            let (a, _) = trim_span(&said);
            let head = &said[a..];
            for p in &self.sets.pronouns_f {
                if starts_with_at(head, p, 0) {
                    // _lastF 恒为 null → 等价于不改 last_actor。
                    break;
                }
            }
            for p in &self.sets.pronouns_m {
                if starts_with_at(head, p, 0) {
                    break;
                }
            }
        }

        for idx in 0..segs.len() {
            let seg = &segs[idx];
            if !seg.is_dialog {
                self.out.push(Mark {
                    start: (base + seg.start) as u32,
                    end: (base + seg.end) as u32,
                    is_dialog: false,
                    speaker: None,
                });
                continue;
            }
            let body = &para[seg.start..seg.end];
            if self.is_noise(body) {
                self.out.push(Mark {
                    start: (base + seg.start) as u32,
                    end: (base + seg.end) as u32,
                    is_dialog: false,
                    speaker: None,
                });
                continue;
            }

            // before/after 直接引用 para 切片，避免每个对白段两次堆拷贝。
            let before: &[u16] = if idx == 0 {
                &[]
            } else {
                let ps = &segs[idx - 1];
                &para[ps.start..ps.end]
            };
            let before_is_narr = idx == 0 || !segs[idx - 1].is_dialog;
            let after: &[u16] = if idx + 1 < segs.len() {
                let ns = &segs[idx + 1];
                &para[ns.start..ns.end]
            } else {
                &[]
            };
            // lead = para[0..seg.start] + para[seg.end..]（保留引号与原始空白）。
            let mut lead: Vec<u16> = Vec::with_capacity(seg.start + (para.len() - seg.end));
            lead.extend_from_slice(&para[0..seg.start]);
            lead.extend_from_slice(&para[seg.end..]);
            let all_dialog = segs.iter().all(|s| s.is_dialog);

            let name = self.speaker_of(
                before,
                after,
                &lead,
                before_is_narr,
                body,
                all_dialog,
            );

            self.out.push(Mark {
                start: (base + seg.start) as u32,
                end: (base + seg.end) as u32,
                is_dialog: true,
                speaker: name.clone(),
            });

            if let Some(nm) = name {
                if let Some(ls) = &self.last_speaker {
                    if ls != &nm {
                        self.turn_a = self.last_speaker.clone();
                        self.turn_b = Some(nm.clone());
                    }
                }
                self.last_speaker = Some(nm.clone());
                self.para_prev = Some(nm.clone());
                self.bump_name_hit(&nm);
            }
        }
        self.last_para_all_dialog = !segs.is_empty() && segs.iter().all(|s| s.is_dialog);
    }

    /// 对应 `_walkNarration`（base/segs 在 Dart 里也没用到）。
    fn walk_narration(&mut self, para: &[u16]) {
        if let Some(first) = self.first_subject(para) {
            self.last_actor = Some(first);
            self.actor_age = 0;
        }
    }

    // ---- 判定链：对应 _speakerOf() ----

    fn speaker_of(
        &self,
        before: &[u16],
        after: &[u16],
        lead: &[u16],
        before_is_narr: bool,
        body: &[u16],
        all_dialog: bool,
    ) -> Option<Vec<u16>> {
        // L1 引号前最后一个小句
        if before_is_narr && !before.is_empty() {
            let cl = self.clause_tail(before);
            if let Some(h) = self.name_with_verb(&cl) {
                return Some(h);
            }
            if self.ends_with_verb(&cl) {
                let st = self.sentence_tail(before);
                if let Some(hn) = self.first_subject(&st) {
                    return Some(hn);
                }
            }
        }

        // L1c 引号后第一个小句
        if !after.is_empty() {
            let cl = self.clause_head(after);
            if let Some(h) = self.name_with_verb(&cl) {
                return Some(h);
            }
            if self.ends_with_verb(&cl) {
                if let Some(hn) = self.first_subject(&cl) {
                    return Some(hn);
                }
            }
        }

        // L1d 导语写法：「张三冷笑一声，」+ 引号
        if self.left_trim_starts_with_colon(before) {
            let st = self.sentence_tail(before);
            if let Some(h) = self.first_subject(&st) {
                return Some(h);
            }
        }

        // L4 整段只提过一个名字
        let uniq = self.bare_names(lead);
        let uniq = dedup_ordered(uniq);
        if uniq.len() == 1 {
            return Some(uniq[0].clone());
        }

        // 上一段纯对白 → 两人你来我往
        if self.last_para_all_dialog {
            if let (Some(a), Some(b)) = (&self.turn_a, &self.turn_b) {
                if self.last_speaker.as_ref() == Some(a) {
                    return Some(b.clone());
                } else {
                    return Some(a.clone());
                }
            }
        }
        if self.last_para_all_dialog {
            if let Some(ls) = &self.last_speaker {
                if let Some(o) = self.other_than(ls) {
                    return Some(o);
                }
            }
        }
        // 这一段旁白刚点过名
        if let Some(la) = &self.last_actor {
            if self.actor_age <= 2 {
                return Some(la.clone());
            }
        }
        // 同一段前一个引号归谁
        if let Some(pp) = &self.para_prev {
            return Some(pp.clone());
        }
        // 短应答
        if self.is_answer(body) {
            if let Some(ls) = &self.last_speaker {
                return Some(ls.clone());
            }
            if let Some(la) = &self.last_actor {
                return Some(la.clone());
            }
        }
        // 这一段只牵涉两个人 → 换另一个
        if uniq.len() == 2 {
            for n in &uniq {
                if self.last_speaker.as_ref() != Some(n) {
                    return Some(n.clone());
                }
            }
        }
        // 整段只有引号：两人交替
        if all_dialog {
            if let Some(ls) = &self.last_speaker {
                if let Some(o) = self.other_than(ls) {
                    return Some(o);
                }
            }
        }
        None
    }

    fn other_than(&self, not: &[u16]) -> Option<Vec<u16>> {
        for (n, cnt) in &self.name_hits {
            if n.as_slice() != not && *cnt > 0 {
                return Some(n.clone());
            }
        }
        None
    }

    fn bump_name_hit(&mut self, name: &[u16]) {
        if let Some(pos) = self.name_hits.iter().position(|(n, _)| n.as_slice() == name) {
            self.name_hits[pos].1 += 1;
        } else {
            self.name_hits.push((name.to_vec(), 1));
        }
    }

    // ---- 词法助手 ----

    /// `_nameWithVerb`：取离引号最近（下标最大）的「名字 + 说类动词」。
    fn name_with_verb(&self, clause: &[u16]) -> Option<Vec<u16>> {
        let mut best: Option<Vec<u16>> = None;
        let mut best_at: isize = -1;
        for n in &self.names {
            let mut from = 0usize;
            while let Some(i) = index_of(clause, n, from) {
                from = i + 1;
                // 「他的」「张三是…」不算
                if i >= 1 && clause[i - 1] == 0x7684 {
                    continue;
                }
                if self.starts_with_verb(clause, i + n.len()) {
                    if (i as isize) > best_at {
                        best_at = i as isize;
                        best = Some(n.clone());
                    }
                }
            }
        }
        best
    }

    /// `_startsWithVerb`：允许最多 4 个状语/情态字，不跨标点引号。
    fn starts_with_verb(&self, s: &[u16], start: usize) -> bool {
        for gap in 0..=4usize {
            let at = start + gap;
            if at > s.len() {
                break;
            }
            for vu in &self.sets.verbs {
                if !starts_with_at(s, vu, at) {
                    continue;
                }
                if vu.len() == 1 {
                    let idx = at + 1;
                    let c = if idx < s.len() { s[idx] } else { 0x0A };
                    if !Sets::contains(&self.sets.verb_boundary, c) {
                        continue;
                    }
                }
                return true;
            }
            if at < s.len() && Sets::contains(&self.sets.verb_break, s[at]) {
                break;
            }
        }
        false
    }

    /// `_endsWithVerb`：trimRight 后以任一动词收尾（单字动词不做边界确认）。
    fn ends_with_verb(&self, clause: &[u16]) -> bool {
        let (_, e) = trim_span(clause);
        let t = &clause[..e];
        for vu in &self.sets.verbs {
            if ends_with(t, vu) {
                return true;
            }
        }
        false
    }

    /// `_firstSubject`：取最早出现的名字；同位置时按 lexicon 顺序（先到先得）。
    fn first_subject(&self, s: &[u16]) -> Option<Vec<u16>> {
        let mut best: isize = -1;
        let mut got: Option<Vec<u16>> = None;
        for n in &self.names {
            let Some(i) = index_of(s, n, 0) else { continue };
            if best >= 0 && (i as isize) >= best {
                continue;
            }
            best = i as isize;
            got = Some(n.clone());
        }
        got
    }

    /// `_bareNames`：所有出现（含重复），按位置升序。
    fn bare_names(&self, s: &[u16]) -> Vec<Vec<u16>> {
        let mut seen: Vec<(usize, Vec<u16>)> = Vec::new();
        for n in &self.names {
            let mut from = 0usize;
            while let Some(i) = index_of(s, n, from) {
                seen.push((i, n.clone()));
                from = i + 1;
            }
        }
        // Dart List.sort 非稳定；但 lexicon 已保证无互为前缀的名字，同位置不可能有两个，
        // 故按位置排序结果唯一确定。Rust sort_by 稳定，结果一致。
        seen.sort_by(|a, b| a.0.cmp(&b.0));
        seen.into_iter().map(|(_, n)| n).collect()
    }

    fn is_answer(&self, body: &[u16]) -> bool {
        let t = filter_non_han(body);
        if t.is_empty() {
            return false;
        }
        if t.len() <= 2 {
            return true;
        }
        self.sets.answers.iter().any(|a| a.as_slice() == t.as_slice())
    }

    fn is_noise(&self, body: &[u16]) -> bool {
        let han = filter_non_han(body);
        if han.is_empty() {
            return true;
        }
        if han.len() > 4 {
            return false;
        }
        han.iter().all(|u| Sets::contains(&self.sets.noise, *u))
    }

    fn left_trim_starts_with_colon(&self, s: &[u16]) -> bool {
        let (_, e) = trim_span(s);
        let t = &s[..e];
        ends_with(t, &[0xFF1A]) || ends_with(t, &[0x003A])
    }

    fn clause_tail(&self, s: &[u16]) -> Vec<u16> {
        let mut e = s.len();
        while e > 0 && Sets::contains(&self.sets.clause_tail_trim, s[e - 1]) {
            e -= 1;
        }
        let mut i = e;
        while i > 0 {
            i -= 1;
            if Sets::contains(&self.sets.clause_break, s[i]) {
                return s[i + 1..e].to_vec();
            }
        }
        s[..e].to_vec()
    }

    fn clause_head(&self, s: &[u16]) -> Vec<u16> {
        for i in 0..s.len() {
            if Sets::contains(&self.sets.clause_break, s[i]) {
                return s[..i + 1].to_vec();
            }
        }
        s.to_vec()
    }

    fn sentence_tail(&self, s: &[u16]) -> Vec<u16> {
        let mut e = s.len();
        while e > 0 && Sets::contains(&self.sets.sentence_tail_trim, s[e - 1]) {
            e -= 1;
        }
        let mut i = e;
        while i > 0 {
            i -= 1;
            if Sets::contains(&self.sets.sentence_break, s[i]) {
                return s[i + 1..e].to_vec();
            }
        }
        s[..e].to_vec()
    }

    fn is_chapter_head(&self, para: &[u16]) -> bool {
        let (a, b) = trim_span(para);
        let t = &para[a..b];
        if t.len() > 24 {
            return false;
        }
        chapter_head_match(t)
    }

    /// `_splitQuotes`：返回旁白/对白交替片段（区间相对 para）。
    fn split_quotes(&self, para: &[u16]) -> Vec<Seg> {
        let mut res: Vec<Seg> = Vec::new();
        let len = para.len();
        let mut i = 0usize;
        let mut seg_start = 0usize;
        while i < len {
            let close = quote_close_unit(para[i]);
            if close < 0 {
                i += 1;
                continue;
            }
            push_range(&mut res, para, seg_start, i, false);
            let from = i + 1;
            let mut j = from;
            let mut found: Option<usize> = None;
            while j < len {
                if para[j] == close as u16 {
                    found = Some(j);
                    break;
                }
                j += 1;
            }
            match found {
                None => {
                    push_range(&mut res, para, i, len, false);
                    return res;
                }
                Some(f) => {
                    res.push(Seg {
                        is_dialog: true,
                        start: from,
                        end: f,
                    });
                    i = f + 1;
                    seg_start = i;
                }
            }
        }
        push_range(&mut res, para, seg_start, len, false);
        res
    }
}

/// `_pushRange`：旁白片段两端 trim，非空才加入。
fn push_range(res: &mut Vec<Seg>, para: &[u16], a0: usize, b0: usize, is_dialog: bool) {
    let mut a = a0;
    let mut b = b0;
    while a < b && is_trim_unit(para[a]) {
        a += 1;
    }
    while b > a && is_trim_unit(para[b - 1]) {
        b -= 1;
    }
    if b > a {
        res.push(Seg { is_dialog, start: a, end: b });
    }
}

/// 去重并保留首次出现顺序（等价 Dart `List.toSet()` 的 LinkedHashSet 顺序）。
fn dedup_ordered(v: Vec<Vec<u16>>) -> Vec<Vec<u16>> {
    let mut out: Vec<Vec<u16>> = Vec::new();
    for n in v {
        if !out.iter().any(|x| x.as_slice() == n.as_slice()) {
            out.push(n);
        }
    }
    out
}

/// 保留 U+4E00..=U+9FA5 的码元（等价 `replaceAll(RegExp(r'[^\u4e00-\u9fa5]'), '')`）。
fn filter_non_han(s: &[u16]) -> Vec<u16> {
    s.iter().copied().filter(|u| (0x4E00..=0x9FA5).contains(u)).collect()
}

fn quote_close_unit(open: u16) -> isize {
    match open {
        0x201C => 0x201D, // “
        0x300C => 0x300D, // 「
        0x300E => 0x300F, // 『
        _ => -1,
    }
}

fn is_chapter_digit(u: u16) -> bool {
    matches!(
        u,
        0x30..=0x39 // 0-9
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
        | 0x96F6 // 零
        | 0x3007 // 〇
        | 0x4E24 // 两
    )
}

fn is_chapter_marker(u: u16) -> bool {
    matches!(u, 0x7AE0 /*章*/ | 0x8282 /*节*/ | 0x56DE /*回*/ | 0x5377 /*卷*/ | 0x8BDD /*话*/ | 0x7BC7 /*篇*/)
}

/// 手写 `^第\s*[0-9一二三四五六七八九十百千零〇两]+\s*[章节回卷话篇]`。
/// 内部 `\s` 用 ECMAScript 集合（不含 U+0085）。
fn chapter_head_match(t: &[u16]) -> bool {
    if t.is_empty() || t[0] != 0x7B2C {
        // 第
        return false;
    }
    let mut i = 1;
    while i < t.len() && is_ecma_ws(t[i]) {
        i += 1;
    }
    let digit_start = i;
    while i < t.len() && is_chapter_digit(t[i]) {
        i += 1;
    }
    if i == digit_start {
        return false;
    }
    while i < t.len() && is_ecma_ws(t[i]) {
        i += 1;
    }
    if i >= t.len() {
        return false;
    }
    is_chapter_marker(t[i])
}

// ---------------------------------------------------------------------------
// C ABI
// ---------------------------------------------------------------------------

fn alloc_out(len: usize) -> *mut u8 {
    let n = if len == 0 { 1 } else { len };
    match std::alloc::Layout::from_size_align(n, 1) {
        Ok(layout) => unsafe { std::alloc::alloc(layout) },
        Err(_) => ptr::null_mut(),
    }
}

/// 扫描一章，输出全部 marks。
///
/// 输出布局：`u32 count` + `count * 16` 字节，每条
/// `u32 start, u32 end, u32 flags, u32 speaker_idx`（小端）。
/// 失败（非法 UTF-8 / 空 out_len / 内部异常）返回 null，Dart 回落原实现。
///
/// # Safety
/// `text_ptr..text_ptr+text_len` 与 `names_ptr..names_ptr+names_len` 必须是有效
/// UTF-8 缓冲；`out_len` 必须可写。
#[no_mangle]
pub unsafe extern "C" fn han_speaker_scan(
    text_ptr: *const u8,
    text_len: usize,
    names_ptr: *const u8,
    names_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return ptr::null_mut();
    }
    *out_len = 0;

    let text = if text_len == 0 {
        String::new()
    } else {
        if text_ptr.is_null() {
            return ptr::null_mut();
        }
        let bytes = std::slice::from_raw_parts(text_ptr, text_len);
        match std::str::from_utf8(bytes) {
            Ok(s) => s.to_string(),
            Err(_) => return ptr::null_mut(),
        }
    };

    // names：NUL 分隔的 UTF-8。
    let mut names: Vec<Vec<u16>> = Vec::new();
    if names_len > 0 {
        if names_ptr.is_null() {
            return ptr::null_mut();
        }
        let nb = std::slice::from_raw_parts(names_ptr, names_len);
        for part in nb.split(|&b| b == 0) {
            if part.is_empty() {
                continue;
            }
            match std::str::from_utf8(part) {
                Ok(s) => {
                    let v: Vec<u16> = s.encode_utf16().collect();
                    if !v.is_empty() {
                        names.push(v);
                    }
                }
                Err(_) => return ptr::null_mut(),
            }
        }
    }

    let text_u16: Vec<u16> = text.encode_utf16().collect();
    let mut scan = Scan::new(text_u16, names);
    scan.run();

    // 先在 Rust 侧拼好 payload，再一次性分配拷贝，避免半分配清理。
    let count = scan.out.len();
    let mut payload: Vec<u8> = Vec::with_capacity(4 + 16 * count);
    payload.extend_from_slice(&(count as u32).to_le_bytes());
    for m in &scan.out {
        payload.extend_from_slice(&m.start.to_le_bytes());
        payload.extend_from_slice(&m.end.to_le_bytes());
        payload.extend_from_slice(&((if m.is_dialog { 1u32 } else { 0u32 }).to_le_bytes()));
        let idx = match &m.speaker {
            Some(n) => match scan.name_index.get(n) {
                Some(&i) => i,
                None => return ptr::null_mut(),
            },
            None => 0xFFFF_FFFFu32,
        };
        payload.extend_from_slice(&idx.to_le_bytes());
    }

    let total = payload.len();
    let buf = alloc_out(total);
    if buf.is_null() {
        return ptr::null_mut();
    }
    ptr::copy_nonoverlapping(payload.as_ptr(), buf, total);
    *out_len = total;
    buf
}
