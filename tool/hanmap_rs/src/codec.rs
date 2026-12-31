//! 通用编解码：`decode_b64`（严格对齐 Dart `base64Decode`：标准/URL 两种
//! 字母表、必须 4 字节对齐且 padding / 末尾未用位规范；空串成功返回 0 字节）。
//!
//! v1.35.25 回退：原先导出的 `han_b64_decode` / `han_gzip_decompress` 在 wasm
//! 实测不如桌面 Dart 原生实现（128KB Base64 2.44ms vs 1.46ms；gzip 0.82ms
//! vs 0.27ms），已删除导出，Dart 侧改回 `dart:convert` / `dart:io`。
//! `decode_b64` 仍被 `jm.rs` / `api_content.rs` 内部复用，保留。

#[inline]
fn b64val(c: u8) -> Option<u8> {
    match c {
        b'A'..=b'Z' => Some(c - b'A'),
        b'a'..=b'z' => Some(c - b'a' + 26),
        b'0'..=b'9' => Some(c - b'0' + 52),
        b'+' | b'-' => Some(62),
        b'/' | b'_' => Some(63),
        _ => None,
    }
}

pub(crate) fn decode_b64(input: &[u8]) -> Option<Vec<u8>> {
    if input.is_empty() {
        return Some(Vec::new());
    }
    if input.len() % 4 != 0 {
        return None;
    }
    let chunks = input.len() / 4;
    let mut out = Vec::with_capacity(chunks * 3);
    for (ci, chunk) in input.chunks_exact(4).enumerate() {
        let is_last = ci + 1 == chunks;
        let c0 = b64val(chunk[0])?;
        let c1 = b64val(chunk[1])?;
        if chunk[2] == b'=' {
            if !is_last || chunk[3] != b'=' {
                return None;
            }
            // 校验末尾未使用的 4 位必须为 0（与 Dart 一样拒绝非规范编码）。
            if (c1 & 0x0f) != 0 {
                return None;
            }
            out.push((c0 << 2) | (c1 >> 4));
            continue;
        }
        let c2 = b64val(chunk[2])?;
        if chunk[3] == b'=' {
            if !is_last {
                return None;
            }
            if (c2 & 0x03) != 0 {
                return None;
            }
            out.push((c0 << 2) | (c1 >> 4));
            out.push(((c1 & 0x0f) << 4) | (c2 >> 2));
            continue;
        }
        let c3 = b64val(chunk[3])?;
        out.push((c0 << 2) | (c1 >> 4));
        out.push(((c1 & 0x0f) << 4) | (c2 >> 2));
        out.push(((c2 & 0x03) << 6) | c3);
    }
    Some(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn base64_vectors_match_dart() {
        assert_eq!(decode_b64(b"").unwrap(), b"");
        assert_eq!(decode_b64(b"YQ==").unwrap(), b"a");
        assert_eq!(decode_b64(b"YWI=").unwrap(), b"ab");
        assert_eq!(decode_b64(b"YWJj").unwrap(), b"abc");
        assert_eq!(decode_b64(b"-_8=").unwrap(), vec![0xfb, 0xff]);
        assert_eq!(decode_b64(b"+/8=").unwrap(), vec![0xfb, 0xff]);
        assert!(decode_b64(b"YQ").is_none());
        assert!(decode_b64(b"YQ===").is_none());
        assert!(decode_b64(b"YR==").is_none());
        assert!(decode_b64(b"AAB=").is_none());
        assert!(decode_b64(b"==== ").is_none());
        assert!(decode_b64(b"Y Q==").is_none());
    }
}
