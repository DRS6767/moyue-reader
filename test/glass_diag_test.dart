// 诊断样张：背景画高对比棋盘 + 网格，看玻璃边缘是否把网格掰弯。
// `flutter test test/glass_diag_test.dart` → .shots/dock_grid_diag.png
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('网格折射诊断', () async {
    const dpr = 2.0;
    const width = 360.0;
    const height = 160.0;

    // ① 背景：棋盘 + 竖线，任何位移都会立刻看出来
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.scale(dpr);
    for (var y = 0; y < 160; y += 20) {
      for (var x = 0; x < 360; x += 20) {
        final on = ((x ~/ 20) + (y ~/ 20)) % 2 == 0;
        canvas.drawRect(
          Rect.fromLTWH(x.toDouble(), y.toDouble(), 20, 20),
          Paint()
            ..color = on ? const Color(0xFF1F6FEB) : const Color(0xFFE8F0FE),
        );
      }
    }
    final grid = Paint()
      ..color = const Color(0xFFE11D48)
      ..strokeWidth = 1.5;
    for (var x = 0.0; x < 360; x += 40) {
      canvas.drawLine(Offset(x, 0), Offset(x, 160), grid);
    }
    final pic = recorder.endRecording();
    final shot = await pic.toImage(
      (width * dpr).round(),
      (height * dpr).round(),
    );
    pic.dispose();

    // ② 模拟 GlassSurface 快照：模糊 8dp
    final blurRec = ui.PictureRecorder();
    Canvas(blurRec).drawImage(
      shot,
      Offset.zero,
      Paint()
        ..imageFilter = ui.ImageFilter.blur(sigmaX: 8 * dpr, sigmaY: 8 * dpr),
    );
    final blurredPic = blurRec.endRecording();
    final content = await blurredPic.toImage(
      (width * dpr).round(),
      (height * dpr).round(),
    );
    blurredPic.dispose();

    // ③ 同一颗 Dock 的形状与参数
    final lens = (await ui.FragmentProgram.fromAsset('shaders/glass_lens.frag'))
        .fragmentShader();
    final out = ui.PictureRecorder();
    final c = Canvas(out);
    c.scale(dpr);
    c.drawImageRect(
      shot,
      Rect.fromLTWH(0, 0, shot.width.toDouble(), shot.height.toDouble()),
      const Rect.fromLTWH(0, 0, width, height),
      Paint(),
    );

    const rect = Rect.fromLTWH(16, 56, 328, 64);
    const radius = 32.0;
    lens
      ..setFloat(0, rect.width)
      ..setFloat(1, rect.height)
      ..setFloat(2, 0)
      ..setFloat(3, 0)
      ..setFloat(4, radius)
      ..setFloat(5, radius)
      ..setFloat(6, radius)
      ..setFloat(7, radius)
      ..setFloat(8, 24)
      ..setFloat(9, -24)
      ..setFloat(10, 0)
      ..setFloat(11, 0)
      ..setFloat(12, dpr)
      ..setFloat(13, rect.left * dpr)
      ..setFloat(14, rect.top * dpr)
      ..setFloat(15, content.width.toDouble())
      ..setFloat(16, content.height.toDouble())
      ..setImageSampler(0, content);

    c.save();
    c.translate(rect.left, rect.top);
    final local = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(0, 0, 328, 64),
          const Radius.circular(radius),
        ),
      );
    c.clipPath(local);
    c.drawRect(const Rect.fromLTWH(0, 0, 328, 64), Paint()..shader = lens);
    c.drawRect(
      const Rect.fromLTWH(0, 0, 328, 64),
      Paint()..color = const Color(0x24FAFAFA),
    );
    c.restore();

    final picture = out.endRecording();
    final image = await picture.toImage(
      (width * dpr).round(),
      (height * dpr).round(),
    );
    picture.dispose();
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    final file = File('.shots/dock_grid_diag.png');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(data!.buffer.asUint8List());
    image.dispose();
    shot.dispose();
    content.dispose();
    lens.dispose();
    expect(file.existsSync(), isTrue);
  });
}
