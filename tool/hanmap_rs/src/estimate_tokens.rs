//! AI 上下文 token 粗估（Rust 实现）——与 Dart
//! `ContextCompactor.estimateTokens` 逐字对齐。
//!
//! 每轮对话都要扫描全部历史消息（含大段工具结果）来规划压缩/截断；
//! Dart 侧按 UTF-16 码元逐位判断，这里直接按 UTF-8 码点扫一遍：
//!   * 宽字符（CJK / 韩 / 日 / 兼容 / 全角）记 1 token；
//!   * 其余码点（含空格、ASCII、emoji 等）按 3.6 字符 ≈ 1 token，
//!     最后整体向上取整：`cjk + ceil(other / 3.6)`。
//!
//! 口径说明：Dart 把代理对合成一个码点、未配对代理按一个码元计；经
//! `utf8.encode` 后前者是一个 4 字节码点、后者是 U+FFFD，两者在 Rust 侧
//! 都落入「非宽字符」分支，计数与 Dart 完全一致。

/// 纯 Rust 入口：返回估算 token 数。
pub fn estimate_tokens_impl(text: &str) -> i64 {
    if text.is_empty() {
        return 0;
    }
    let mut cjk = 0i64;
    let mut other = 0i64;
    for ch in text.chars() {
        let r = ch as u32;
        let wide = (0x2E80..=0x9FFF).contains(&r) // CJK
            || (0xAC00..=0xD7AF).contains(&r) // 韩
            || (0x3040..=0x30FF).contains(&r) // 日
            || (0xF900..=0xFAFF).contains(&r) // 兼容汉字
            || (0xFF00..=0xFFEF).contains(&r); // 全角标点
        if wide {
            cjk += 1;
        } else {
            other += 1;
        }
    }
    // 与 Dart `(other / 3.6).ceil()` 使用同一 IEEE-754 双精度除法，
    // 边界值（如 other = 18 的倍数）结果逐位一致。
    cjk + ((other as f64) / 3.6).ceil() as i64
}

/// 估算一段 UTF-8 文本的 token 数。
///
/// 返回 `-1` 表示输入非法（空指针带非零长度 / 非法 UTF-8），宿主回落 Dart。
///
/// # Safety
/// `ptr`/`len` 描述一段有效内存；`len == 0` 时 `ptr` 可为任意值。
#[no_mangle]
pub unsafe extern "C" fn han_estimate_tokens(ptr: *const u8, len: usize) -> i64 {
    if len == 0 {
        return 0;
    }
    if ptr.is_null() {
        return -1;
    }
    let bytes = std::slice::from_raw_parts(ptr, len);
    match std::str::from_utf8(bytes) {
        Ok(text) => estimate_tokens_impl(text),
        Err(_) => -1,
    }
}