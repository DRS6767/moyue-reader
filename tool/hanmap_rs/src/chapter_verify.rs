//! 逐章核对（`lib/assistant/search/chapter_verify.dart`）的 Rust 原生扫描。
//!
//! Dart 侧 `countChapterChars` / `verifyChapter` 每章都要把整章按 `[\r\n]+`
//! 切行、逐行 `trim()` + 去空白 + 查残章词，再对全文 `_squeeze` 一次；全量抓
//! 800 章就是反复切分 3000 字正文。这里用**单次扫描**同时算出：
//!   · `chars`：`countChapterChars(text)`（去掉纯空白行与残章行后的非空白码元数）；
//!   · `plain_len`：`_squeeze(text).length`（全文去掉 ECMAScript `\s` 后的码元数）；
//!   · `paras`：非空且非残章行的行数（`verifyChapter` 的 `paras.length`）；
//!   · `residue_idx`：`kResidueWords` 里第一个出现在全文中的词下标（1 基；0 无）。
//!     `kResidueShortChars` 是 600，`plain_len >= 600` 时 Dart 不会看残章词，
//!     这里也跳过扫描，省掉 13 次全文查找。
//!
//! 语义必须与 Dart 版本逐字等价：
//!   · 长度口径是 **UTF-16 码元**（Dart `String.length`），非 BMP 字符算 2；
//!   · Dart `String.trim()` 的空白集（`is_dart_space`）与 ECMAScript `\s`
//!     （`is_js_space`）不同：前者含 U+0085，后者不含 —— 与 `go_clean.rs` 同口径；
//!   · 残章词列表与 Dart `kResidueWords` 保持一致（改一处必须同步另一处）；
//!   · 行切分按单个 `\r` / `\n` 逐个切（连续分隔符会产生空段，空段直接跳过），
//!     与 `RegExp(r'[\r\n]+')` 的效果一致。
//!
//! 导出 `han_chapter_scan(ptr,len,out)`：成功返回 1 并写 4 个 little-endian u32；
//! 失败（非法 UTF-8 / 空指针）返回 0，调用方回落 Dart 实现。

/// 与 Dart `chapter_verify.dart` 的 `kResidueWords` 同序同词。
pub const RESIDUE_WORDS: [&str; 13] = [
    "本章未完",
    "请点下一页",
    "点击下一页继续",
    "继续阅读请",
    "本章尚未完结",
    "订阅后阅读",
    "VIP章节",
    "请支持作者",
    "购买后",
    "登录后阅读",
    "章节内容加载中",
    "正在手打中",
    "请记住本站",
];

/// 与 Dart 侧 `kResidueShortChars` 一致：长于此值的长章不查残章词。
const RESIDUE_SHORT_CHARS: u32 = 600;

/// Dart `String.trim()` 认定的空白集合（与 speech.rs / htmltext.rs / go_clean.rs 一致）。
#[inline]
fn is_dart_space(c: char) -> bool {
    matches!(
        c as u32,
        0x20 | 0x09..=0x0D | 0x85 | 0xA0 | 0x1680 | 0x2000..=0x200A | 0x2028 | 0x2029 | 0x202F
            | 0x205F | 0x3000 | 0xFEFF
    )
}

/// ECMAScript `\s` 空白集合（Dart RegExp 实测：不含 U+0085）。
#[inline]
fn is_js_space(c: char) -> bool {
    matches!(
        c as u32,
        0x20 | 0x09..=0x0D | 0xA0 | 0x1680 | 0x2000..=0x200A | 0x2028 | 0x2029 | 0x202F | 0x205F
            | 0x3000 | 0xFEFF
    )
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ChapterScan {
    /// `countChapterChars(text)`。
    pub chars: u32,
    /// `_squeeze(text).length`（全文去 `\s`）。
    pub plain_len: u32,
    /// 非空且非残章行的行数。
    pub paras: u32,
    /// `kResidueWords` 第一个命中词下标 + 1；0 = 未命中（或 `plain_len >= 600`）。
    pub residue_idx: u32,
}

pub fn scan_chapter(text: &str) -> ChapterScan {
    let mut chars: usize = 0;
    let mut paras: usize = 0;

    for raw in text.split(|c| c == '\r' || c == '\n') {
        let t = raw.trim_matches(is_dart_space);
        if t.is_empty() {
            continue;
        }
        // `_isResidueLine`：只对短行查残章词；先算 UTF-16 码元数（>40 直接跳过）。
        let mut t_len: usize = 0;
        for ch in t.chars() {
            t_len += ch.len_utf16();
            if t_len > 40 {
                break;
            }
        }
        if t_len <= 40 && RESIDUE_WORDS.iter().any(|w| t.contains(w)) {
            continue;
        }
        paras += 1;
        for ch in raw.chars() {
            if !is_js_space(ch) {
                chars += ch.len_utf16();
            }
        }
    }

    let mut plain_len: usize = 0;
    for ch in text.chars() {
        if !is_js_space(ch) {
            plain_len += ch.len_utf16();
        }
    }

    // 与 Dart 侧一致：只有短章才可能查残章词（verifyChapter 在 plain < 600 时才查）。
    let residue_idx = if plain_len < RESIDUE_SHORT_CHARS as usize {
        RESIDUE_WORDS
            .iter()
            .position(|w| text.contains(w))
            .map(|i| i as u32 + 1)
            .unwrap_or(0)
    } else {
        0
    };

    ChapterScan {
        chars: chars.min(u32::MAX as usize) as u32,
        plain_len: plain_len.min(u32::MAX as usize) as u32,
        paras: paras.min(u32::MAX as usize) as u32,
        residue_idx,
    }
}

/// 逐章核对扫描的 C ABI：`out` 写 4 个 u32（chars / plain_len / paras / residue_idx）。
///
/// # Safety
/// `(ptr,len)` 描述一段有效 UTF-8（`len==0` 时 `ptr` 可为空）；`out` 至少可写 4 个 u32。
#[no_mangle]
pub unsafe extern "C" fn han_chapter_scan(
    ptr: *const u8,
    len: usize,
    out: *mut u32,
) -> i32 {
    if out.is_null() {
        return 0;
    }
    let bytes: &[u8] = if len == 0 {
        &[]
    } else if ptr.is_null() {
        return 0;
    } else {
        std::slice::from_raw_parts(ptr, len)
    };
    let Ok(text) = std::str::from_utf8(bytes) else {
        return 0;
    };
    let s = scan_chapter(text);
    *out = s.chars;
    *out.add(1) = s.plain_len;
    *out.add(2) = s.paras;
    *out.add(3) = s.residue_idx;
    1
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn counts_whitespace_and_residue_lines() {
        let s = scan_chapter("他 说：\n\n「 你 来了 。」\n\n　她点头。");
        assert_eq!(s.chars, 13);
        assert_eq!(s.plain_len, 13);
        assert_eq!(s.paras, 3);

        let s = scan_chapter("他说。\n请记住本站域名\n她笑。");
        assert_eq!(s.chars, 6);
        // plain_len 统计整章去空白后的 UTF-16 码元（含水印行）；chars 才排除残章行。
        assert_eq!(s.plain_len, 13);
        assert_eq!(s.paras, 2);
        assert_eq!(s.residue_idx, 13);
    }

    #[test]
    fn matches_dart_utf16_and_whitespace_sets() {
        assert_eq!(scan_chapter("😀😀").chars, 4);
        // U+0085：Dart trim 认它是空白，但 ECMAScript \s 不认 → 算字符。
        assert_eq!(scan_chapter("A\u{0085}B").chars, 3);
        // BOM / 全角空格：两边都不算。
        assert_eq!(scan_chapter("\u{feff}中\u{3000}文").chars, 2);
        // 残章词只在短章里返回 index（长章不扫）。
        let long = "字。".repeat(400);
        assert_eq!(scan_chapter(&long).residue_idx, 0);
        assert_eq!(scan_chapter("订阅后阅读\n第二段正文。").residue_idx, 6);
    }
}
