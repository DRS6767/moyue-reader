/// 导出格式的字节级验证。
///
/// EPUB 是 zip，但**顺序和压缩方式**都是规范的一部分：第一个条目必须是
/// `mimetype`、内容 `application/epub+zip`、并且**不能压缩**。这三点错了
/// 多数阅读器直接判「不是有效的 EPUB」，而不是给个警告。所以这组用例
/// 不只检查「能解出内容」，还逐条检查 zip 条目顺序与方法。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/export_format.dart';

List<ExportChapter> _chapters() => const [
  ExportChapter('第一章 开始', '第一段内容。\n第二段内容。'),
  ExportChapter('第二章 继续', '第三章之前的正文。'),
];

Archive _unzip(Uint8List bytes) => ZipDecoder().decodeBytes(bytes);

/// zip 本地文件头的压缩方法（0 = stored，8 = deflate）。
///
/// 不从 Archive 对象读：解出来的 `ArchiveFile` 不带「原始压缩方法」，
/// 要判断「mimetype 真的没被压」只能回到字节层。
int _firstEntryCompression(Uint8List bytes) {
  // 本地文件头：signature(4) version(2) flags(2) method(2) ...
  expect(bytes[0], 0x50); // P
  expect(bytes[1], 0x4b); // K
  expect(bytes[2], 0x03);
  expect(bytes[3], 0x04);
  final method = bytes[8] | (bytes[9] << 8);
  return method;
}

String _firstEntryName(Uint8List bytes) {
  // 本地文件头的文件名长度在偏移 26，文件名从 30 开始
  final nameLen = bytes[26] | (bytes[27] << 8);
  return utf8.decode(bytes.sublist(30, 30 + nameLen));
}

void main() {
  group('TXT', () {
    test('带书名 / 作者 / 来源，章节按顺序', () {
      final bytes = renderExport(
        format: ExportFormat.txt,
        bookName: '测试书',
        author: '某作者',
        sourceName: '某站',
        chapters: _chapters(),
      );
      final text = utf8.decode(bytes);
      expect(text, contains('测试书'));
      expect(text, contains('作者：某作者'));
      expect(text, contains('来源：某站'));
      final i1 = text.indexOf('第一章 开始');
      final i2 = text.indexOf('第二章 继续');
      expect(i1, greaterThan(0));
      expect(i2, greaterThan(i1));
    });

    test('空章节被跳过，不留下只有标题的空段', () {
      final bytes = renderExport(
        format: ExportFormat.txt,
        bookName: '书',
        chapters: const [
          ExportChapter('空章', '   \n  '),
          ExportChapter('有内容', '正文'),
        ],
      );
      final text = utf8.decode(bytes);
      expect(text, isNot(contains('空章')));
      expect(text, contains('有内容'));
    });
  });

  group('HTML', () {
    test('单文件、带目录锚点、每章一个 section', () {
      final bytes = renderExport(
        format: ExportFormat.html,
        bookName: '测试书',
        author: '作者',
        chapters: _chapters(),
      );
      final html = utf8.decode(bytes);
      expect(html, startsWith('<!DOCTYPE html>'));
      expect(html, contains('<h1>测试书</h1>'));
      expect(html, contains('href="#c1"'));
      expect(html, contains('id="c1"'));
      expect(html, contains('id="c2"'));
      // 单章时不生成目录
      expect(html, contains('<nav class="toc">'));
      // 段落是 <p>，不是把整章塞进一个 <p>
      expect(html, contains('<p>第一段内容。</p>'));
      expect(html, contains('<p>第二段内容。</p>'));
    });

    test('单章不生成目录', () {
      final html = utf8.decode(
        renderExport(
          format: ExportFormat.html,
          bookName: '书',
          chapters: const [ExportChapter('唯一章', '正文')],
        ),
      );
      expect(html, isNot(contains('<nav class="toc">')));
    });

    test('转义 & < > 与引号，且 & 只转义一次', () {
      final html = utf8.decode(
        renderExport(
          format: ExportFormat.html,
          bookName: 'A & B <c>',
          chapters: const [ExportChapter('章 & 节', '正文里有 <script> 与 "引号"')],
        ),
      );
      expect(html, contains('A &amp; B &lt;c&gt;'));
      expect(html, contains('章 &amp; 节'));
      expect(html, contains('&lt;script&gt;'));
      expect(html, contains('&quot;引号&quot;'));
      // 二次转义会产生 &amp;lt;
      expect(html, isNot(contains('&amp;lt;')));
    });
  });

  group('EPUB', () {
    late Uint8List bytes;

    setUp(() {
      bytes = renderExport(
        format: ExportFormat.epub,
        bookName: '测试书',
        author: '某作者',
        sourceName: '某站',
        intro: '这是一段简介。',
        chapters: _chapters(),
      );
    });

    test('第一个条目是 mimetype，且不压缩', () {
      expect(_firstEntryName(bytes), 'mimetype');
      expect(_firstEntryCompression(bytes), 0, reason: 'mimetype 必须 stored');
      final archive = _unzip(bytes);
      expect(
        utf8.decode(archive.files.first.content as List<int>),
        'application/epub+zip',
      );
    });

    test('必需条目齐全', () {
      final names = _unzip(bytes).files.map((f) => f.name).toSet();
      for (final n in [
        'mimetype',
        'META-INF/container.xml',
        'OEBPS/content.opf',
        'OEBPS/nav.xhtml',
        'OEBPS/style.css',
        'OEBPS/ch1.xhtml',
        'OEBPS/ch2.xhtml',
      ]) {
        expect(names.contains(n), isTrue, reason: '缺少 $n');
      }
    });

    test('container.xml 指向 opf', () {
      final archive = _unzip(bytes);
      final xml = utf8.decode(
        archive.files
            .firstWhere((f) => f.name == 'META-INF/container.xml')
            .content as List<int>,
      );
      expect(xml, contains('OEBPS/content.opf'));
      expect(xml, contains('application/oebps-package+xml'));
    });

    test('opf 的 manifest 与 spine 覆盖所有章节', () {
      final archive = _unzip(bytes);
      final opf = utf8.decode(
        archive.files
            .firstWhere((f) => f.name == 'OEBPS/content.opf')
            .content as List<int>,
      );
      expect(opf, contains('version="3.0"'));
      expect(opf, contains('<dc:title>测试书</dc:title>'));
      expect(opf, contains('<dc:creator>某作者</dc:creator>'));
      expect(opf, contains('id="ch1"'));
      expect(opf, contains('id="ch2"'));
      expect(opf, contains('<itemref idref="ch1"/>'));
      expect(opf, contains('<itemref idref="ch2"/>'));
      // nav 必须标了 properties="nav"，否则阅读器不认目录
      expect(opf, contains('properties="nav"'));
      expect(opf, contains('dcterms:modified'));
    });

    test('nav 的链接指向真实存在的章节文件', () {
      final archive = _unzip(bytes);
      final nav = utf8.decode(
        archive.files
            .firstWhere((f) => f.name == 'OEBPS/nav.xhtml')
            .content as List<int>,
      );
      expect(nav, contains('href="ch1.xhtml"'));
      expect(nav, contains('href="ch2.xhtml"'));
      final names = archive.files.map((f) => f.name).toSet();
      for (final m in RegExp(r'href="(ch\d+\.xhtml)"').allMatches(nav)) {
        expect(names.contains('OEBPS/${m.group(1)}'), isTrue);
      }
    });

    test('章节文件是合法 XHTML 片段，正文逐段 <p>', () {
      final archive = _unzip(bytes);
      final ch = utf8.decode(
        archive.files
            .firstWhere((f) => f.name == 'OEBPS/ch1.xhtml')
            .content as List<int>,
      );
      expect(ch, startsWith('<?xml version="1.0" encoding="UTF-8"?>'));
      expect(ch, contains('xmlns="http://www.w3.org/1999/xhtml"'));
      expect(ch, contains('<h2>第一章 开始</h2>'));
      expect(ch, contains('<p>第一段内容。</p>'));
      expect(ch, contains('<p>第二段内容。</p>'));
    });

    test('空章节不进 manifest，也不生成空文件', () {
      final b = renderExport(
        format: ExportFormat.epub,
        bookName: '书',
        chapters: const [
          ExportChapter('空', '   '),
          ExportChapter('实', '正文'),
        ],
      );
      final archive = _unzip(b);
      final names = archive.files.map((f) => f.name).toSet();
      expect(names.contains('OEBPS/ch1.xhtml'), isTrue);
      expect(names.contains('OEBPS/ch2.xhtml'), isFalse);
      final opf = utf8.decode(
        archive.files
            .firstWhere((f) => f.name == 'OEBPS/content.opf')
            .content as List<int>,
      );
      expect(opf, isNot(contains('id="ch2"')));
    });

    test('同一本书两次导出得到同一个 unique-identifier', () {
      String idOf(Uint8List b) {
        final archive = _unzip(b);
        final opf = utf8.decode(
          archive.files
              .firstWhere((f) => f.name == 'OEBPS/content.opf')
              .content as List<int>,
        );
        return RegExp(r'<dc:identifier id="bookid">([^<]+)<')
            .firstMatch(opf)!
            .group(1)!;
      }

      final a = renderExport(
        format: ExportFormat.epub,
        bookName: '同名书',
        author: '作者甲',
        chapters: _chapters(),
      );
      final b = renderExport(
        format: ExportFormat.epub,
        bookName: '同名书',
        author: '作者甲',
        chapters: const [ExportChapter('别的章', '别的正文')],
      );
      final c = renderExport(
        format: ExportFormat.epub,
        bookName: '同名书',
        author: '作者乙',
        chapters: _chapters(),
      );
      expect(idOf(a), idOf(b), reason: '内容不同但同书同作者，id 应一致');
      expect(idOf(a), isNot(idOf(c)), reason: '不同作者不应撞 id');
    });

    test('有封面时写进 manifest 与 spine 首位', () {
      final b = renderExport(
        format: ExportFormat.epub,
        bookName: '书',
        chapters: _chapters(),
        coverBytes: Uint8List.fromList(List.filled(64, 7)),
        coverName: 'cover.png',
      );
      final archive = _unzip(b);
      final names = archive.files.map((f) => f.name).toSet();
      expect(names.contains('OEBPS/cover.png'), isTrue);
      expect(names.contains('OEBPS/cover.xhtml'), isTrue);
      final opf = utf8.decode(
        archive.files
            .firstWhere((f) => f.name == 'OEBPS/content.opf')
            .content as List<int>,
      );
      expect(opf, contains('properties="cover-image"'));
      expect(opf, contains('media-type="image/png"'));
      // spine 里封面必须在第一章之前
      expect(
        opf.indexOf('<itemref idref="coverpage"/>'),
        lessThan(opf.indexOf('<itemref idref="ch1"/>')),
      );
    });

    test('没有封面时不写 cover 相关条目', () {
      final archive = _unzip(bytes);
      final names = archive.files.map((f) => f.name).toSet();
      expect(names.any((n) => n.contains('cover')), isFalse);
      final opf = utf8.decode(
        archive.files
            .firstWhere((f) => f.name == 'OEBPS/content.opf')
            .content as List<int>,
      );
      expect(opf, isNot(contains('cover-image')));
    });

    test('书名里的 & 在 opf 里被转义', () {
      final b = renderExport(
        format: ExportFormat.epub,
        bookName: 'A & B',
        chapters: _chapters(),
      );
      final opf = utf8.decode(
        _unzip(b).files
            .firstWhere((f) => f.name == 'OEBPS/content.opf')
            .content as List<int>,
      );
      expect(opf, contains('<dc:title>A &amp; B</dc:title>'));
    });
  });

  group('ExportFormat 元数据', () {
    test('三种格式齐全，扩展名互不重复', () {
      expect(ExportFormat.values.length, 3);
      final exts = ExportFormat.values.map((f) => f.ext).toList();
      expect(exts.toSet().length, exts.length);
      expect(exts, ['txt', 'epub', 'html']);
    });

    test('fromName 不认识的名字回落 TXT', () {
      expect(ExportFormat.fromName('epub'), ExportFormat.epub);
      expect(ExportFormat.fromName('html'), ExportFormat.html);
      expect(ExportFormat.fromName('docx'), ExportFormat.txt);
      expect(ExportFormat.fromName(null), ExportFormat.txt);
    });
  });
}