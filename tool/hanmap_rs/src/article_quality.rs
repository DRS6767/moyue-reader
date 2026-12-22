//! 正文质量判据（`article_quality.dart::judgeArticle`）的 Rust 计数内核。
//!
//! Rust 只负责逐段扫描得到 8 个整数指标：
//!   `n, total, short, nav_hit, punct_count, uniq, ad_hit, ctrl_hit`
//! 打分与问题文案仍在 Dart 侧按原公式拼装，保证与 `judgeArticle` 逐字段一致。
//!
//! 输入协议：UTF-8 字节串，段落用 NUL (`0x00`) 分隔（与 Dart 列表 `join('\0')`
//! 对应；各段在 Rust 内按 Dart `String.trim()` 空白口径 trim，空段跳过）。
//! 导出 `han_article_quality(in_ptr, in_len, out_ptr) -> i32`：
//!   - `out_ptr` 指向 8 个 `u64`（按顺序写 8 个计数）；成功返回 1；
//!   - 非法 UTF-8 / 空指针 / 参数异常返回 0，由 Dart 回落原实现。
//!
//! 判据逐条对齐 `article_quality.dart` 的静态正则：
//!   - 导航词（长度 ≤12）：前 6 组按前缀匹配，第 7 组 `^(首页|登录|…)$` 全等；
//!   - 广告词（长度 ≤45）：包含词 + `未完待续.*点击`（`.` 不跨 JS 行终止符）+
//!     `m\.\w+\.(com|net|cc)`（`\w` 为 ASCII `[A-Za-z0-9_]`）；
//!   - 控件词（长度 ≤10）：四组全等；
//!   - 标点、重复段、UTF-16 码元长度均与 Dart `String.length` / `toSet` 对齐。

use std::collections::HashSet;
use std::slice;

#[inline]
fn is_dart_space(c: char) -> bool {
    matches!(
        c as u32,
        0x20 | 0x09..=0x0D | 0x85 | 0xA0 | 0x1680 | 0x2000..=0x200A | 0x2028 | 0x2029 | 0x202F
            | 0x205F | 0x3000 | 0xFEFF
    )
}

fn trim_dart(s: &str) -> &str {
    s.trim_matches(is_dart_space)
}

fn starts_any(s: &str, pats: &[&str]) -> bool {
    pats.iter().any(|p| s.starts_with(p))
}


/// `_navWords` 前 6 条均为 `^(…)` 前缀匹配（第 7 条精确匹配单列）。
const NAV_PREFIXES: &[&str] = &[
    "上一章", "下一章", "上一页", "下一页", "上章", "下章", // ①
    "返回目录", "章节目录", "目录", "回目录", "返回书页", "书页", // ②
    "加入书架", "书架", "我的书架", "收藏", "加入收藏", "加入书签", // ③
    "推荐阅读", "猜你喜欢", "相关推荐", "热门推荐", "推荐本书", // ④
    "最新章节", "最新网址", "全文阅读", "无弹窗", "手机阅读", "手机版", // ⑤
    "章节报错", "报错", "举报", "投推荐票", "投月票", "求月票", "求收藏", // ⑥
];

const NAV_EXACT: &[&str] = &["首页", "登录", "注册", "搜索", "排行", "排行榜", "分类"];

fn nav_match(s: &str) -> bool {
    starts_any(s, NAV_PREFIXES) || NAV_EXACT.contains(&s)
}

/// 广告字面词的子串匹配：按首字符分派，整段只扫一遍，避免逐词 `contains`
/// 把每个短行扫 18 遍（短行在上千段章节里是绝对多数）。
fn ad_contains_any(s: &str) -> bool {
    for (i, ch) in s.char_indices() {
        let rest = &s[i..];
        let hit = match ch {
            '请' => rest.starts_with("请记住本站"),
            '记' => rest.starts_with("记住本站"),
            '一' => rest.starts_with("一秒记住"),
            '本' => rest.starts_with("本站域名") || rest.starts_with("本章未完"),
            '最' => rest.starts_with("最新网址"),
            '点' => rest.starts_with("点击下一页"),
            '下' => rest.starts_with("下一页继续"),
            '手' => rest.starts_with("手机版阅读") || rest.starts_with("手机阅读网址"),
            'w' => rest.starts_with("wap."),
            '笔' => rest.starts_with("笔趣阁"),
            '新' => rest.starts_with("新笔趣"),
            '燃' => rest.starts_with("燃文"),
            '顶' => rest.starts_with("顶点"),
            '八' => rest.starts_with("八零"),
            '书' => rest.starts_with("书趣阁"),
            '3' => rest.starts_with("33言情"),
            _ => false,
        };
        if hit {
            return true;
        }
    }
    false
}

fn is_ascii_word(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b == b'_'
}

/// `未完待续.*点击`：`.` 不匹配 `\n` / `\r` / U+2028 / U+2029。
fn has_weiren_click(s: &str) -> bool {
    const PAT: &str = "未完待续";
    let mut search = 0usize;
    while let Some(rel) = s[search..].find(PAT) {
        let abs = search + rel;
        let after = abs + PAT.len();
        let rest = &s[after..];
        for (off, ch) in rest.char_indices() {
            if matches!(ch, '\n' | '\r' | '\u{2028}' | '\u{2029}') {
                break;
            }
            let pos = after + off;
            if s[pos..].starts_with("点击") {
                return true;
            }
        }
        let Some(ch) = s[abs..].chars().next() else {
            break;
        };
        search = abs + ch.len_utf8();
    }
    false
}

/// `m\.\w+\.(com|net|cc)`：`\w` 按 ECMAScript ASCII 口径。
fn has_m_domain(s: &str) -> bool {
    let b = s.as_bytes();
    let len = b.len();
    let mut i = 0usize;
    while i + 2 < len {
        if b[i] == b'm' && b[i + 1] == b'.' {
            let mut j = i + 2;
            let word_start = j;
            while j < len && is_ascii_word(b[j]) {
                j += 1;
            }
            if j > word_start && j < len && b[j] == b'.' {
                let t = &b[j + 1..];
                if t.starts_with(b"com") || t.starts_with(b"net") || t.starts_with(b"cc") {
                    return true;
                }
            }
        }
        i += 1;
    }
    false
}

fn ad_match(s: &str) -> bool {
    if ad_contains_any(s) {
        return true;
    }
    if has_weiren_click(s) {
        return true;
    }
    if has_m_domain(s) {
        return true;
    }
    if s.contains("http://") || s.contains("https://") || s.contains("www.") {
        return true;
    }
    false
}

const CONTROL_EXACT: &[&str] = &[
    "字体", "字号", "字体大小", "字色", "颜色", "背景", "背景色", "护眼", "护眼色", "亮度", "宽度",
    "行距", "排版", // ①
    "滚屏", "滚屏速度", "翻页", "翻页速度", "自动滚屏", "自动翻页", "阅读设置", "阅读模式", // ②
    "默认", "大", "中", "小", "特大", "日间", "夜间", "白天", "黑夜", "简约", "仿真", // ③
    "加入书架", "投推荐票", "求月票", "打赏", "举报", "章节报错", // ④
];

fn control_match(s: &str) -> bool {
    CONTROL_EXACT.contains(&s)
}

#[inline]
fn is_punct(c: char) -> bool {
    matches!(
        c,
        '，' | '。' | '！' | '？' | '；' | '：' | '、' | '…' | '—' | '～' | '“' | '”' | '‘' | '’'
            | '（' | '）' | '《' | '》'
    )
}

#[derive(Default, Debug, Clone, Copy, PartialEq, Eq)]
pub struct QualityCounts {
    pub n: u64,
    pub total: u64,
    pub short: u64,
    pub nav_hit: u64,
    pub punct_count: u64,
    pub uniq: u64,
    pub ad_hit: u64,
    pub ctrl_hit: u64,
}

/// 输入为 NUL 分隔的原始段落；按 Dart `trim()` 后过滤空串再统计。
pub fn judge_counts(input: &str) -> QualityCounts {
    let mut c = QualityCounts::default();
    let mut uniq: HashSet<&str> = HashSet::new();
    for raw in input.split('\0') {
        let p = trim_dart(raw);
        if p.is_empty() {
            continue;
        }
        c.n += 1;
        let len_u16 = p.encode_utf16().count() as u64;
        c.total += len_u16;
        if len_u16 <= 5 {
            c.short += 1;
        }
        if len_u16 <= 12 && nav_match(p) {
            c.nav_hit += 1;
        }
        c.punct_count += p.chars().filter(|&ch| is_punct(ch)).count() as u64;
        if uniq.insert(p) {
            c.uniq += 1;
        }
        if len_u16 <= 45 && ad_match(p) {
            c.ad_hit += 1;
        }
        if len_u16 <= 10 && control_match(p) {
            c.ctrl_hit += 1;
        }
    }
    c
}

/// # Safety
/// `in_ptr/in_len` 描述有效输入内存，`out_ptr` 指向 8 个可写 `u64`。
#[no_mangle]
pub unsafe extern "C" fn han_article_quality(
    in_ptr: *const u8,
    in_len: usize,
    out_ptr: *mut u64,
) -> i32 {
    if out_ptr.is_null() {
        return 0;
    }
    if in_len > 0 && in_ptr.is_null() {
        return 0;
    }
    let bytes: &[u8] = if in_len == 0 {
        &[]
    } else {
        slice::from_raw_parts(in_ptr, in_len)
    };
    let Ok(input) = std::str::from_utf8(bytes) else {
        return 0;
    };
    let c = judge_counts(input);
    let vals = [
        c.n,
        c.total,
        c.short,
        c.nav_hit,
        c.punct_count,
        c.uniq,
        c.ad_hit,
        c.ctrl_hit,
    ];
    for (i, v) in vals.iter().enumerate() {
        unsafe {
            std::ptr::write_unaligned(out_ptr.add(i), *v);
        }
    }
    1
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn counts_basic() {
        let c = judge_counts("上一章\0目录\0这是正文，带标点。\0这是正文，带标点。\0m.xx.com\0字体");
        assert_eq!(c.n, 6);
        assert_eq!(c.nav_hit, 2);
        assert_eq!(c.ad_hit, 1);
        assert_eq!(c.ctrl_hit, 1);
        assert_eq!(c.uniq, 5);
    }

    #[test]
    fn regex_edge_cases() {
        assert!(ad_match("未完待续x点击"));
        assert!(!ad_match("未完待续\n点击"));
        assert!(ad_match("am.x.net"));
        assert!(!ad_match("am..com"));
        assert!(nav_match("目录后面还有字"));
        assert!(!nav_match("首页推荐"));
    }
}