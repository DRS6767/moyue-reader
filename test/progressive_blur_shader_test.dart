import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<ui.Image> _solid(int w, int h, Color color) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    Paint()..color = color,
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(w, h);
  picture.dispose();
  return image;
}

Future<ByteData> _render(
  ui.FragmentShader shader, {
  required int w,
  required int h,
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    Paint()..shader = shader,
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(w, h);
  picture.dispose();
  final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  image.dispose();
  return bytes!;
}

void main() {
  test('渐进模糊 shader：0.42→1.0 渐隐，顶部 42% 满强度且实色保持原样', () async {
    final program = await ui.FragmentProgram.fromAsset(
      'shaders/glass_progressive_blur.frag',
    );
    const w = 40;
    const h = 100;
    final input = await _solid(w, h, const Color(0xFF808080));
    const sigmaPx = 30.0;
    const taps = 5;
    final step = sigmaPx * 0.355;
    final weights = List<double>.filled(taps, 0);
    var weightSum = 1.0;
    for (var i = 0; i < taps; i++) {
      final d = (i + 1) * step;
      final weight = math.exp(-(d * d) / (2 * sigmaPx * sigmaPx));
      weights[i] = weight;
      weightSum += 2 * weight;
    }

    final shader = program.fragmentShader()
      ..setFloat(0, w.toDouble())
      ..setFloat(1, h.toDouble())
      ..setFloat(2, h.toDouble())
      ..setFloat(3, step)
      ..setFloat(9, 1.0 / weightSum)
      ..setFloat(10, 1.0) // 纵向趟：带渐隐
      ..setFloat(11, 0.0) // 上移偏移（原版测试不偏移）
      ..setImageSampler(0, input);
    for (var i = 0; i < taps; i++) {
      shader.setFloat(4 + i, weights[i]);
    }

    final bytes = await _render(shader, w: w, h: h);
    int alphaAt(int y) => bytes.getUint8((y * w + w ~/ 2) * 4 + 3);

    // 1.34.156：0..42% 满强度不透明。
    for (var y = 0; y < 42; y++) {
      expect(alphaAt(y), 255, reason: 'y=$y 在顶部 42% 内必须满强度不透明');
    }
    // 42%..100% 单调渐隐到透明。
    final a50 = alphaAt(50);
    final a70 = alphaAt(70);
    final a90 = alphaAt(90);
    expect(a50, inExclusiveRange(0, 255));
    expect(a70, inExclusiveRange(0, 255));
    expect(a90, inExclusiveRange(0, 255));
    expect(a50, greaterThan(a70));
    expect(a70, greaterThan(a90));
    expect(alphaAt(99), 0);

    // 中心颜色保持灰色（实色输入经归一化高斯后仍是同一颜色）。
    final mid = (20 * w + w ~/ 2) * 4;
    expect(bytes.getUint8(mid), closeTo(0x80, 2));
    expect(bytes.getUint8(mid + 1), closeTo(0x80, 2));
    expect(bytes.getUint8(mid + 2), closeTo(0x80, 2));

    shader.dispose();
    input.dispose();
  });
}
