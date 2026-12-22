import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/zip_native.dart' as zn;

/// 降级契约 + 编码正确性：在本机（无 .so）原生一定不可用，
/// 走 nativeZipBuild 必须返回 null，让上层回落 package:archive。
void main() {
  test('本机无 .so：zipNativeReady=false，nativeZipBuild 返 null', () {
    expect(zn.zipNativeReady, isFalse);
    final out = zn.nativeZipBuild([
      zn.ZipEntry('mimetype', Uint8List.fromList('application/epub+zip'.codeUnits),
          compress: false),
    ]);
    expect(out, isNull);
  });

  test('本机无 .so：nativeZipExtract 返 null，降级 package:archive', () {
    final out = zn.nativeZipExtract(Uint8List.fromList([1, 2, 3, 4]));
    expect(out, isNull);
  });

  test('ZipExtractEntry 保留名字与解压字节', () {
    final e = zn.ZipExtractEntry('a/1.jpg', Uint8List.fromList([9, 8]));
    expect(e.name, 'a/1.jpg');
    expect(e.data, [9, 8]);
  });

  test('ZipEntry 默认 compress=true，可显式关掉', () {
    final a = zn.ZipEntry('a.txt', Uint8List.fromList([1, 2, 3]));
    final b = zn.ZipEntry('mimetype', Uint8List.fromList([1, 2, 3]), compress: false);
    expect(a.compress, isTrue);
    expect(b.compress, isFalse);
  });
}
