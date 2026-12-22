// flutter test --no-pub tool/epub_bench.dart -r expanded
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/importer.dart';

void main() {
  test('EPUB 内存导入（合成图文书，含 ZIP 解压、HTML 解析与图片读取）', benchmark);
}

Future<void> benchmark() async {
  for (final exact in [true, false]) {
    const count = 1000;
    final zip = Archive()
      ..addFile(ArchiveFile.string('mimetype', 'application/epub+zip'))
      ..addFile(
        ArchiveFile.string('O/book.opf', '''
        <package><manifest>
          <item id="ch" href="ch.xhtml" media-type="application/xhtml+xml"/>
        </manifest><spine><itemref idref="ch"/></spine></package>'''),
      );
    final html = StringBuffer('<html><body>');
    for (var i = 0; i < count; i++) {
      final ext = exact ? 'png' : 'PNG';
      html.write('<img src="Images/$i.$ext">');
      zip.addFile(ArchiveFile.string('O/Images/$i.png', 'page$i'));
    }
    zip.addFile(ArchiveFile.string('O/ch.xhtml', '$html</body></html>'));
    final bytes = Uint8List.fromList(ZipEncoder().encode(zip)!);
    final samples = <int>[];
    for (var round = 0; round < 9; round++) {
      final watch = Stopwatch()..start();
      final book = await parseBytes(bytes, 'bench.epub');
      watch.stop();
      final images = book.chapterFigures.single;
      if (images.length != count) throw StateError('图片数量不匹配');
      for (var i = 0; i < count; i++) {
        if (utf8.decode(images[i]) != 'page$i') throw StateError('图片顺序错误 $i');
      }
      if (round >= 2) samples.add(watch.elapsedMicroseconds);
    }
    samples.sort();
    print('epub/$count exact=$exact median_us=${samples[3]} samples=$samples');
  }
}
