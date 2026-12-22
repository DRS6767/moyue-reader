/// 极简 AES-128-CBC 解密（仅漫画图源章节参数用，无外部依赖）。
///
/// 漫蛙章节页把图片列表塞进 Base64(16B IV + AES-CBC 密文)，
/// 密钥固定；这里只实现解密所需的最小闭环，避免为一个源引入整个加密库。
library;

import 'dart:typed_data';

import '../../core/cipher_native.dart';

final List<int> _sbox = _buildSbox();
final List<int> _invSbox = _buildInvSbox();

int _rotl8(int x, int s) => ((x << s) | (x >> (8 - s))) & 0xff;

int _gmul(int a, int b) {
  a &= 0xff;
  b &= 0xff;
  var p = 0;
  for (var i = 0; i < 8; i++) {
    if ((b & 1) == 1) p ^= a;
    final hi = a & 0x80;
    a = (a << 1) & 0xff;
    if (hi != 0) a ^= 0x1b;
    b >>= 1;
  }
  return p;
}

List<int> _buildSbox() {
  final s = List<int>.filled(256, 0);
  for (var i = 0; i < 256; i++) {
    var inv = 0;
    if (i != 0) {
      var r = 1;
      var base = i;
      var e = 254;
      while (e > 0) {
        if ((e & 1) == 1) r = _gmul(r, base);
        base = _gmul(base, base);
        e >>= 1;
      }
      inv = r;
    }
    final x = inv;
    s[i] =
        (x ^
            _rotl8(x, 1) ^
            _rotl8(x, 2) ^
            _rotl8(x, 3) ^
            _rotl8(x, 4) ^
            0x63) &
        0xff;
  }
  return s;
}

List<int> _buildInvSbox() {
  final inv = List<int>.filled(256, 0);
  for (var i = 0; i < 256; i++) {
    inv[_sbox[i]] = i;
  }
  return inv;
}

List<int> _expandKey(List<int> key) {
  if (key.length != 16) {
    throw ArgumentError.value(key.length, 'key', 'AES-128 key must be 16 bytes');
  }
  const rcon = <int>[
    0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0x1b, 0x36,
  ];
  final w = List<int>.filled(176, 0);
  w.setRange(0, 16, key);
  var bytes = 16;
  var rc = 0;
  while (bytes < 176) {
    var t0 = w[bytes - 4];
    var t1 = w[bytes - 3];
    var t2 = w[bytes - 2];
    var t3 = w[bytes - 1];
    // AES-128 的密钥扩展以 32-bit 字为单位：每 16 字节做一次
    // RotWord + SubWord + Rcon，其余轮次只是上一个字原样异或。
    if (bytes % 16 == 0) {
      final tmp = t0;
      t0 = _sbox[t1] ^ rcon[rc++];
      t1 = _sbox[t2];
      t2 = _sbox[t3];
      t3 = _sbox[tmp];
    }
    w[bytes] = w[bytes - 16] ^ t0;
    w[bytes + 1] = w[bytes - 15] ^ t1;
    w[bytes + 2] = w[bytes - 14] ^ t2;
    w[bytes + 3] = w[bytes - 13] ^ t3;
    bytes += 4;
  }
  return w;
}

void _addRoundKey(List<int> s, List<int> rk, int round) {
  final off = round * 16;
  for (var i = 0; i < 16; i++) {
    s[i] ^= rk[off + i];
  }
}

void _invShiftRows(List<int> s) {
  final t = List<int>.of(s);
  for (var r = 0; r < 4; r++) {
    for (var c = 0; c < 4; c++) {
      s[r + 4 * c] = t[r + 4 * ((c - r + 4) % 4)];
    }
  }
}

void _invMixColumns(List<int> s) {
  for (var c = 0; c < 4; c++) {
    final o = 4 * c;
    final a0 = s[o];
    final a1 = s[o + 1];
    final a2 = s[o + 2];
    final a3 = s[o + 3];
    s[o] = _gmul(a0, 14) ^ _gmul(a1, 11) ^ _gmul(a2, 13) ^ _gmul(a3, 9);
    s[o + 1] = _gmul(a0, 9) ^ _gmul(a1, 14) ^ _gmul(a2, 11) ^ _gmul(a3, 13);
    s[o + 2] = _gmul(a0, 13) ^ _gmul(a1, 9) ^ _gmul(a2, 14) ^ _gmul(a3, 11);
    s[o + 3] = _gmul(a0, 11) ^ _gmul(a1, 13) ^ _gmul(a2, 9) ^ _gmul(a3, 14);
  }
}

List<int> _decryptBlock(List<int> block, List<int> rk) {
  final s = List<int>.of(block);
  _addRoundKey(s, rk, 10);
  for (var round = 9; round >= 1; round--) {
    _invShiftRows(s);
    for (var i = 0; i < 16; i++) {
      s[i] = _invSbox[s[i]];
    }
    _addRoundKey(s, rk, round);
    _invMixColumns(s);
  }
  _invShiftRows(s);
  for (var i = 0; i < 16; i++) {
    s[i] = _invSbox[s[i]];
  }
  _addRoundKey(s, rk, 0);
  return s;
}

/// AES-128-CBC 解密，不去除填充。
Uint8List aes128CbcDecryptRaw(List<int> key, List<int> iv, List<int> data) {
  if (iv.length != 16) {
    throw ArgumentError.value(iv.length, 'iv', 'AES-CBC IV must be 16 bytes');
  }
  if (data.isEmpty || data.length % 16 != 0) {
    throw FormatException('ciphertext must be non-empty multiple of 16 bytes');
  }
  final rk = _expandKey(key);
  final out = Uint8List(data.length);
  var prev = List<int>.of(iv);
  for (var off = 0; off < data.length; off += 16) {
    final block = List<int>.of(data.sublist(off, off + 16));
    final dec = _decryptBlock(block, rk);
    for (var i = 0; i < 16; i++) {
      dec[i] ^= prev[i];
    }
    out.setRange(off, off + 16, dec);
    prev = block;
  }
  return out;
}

Uint8List _asU8(List<int> v) => v is Uint8List ? v : Uint8List.fromList(v);

/// AES-128-CBC + PKCS#7 去填充。
///
/// Android 且 so 可用时优先走 Rust `han_aes_cbc_decrypt_strict`（仅接受严格的
/// 16B key/16B IV + 逐字节校验的 PKCS#7 填充）；任何不可用/非法输入返回
/// null 时回落纯 Dart 原实现，保持完全相同的异常类型与文案。
Uint8List aes128CbcDecryptPkcs7(List<int> key, List<int> iv, List<int> data) {
  final fast = nativeAesCbcDecryptStrict(_asU8(key), _asU8(iv), _asU8(data));
  if (fast != null) return fast;
  final raw = aes128CbcDecryptRaw(key, iv, data);
  if (raw.isEmpty) throw const FormatException('empty plaintext');
  final pad = raw.last;
  if (pad < 1 || pad > 16) {
    throw FormatException('bad PKCS#7 padding length: $pad');
  }
  for (var i = raw.length - pad; i < raw.length; i++) {
    if (raw[i] != pad) {
      throw const FormatException('bad PKCS#7 padding bytes');
    }
  }
  return Uint8List.fromList(raw.sublist(0, raw.length - pad));
}
