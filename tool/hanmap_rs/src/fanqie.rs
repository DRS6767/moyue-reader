//! 番茄小说请求签名（`lib/data/fanqie_sign.dart`）的 Rust 实现。
//!
//! 完整移植 `FqSign.signRequest`：
//!   - 查询串编码（`FqBytes.encodeQuery` 的 unreserved 口径）
//!   - 32 次重试的 SM3 分支判定（body md5 + khronos）
//!   - x-gorgon（MD5 + RC4 + 位变换）
//!   - x-helios（64 位扩散 + 块迭代 + base64）
//!   - x-medusa（f13 三路分支 + protobuf + xmxor + 自定义 AES-V3）
//!
//! 契约：固定 entropy 下输出必须与 Dart / JS golden 逐字节一致；不确定/非法输入
//! 返回 null，由 Dart 侧回落原实现。算法全部用 u32/u64 定宽算术与栈/小 Vec
//! 完成，零新增依赖，可编 wasm32-unknown-unknown（对拍脚本
//! `D:/tmp/verify_fanqie60.mjs`）。
//!
//! 输入/输出二进制格式（小端）：
//!   输入：
//!     i64 nowMillis
//!     8 × i64 entropy（EnvLaunch, EnvPID, NowSecs, MessageRandom,
//!                    Random, PackedRandom, GorgonRandom, HeliosRandom）
//!     str path / str deviceId / str versionName
//!     u32 pairCount, 每项 str key + str value
//!     u8 hasBody(0/1) + bytes body
//!   输出：u32 count=9，随后每项 u32 len + utf8 bytes：
//!     query, ticket, khronos, ladon, argus, gorgon, helios, medusa, stub

use crate::aes::sm3_digest;

include!("fanqie_tables.rs");

// ---------------------------------------------------------------------------
// 基础编码 / 哈希
// ---------------------------------------------------------------------------

pub(crate) fn md5(data: &[u8]) -> [u8; 16] {
    const S: [u32; 64] = [
        7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 5, 9, 14, 20, 5, 9, 14, 20, 5,
        9, 14, 20, 5, 9, 14, 20, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 6, 10,
        15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
    ];
    const K: [u32; 64] = [
        0xd76aa478, 0xe8c7b756, 0x242070db, 0xc1bdceee, 0xf57c0faf, 0x4787c62a, 0xa8304613,
        0xfd469501, 0x698098d8, 0x8b44f7af, 0xffff5bb1, 0x895cd7be, 0x6b901122, 0xfd987193,
        0xa679438e, 0x49b40821, 0xf61e2562, 0xc040b340, 0x265e5a51, 0xe9b6c7aa, 0xd62f105d,
        0x02441453, 0xd8a1e681, 0xe7d3fbc8, 0x21e1cde6, 0xc33707d6, 0xf4d50d87, 0x455a14ed,
        0xa9e3e905, 0xfcefa3f8, 0x676f02d9, 0x8d2a4c8a, 0xfffa3942, 0x8771f681, 0x6d9d6122,
        0xfde5380c, 0xa4beea44, 0x4bdecfa9, 0xf6bb4b60, 0xbebfbc70, 0x289b7ec6, 0xeaa127fa,
        0xd4ef3085, 0x04881d05, 0xd9d4d039, 0xe6db99e5, 0x1fa27cf8, 0xc4ac5665, 0xf4292244,
        0x432aff97, 0xab9423a7, 0xfc93a039, 0x655b59c3, 0x8f0ccc92, 0xffeff47d, 0x85845dd1,
        0x6fa87e4f, 0xfe2ce6e0, 0xa3014314, 0x4e0811a1, 0xf7537e82, 0xbd3af235, 0x2ad7d2bb,
        0xeb86d391,
    ];

    let mut msg = Vec::with_capacity(data.len() + 72);
    msg.extend_from_slice(data);
    let bit_len = (data.len() as u64).wrapping_mul(8);
    msg.push(0x80);
    while msg.len() % 64 != 56 {
        msg.push(0);
    }
    msg.extend_from_slice(&bit_len.to_le_bytes());

    let mut a0: u32 = 0x67452301;
    let mut b0: u32 = 0xefcdab89;
    let mut c0: u32 = 0x98badcfe;
    let mut d0: u32 = 0x10325476;
    for chunk in msg.chunks_exact(64) {
        let mut m = [0u32; 16];
        for i in 0..16 {
            m[i] = u32::from_le_bytes([
                chunk[i * 4],
                chunk[i * 4 + 1],
                chunk[i * 4 + 2],
                chunk[i * 4 + 3],
            ]);
        }
        let mut a = a0;
        let mut b = b0;
        let mut c = c0;
        let mut d = d0;
        for i in 0..64 {
            let (f, g);
            if i < 16 {
                f = (b & c) | (!b & d);
                g = i;
            } else if i < 32 {
                f = (d & b) | (!d & c);
                g = (5 * i + 1) % 16;
            } else if i < 48 {
                f = b ^ c ^ d;
                g = (3 * i + 5) % 16;
            } else {
                f = c ^ (b | !d);
                g = (7 * i) % 16;
            }
            let temp = d;
            d = c;
            c = b;
            let sum = a
                .wrapping_add(f)
                .wrapping_add(K[i])
                .wrapping_add(m[g]);
            b = b.wrapping_add(sum.rotate_left(S[i]));
            a = temp;
        }
        a0 = a0.wrapping_add(a);
        b0 = b0.wrapping_add(b);
        c0 = c0.wrapping_add(c);
        d0 = d0.wrapping_add(d);
    }
    let mut out = [0u8; 16];
    out[0..4].copy_from_slice(&a0.to_le_bytes());
    out[4..8].copy_from_slice(&b0.to_le_bytes());
    out[8..12].copy_from_slice(&c0.to_le_bytes());
    out[12..16].copy_from_slice(&d0.to_le_bytes());
    out
}

fn base64_encode(data: &[u8]) -> String {
    const T: &[u8; 64] =
        b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::with_capacity((data.len() + 2) / 3 * 4);
    let mut i = 0;
    while i + 3 <= data.len() {
        let n = ((data[i] as u32) << 16)
            | ((data[i + 1] as u32) << 8)
            | (data[i + 2] as u32);
        out.push(T[((n >> 18) & 63) as usize] as char);
        out.push(T[((n >> 12) & 63) as usize] as char);
        out.push(T[((n >> 6) & 63) as usize] as char);
        out.push(T[(n & 63) as usize] as char);
        i += 3;
    }
    let rem = data.len() - i;
    if rem == 1 {
        let n = (data[i] as u32) << 16;
        out.push(T[((n >> 18) & 63) as usize] as char);
        out.push(T[((n >> 12) & 63) as usize] as char);
        out.push('=');
        out.push('=');
    } else if rem == 2 {
        let n = ((data[i] as u32) << 16) | ((data[i + 1] as u32) << 8);
        out.push(T[((n >> 18) & 63) as usize] as char);
        out.push(T[((n >> 12) & 63) as usize] as char);
        out.push(T[((n >> 6) & 63) as usize] as char);
        out.push('=');
    }
    out
}

fn hex_lower(data: &[u8]) -> String {
    const H: &[u8; 16] = b"0123456789abcdef";
    let mut out = String::with_capacity(data.len() * 2);
    for &b in data {
        out.push(H[((b >> 4) & 15) as usize] as char);
        out.push(H[(b & 15) as usize] as char);
    }
    out
}

fn hex_upper(data: &[u8]) -> String {
    const H: &[u8; 16] = b"0123456789ABCDEF";
    let mut out = String::with_capacity(data.len() * 2);
    for &b in data {
        out.push(H[((b >> 4) & 15) as usize] as char);
        out.push(H[(b & 15) as usize] as char);
    }
    out
}

fn hex_decode(s: &str) -> Vec<u8> {
    fn nibble(c: u8) -> u8 {
        match c {
            b'0'..=b'9' => c - b'0',
            b'a'..=b'f' => c - b'a' + 10,
            b'A'..=b'F' => c - b'A' + 10,
            _ => 0,
        }
    }
    let b = s.as_bytes();
    let mut out = Vec::with_capacity(b.len() / 2);
    let mut i = 0;
    while i + 1 < b.len() {
        out.push((nibble(b[i]) << 4) | nibble(b[i + 1]));
        i += 2;
    }
    out
}

#[inline]
fn le32(value: u32) -> [u8; 4] {
    value.to_le_bytes()
}

#[inline]
fn be32(value: u32) -> [u8; 4] {
    value.to_be_bytes()
}

#[inline]
fn read_u32_le(b: &[u8], off: usize) -> u32 {
    u32::from_le_bytes([b[off], b[off + 1], b[off + 2], b[off + 3]])
}

#[inline]
fn read_u64_le(b: &[u8], off: usize) -> u64 {
    u64::from_le_bytes([
        b[off],
        b[off + 1],
        b[off + 2],
        b[off + 3],
        b[off + 4],
        b[off + 5],
        b[off + 6],
        b[off + 7],
    ])
}

#[inline]
fn rol32(v: u32, n: u32) -> u32 {
    v.rotate_left(n & 31)
}

#[inline]
fn ror32(v: u32, n: u32) -> u32 {
    v.rotate_right(n & 31)
}

#[inline]
fn ror64(v: u64, n: u32) -> u64 {
    v.rotate_right(n & 63)
}

// ---------------------------------------------------------------------------
// f13 / branch
// ---------------------------------------------------------------------------

fn get_iv(mut value: u32, data: &[u8]) -> u32 {
    for (i, &b) in data.iter().enumerate() {
        let b = b as u32;
        if (i & 1) == 0 {
            value = (value >> 4) ^ value ^ (value << 6) ^ b;
        } else {
            let inner = (value >> 7) ^ value ^ (b | (value << 12));
            value = !inner;
        }
    }
    value
}

fn sum_md5(data: &[u8]) -> u32 {
    let mut check: u32 = 0x20220420;
    for i in 0..12 {
        let temp;
        if (i & 1) == 0 {
            temp = (check >> 3) ^ check;
            check = (data[i] as u32) ^ (check << 7);
        } else {
            temp = (check >> 5) ^ check;
            check = !((data[i] as u32) | (check << 11));
        }
        check ^= temp;
    }
    (check | 4) ^ 0x01000000
}

fn branch_of(query: &[u8], body_md5: &[u8], ts: &[u8]) -> u32 {
    let mut iv = get_iv(0x20230928, query);
    iv = get_iv(iv, body_md5);
    iv = get_iv(iv, ts);
    let low = iv & 15;
    low - (((low * 171) >> 9) * 3)
}

fn expand_words(data: &[u8]) -> Vec<u32> {
    let mut di: Vec<u32> = Vec::with_capacity(128);
    let mut off = 0;
    while off + 4 <= data.len() && di.len() < 16 {
        di.push(u32::from_be_bytes([
            data[off],
            data[off + 1],
            data[off + 2],
            data[off + 3],
        ]));
        off += 4;
    }
    while di.len() < 16 {
        di.push(0);
    }
    let mut di0 = di[0];
    for i in 0..112 {
        let di1 = di[i + 1];
        let di14 = di[i + 14];
        let r1 = di1.rotate_left(14) ^ di1.rotate_left(25) ^ (di1 >> 3);
        let r2 = di14.rotate_left(13) ^ di14.rotate_left(15) ^ (di14 >> 10);
        let next = di0
            .wrapping_add(di[i + 9])
            .wrapping_add(r1)
            .wrapping_add(r2);
        di.push(next);
        di0 = di1;
    }
    di
}

fn mix_rounds(
    mut s: [u32; 8],
    rounds: &[u32; 11],
    di: &[u32],
    tt: &[u32],
    iv_v1: u32,
) -> [u32; 8] {
    let idx = |k: usize| rounds[k] as usize;
    for i in 0..rounds[0] {
        let base = iv_v1.wrapping_add(i);
        let w = di[(base & 127) as usize];
        let n1 = ((s[idx(3)] ^ s[idx(4)]) & s[idx(1)]) ^ s[idx(3)];
        let n2 = s[idx(1)].rotate_left(26)
            ^ s[idx(1)].rotate_left(21)
            ^ s[idx(1)].rotate_left(7);
        let n4 = w
            .wrapping_add(n1)
            .wrapping_add(n2)
            .wrapping_add(tt[(base & 63) as usize])
            .wrapping_add(s[idx(5)]);
        let n5 = s[idx(2)].rotate_left(30)
            ^ s[idx(2)].rotate_left(19)
            ^ s[idx(2)].rotate_left(10);
        let n6 = (s[idx(2)] & s[idx(6)]) | ((s[idx(2)] | s[idx(6)]) & s[idx(7)]);
        let n7 = n5.wrapping_add(n6);
        let old = s[idx(9)];
        let last = s[7];
        for j in (1..8).rev() {
            s[j] = s[j - 1];
        }
        s[0] = last;
        s[idx(10)] = n7.wrapping_add(n4);
        s[idx(8)] = old.wrapping_add(n4);
    }
    s
}

fn branch0_f13(
    query_sm3: &[u8],
    body_md5: &[u8],
    ts: &[u8],
    khronos: u32,
    iv_v0: u32,
) -> Vec<u8> {
    let iv_i = iv_v0.clamp(0, (BRANCH0_IV.len() - 1) as u32) as usize;
    let iv_v1 = BRANCH0_IV[iv_i];
    let count_v1 = iv_v1.wrapping_add(khronos).wrapping_add(1) & 255;
    let count_v2 = iv_v1.wrapping_add(khronos);
    let tt: Vec<u32> = BRANCH0_TT
        .iter()
        .map(|&v| ror32(v, count_v1))
        .collect();
    let n0 = count_v2.wrapping_add(2) & 7;
    let seed = [0xfa_u32, 0x45, 0x61, 0xd7];
    let mut pad = [0u8; 4];
    for i in 0..4 {
        let combined = seed[i] | (seed[i] << 8);
        pad[i] = (combined >> n0) as u8;
    }
    let mut data = Vec::with_capacity(64);
    data.extend_from_slice(query_sm3);
    data.extend_from_slice(body_md5);
    data.extend_from_slice(ts);
    data.extend_from_slice(&pad);
    data.extend_from_slice(&hex_decode("00000000000001a0"));
    let di = expand_words(&data);
    let mut init = [0u32; 8];
    for i in 0..8 {
        init[i] = ror32(BRANCH0_INIT[i], count_v2);
    }
    let rounds_i = iv_v0.clamp(0, (BRANCH0_ROUNDS.len() - 1) as u32) as usize;
    let d = mix_rounds(init, &BRANCH0_ROUNDS[rounds_i], &di, &tt, iv_v1);
    let mut ret = [0u8; 32];
    for i in 0..8 {
        let val = d[i].wrapping_add(init[i]);
        ret[i * 4..i * 4 + 4].copy_from_slice(&val.to_be_bytes());
    }
    for i in 0..16 {
        ret[i] ^= ret[16 + i];
    }
    let mut out = ret[0..16].to_vec();
    let sum = sum_md5(&ret[0..16]);
    out.extend_from_slice(&le32(sum));
    out
}

fn md5_v3_step(
    kind: u8,
    a: u32,
    b: u32,
    c: u32,
    d: u32,
    m: u32,
    shift: u32,
    constant: u32,
) -> u32 {
    let f = match kind {
        0 => (b & c) | (!b & d),
        1 => (b & d) | (c & !d),
        2 => b ^ c ^ d,
        _ => c ^ (b | !d),
    };
    let inner = a
        .wrapping_add(f)
        .wrapping_add(m)
        .wrapping_add(constant);
    b.wrapping_add(rol32(inner, shift))
}

fn md5_v3_run(
    kind: u8,
    shifts: &[u8; 16],
    offset: usize,
    a: &mut u32,
    b: &mut u32,
    c: &mut u32,
    d: &mut u32,
    m: &[u32; 16],
    sv: &[u32],
    orders: &[u8],
) {
    for i in 0..16 {
        let phase = i & 3;
        let w = m[orders[offset + i] as usize];
        let k = sv[offset + i];
        let shift = shifts[i] as u32;
        match phase {
            0 => *a = md5_v3_step(kind, *a, *b, *c, *d, w, shift, k),
            1 => *d = md5_v3_step(kind, *d, *a, *b, *c, w, shift, k),
            2 => *c = md5_v3_step(kind, *c, *d, *a, *b, w, shift, k),
            _ => *b = md5_v3_step(kind, *b, *c, *d, *a, w, shift, k),
        }
    }
}

fn md5_sum_v3(
    message: &[u8],
    count_v2: u32,
    orders: &[u8],
    count_v1: u32,
) -> Vec<u8> {
    let mut sv = [0u32; 64];
    for i in 0..64 {
        sv[i] = ror32(BRANCH2_SV[i], count_v1);
    }
    let start = [
        ror32(0x79e0f2fb, count_v2),
        ror32(0xc8b52570, count_v2),
        ror32(0xebc2f8cd, count_v2),
        ror32(0x7c104d93, count_v2),
    ];
    let end_count = count_v2.wrapping_add(6) & 255;
    let end = [
        ror32(0x19be4866, end_count),
        ror32(0xe85986b4, end_count),
        ror32(0xe19b326e, end_count),
        ror32(0x71d1d7d4, end_count),
    ];
    let mut m = [0u32; 16];
    for i in 0..16 {
        if i * 4 + 4 <= message.len() {
            m[i] = read_u32_le(message, i * 4);
        }
    }
    let mut a = start[0];
    let mut b = start[1];
    let mut c = start[2];
    let mut d = start[3];

    let s0: [u8; 16] = [7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22];
    let s1: [u8; 16] = [5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20];
    let s2: [u8; 16] = [4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23];
    let s3: [u8; 16] = [6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21];
    md5_v3_run(0, &s0, 0, &mut a, &mut b, &mut c, &mut d, &m, &sv, orders);
    md5_v3_run(1, &s1, 16, &mut a, &mut b, &mut c, &mut d, &m, &sv, orders);
    md5_v3_run(2, &s2, 32, &mut a, &mut b, &mut c, &mut d, &m, &sv, orders);
    md5_v3_run(3, &s3, 48, &mut a, &mut b, &mut c, &mut d, &m, &sv, orders);

    let mut words = Vec::with_capacity(20);
    for i in 0..4 {
        let (sum, e) = match i {
            0 => (start[0].wrapping_add(a), end[0]),
            1 => (start[1].wrapping_add(b), end[1]),
            2 => (start[2].wrapping_add(c), end[2]),
            _ => (start[3].wrapping_add(d), end[3]),
        };
        words.extend_from_slice(&le32(sum ^ e));
    }
    let sum = sum_md5(&words);
    words.extend_from_slice(&le32(sum));
    words
}

fn branch2_f13(
    iv: u32,
    query_sm3: &[u8],
    body_md5: &[u8],
    ts: &[u8],
    khronos: u32,
) -> Vec<u8> {
    let v = (iv & 13) * 86;
    let iv_v0 = (((v >> 15) & 255) + ((v >> 8) & 255)) & 0xffffffff;
    let n1s = [
        0x8980f29b_u32,
        0xeb549c7f,
        0xb08726db,
        0xd40cb5e6,
        0xe8f559e4,
    ];
    let n1 = n1s[iv_v0.clamp(0, (n1s.len() - 1) as u32) as usize];
    let count_v1 = n1.wrapping_add(khronos).wrapping_add(1) & 255;
    let count_v2 = n1.wrapping_add(khronos);
    let shift = count_v2.wrapping_add(5) & 7;
    let seed = [0x84_u32, 0x96, 0x77, 0x9d, 0xd4, 0x15, 0x0b, 0xf8];
    let mut pad = [0u8; 8];
    for i in 0..8 {
        let combined = seed[i] | (seed[i] << 8);
        pad[i] = (combined >> shift) as u8;
    }
    let mut input = Vec::with_capacity(64);
    input.extend_from_slice(query_sm3);
    input.extend_from_slice(body_md5);
    input.extend_from_slice(ts);
    input.extend_from_slice(&pad);
    input.extend_from_slice(&hex_decode("a0010000"));
    let begin = (iv_v0 << 6) as usize;
    let all = &BRANCH2_ORDERS_BYTES;
    if begin + 64 > all.len() {
        return Vec::new();
    }
    md5_sum_v3(&input, count_v2, &all[begin..begin + 64], count_v1)
}

fn hash_f13(query_sm3: &[u8], body_md5: &[u8], ts: &[u8], khronos: u32) -> Vec<u8> {
    let mut iv = get_iv(0x20230928, query_sm3);
    iv = get_iv(iv, body_md5);
    iv = get_iv(iv, ts);
    let low = iv & 15;
    let iv_v0 = (low * 171) >> 9;
    let branch = low.wrapping_sub(iv_v0.wrapping_mul(3));
    if branch == 2 {
        return branch2_f13(iv, query_sm3, body_md5, ts, khronos);
    }
    if branch != 0 {
        let mut summed = Vec::with_capacity(query_sm3.len() + body_md5.len());
        summed.extend_from_slice(query_sm3);
        summed.extend_from_slice(body_md5);
        let mut out = query_sm3[0..16].to_vec();
        out.extend_from_slice(body_md5);
        out.extend_from_slice(&le32(sum_md5(&summed)));
        return out;
    }
    branch0_f13(query_sm3, body_md5, ts, khronos, iv_v0)
}

// ---------------------------------------------------------------------------
// gorgon / helios
// ---------------------------------------------------------------------------

fn rc4(data: &[u8], key: &[u8]) -> Vec<u8> {
    let mut s = [0u8; 256];
    for i in 0..256 {
        s[i] = i as u8;
    }
    let mut j: u8 = 0;
    for i in 0..256 {
        j = j.wrapping_add(s[i]).wrapping_add(key[i % key.len()]);
        // 对齐 Dart `_rc4Gorgon`：KSA 只做 s[i] = s[j]（不是互换）。
        s[i] = s[j as usize];
    }
    let mut out = vec![0u8; data.len()];
    let mut i: u8 = 0;
    j = 0;
    for n in 0..data.len() {
        i = i.wrapping_add(1);
        let x = s[i as usize];
        j = j.wrapping_add(x);
        let y = s[j as usize];
        s[i as usize] = y;
        out[n] = data[n] ^ s[y.wrapping_add(y) as usize];
    }
    out
}

fn x_gorgon(query: &str, body_md5: &[u8; 16], khronos: u32, random: u32) -> String {
    let query_md5 = md5(query.as_bytes());
    let r = random;
    let mut input = [0u8; 20];
    input[0..4].copy_from_slice(&query_md5[0..4]);
    input[4..8].copy_from_slice(&body_md5[0..4]);
    // 8..12 already zero
    input[12..16].copy_from_slice(&le32(GORGON_SDK_VERSION));
    input[16..20].copy_from_slice(&be32(khronos));
    let key = [0x4a_u8, 0x40, 0x16, ((r >> 8) & 255) as u8, 0x47, 0x6c, 0x01, (r & 255) as u8];
    let mut out = rc4(&input, &key);
    let n = out.len();
    for i in 0..n {
        let value = out[i];
        let swapped = value.rotate_left(4);
        let next = if i + 1 < n { out[i + 1] } else { out[0] };
        let br = (next ^ swapped).reverse_bits();
        out[i] = !(br ^ 20);
    }
    let mut result = Vec::with_capacity(6 + n);
    result.extend_from_slice(&[0x84, 0x04, (r & 255) as u8, ((r >> 8) & 255) as u8, 0x40, 0x01]);
    result.extend_from_slice(&out);
    hex_lower(&result)
}

fn diffuse(words: &[u64; 4]) -> Vec<u64> {
    let mut table = Vec::with_capacity(35);
    table.push(words[0]);
    let mut b0 = words[0];
    let mut b8 = words[1];
    let mut queue = vec![words[2], words[3]];
    for i in 0..34u64 {
        let mut x8 = ror64(b8, 8).wrapping_add(b0) ^ i;
        queue.push(x8);
        x8 ^= ror64(b0, 61);
        table.push(x8);
        b0 = x8;
        b8 = queue.remove(0);
    }
    table
}

fn helios_pad(khronos: u32) -> Vec<u8> {
    let text = format!("{}-{}-{}", khronos, CHANNEL_ID, APP_ID);
    let b = text.as_bytes();
    let fill = (16 - (b.len() % 16)) as u8;
    let size = ((b.len() + 1 + 15) / 16) * 16;
    let mut out = vec![fill; size];
    out[0..b.len()].copy_from_slice(b);
    out
}

fn assemble_helios(khronos: u32, random: u32) -> String {
    let r = random;
    let mut seed = Vec::with_capacity(4 + APP_ID.len());
    seed.extend_from_slice(&le32(r));
    seed.extend_from_slice(APP_ID.as_bytes());
    let digest = md5(&seed);
    let ascii = hex_lower(&digest).into_bytes();
    let mut words = [0u64; 4];
    for i in 0..4 {
        words[i] = read_u64_le(&ascii, i * 8);
    }
    let table = diffuse(&words);
    let padded = helios_pad(khronos);
    let mut output = Vec::with_capacity(padded.len());
    for chunk in padded.chunks_exact(16) {
        let mut a = read_u64_le(chunk, 0);
        let mut b = read_u64_le(chunk, 8);
        for &t in table.iter().take(34) {
            b = t ^ a.wrapping_add(ror64(b, 8));
            a = b ^ ror64(a, 61);
        }
        output.extend_from_slice(&a.to_le_bytes());
        output.extend_from_slice(&b.to_le_bytes());
    }
    let mut all = Vec::with_capacity(4 + output.len());
    all.extend_from_slice(&le32(r));
    all.extend_from_slice(&output);
    base64_encode(&all)
}

// ---------------------------------------------------------------------------
// protobuf 小工具（与 Dart _proto* 逐字节对齐）
// ---------------------------------------------------------------------------

fn put_varint(out: &mut Vec<u8>, mut v: u64) {
    while v > 127 {
        out.push(((v & 127) | 128) as u8);
        v >>= 7;
    }
    out.push(v as u8);
}

fn put_key(out: &mut Vec<u8>, tag: u32, wire: u32) {
    put_varint(out, ((tag << 3) | wire) as u64);
}

fn put_bytes(out: &mut Vec<u8>, tag: u32, body: &[u8]) {
    if body.is_empty() {
        return;
    }
    put_key(out, tag, 2);
    put_varint(out, body.len() as u64);
    out.extend_from_slice(body);
}

fn put_string(out: &mut Vec<u8>, tag: u32, s: &str) {
    put_bytes(out, tag, s.as_bytes());
}

fn put_sint(out: &mut Vec<u8>, tag: u32, value: i64) {
    put_key(out, tag, 0);
    let u = value as u64;
    let zz = if value < 0 {
        u.wrapping_shl(1) ^ u64::MAX
    } else {
        u.wrapping_shl(1)
    };
    put_varint(out, zz);
}

fn put_float(out: &mut Vec<u8>, tag: u32, value: f64) {
    put_key(out, tag, 5);
    out.extend_from_slice(&(value as f32).to_le_bytes());
}

// ---------------------------------------------------------------------------
// xmxor / Medusa AES-V3 / medusa
// ---------------------------------------------------------------------------

fn xmxor(data: &[u8], key: &[u8]) -> Vec<u8> {
    let n = data.len();
    let mut encoded = vec![0u8; n];
    for i in 0..n {
        let at = (i * 4) & 28;
        let d0 = key[at];
        let d1 = key[at + 1];
        let mut d2 = data[i].rotate_left(4).wrapping_add(d0);
        d2 = (!d2) ^ d1;
        d2 = d2.rotate_left(3);
        d2 = d2.wrapping_add(d1);
        d2 ^= d0;
        encoded[n - i - 1] = !d2;
    }
    if n < 2 {
        return encoded;
    }
    let last = encoded[n - 1] ^ encoded[n - 2];
    let first = encoded[0];
    encoded[0] = (!last).wrapping_add(first);
    encoded[1] = (encoded[0] ^ encoded[n - 1] ^ 254).wrapping_add(encoded[1]);
    let shifted = encoded[1].rotate_left(3);
    let fix2 = last.wrapping_sub(first) ^ (shifted ^ 2);
    if n < 3 {
        return encoded;
    }
    encoded[2] = encoded[2].wrapping_add(fix2);
    if n > 4 {
        for i in 0..n - 4 {
            let sh = encoded[i + 2].rotate_left(3);
            let temp = sh ^ encoded[i + 1] ^ ((i + 3) as u8);
            encoded[i + 3] = (!temp).wrapping_add(encoded[i + 3]);
        }
    }
    encoded[n - 1] ^= encoded[n - 2];
    let mut sum: u32 = 0;
    for i in 1..n {
        sum = sum.wrapping_add(encoded[i] as u32);
    }
    encoded[0] = (encoded[0] ^ encoded[1]).wrapping_add((sum & 0xff) as u8);
    encoded
}

fn key_hash(sign_key: &[u8], random: u32) -> ([u8; 32], [u8; 4]) {
    let r = random;
    let mut msg = Vec::with_capacity(sign_key.len() * 2 + 4);
    msg.extend_from_slice(sign_key);
    msg.extend_from_slice(&le32(r));
    msg.extend_from_slice(sign_key);
    let hash = sm3_digest(&msg);
    let d1 = (r >> 16) & 255;
    let mut d2 = ((d1 << 11) | (r >> 24)) & 0xffffffff;
    d2 ^= d1 >> 5;
    d2 ^= d1;
    d2 = !d2;
    (hash, le32(d2))
}

struct AesV3 {
    sbox: [u8; 256],
    con2: [u8; 4],
    order: [u8; 16],
    keys: [[u8; 4]; 12],
}

fn expand_aes(key: &[u8; 16], word: usize, sbox: &[u8; 256]) -> [[u8; 4]; 12] {
    let init = AES_INIT_WORD[word];
    let le = le32(init);
    let mut initial = [0u8; 16];
    for i in 0..4 {
        for j in 0..4 {
            initial[i * 4 + j] = le[j];
        }
    }
    let mut expanded = [0u8; 48];
    for i in 0..16 {
        expanded[i] = initial[i] ^ key[i];
    }
    let mut rounds: u32 = 8;
    for i in 4..12 {
        let at = 4 * (i - 1);
        let mut a = expanded[at];
        let mut b = expanded[at + 1];
        let mut c = expanded[at + 2];
        let mut d = expanded[at + 3];
        if (i & 3) == 0 {
            let old_a = a;
            let t = (((init >> (rounds & 24)) ^ (sbox[b as usize] as u32)) & 255) as u8;
            b = sbox[c as usize];
            c = sbox[d as usize];
            d = sbox[old_a as usize];
            a = t;
        }
        rounds = rounds.wrapping_add(2);
        expanded[at + 4] = a ^ expanded[at - 12];
        expanded[at + 5] = b ^ expanded[at - 11];
        expanded[at + 6] = c ^ expanded[at - 10];
        expanded[at + 7] = d ^ expanded[at - 9];
    }
    let mut keys = [[0u8; 4]; 12];
    for i in 0..12 {
        keys[i].copy_from_slice(&expanded[i * 4..i * 4 + 4]);
    }
    keys
}

fn new_aes_v3(key: &[u8; 16], khronos: u32) -> AesV3 {
    let word = (khronos & 3) as usize;
    let mut sbox = [0u8; 256];
    sbox.copy_from_slice(&SBOX_BYTES[word * 256..word * 256 + 256]);
    let con2 = AES_CON2[word];
    let order = AES_ORDER[word];
    let keys = expand_aes(key, word, &sbox);
    AesV3 {
        sbox,
        con2,
        order,
        keys,
    }
}

fn add_con(state: &mut [[u8; 4]; 4], keys: &[[u8; 4]; 4], con2: &[u8; 4]) {
    for i in 0..4 {
        for j in 0..4 {
            state[i][j] ^= keys[i][con2[j] as usize];
        }
    }
}

fn sub_bytes_v3(a: &AesV3, state: &mut [[u8; 4]; 4]) {
    let mut subbed = [[0u8; 4]; 4];
    for i in 0..4 {
        for j in 0..4 {
            subbed[i][j] = a.sbox[state[i][j] as usize];
        }
    }
    let mut out = [[0u8; 4]; 4];
    for i in 0..4 {
        out[i] = subbed[a.con2[i] as usize];
    }
    *state = out;
}

fn shift_v3(a: &AesV3, state: &mut [[u8; 4]; 4]) {
    let mut flat = [0u8; 16];
    for i in 0..4 {
        for j in 0..4 {
            flat[i * 4 + j] = state[i][j];
        }
    }
    for i in 0..4 {
        for j in 0..4 {
            state[i][j] = flat[a.order[i * 4 + j] as usize];
        }
    }
}

fn shift_con(state: &mut [[u8; 4]; 4], con2: &[u8; 4]) {
    let old = *state;
    for i in 0..4 {
        for j in 0..4 {
            state[i][j] = old[i][con2[j] as usize];
        }
    }
}

#[inline]
fn xt(x: u8) -> u8 {
    let v = x.wrapping_shl(1);
    if (x & 128) != 0 {
        v ^ 0x1b
    } else {
        v
    }
}

fn mix_columns_v3(state: &mut [[u8; 4]; 4]) {
    for i in 0..4 {
        let t = state[0][i] ^ state[1][i] ^ state[2][i] ^ state[3][i];
        let u = state[0][i];
        state[0][i] ^= t ^ xt(state[0][i] ^ state[1][i]);
        state[1][i] ^= t ^ xt(state[1][i] ^ state[2][i]);
        state[2][i] ^= t ^ xt(state[2][i] ^ state[3][i]);
        state[3][i] ^= t ^ xt(state[3][i] ^ u);
    }
}

fn aes_block_v3(a: &AesV3, value: &[u8; 16]) -> [u8; 16] {
    let mut state = [[0u8; 4]; 4];
    for i in 0..4 {
        for j in 0..4 {
            state[i][j] = value[i * 4 + j];
        }
    }
    let mut k0 = [[0u8; 4]; 4];
    k0.copy_from_slice(&a.keys[0..4]);
    add_con(&mut state, &k0, &a.con2);
    for i in 1..3 {
        sub_bytes_v3(a, &mut state);
        shift_v3(a, &mut state);
        if i == 1 {
            shift_con(&mut state, &a.con2);
            mix_columns_v3(&mut state);
        }
        let mut kk = [[0u8; 4]; 4];
        kk.copy_from_slice(&a.keys[i * 4..i * 4 + 4]);
        add_con(&mut state, &kk, &a.con2);
    }
    for i in 0..4 {
        for j in 0..4 {
            state[i][j] ^= a.keys[4 + i][j];
        }
    }
    let mut out = [0u8; 16];
    for i in 0..4 {
        for j in 0..4 {
            out[i * 4 + j] = state[i][j];
        }
    }
    out
}

fn xor_bytes(a: &[u8], b: &[u8]) -> [u8; 16] {
    let mut out = [0u8; 16];
    for i in 0..16 {
        out[i] = a[i] ^ b[i % b.len()];
    }
    out
}

fn encrypt_medusa(data: &[u8], khronos: u32) -> Vec<u8> {
    let source = data.to_vec();
    if source.len() < 256 {
        return Vec::new();
    }
    let mut plaintext = [0u8; 32];
    for i in 0..31 {
        let at = i * 8;
        let n0 = (source[at] >> 4) & 2;
        let n1 = n0 | (source[at + 1] & 64);
        let n2 = n1 | ((source[at + 2] >> 2) & 1);
        let n3 = n2 | (source[at + 3].wrapping_shl(3) & 128);
        let n4 = n3 | ((source[at + 4] >> 1) & 4);
        let n5 = n4 | (source[at + 5].wrapping_shl(3) & 16);
        let n6 = n5 | (source[at + 6].wrapping_shl(5) & 32);
        plaintext[i] = n6 | ((source[at + 7] >> 4) & 8);
    }
    plaintext[31] = 1;
    let aes = new_aes_v3(&MEDUSA_AES_KEY, khronos);
    let mut previous = MEDUSA_AES_IV;
    let mut block_bytes = [0u8; 32];
    for blk in 0..2 {
        let off = blk * 16;
        let input = xor_bytes(&plaintext[off..off + 16], &previous);
        let value = aes_block_v3(&aes, &input);
        block_bytes[off..off + 16].copy_from_slice(&value);
        previous = value;
    }
    let mut out = source;
    for i in 0..31 {
        let at = i * 8;
        let k = block_bytes[i];
        out[at] = (out[at] & 0xdf) | (k.wrapping_shl(4) & 32);
        out[at + 1] = (out[at + 1] & 0xbf) | (k & 64);
        out[at + 2] = (out[at + 2] & 0xfb) | (k.wrapping_shl(2) & 4);
        out[at + 3] = (out[at + 3] & 0xef) | ((k >> 3) & 16);
        out[at + 4] = (out[at + 4] & 0xf7) | (k.wrapping_add(k) & 8);
        out[at + 5] = (out[at + 5] & 0xfd) | ((k >> 3) & 2);
        out[at + 6] = (out[at + 6] & 0xfe) | ((k >> 5) & 1);
        out[at + 7] = (out[at + 7] & 0x7f) | (k.wrapping_shl(4) & 128);
    }
    let mut res = Vec::with_capacity(1 + out.len());
    res.push(block_bytes[31]);
    res.extend_from_slice(&out);
    res
}

struct Entropy {
    env_launch: i64,
    env_pid: i64,
    now_secs: i64,
    message_random: i64,
    random: i64,
    packed_random: i64,
    gorgon_random: i64,
    helios_random: i64,
}

fn device_proto(device_id: &str) -> Vec<u8> {
    let mut out = Vec::with_capacity(256);
    put_sint(&mut out, 1, 1);
    put_sint(&mut out, 2, 2);
    put_string(&mut out, 3, APP_ID);
    put_string(&mut out, 4, device_id);
    put_string(&mut out, 5, "Ai6svO3PyrwDOUSmO6ZcResxu");
    put_string(&mut out, 6, "!noperm!");
    put_sint(&mut out, 7, -888888);
    put_sint(&mut out, 8, -888888);
    put_sint(&mut out, 9, 3);
    put_sint(&mut out, 10, -888888);
    put_string(&mut out, 11, "!notset!");
    put_string(&mut out, 12, "Asia/Shanghai,8");
    put_string(&mut out, 13, "zh_CN");
    put_sint(&mut out, 14, 4);
    put_float(&mut out, 16, 255.24993896484375);
    put_float(&mut out, 17, 35.58599090576172);
    put_float(&mut out, 18, 3.467449188232422);
    put_float(&mut out, 19, 3.467449188232422);
    put_float(&mut out, 20, 255.1754913330078);
    put_float(&mut out, 21, 42.17544174194336);
    put_string(&mut out, 22, "16");
    put_sint(&mut out, 23, 41);
    put_sint(&mut out, 24, 36);
    put_sint(&mut out, 25, 1728388016635);
    put_sint(&mut out, 26, 1728388016635);
    put_sint(&mut out, 27, 1728388016635);
    put_sint(&mut out, 28, 1728388016637);
    put_sint(&mut out, 29, -1);
    put_string(&mut out, 30, "25053RT47C");
    put_string(&mut out, 31, "Redmi");
    put_string(&mut out, 32, "25053RT47C");
    put_string(&mut out, 33, "25053RT47C");
    put_string(&mut out, 34, "Xiaomi");
    put_string(&mut out, 35, "Redmi");
    put_string(&mut out, 36, "Redmi");
    put_sint(&mut out, 38, 31);
    out
}

fn assemble_medusa(
    raw_url: &str,
    body_md5: &[u8; 16],
    khronos: u32,
    device_id: &str,
    version_name: &str,
    entropy: &Entropy,
) -> String {
    let query_raw = match raw_url.find('?') {
        Some(q) => &raw_url[q + 1..],
        None => "",
    };
    let query_sm3 = sm3_digest(query_raw.as_bytes());
    let ts = le32(khronos);
    let query_body_ts = hash_f13(&query_sm3, body_md5, &ts, khronos);
    let check = ((((query_sm3[0] & 63) as u32) << 14)
        | 0x18000001
        | (((query_body_ts[0] & 63) as u32) << 8))
        & 0xffffffff;

    let mut nested = Vec::new();
    put_sint(&mut nested, 1, 111);
    put_sint(&mut nested, 2, 10);
    put_sint(&mut nested, 3, 694367);
    put_sint(&mut nested, 5, 586952199);

    let mut nested13 = Vec::new();
    put_sint(&mut nested13, 1, entropy.now_secs);
    put_sint(&mut nested13, 2, -2);
    put_sint(&mut nested13, 4, 200);

    let mut env = Vec::new();
    put_sint(&mut env, 1, entropy.env_launch);
    put_sint(&mut env, 2, 146331399);
    put_sint(&mut env, 3, 146331396);
    put_sint(&mut env, 5, 7);
    put_string(&mut env, 6, "v04.06.04.03-bugfix");
    put_sint(&mut env, 7, entropy.env_pid);
    put_bytes(&mut env, 12, &device_proto(device_id));
    put_bytes(&mut env, 13, &nested13);
    put_string(&mut env, 14, version_name);

    let mut qh_input = Vec::with_capacity(query_raw.len() + body_md5.len() + 4);
    qh_input.extend_from_slice(query_raw.as_bytes());
    qh_input.extend_from_slice(body_md5);
    qh_input.extend_from_slice(b"none");
    let query_hash = sm3_digest(&qh_input);

    let fixed1 = hex_decode("f7e85ffad7d7dc3bd62ac87057cf6118");
    let fixed2 = hex_decode("4001000000000000");

    let mut message = Vec::with_capacity(512);
    put_bytes(&mut message, 1, &fixed1);
    put_sint(&mut message, 2, 3);
    put_sint(&mut message, 3, entropy.message_random & 0xffffffff);
    put_string(&mut message, 4, APP_ID);
    put_string(&mut message, 5, device_id);
    put_string(&mut message, 6, CHANNEL_ID);
    put_string(&mut message, 7, version_name);
    put_string(&mut message, 8, "v04.06.04-ml-android");
    put_sint(&mut message, 9, 67503104);
    put_bytes(&mut message, 10, &fixed2);
    put_sint(&mut message, 12, khronos as i64);
    put_bytes(&mut message, 13, &query_body_ts);
    put_bytes(&mut message, 14, &query_sm3[0..6]);
    put_bytes(&mut message, 15, &nested);
    put_string(&mut message, 16, "AXYQOS6n2m60x1fVZHIrH3iol");
    put_sint(&mut message, 17, khronos as i64);
    put_bytes(&mut message, 19, &query_hash);
    put_string(&mut message, 20, "none");
    put_sint(&mut message, 21, 312);
    put_bytes(&mut message, 23, &env);
    put_string(
        &mut message,
        24,
        "{\"cmr\":16777216,\"cmr2\":16777216,\"un_h\":1879194040,\"vpn\":0,\"kd\":0,\"fkd\":3672518972,\"pd\":-1872573247,\"dyn\":\"\",\"do\":0,\"tk\":true}",
    );

    let random = (entropy.random & 0xffffffff) as u32;
    let (hash, seed) = key_hash(&MEDUSA_SIGN_KEY, random);
    let mut transformed = Vec::with_capacity(8 + message.len());
    transformed.extend_from_slice(&fixed2);
    transformed.extend_from_slice(&xmxor(&message, &hash));
    transformed.reverse();
    for i in 0..transformed.len() {
        transformed[i] ^= seed[3 - (i & 3)];
    }

    let mut packed = Vec::with_capacity(1 + 4 + 4 + transformed.len() + 2);
    packed.push(0x35);
    packed.extend_from_slice(&le32((entropy.packed_random & 0xffffffff) as u32));
    packed.extend_from_slice(&le32(check));
    packed.extend_from_slice(&transformed);
    packed.push(((random >> 16) & 255) as u8);
    packed.push(((random >> 24) & 255) as u8);
    let encrypted = encrypt_medusa(&packed, khronos);

    let version = hex_decode("03000000f7e85ffad7d7dc3bd62ac87057cf6118");
    let mut out = Vec::with_capacity(20 + 4 + encrypted.len());
    for i in 0..5 {
        let v = read_u32_le(&version, i * 4);
        out.extend_from_slice(&le32(v ^ khronos));
    }
    out.push((random & 255) as u8);
    out.push(((random >> 8) & 255) as u8);
    out.push(0);
    out.push(1);
    out.extend_from_slice(&encrypted);
    base64_encode(&out)
}

// ---------------------------------------------------------------------------
// 查询串编码
// ---------------------------------------------------------------------------

fn is_unreserved(c: u8) -> bool {
    c.is_ascii_alphanumeric()
        || matches!(c, b'-' | b'_' | b'.' | b'!' | b'~' | b'*' | b'\'' | b'(' | b')')
}

fn encode_component(value: &str, out: &mut String) {
    const HEX: &[u8; 16] = b"0123456789ABCDEF";
    for &c in value.as_bytes() {
        if is_unreserved(c) {
            out.push(c as char);
        } else {
            out.push('%');
            out.push(HEX[((c >> 4) & 15) as usize] as char);
            out.push(HEX[(c & 15) as usize] as char);
        }
    }
}

fn encode_query_with_ticket(pairs: &[(&str, &str)], khronos: u32, ticket: i64) -> String {
    let mut out = String::new();
    let mut first = true;
    for (k, v) in pairs {
        if !first {
            out.push('&');
        }
        first = false;
        encode_component(k, &mut out);
        out.push('=');
        encode_component(v, &mut out);
    }
    if !first {
        out.push('&');
    }
    out.push_str("ts=");
    out.push_str(&khronos.to_string());
    out.push_str("&_rticket=");
    out.push_str(&ticket.to_string());
    out
}

// ---------------------------------------------------------------------------
// 输入解析 / 输出编码
// ---------------------------------------------------------------------------

struct Reader<'a> {
    b: &'a [u8],
    p: usize,
}

impl<'a> Reader<'a> {
    fn new(b: &'a [u8]) -> Self {
        Reader { b, p: 0 }
    }

    fn remaining(&self) -> usize {
        self.b.len().saturating_sub(self.p)
    }

    fn u8(&mut self) -> Option<u8> {
        if self.p >= self.b.len() {
            return None;
        }
        let v = self.b[self.p];
        self.p += 1;
        Some(v)
    }

    fn u32(&mut self) -> Option<u32> {
        if self.remaining() < 4 {
            return None;
        }
        let v = read_u32_le(self.b, self.p);
        self.p += 4;
        Some(v)
    }

    fn i64(&mut self) -> Option<i64> {
        if self.remaining() < 8 {
            return None;
        }
        let mut arr = [0u8; 8];
        arr.copy_from_slice(&self.b[self.p..self.p + 8]);
        self.p += 8;
        Some(i64::from_le_bytes(arr))
    }

    fn bytes(&mut self) -> Option<&'a [u8]> {
        let n = self.u32()? as usize;
        if n > self.remaining() {
            return None;
        }
        let s = &self.b[self.p..self.p + n];
        self.p += n;
        Some(s)
    }

    fn str(&mut self) -> Option<&'a str> {
        std::str::from_utf8(self.bytes()?).ok()
    }
}

fn sign_impl(input: &[u8]) -> Option<Vec<u8>> {
    let mut r = Reader::new(input);
    let now_millis = r.i64()?;
    let mut entropy = Entropy {
        env_launch: r.i64()?,
        env_pid: r.i64()?,
        now_secs: r.i64()?,
        message_random: r.i64()?,
        random: r.i64()?,
        packed_random: r.i64()?,
        gorgon_random: r.i64()?,
        helios_random: r.i64()?,
    };
    let path = r.str()?;
    let device_id = r.str()?;
    let version_name = r.str()?;
    let pair_count = r.u32()? as usize;
    if pair_count > 4096 {
        return None;
    }
    let mut pairs: Vec<(&str, &str)> = Vec::with_capacity(pair_count);
    for _ in 0..pair_count {
        let k = r.str()?;
        let v = r.str()?;
        pairs.push((k, v));
    }
    let has_body = match r.u8()? {
        0 => false,
        1 => true,
        _ => return None,
    };
    let body = r.bytes()?;
    if !has_body && !body.is_empty() {
        return None;
    }
    if r.remaining() != 0 {
        return None;
    }

    let body_md5 = if has_body { md5(body) } else { [0u8; 16] };
    let base = now_millis;
    let mut query = String::new();
    let mut ticket: i64 = 0;
    let mut khronos: u32 = 0;
    for offset in 0..32i64 {
        ticket = base + offset;
        khronos = (ticket / 1000) as u32;
        let candidate = encode_query_with_ticket(&pairs, khronos, ticket);
        let sum = sm3_digest(candidate.as_bytes());
        let ts = le32(khronos);
        let branch = branch_of(&sum, &body_md5, &ts);
        query = candidate;
        if branch != 1 {
            break;
        }
    }
    if entropy.now_secs == 0 {
        entropy.now_secs = khronos as i64;
    }

    let raw_url = format!("https://reading.snssdk.com{}?{}", path, query);
    let gorgon_random = (entropy.gorgon_random & 0xffffffff) as u32;
    let helios_random = (entropy.helios_random & 0xffffffff) as u32;
    let gorgon = x_gorgon(&query, &body_md5, khronos, gorgon_random);
    let helios = assemble_helios(khronos, helios_random);
    let medusa = assemble_medusa(
        &raw_url,
        &body_md5,
        khronos,
        device_id,
        version_name,
        &entropy,
    );
    let ladon = base64_encode(&be32(khronos));
    let argus = base64_encode(&le32(khronos));
    let stub = if has_body { hex_upper(&body_md5) } else { String::new() };
    let ticket_s = ticket.to_string();
    let khronos_s = khronos.to_string();

    let fields: [Vec<u8>; 9] = [
        query.into_bytes(),
        ticket_s.into_bytes(),
        khronos_s.into_bytes(),
        ladon.into_bytes(),
        argus.into_bytes(),
        gorgon.into_bytes(),
        helios.into_bytes(),
        medusa.into_bytes(),
        stub.into_bytes(),
    ];
    let mut out = Vec::new();
    out.extend_from_slice(&(fields.len() as u32).to_le_bytes());
    for f in &fields {
        out.extend_from_slice(&(f.len() as u32).to_le_bytes());
        out.extend_from_slice(f);
    }
    Some(out)
}

/// C ABI：输入格式见模块注释；输出堆内存由调用方 `han_free(ptr, out_len)`。
///
/// # Safety
/// `input_ptr`/`input_len` 描述一段可读内存（允许 0 长度）；`out_len` 非空可写。
#[no_mangle]
pub unsafe extern "C" fn han_fq_sign(
    input_ptr: *const u8,
    input_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if out_len.is_null() {
        return std::ptr::null_mut();
    }
    if input_ptr.is_null() && input_len != 0 {
        return std::ptr::null_mut();
    }
    let input = if input_len == 0 {
        &[][..]
    } else {
        std::slice::from_raw_parts(input_ptr, input_len)
    };
    let out = match sign_impl(input) {
        Some(v) if !v.is_empty() => v,
        _ => return std::ptr::null_mut(),
    };
    let ptr = crate::han_alloc(out.len());
    if ptr.is_null() {
        return std::ptr::null_mut();
    }
    std::ptr::copy_nonoverlapping(out.as_ptr(), ptr, out.len());
    *out_len = out.len();
    ptr
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn md5_known_vectors() {
        assert_eq!(hex_lower(&md5(b"")), "d41d8cd98f00b204e9800998ecf8427e");
        assert_eq!(hex_lower(&md5(b"abc")), "900150983cd24fb0d6963f7d28e17f72");
        assert_eq!(
            hex_lower(&md5(b"The quick brown fox jumps over the lazy dog")),
            "9e107d9d372bb6826bd81d3542a419d6"
        );
    }

    #[test]
    fn encode_component_matches_dart() {
        assert_eq!(
            encode_query_with_ticket(
                &[("a b", "测试"), ("x-y", "!~*()")],
                1700000000,
                1700000000123
            ),
            "a%20b=%E6%B5%8B%E8%AF%95&x-y=!~*()&ts=1700000000&_rticket=1700000000123"
        );
    }

    #[test]
    fn base64_known_vectors() {
        assert_eq!(base64_encode(b"abc"), "YWJj");
        assert_eq!(base64_encode(b"ab"), "YWI=");
        assert_eq!(base64_encode(b"a"), "YQ==");
        assert_eq!(base64_encode(&[0, 1, 2, 3]), "AAECAw==");
    }
}