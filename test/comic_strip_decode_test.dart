/// 条漫连读图片按屏宽档位解码（v1.25.1）。
///
/// 起因：条漫连读（`comicMode==0`）走 `_strip()`，`fitWidth` 撑满屏宽、
/// 没有缩放手势，但图片此前用裸 `Image.memory/file`（无 `cacheWidth`）⇒
/// 每张按原图全尺寸解码 —— 1200×1800 ≈ 8MB 位图，一屏两三张、缓存几十张
/// 就是几百 MB，滚动时反复解码 / 驱逐，正是「翻漫画卡一下」。
///
/// 翻页 / 双页模式有 `_Zoomable`（双击放大到 4×），必须保持原图，不能下采样。
/// 所以修法只作用在条漫分支：传 `decodeWidth`，翻页分支传 null。
///
/// 断言方式：拦 `PaintingBinding.instantiateImageCodecWithSize`，
/// `getTargetSize == null` = 全尺寸（FULL），否则按目标宽度解（RESIZED）。
library;

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/manga/comic_picture.dart';
import 'package:moyue_reader/ui/manga/strip_layout.dart';

/// 一张真实的 96×128 PNG（纯色）。
Uint8List _png() {
  const b64 =
      'iVBORw0KGgoAAAANSUhEUgAAAGAAAACACAYAAABxYvLzAAAAJUlEQVR4nO3BAQ0AAADCoPdP'
      'b4gHAAAAAAAAAAAAAAAAAAAA4NsAHhgAAX0aVLQAAAAASUVORK5CYII=';
  const table =
      'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  final out = <int>[];
  var buf = 0, bits = 0;
  for (final c in b64.codeUnits) {
    final v = table.indexOf(String.fromCharCode(c));
    if (v < 0) continue;
    buf = (buf << 6) | v;
    bits += 6;
    if (bits >= 8) {
      bits -= 8;
      out.add((buf >> bits) & 0xff);
    }
  }
  return Uint8List.fromList(out);
}

class _ProbeBinding extends AutomatedTestWidgetsFlutterBinding {
  final List<String> calls = <String>[];

  @override
  Future<ui.Codec> instantiateImageCodecWithSize(
    ui.ImmutableBuffer buffer, {
    ui.TargetImageSizeCallback? getTargetSize,
  }) {
    if (getTargetSize == null) {
      calls.add('FULL');
    } else {
      final t = getTargetSize(96, 128);
      final w = t.width ?? 0;
      calls.add('RESIZED(${w.toStringAsFixed(0)})');
    }
    return super.instantiateImageCodecWithSize(buffer,
        getTargetSize: getTargetSize);
  }
}

void main() {
  final binding = _ProbeBinding();

  setUp(() {
    PaintingBinding.instance.imageCache.clear();
    binding.calls.clear();
  });

  Widget wrap(Widget img) => MaterialApp(
        home: Center(child: SizedBox(width: 120, height: 160, child: img)),
      );

  group('解码档位纯函数', () {
    test('常见手机屏宽落在 720~1440 档，不返回原图尺寸档', () {
      // 360dp × dpr 3 = 1080 → 恰好档位；390 × 3 = 1170 → 1200
      expect(comicStripDecodeWidth(360, 3), 1080);
      expect(comicStripDecodeWidth(390, 3), 1200);
      expect(comicStripDecodeWidth(430, 3), 1440);
      // 折叠屏展开
      expect(comicStripDecodeWidth(720, 2), 1440);
    });

    test('档位单调递增、超上限兜到最大档、异常输入兜到首档', () {
      final steps = kComicStripDecodeSteps;
      for (var i = 1; i < steps.length; i++) {
        expect(steps[i] > steps[i - 1], isTrue);
      }
      expect(comicStripDecodeWidth(4000, 4), steps.last);
      expect(comicStripDecodeWidth(0, 3), steps.first);
      expect(comicStripDecodeWidth(360, 0), steps.first);
    });
  });

  testWidgets('条漫连读：加 decodeWidth 后按屏宽档位解码，不再全尺寸',
      (tester) async {
    await tester.pumpWidget(wrap(comicPicture(
      bytes: _png(),
      fit: BoxFit.fitWidth,
      fillWidth: true,
      decodeWidth: comicStripDecodeWidth(360, 3),
      errorBuilder: () => const SizedBox.shrink(),
    )));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    debugPrint('条漫（有档位）解码=${binding.calls}');
    expect(binding.calls, isNotEmpty, reason: '应当解码一次');
    expect(binding.calls.where((c) => c == 'FULL'), isEmpty,
        reason: '条漫连读绝不能按原图全尺寸解码');
    expect(binding.calls.every((c) => c.startsWith('RESIZED')), isTrue);
  });

  testWidgets('翻页 / 双页：不传 decodeWidth 时保持原图全尺寸（供 4× 放大）',
      (tester) async {
    await tester.pumpWidget(wrap(comicPicture(
      bytes: _png(),
      fit: BoxFit.contain,
      fillWidth: false,
      decodeWidth: null,
      errorBuilder: () => const SizedBox.shrink(),
    )));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    debugPrint('翻页（无档位）解码=${binding.calls}');
    expect(binding.calls, contains('FULL'),
        reason: '翻页模式要放大到 4×，必须保留原图清晰度，不能下采样');
  });

  testWidgets('本地文件封面同样带 ResizeImage 档位（不按原图全尺寸）', (tester) async {
    final dir = Directory.systemTemp.createTempSync('comic_strip');
    final f = File('${dir.path}/page.png')..writeAsBytesSync(_png());

    await tester.pumpWidget(wrap(comicPicture(
      file: f,
      fit: BoxFit.fitWidth,
      fillWidth: true,
      decodeWidth: comicStripDecodeWidth(390, 3),
      errorBuilder: () => const SizedBox.shrink(),
    )));
    await tester.pump();

    final img = tester.widget<Image>(find.byType(Image));
    final provider = img.image;
    expect(provider, isA<ResizeImage>(),
        reason: '有 decodeWidth 时 FileImage 必须被 ResizeImage 包住');
    expect((provider as ResizeImage).width, comicStripDecodeWidth(390, 3));

    // 同步删不掉就留给系统清理，不让测试因 Windows 文件占用而失败。
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });
}
