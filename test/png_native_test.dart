import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/manga/png_native.dart' as pn;

void main() {
  test('本机无 .so：pngNativeReady=false，nativePngEncode 返 null', () {
    expect(pn.pngNativeReady, isFalse);
    final rgba = Uint8List(4 * 4 * 4);
    final out = pn.nativePngEncode(rgba, 4, 4, alpha: true, level: 6);
    expect(out, isNull);
  });

  test('尺寸不足也返 null（不越界读）', () {
    final out = pn.nativePngEncode(Uint8List(8), 4, 4, alpha: true, level: 6);
    expect(out, isNull);
  });
}
