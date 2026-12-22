//! AES-CBC 与 SM3 —— 逐条对齐 `lib/data/fanqie_crypto.dart`。
//!
//! 【为什么手写而不是用 aes crate】
//! `aes`/`cbc` 带 build script，构建脚本要在**宿主机**上链接 `kernel32.lib`
//! 之类的系统 import lib —— 本机没有 MSVC / Windows SDK，编译直接失败。
//! 而 `hanmap` 原本零依赖零 build script，靠 rustc 自带的 LLD 就能编到
//! wasm32 和 aarch64-linux-android。为了不破坏这条「无 MSVC 也能编」的链路，
//! AES 也和 SM3 一样自己写，整体仍然零依赖。
//!
//! 【真实收益在哪】
//! `_StdAES` 是手写纯 Dart 实现，实测 **2.66ms/KB**（4KB 密文 10.97ms）；
//! 一章正文 HTML 通常 10~20KB → 单章 **26~52ms** 全卡在主 isolate 上。
//! 四个书源（番茄 / 七猫 / 刺猬猫 / go_site）都走 `FqBytes.aesCbcDecrypt`，
//! 换这一处、四处受益。
//!
//! 【契约必须逐条对齐，不能"更标准"】
//! * 去填充：Dart 只做「读最后一个字节 p，若 `0 < p <= 16 && p <= len` 就
//!   截掉 p 字节」，**不校验其余填充字节**。这里照抄 —— 某些书源的密文
//!   末尾本来就是脏数据，严格校验反而会把能读的章判坏。
//! * 长度不合法（空 / 非 16 的整数倍）→ 返回 null（Dart 侧抛 ArgumentError，
//!   由调用方 try/catch 兜住，等价于"这次没解出来"）。
//! * key 长度只允许 16 / 24 / 32。

use std::alloc::Layout;
use std::sync::OnceLock;

// ---------------------------------------------------------------------------
// S 盒（与 Dart `_sbox` 完全一致）
// ---------------------------------------------------------------------------

const SBOX_HEX: &str = concat!(
    "637c777bf26b6fc53001672bfed7ab76",
    "ca82c97dfa5947f0add4a2af9ca472c0",
    "b7fd9326363ff7cc34a5e5f171d83115",
    "04c723c31896059a071280e2eb27b275",
    "09832c1a1b6e5aa0523bd6b329e32f84",
    "53d100ed20fcb15b6acbbe394a4c58cf",
    "d0efaafb434d338545f9027f503c9fa8",
    "51a3408f929d38f5bcb6da2110fff3d2",
    "cd0c13ec5f974417c4a77e3d645d1973",
    "60814fdc222a908846eeb814de5e0bdb",
    "e0323a0a4906245cc2d3ac629195e479",
    "e7c8376d8dd54ea96c56f4ea657aae08",
    "ba78252e1ca6b4c6e8dd741f4bbd8b8a",
    "703eb5664803f60e613557b986c11d9e",
    "e1f8981169d98e949b1e87e9ce5528df",
    "8ca1890dbfe6426841992d0fb054bb16",
);

fn nibble(c: u8) -> u8 {
    match c {
        b'0'..=b'9' => c - b'0',
        b'a'..=b'f' => c - b'a' + 10,
        b'A'..=b'F' => c - b'A' + 10,
        _ => 0,
    }
}

fn sbox() -> &'static [u8; 256] {
    static BOX: OnceLock<[u8; 256]> = OnceLock::new();
    BOX.get_or_init(|| {
        let b = SBOX_HEX.as_bytes();
        let mut out = [0u8; 256];
        let mut i = 0;
        while i < 256 {
            out[i] = (nibble(b[i * 2]) << 4) | nibble(b[i * 2 + 1]);
            i += 1;
        }
        out
    })
}

fn inv_sbox() -> &'static [u8; 256] {
    static INV: OnceLock<[u8; 256]> = OnceLock::new();
    INV.get_or_init(|| {
        let s = sbox();
        let mut inv = [0u8; 256];
        let mut i = 0;
        while i < 256 {
            inv[s[i] as usize] = i as u8;
            i += 1;
        }
        inv
    })
}

const RCON: [u8; 15] = [
    0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0x1b, 0x36, 0x6c, 0xd8, 0xab, 0x4d, 0x9a,
];

#[inline]
fn gmul(a: u8, b: u8) -> u8 {
    let mut p = 0u8;
    let mut x = a;
    let mut y = b;
    for _ in 0..8 {
        if y & 1 != 0 {
            p ^= x;
        }
        let hi = x & 0x80 != 0;
        x <<= 1;
        if hi {
            x ^= 0x1b;
        }
        y >>= 1;
    }
    p
}

/// 展开轮密钥，返回 (nr, 轮密钥字节) —— 轮 r 的 16 字节在 `[r*16..r*16+16]`。
fn key_expand(key: &[u8]) -> Option<(usize, Vec<u8>)> {
    if key.len() != 16 && key.len() != 24 && key.len() != 32 {
        return None;
    }
    let nk = key.len() / 4;
    let nr = nk + 6;
    let total = 4 * (nr + 1);
    let mut w = vec![[0u8; 4]; total];
    for i in 0..nk {
        w[i] = [key[i * 4], key[i * 4 + 1], key[i * 4 + 2], key[i * 4 + 3]];
    }
    let s = sbox();
    for i in nk..total {
        let mut temp = w[i - 1];
        if i % nk == 0 {
            // rotate left
            temp = [temp[1], temp[2], temp[3], temp[0]];
            for j in 0..4 {
                temp[j] = s[temp[j] as usize];
            }
            temp[0] ^= RCON[(i / nk) - 1];
        } else if nk > 6 && i % nk == 4 {
            for j in 0..4 {
                temp[j] = s[temp[j] as usize];
            }
        }
        for j in 0..4 {
            w[i][j] = w[i - nk][j] ^ temp[j];
        }
    }
    // 拼成连续字节：轮 r = w[4r..4r+4]，每字 4 字节
    let mut rk = vec![0u8; 16 * (nr + 1)];
    for r in 0..=nr {
        for c in 0..4 {
            let word = w[4 * r + c];
            rk[r * 16 + c * 4..r * 16 + c * 4 + 4].copy_from_slice(&word);
        }
    }
    Some((nr, rk))
}

#[inline]
fn add_round_key(s: &mut [u8; 16], rk: &[u8], round: usize) {
    let base = round * 16;
    for i in 0..16 {
        s[i] ^= rk[base + i];
    }
}

#[inline]
fn sub_bytes(s: &mut [u8; 16], boxed: &[u8; 256]) {
    for i in 0..16 {
        s[i] = boxed[s[i] as usize];
    }
}

/// s[r + 4c] = t[r + 4*srcCol]，与 Dart `_shiftRows` 同一写法。
#[inline]
fn shift_rows(s: &mut [u8; 16], inverse: bool) {
    let t = *s;
    for r in 1..4 {
        for c in 0..4 {
            let src_col = if inverse {
                (c + 4 - r) % 4
            } else {
                (c + r) % 4
            };
            s[r + 4 * c] = t[r + 4 * src_col];
        }
    }
}

#[inline]
fn mix_columns(s: &mut [u8; 16], inverse: bool) {
    for c in 0..4 {
        let i = 4 * c;
        let (a0, a1, a2, a3) = (s[i], s[i + 1], s[i + 2], s[i + 3]);
        if !inverse {
            s[i] = gmul(a0, 2) ^ gmul(a1, 3) ^ a2 ^ a3;
            s[i + 1] = a0 ^ gmul(a1, 2) ^ gmul(a2, 3) ^ a3;
            s[i + 2] = a0 ^ a1 ^ gmul(a2, 2) ^ gmul(a3, 3);
            s[i + 3] = gmul(a0, 3) ^ a1 ^ a2 ^ gmul(a3, 2);
        } else {
            s[i] = gmul(a0, 14) ^ gmul(a1, 11) ^ gmul(a2, 13) ^ gmul(a3, 9);
            s[i + 1] = gmul(a0, 9) ^ gmul(a1, 14) ^ gmul(a2, 11) ^ gmul(a3, 13);
            s[i + 2] = gmul(a0, 13) ^ gmul(a1, 9) ^ gmul(a2, 14) ^ gmul(a3, 11);
            s[i + 3] = gmul(a0, 11) ^ gmul(a1, 13) ^ gmul(a2, 9) ^ gmul(a3, 14);
        }
    }
}

fn encrypt_block(block: &[u8; 16], nr: usize, rk: &[u8]) -> [u8; 16] {
    let mut s = *block;
    add_round_key(&mut s, rk, 0);
    let sb = sbox();
    for round in 1..nr {
        sub_bytes(&mut s, sb);
        shift_rows(&mut s, false);
        mix_columns(&mut s, false);
        add_round_key(&mut s, rk, round);
    }
    sub_bytes(&mut s, sb);
    shift_rows(&mut s, false);
    add_round_key(&mut s, rk, nr);
    s
}

fn decrypt_block(block: &[u8; 16], nr: usize, rk: &[u8]) -> [u8; 16] {
    let mut s = *block;
    add_round_key(&mut s, rk, nr);
    let isb = inv_sbox();
    let mut round = nr as isize - 1;
    while round >= 1 {
        shift_rows(&mut s, true);
        sub_bytes(&mut s, isb);
        add_round_key(&mut s, rk, round as usize);
        mix_columns(&mut s, true);
        round -= 1;
    }
    shift_rows(&mut s, true);
    sub_bytes(&mut s, isb);
    add_round_key(&mut s, rk, 0);
    s
}

fn cbc_decrypt_raw(ct: &[u8], key: &[u8], iv: &[u8]) -> Option<Vec<u8>> {
    if ct.is_empty() || ct.len() % 16 != 0 {
        return None;
    }
    let (nr, rk) = key_expand(key)?;
    let mut prev = [0u8; 16];
    let n = iv.len().min(16);
    prev[..n].copy_from_slice(&iv[..n]);
    let mut out = Vec::with_capacity(ct.len());
    for chunk in ct.chunks_exact(16) {
        let mut block = [0u8; 16];
        block.copy_from_slice(chunk);
        let dec = decrypt_block(&block, nr, &rk);
        for i in 0..16 {
            out.push(dec[i] ^ prev[i]);
        }
        prev = block;
    }
    Some(out)
}

pub fn cbc_decrypt(ct: &[u8], key: &[u8], iv: &[u8]) -> Option<Vec<u8>> {
    let mut out = cbc_decrypt_raw(ct, key, iv)?;
    // 与 Dart 完全一致的宽松去填充
    if let Some(&p) = out.last() {
        let p = p as usize;
        if p > 0 && p <= 16 && p <= out.len() {
            out.truncate(out.len() - p);
        }
    }
    Some(out)
}

/// 严格 PKCS#7 解密：只接受 AES-128、16B IV，并要求末尾每个填充字节都等于
/// 填充长度；任何不满足返回 None（调用方回落 Dart 原实现以保留同样的异常
/// 类型与文案）。成功时允许明文为空（整块 0x10 填充）。
pub fn cbc_decrypt_strict(ct: &[u8], key: &[u8], iv: &[u8]) -> Option<Vec<u8>> {
    if key.len() != 16 || iv.len() != 16 {
        return None;
    }
    let mut out = cbc_decrypt_raw(ct, key, iv)?;
    let p = *out.last()? as usize;
    if p < 1 || p > 16 || p > out.len() {
        return None;
    }
    if out[out.len() - p..].iter().any(|&b| b != p as u8) {
        return None;
    }
    out.truncate(out.len() - p);
    Some(out)
}

/// AES-ECB 解密（支持 128/192/256），去填充口径与 JM 的 Dart 实现完全一致：
/// 只读最后一个字节 p，若 `0 < p <= 16 && p <= len` 就截掉 p 字节，不校验其余
/// 填充字节；空密文成功返回空 Vec；长度非法/密钥非法返回 None。
pub fn ecb_decrypt_loose(ct: &[u8], key: &[u8]) -> Option<Vec<u8>> {
    if ct.len() % 16 != 0 {
        return None;
    }
    let (nr, rk) = key_expand(key)?;
    let mut out = Vec::with_capacity(ct.len());
    for chunk in ct.chunks_exact(16) {
        let mut block = [0u8; 16];
        block.copy_from_slice(chunk);
        let dec = decrypt_block(&block, nr, &rk);
        out.extend_from_slice(&dec);
    }
    if let Some(&p) = out.last() {
        let p = p as usize;
        if p > 0 && p <= 16 && p <= out.len() {
            out.truncate(out.len() - p);
        }
    }
    Some(out)
}

pub fn cbc_encrypt(pt: &[u8], key: &[u8], iv: &[u8]) -> Option<Vec<u8>> {
    let (nr, rk) = key_expand(key)?;
    let pad = 16 - (pt.len() % 16);
    let mut buf = Vec::with_capacity(pt.len() + pad);
    buf.extend_from_slice(pt);
    buf.extend(std::iter::repeat(pad as u8).take(pad));
    let mut prev = [0u8; 16];
    let n = iv.len().min(16);
    prev[..n].copy_from_slice(&iv[..n]);
    let mut out = Vec::with_capacity(buf.len());
    for chunk in buf.chunks_exact(16) {
        let mut block = [0u8; 16];
        for i in 0..16 {
            block[i] = chunk[i] ^ prev[i];
        }
        let enc = encrypt_block(&block, nr, &rk);
        out.extend_from_slice(&enc);
        prev = enc;
    }
    Some(out)
}

// ---------------------------------------------------------------------------
// SM3 (GM/T 0004-2012)
// ---------------------------------------------------------------------------

const SM3_IV: [u32; 8] = [
    0x7380_166F,
    0x4914_B2B9,
    0x1724_42D7,
    0xDA8A_0600,
    0xA96F_30BC,
    0x1631_38AA,
    0xE38D_EE4D,
    0xB0FB_0E4E,
];

#[inline]
fn sm3_p0(x: u32) -> u32 {
    x ^ x.rotate_left(9) ^ x.rotate_left(17)
}

#[inline]
fn sm3_p1(x: u32) -> u32 {
    x ^ x.rotate_left(15) ^ x.rotate_left(23)
}

fn sm3_compress(v: &mut [u32; 8], block: &[u8]) {
    let mut w = [0u32; 68];
    for i in 0..16 {
        w[i] = u32::from_be_bytes([
            block[i * 4],
            block[i * 4 + 1],
            block[i * 4 + 2],
            block[i * 4 + 3],
        ]);
    }
    for j in 16..68 {
        w[j] = sm3_p1(w[j - 16] ^ w[j - 9] ^ w[j - 3].rotate_left(15))
            ^ w[j - 13].rotate_left(7)
            ^ w[j - 6];
    }
    let (mut a, mut b, mut c, mut d) = (v[0], v[1], v[2], v[3]);
    let (mut e, mut f, mut g, mut h) = (v[4], v[5], v[6], v[7]);
    for j in 0..64 {
        let t: u32 = if j < 16 { 0x79CC_4519 } else { 0x7A87_9D8A };
        let ss1 = a
            .rotate_left(12)
            .wrapping_add(e)
            .wrapping_add(t.rotate_left(j as u32))
            .rotate_left(7);
        let ss2 = ss1 ^ a.rotate_left(12);
        let ff = if j < 16 {
            a ^ b ^ c
        } else {
            (a & b) | (a & c) | (b & c)
        };
        let gg = if j < 16 {
            e ^ f ^ g
        } else {
            (e & f) | (!e & g)
        };
        let tt1 = ff.wrapping_add(d).wrapping_add(ss2).wrapping_add(w[j] ^ w[j + 4]);
        let tt2 = gg.wrapping_add(h).wrapping_add(ss1).wrapping_add(w[j]);
        d = c;
        c = b.rotate_left(9);
        b = a;
        a = tt1;
        h = g;
        g = f.rotate_left(19);
        f = e;
        e = sm3_p0(tt2);
    }
    v[0] ^= a;
    v[1] ^= b;
    v[2] ^= c;
    v[3] ^= d;
    v[4] ^= e;
    v[5] ^= f;
    v[6] ^= g;
    v[7] ^= h;
}

pub fn sm3_digest(msg: &[u8]) -> [u8; 32] {
    let mut v = SM3_IV;
    let mut i = 0;
    while i + 64 <= msg.len() {
        sm3_compress(&mut v, &msg[i..i + 64]);
        i += 64;
    }
    let rem = &msg[i..];
    let mut tail = Vec::with_capacity(64);
    tail.extend_from_slice(rem);
    tail.push(0x80);
    while tail.len() % 64 != 56 {
        tail.push(0);
    }
    let bit_len = (msg.len() as u64).wrapping_mul(8);
    tail.extend_from_slice(&bit_len.to_be_bytes());
    for chunk in tail.chunks_exact(64) {
        sm3_compress(&mut v, chunk);
    }
    let mut out = [0u8; 32];
    for (k, word) in v.iter().enumerate() {
        out[k * 4..k * 4 + 4].copy_from_slice(&word.to_be_bytes());
    }
    out
}

// ---------------------------------------------------------------------------
// C ABI
// ---------------------------------------------------------------------------

unsafe fn return_bytes(buf: Vec<u8>, out_len: *mut usize) -> *mut u8 {
    let len = buf.len();
    if len == 0 {
        if !out_len.is_null() {
            *out_len = 0;
        }
        return std::ptr::null_mut();
    }
    let ptr = match Layout::from_size_align(len, 1) {
        Ok(layout) => std::alloc::alloc(layout),
        Err(_) => return std::ptr::null_mut(),
    };
    if ptr.is_null() {
        return std::ptr::null_mut();
    }
    std::ptr::copy_nonoverlapping(buf.as_ptr(), ptr, len);
    if !out_len.is_null() {
        *out_len = len;
    }
    ptr
}

unsafe fn as_slice<'a>(ptr: *const u8, len: usize) -> &'a [u8] {
    if ptr.is_null() || len == 0 {
        &[]
    } else {
        std::slice::from_raw_parts(ptr, len)
    }
}

/// AES-CBC 解密。成功返回堆指针并写回明文长度；失败返回 null 且 `*out_len = 0`。
/// 返回的指针要用 `han_free` 释放，长度取 `out_len` 里读到的值。
#[no_mangle]
pub unsafe extern "C" fn han_aes_cbc_decrypt(
    key_ptr: *const u8,
    key_len: usize,
    iv_ptr: *const u8,
    iv_len: usize,
    ct_ptr: *const u8,
    ct_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if !out_len.is_null() {
        *out_len = 0;
    }
    let key = as_slice(key_ptr, key_len);
    let iv = as_slice(iv_ptr, iv_len);
    let ct = as_slice(ct_ptr, ct_len);
    match cbc_decrypt(ct, key, iv) {
        Some(buf) if buf.is_empty() => {
            // 成功但明文为空（如原文就是空串、只解出一整块填充）：
            // 必须返回**非 null** 才能和"解密失败(null)"区分开。
            // 宿主按 out_len=0 读，得到空数组。
            let p = std::alloc::alloc(Layout::from_size_align(1, 1).unwrap());
            if !out_len.is_null() {
                *out_len = 0;
            }
            p
        }
        Some(buf) => return_bytes(buf, out_len),
        None => std::ptr::null_mut(),
    }
}

/// 严格 PKCS#7 的 AES-128-CBC 解密（仅接受 16B key / 16B IV）。语义与 Dart
/// `aes128CbcDecryptPkcs7` 一致：填充电平或任一填充字节非法均返回 null；
/// 调用方回落 Dart 原实现，从而保留完全相同的 FormatException/ArgumentError。
#[no_mangle]
pub unsafe extern "C" fn han_aes_cbc_decrypt_strict(
    key_ptr: *const u8,
    key_len: usize,
    iv_ptr: *const u8,
    iv_len: usize,
    ct_ptr: *const u8,
    ct_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if !out_len.is_null() {
        *out_len = 0;
    }
    let key = as_slice(key_ptr, key_len);
    let iv = as_slice(iv_ptr, iv_len);
    let ct = as_slice(ct_ptr, ct_len);
    match cbc_decrypt_strict(ct, key, iv) {
        Some(buf) if buf.is_empty() => {
            let p = std::alloc::alloc(Layout::from_size_align(1, 1).unwrap());
            if !out_len.is_null() {
                *out_len = 0;
            }
            p
        }
        Some(buf) => return_bytes(buf, out_len),
        None => std::ptr::null_mut(),
    }
}

/// AES-CBC 加密（PKCS#7 补齐）。语义同 Dart `aesCbcEncrypt(pad: true)`。
#[no_mangle]
pub unsafe extern "C" fn han_aes_cbc_encrypt(
    key_ptr: *const u8,
    key_len: usize,
    iv_ptr: *const u8,
    iv_len: usize,
    pt_ptr: *const u8,
    pt_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if !out_len.is_null() {
        *out_len = 0;
    }
    let key = as_slice(key_ptr, key_len);
    let iv = as_slice(iv_ptr, iv_len);
    let pt = as_slice(pt_ptr, pt_len);
    match cbc_encrypt(pt, key, iv) {
        Some(buf) => return_bytes(buf, out_len),
        None => std::ptr::null_mut(),
    }
}

/// SM3 摘要（固定 32 字节）。
#[no_mangle]
pub unsafe extern "C" fn han_sm3(msg_ptr: *const u8, msg_len: usize, out_len: *mut usize) -> *mut u8 {
    if !out_len.is_null() {
        *out_len = 0;
    }
    let msg = as_slice(msg_ptr, msg_len);
    return_bytes(sm3_digest(msg).to_vec(), out_len)
}
