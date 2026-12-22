import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/comic_page.dart';

void main() {
  test('rearrangeJmRgba 与 Rust descramble_rgba 同序（行号校验）', () {
    const w = 1, h = 10, num = 3;
    final src = Uint8List(w * h * 4);
    for (var y = 0; y < h; y++) {
      src[y * 4] = y;
    }
    final out = rearrangeJmRgba(src, w, h, num);
    expect([for (var y = 0; y < h; y++) out[y * 4]], [6, 7, 8, 9, 3, 4, 5, 0, 1, 2]);
    expect(rearrangeJmRgba(src, w, h, 20).every((v) => v == 0), isTrue);
  });

  testWidgets('禁漫条带反混淆保持尺寸且与原件不同', (tester) async {
    final f = File('D:/tmp/jm_1497875_00001.webp');
    if (!f.existsSync()) return;
    await tester.runAsync(() async {
      final bytes = await f.readAsBytes();
      Future<ui.Image> decode(Uint8List b) async {
        final c = await ui.instantiateImageCodec(b);
        final fr = await c.getNextFrame();
        return fr.image;
      }
      final before = await decode(bytes);
      final out = await descrambleJm(bytes, 12);
      expect(out, isNotNull);
      final after = await decode(out!);
      expect(after.width, before.width);
      expect(after.height, before.height);
      final a = await before.toByteData(format: ui.ImageByteFormat.rawRgba);
      final b = await after.toByteData(format: ui.ImageByteFormat.rawRgba);
      expect(a, isNotNull);
      expect(b, isNotNull);
      expect(a!.buffer.asUint8List(), isNot(equals(b!.buffer.asUint8List())));
    });
  });
}
