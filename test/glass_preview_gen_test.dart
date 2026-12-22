// 离屏样张：按 App 里真实的绘制顺序画一颗 Dock（容器 + 选择器），导出 PNG。
// `flutter test test/glass_preview_gen_test.dart` → .shots/dock_shader_preview.png
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const String _wallpaperAsset = 'assets/wallpaper_default.webp';

Future<ui.Image> _wallpaper(int w, int h) async {
  final file = File(_wallpaperAsset);
  final Uint8List bytes;
  if (file.existsSync()) {
    bytes = await file.readAsBytes();
  } else {
    // 干净检出时退回 demo 目录里那张。
    bytes = await File(
      '.demo/catalog/assets/composeResources/glass.app.generated.resources/'
      'drawable/wallpaper_light.webp',
    ).readAsBytes();
  }
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  final img = frame.image;

  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final scale = math.max(w / img.width, h / img.height);
  final dw = img.width * scale;
  final dh = img.height * scale;
  canvas.drawImageRect(
    img,
    Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
    Rect.fromLTWH((w - dw) / 2, (h - dh) / 2, dw, dh),
    Paint()..filterQuality = FilterQuality.high,
  );
  final picture = recorder.endRecording();
  final out = await picture.toImage(w, h);
  picture.dispose();
  img.dispose();
  return out;
}

/// 与 GlassSurface._compose 同一条链：模糊 8dp + 饱和 1.5。
Future<ui.Image> _process(ui.Image base, double dpr) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawImage(
    base,
    Offset.zero,
    Paint()
      ..filterQuality = FilterQuality.high
      ..imageFilter = ui.ImageFilter.blur(sigmaX: 8 * dpr, sigmaY: 8 * dpr)
      ..colorFilter = ColorFilter.matrix(<double>[
        1.13, 0.15, 0.02, 0, 0, //
        0.06, 1.29, 0.06, 0, 0, //
        0.03, 0.07, 1.36, 0, 0, //
        0, 0, 0, 1, 0, //
      ]),
  );
  final picture = recorder.endRecording();
  final out = await picture.toImage(base.width, base.height);
  picture.dispose();
  return out;
}

Future<void> _save(ui.Image image, String path) async {
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  final file = File(path);
  await file.parent.create(recursive: true);
  await file.writeAsBytes(data!.buffer.asUint8List());
}

void main() {
  test('生成 Dock 样张', () async {
    const dpr = 2.0;
    const width = 360.0;
    const height = 160.0;
    final base = await _wallpaper(
      (width * dpr).round(),
      (height * dpr).round(),
    );
    final content = await _process(base, dpr);

    final lens = (await ui.FragmentProgram.fromAsset('shaders/glass_lens.frag'))
        .fragmentShader();
    final hl = (await ui.FragmentProgram.fromAsset(
      'shaders/glass_highlight.frag',
    )).fragmentShader();

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.scale(dpr);
    canvas.drawImageRect(
      base,
      Rect.fromLTWH(0, 0, base.width.toDouble(), base.height.toDouble()),
      const Rect.fromLTWH(0, 0, width, height),
      Paint(),
    );

    void capsule({
      required Rect rect,
      required double radius,
      required double refractionHeight,
      required double amount,
      required bool chromatic,
      required Color surface,
      required double highlightAlpha,
      required double highlightWidth,
    }) {
      lens
        ..setFloat(0, rect.width)
        ..setFloat(1, rect.height)
        ..setFloat(2, 0)
        ..setFloat(3, 0)
        ..setFloat(4, radius)
        ..setFloat(5, radius)
        ..setFloat(6, radius)
        ..setFloat(7, radius)
        ..setFloat(8, refractionHeight)
        ..setFloat(9, -amount)
        ..setFloat(10, 0)
        ..setFloat(11, chromatic ? 1 : 0)
        ..setFloat(12, dpr)
        ..setFloat(13, rect.left * dpr)
        ..setFloat(14, rect.top * dpr)
        ..setFloat(15, content.width.toDouble())
        ..setFloat(16, content.height.toDouble())
        ..setImageSampler(0, content);

      final local = Path()
        ..addRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(0, 0, rect.width, rect.height),
            Radius.circular(radius),
          ),
        );

      canvas.save();
      canvas.translate(rect.left, rect.top);
      canvas.clipPath(local);
      canvas.drawRect(
        Rect.fromLTWH(0, 0, rect.width, rect.height),
        Paint()..shader = lens,
      );
      canvas.drawRect(
        Rect.fromLTWH(0, 0, rect.width, rect.height),
        Paint()..color = surface,
      );
      if (highlightAlpha > 0) {
        hl
          ..setFloat(0, rect.width)
          ..setFloat(1, rect.height)
          ..setFloat(2, radius)
          ..setFloat(3, radius)
          ..setFloat(4, radius)
          ..setFloat(5, radius)
          ..setFloat(6, highlightAlpha)
          ..setFloat(7, highlightAlpha)
          ..setFloat(8, highlightAlpha)
          ..setFloat(9, highlightAlpha)
          ..setFloat(10, 45 * math.pi / 180)
          ..setFloat(11, 1);
        canvas.drawPath(
          local,
          Paint()
            ..shader = hl
            ..style = PaintingStyle.stroke
            ..strokeWidth = highlightWidth
            ..blendMode = BlendMode.plus
            ..maskFilter = const ui.MaskFilter.blur(ui.BlurStyle.normal, 0.5),
        );
      }
      canvas.restore();
    }

    // 容器 64dp（lens 24/24）
    capsule(
      rect: const Rect.fromLTWH(16, 56, 328, 64),
      radius: 32,
      refractionHeight: 24,
      amount: 24,
      chromatic: false,
      surface: const Color(0x24FAFAFA),
      highlightAlpha: 0.62,
      highlightWidth: 1,
    );
    // 选择器 56dp，按下态（lens 10/14 + 色散）
    capsule(
      rect: const Rect.fromLTWH(20, 60, 78, 56),
      radius: 28,
      refractionHeight: 10,
      amount: 14,
      chromatic: true,
      surface: const Color(0x1A000000),
      highlightAlpha: 0.32,
      highlightWidth: 1,
    );

    final picture = recorder.endRecording();
    final image = await picture.toImage(
      (width * dpr).round(),
      (height * dpr).round(),
    );
    picture.dispose();
    await _save(image, '.shots/dock_shader_preview.png');
    image.dispose();
    base.dispose();
    content.dispose();
    lens.dispose();
    hl.dispose();
  });
}
