import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/codec_native.dart' as cn;

/// 降级契约：本机（无 .so）原生一定不可用，所有入口返回 null，由调用方
/// 回落 `dart:convert` / `dart:io` / Dart 排序，行为完全不变。
void main() {
  test('本机无 .so：codecNativeReady=false，三个入口全部返 null', () {
    expect(cn.codecNativeReady, isFalse);
    expect(cn.nativeBase64Decode('YWJj'), isNull);
    expect(cn.nativeGzipDecompress(Uint8List.fromList([0x1f, 0x8b])), isNull);
    expect(cn.nativeNaturalSort(<String>['p10.jpg', 'p2.jpg']), isNull);
  });
}