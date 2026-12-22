import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<ui.Image> _stripes(int w, int h) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  const colors = <Color>[
    Color(0xFFFF3B30),
    Color(0xFFFFCC00),
    Color(0xFF34C759),
    Color(0xFF00C7BE),
    Color(0xFF007AFF),
    Color(0xFFAF52DE),
  ];
  final bandW = w / colors.length;
  for (var i = 0; i < colors.length; i++) {
    canvas.drawRect(
      Rect.fromLTWH(i * bandW, 0, bandW + 0.5, h.toDouble()),
      Paint()..color = colors[i],
    );
  }
  // 斜向细线，位移更容易看见
  final line = Paint()
    ..color = Colors.white.withValues(alpha: 0.9)
    ..strokeWidth = 1.5;
  for (var i = -h; i < w; i += 10) {
    canvas.drawLine(
      Offset(i.toDouble(), 0),
      Offset(i + h.toDouble(), h.toDouble()),
      line,
    );
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(w, h);
  picture.dispose();
  return image;
}

Future<void> _save(ui.Image image, String path) async {
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  final file = File(path);
  await file.parent.create(recursive: true);
  await file.writeAsBytes(data!.buffer.asUint8List());
}

void main() {
  test('debug lens', () async {
    const w = 240.0;
    const h = 90.0;
    final content = await _stripes(480, 180);
    final program = await ui.FragmentProgram.fromAsset(
      'shaders/glass_lens.frag',
    );

    for (final dpr in <double>[1, 2]) {
      final shader = program.fragmentShader();
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawRect(
        const Rect.fromLTWH(0, 0, w, h),
        Paint()..color = const Color(0xFFEEEEEE),
      );
      canvas.save();
      canvas.scale(dpr);
      final rect = const Rect.fromLTWH(0, 0, w, h);
      shader
        ..setFloat(0, rect.width)
        ..setFloat(1, rect.height)
        ..setFloat(2, 0)
        ..setFloat(3, 0)
        ..setFloat(4, rect.height / 2)
        ..setFloat(5, rect.height / 2)
        ..setFloat(6, rect.height / 2)
        ..setFloat(7, rect.height / 2)
        ..setFloat(8, 24)
        ..setFloat(9, -24)
        ..setFloat(10, 0)
        ..setFloat(11, 1)
        ..setFloat(12, dpr)
        ..setFloat(13, 0)
        ..setFloat(14, 0)
        ..setFloat(15, content.width.toDouble())
        ..setFloat(16, content.height.toDouble())
        ..setImageSampler(0, content);
      canvas.clipPath(
        Path()..addRRect(
          RRect.fromRectAndRadius(rect, Radius.circular(rect.height / 2)),
        ),
      );
      canvas.drawRect(rect, Paint()..shader = shader);
      canvas.restore();

      final picture = recorder.endRecording();
      final image = await picture.toImage((w * dpr).round(), (h * dpr).round());
      picture.dispose();
      await _save(image, '.shots/debug_lens_dpr${dpr.toInt()}.png');
      image.dispose();
      shader.dispose();
    }
    content.dispose();
  });
}
