import 'dart:convert';
import 'dart:io';
import 'dart:math' show Random;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/fanqie_crypto.dart';

/// 生成 AES-CBC / SM3 的 golden 向量，供 `tool/hanmap_rs/verify_crypto.mjs`
/// 在 Node 里加载 wasm32 版 Rust 实现做**逐字节**比对。
///
/// 重生成：flutter test test/_gen_crypto_golden_test.dart
/// 校验  ：node tool/hanmap_rs/verify_crypto.mjs
void main() {
  test('gen crypto golden', () async {
    final rnd = Random(20251201);
    List<int> bytes(int n) => List<int>.generate(n, (_) => rnd.nextInt(256));

    final vectors = <Map<String, dynamic>>[];

    // AES 边界：三种 key 长度 × 明文长度 0/1/15/16/17/255/1000/4096/16384
    for (final keyLen in <int>[16, 24, 32]) {
      for (final ptLen in <int>[0, 1, 15, 16, 17, 255, 1000, 4096, 16384]) {
        final key = bytes(keyLen);
        final iv = bytes(16);
        final pt = bytes(ptLen);
        final ct = FqBytes.aesCbcEncrypt(pt, key, iv);
        vectors.add(<String, dynamic>{
          'kind': 'aes',
          'key': key,
          'iv': iv,
          'pt': pt,
          'ct': ct,
          // Dart 自己的解密结果：宽松去填充可能吃掉末尾字节，不保证与 pt 全等
          'dartRt': FqBytes.aesCbcDecrypt(ct, key, iv),
        });
      }
    }

    // SM3 长度边界
    for (final len in <int>[0, 1, 3, 55, 56, 63, 64, 65, 200, 4096]) {
      final msg = bytes(len);
      vectors.add(<String, dynamic>{
        'kind': 'sm3',
        'msg': msg,
        'digest': FqSm3.hash(msg),
      });
    }

    // 随机强化：200 条 AES（明文 0~6KB）+ 150 条 SM3
    for (var i = 0; i < 200; i++) {
      final keyLen = <int>[16, 24, 32][rnd.nextInt(3)];
      final key = bytes(keyLen);
      final iv = bytes(16);
      final pt = bytes(rnd.nextInt(6000));
      final ct = FqBytes.aesCbcEncrypt(pt, key, iv);
      vectors.add(<String, dynamic>{
        'kind': 'aes',
        'key': key,
        'iv': iv,
        'pt': pt,
        'ct': ct,
        'dartRt': FqBytes.aesCbcDecrypt(ct, key, iv),
      });
    }
    for (var i = 0; i < 150; i++) {
      final msg = bytes(rnd.nextInt(3000));
      vectors.add(<String, dynamic>{
        'kind': 'sm3',
        'msg': msg,
        'digest': FqSm3.hash(msg),
      });
    }

    final out = File('tool/hanmap_rs/golden/crypto_golden.json');
    out.parent.createSync(recursive: true);
    out.writeAsStringSync(jsonEncode(vectors));
    print('wrote ${vectors.length} vectors → ${out.path} '
        '(${(out.lengthSync() / 1024).toStringAsFixed(1)}KB)');
  }, timeout: const Timeout(Duration(minutes: 3)));
}
