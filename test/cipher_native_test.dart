import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/cipher_native.dart';
import 'package:moyue_reader/data/fanqie_crypto.dart';

/// 降级契约测试：在 `flutter test` 里 `.so` 永远加载不到，
/// 原生路径必须静默回落，Dart 结果保持一致。
void main() {
  test('cipher native unavailable in flutter test', () {
    expect(cipherNativeReady, isFalse,
        reason: 'flutter test 跑在宿主，没有 libhanmap.so，必须降级');
  });

  test('AES 往返仍旧正确（走后端 Dart 实现）', () {
    final key = Uint8List.fromList(List.generate(16, (i) => i * 7 & 0xff));
    final iv = Uint8List.fromList(List.generate(16, (i) => i));
    final pt = Uint8List.fromList(List.generate(1000, (i) => i & 0xff));
    final ct = FqBytes.aesCbcEncrypt(pt, key, iv);
    final back = FqBytes.aesCbcDecrypt(ct, key, iv);
    expect(back, equals(pt));
  });

  test('AES 三种 key 长度都能加解密', () {
    for (final kl in <int>[16, 24, 32]) {
      final key = Uint8List.fromList(List.generate(kl, (i) => i + 1));
      final iv = Uint8List.fromList(List.generate(16, (i) => i));
      final pt = Uint8List.fromList('中文测试 payload 12345'.codeUnits);
      final ct = FqBytes.aesCbcEncrypt(pt, key, iv);
      expect(ct.length % 16, 0);
      expect(FqBytes.aesCbcDecrypt(ct, key, iv), equals(pt));
    }
  });

  test('AES 非法长度仍然抛 ArgumentError', () {
    final key = Uint8List(16);
    final iv = Uint8List(16);
    expect(() => FqBytes.aesCbcDecrypt(Uint8List(15), key, iv),
        throwsArgumentError);
    expect(() => FqBytes.aesCbcDecrypt(Uint8List(0), key, iv),
        throwsArgumentError);
  });

  test('SM3 已知向量（"abc"）', () {
    // GB/T 32905-2016 附录 A 标准向量
    final d = FqSm3.hash('abc'.codeUnits);
    final hex = d.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    expect(hex, '66c7f0f462eeedd9d1f2d46bdc10e4e24167c4875cf2f7a2297da02b8f4ba8e0');
  });

  test('SM3 处理空输入与长输入', () {
    expect(FqSm3.hash(const <int>[]).length, 32);
    expect(FqSm3.hash(List.filled(1000, 65)).length, 32);
  });

  test('native* 在不可用时统一返回 null', () {
    expect(nativeAesCbcDecrypt(Uint8List(16), Uint8List(16), Uint8List(32)),
        isNull);
    expect(nativeAesCbcEncrypt(Uint8List(16), Uint8List(16), Uint8List(32)),
        isNull);
    expect(nativeSm3(Uint8List(4)), isNull);
  });
}
