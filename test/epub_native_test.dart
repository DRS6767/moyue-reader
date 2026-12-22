import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/epub_native.dart';

/// 降级契约：本机（无 `.so` / 非 Android）原生一定不可用，返回 null，
/// `importer.dart` 自动回落原 `package:html` DOM walk，行为完全不变。
void main() {
  test('本机无 .so：nativeEpubChapter 返回 null，不抛异常', () {
    expect(nativeEpubChapter('<html><body><p>hi</p></body></html>'), isNull);
    expect(nativeEpubChapter(''), isNull);
    expect(nativeEpubChapter('<html><body><img src="a.jpg"></body></html>'), isNull);
  });
}