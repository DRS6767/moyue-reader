import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/manga/upscale.dart';
import 'package:moyue_reader/manga/upscale_native.dart';

/// 降级契约：`flutter test` 里没有 libhanmap.so，原生超分必须静默回落
/// 纯 Dart，且结果依旧正确（这条 path 就是绝大多数单测与桌面上跑的路）。
void main() {
  test('upscale native unavailable in flutter test', () {
    expect(upscaleNativeReady, isFalse,
        reason: 'flutter test 跑在宿主，没有 .so，必须降级');
    expect(nativeScaleRgba(Uint8List(64), 4, 4, 8, 8, 3, 0.35), isNull);
  });

  test('scaleRgba 放大后尺寸正确、像素合法', () {
    const sw = 16, sh = 12;
    final src = Uint8List(sw * sh * 4);
    for (var i = 0; i < sw * sh; i++) {
      src[i * 4] = (i * 11) & 0xff;
      src[i * 4 + 1] = (i * 23) & 0xff;
      src[i * 4 + 2] = (i * 37) & 0xff;
      src[i * 4 + 3] = 255;
    }
    final (out, hasAlpha) = scaleRgba(src, sw, sh, 32, 24);
    expect(out.length, 32 * 24 * 4);
    expect(hasAlpha, isFalse);
    // 纯不透明输入放大后仍不透明（无 alpha 路径不动 A 通道）
    for (var i = 3; i < out.length; i += 4) {
      expect(out[i], 255);
    }
  });

  test('scaleRgba 四核都能跑，尺寸不变时原样返回', () {
    const sw = 10, sh = 8;
    final src = Uint8List(sw * sh * 4)..fillRange(0, sw * sh * 4, 128);
    for (final k in UpscaleKernel.values) {
      final (out, _) = scaleRgba(src, sw, sh, 20, 16, kernel: k);
      expect(out.length, 20 * 16 * 4, reason: 'kernel=${k.name}');
    }
    final (same, _) = scaleRgba(src, sw, sh, sw, sh);
    expect(same.length, sw * sh * 4);
  });

  test('含 alpha 的图放大后 hasAlpha=true', () {
    const sw = 8, sh = 8;
    final src = Uint8List(sw * sh * 4);
    for (var i = 0; i < sw * sh; i++) {
      src[i * 4] = 200;
      src[i * 4 + 1] = 100;
      src[i * 4 + 2] = 50;
      src[i * 4 + 3] = i.isEven ? 255 : 0;
    }
    final (out, hasAlpha) = scaleRgba(src, sw, sh, 16, 16);
    expect(hasAlpha, isTrue);
    expect(out.length, 16 * 16 * 4);
  });
}
