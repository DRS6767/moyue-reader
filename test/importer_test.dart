import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/native.dart';
import 'package:moyue_reader/data/importer.dart';

PickedFile _pf(String name) => PickedFile('test/fixtures/$name', name);

void main() {
  test('EPUB 插图优先精确路径，同名兜底保留包内顺序，绝对路径不误匹配', () async {
    final zip = Archive()
      ..addFile(ArchiveFile.string('mimetype', 'application/epub+zip'))
      ..addFile(
        ArchiveFile.string('O/book.opf', '''
        <package><manifest>
          <item id="ch" href="Text/one.xhtml" media-type="application/xhtml+xml"/>
        </manifest><spine><itemref idref="ch"/></spine></package>'''),
      )
      ..addFile(
        ArchiveFile.string('O/Text/one.xhtml', '''
        <html><body>
          <img src="no/ART.png?v=2#x"><img src="art.png">
          <img src="/ART.png"><img src="no/art.png"><img src="lost.png">
          <img src="../art.png"><img src="ROOT.png">
        </body></html>'''),
      )
      ..addFile(ArchiveFile.string('Other/Art.png', 'a'))
      ..addFile(ArchiveFile.string('O/art.png', 'b'))
      ..addFile(ArchiveFile.string('O/Text/art.png', 'c'))
      ..addFile(ArchiveFile.string('root.PNG', 'd'));
    final bytes = Uint8List.fromList(ZipEncoder().encode(zip)!);
    final book = await parseBytes(bytes, 'test.epub');
    expect(book.chapterFigures.single.map((b) => utf8.decode(b)), [
      'a',
      'c',
      'a',
      'b',
      'd',
    ]);
  });

  test('TXT 解析出书名、作者与章节', () async {
    final b = await parseFile(_pf('测试之书.txt'));
    expect(b.title, '测试之书');
    expect(b.author, '墨月');
    expect(b.count, 5);
    expect(b.chapterNames.first, contains('第1章'));
    expect(b.chapterBodies.first, contains('这是第1章的正文内容'));
    expect(b.chapterBodies.every((e) => e.length > 50), isTrue);
  });

  test('EPUB 按 spine 拆章', () async {
    final b = await parseFile(_pf('测试小说.epub'));
    expect(b.count, 3);
    expect(b.title, '测试小说');
    expect(b.chapterNames.first, contains('第1章'));
    expect(b.chapterBodies.first, contains('EPUB 正文段落文字'));
  });

  test('EPUB 正文插图：位置保留成 image:// 行，字节按章收齐', () async {
    final b = await parseFile(_pf('测试插图.epub'));
    expect(b.title, '插图测试书');
    expect(b.count, 2);

    // 第一章没有插图：不能凭空多出图片行
    expect(
      b.chapterBodies[0].split('\n').any((l) => l.startsWith('image://')),
      isFalse,
    );

    // 第二章两张图，位置在「图前」「两张图中间」「图后」之间
    final lines = b.chapterBodies[1].split('\n');
    final marks = <int>[];
    for (var i = 0; i < lines.length; i++) {
      if (lines[i].startsWith('image://')) marks.add(i);
    }
    expect(marks.length, 2);
    final before = lines.indexWhere((l) => l.contains('图前'));
    final middle = lines.indexWhere((l) => l.contains('两张图中间'));
    final after = lines.indexWhere((l) => l.contains('图后的收尾'));
    expect(marks[0], greaterThan(before));
    expect(marks[0], lessThan(middle));
    expect(marks[1], greaterThan(middle));
    expect(marks[1], lessThan(after));

    // 字节收齐，且是真的 PNG（8 字节签名）
    expect(b.chapterFigures.length, b.count);
    expect(b.chapterFigures[0], isEmpty);
    expect(b.chapterFigures[1].length, 2);
    for (final fig in b.chapterFigures[1]) {
      expect(fig.sublist(1, 4), [0x50, 0x4E, 0x47]);
    }
  });

  test('CBZ 按目录分话', () {
    final bytes = File('test/fixtures/测试漫画.cbz').readAsBytesSync();
    final c = parseComicArchive(_pf('测试漫画.cbz'), bytes);
    expect(c.chapterNames.length, 3);
    expect(c.chapterImages.length, 3);
    expect(c.chapterImages.first.length, 3);
    expect(c.pages, 9);
    // 图片字节应是完整 PNG（文件头）
    expect(c.chapterImages.first.first.sublist(1, 4), [0x50, 0x4E, 0x47]);
    expect(c.chapterImages.first.first, isA<Uint8List>());
  });

  test('CBZ 目录/文件名自然排序，过滤根目录 ._ 与 __MACOSX', () {
    List<int> png(int mark) => [0x89, 0x50, 0x4E, 0x47, mark];
    final zip = Archive()
      ..addFile(ArchiveFile('第10话/p10.jpg', 5, png(10)))
      ..addFile(ArchiveFile('第10话/p2.jpg', 5, png(2)))
      ..addFile(ArchiveFile('第2话/001.jpg', 5, png(20)))
      ..addFile(ArchiveFile('第1话/001.jpg', 5, png(1)))
      ..addFile(ArchiveFile('第2话/说明.txt', 5, utf8.encode('note!')))
      ..addFile(ArchiveFile('._root.jpg', 5, png(99)))
      ..addFile(ArchiveFile('__MACOSX/第1话/._001.jpg', 5, png(98)));
    final bytes = Uint8List.fromList(ZipEncoder().encode(zip)!);
    final c = parseComicArchive(_pf('排序.cbz'), bytes);
    expect(c.chapterNames, ['第1话', '第2话', '第10话']);
    expect(c.pages, 4);
    expect(c.chapterImages.map((e) => e.length), [1, 1, 2]);
    // p2 必须排在 p10 前（旧实现先比第一段数字，再按字符串比会颠倒）
    expect(c.chapterImages[2].map((e) => e[4]), [2, 10]);
  });

  test('isComicArchive 只认 cbz/zip', () {
    expect(isComicArchive(_pf('a.cbz')), isTrue);
    expect(isComicArchive(_pf('a.zip')), isTrue);
    expect(isComicArchive(_pf('a.epub')), isFalse);
    expect(isComicArchive(_pf('a.txt')), isFalse);
  });

  test('GBK 文本回退解码', () {
    // "第一章 测试" 的 GBK 字节
    final gbkBytes = <int>[0xB5, 0xDA, 0xD2, 0xBB, 0xD5, 0xC2];
    expect(decodeText(gbkBytes), '第一章');
    expect(decodeText(Uint8List.fromList(utf8.encode('第一章'))), '第一章');
  });
}
