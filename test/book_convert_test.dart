/// EPUB 生成器：结构必须是**真能被阅读器打开**的那种，不是「有个 zip 就算」。
///
/// 这几条坏掉的表现是「导出的书打不开」或「能打开但没目录」，用户只会觉得
/// 转换功能坏了，没人会去猜是 mimetype 被压缩了。
library;

import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/book_convert.dart';
import 'package:xml/xml.dart';

List<ConvertChapter> _chapters(int n) => [
  for (var i = 0; i < n; i++)
    ConvertChapter('第 ${i + 1} 章 标题$i', ['第一段', '', '第二段 & <特殊> 字符']),
];

String _text(Archive a, String name) {
  final f = a.findFile(name);
  expect(f, isNotNull, reason: '缺少 $name');
  final c = f!.content;
  if (c is String) return c;
  return utf8.decode(c as List<int>);
}

void main() {
  group('EPUB 结构', () {
    test('mimetype 是第一个条目且不压缩', () {
      final bytes = buildEpubBytes(title: '测试书', chapters: _chapters(3));
      // ZIP 本地文件头：0x50 0x4B 0x03 0x04，压缩方法在偏移 8（2 字节小端）
      expect(bytes[0], 0x50);
      expect(bytes[1], 0x4B);
      final method = bytes[8] | (bytes[9] << 8);
      expect(method, 0, reason: 'mimetype 必须是 STORE，压缩了部分阅读器直接判为非 EPUB');

      final a = ZipDecoder().decodeBytes(bytes);
      expect(a.files.first.name, 'mimetype');
      expect(_text(a, 'mimetype'), 'application/epub+zip');
    });

    test('container.xml 指向 OEBPS/content.opf（路径写错就等于没打目录）', () {
      final bytes = buildEpubBytes(title: '测试书', chapters: _chapters(2));
      final a = ZipDecoder().decodeBytes(bytes);
      final c = _text(a, 'META-INF/container.xml');
      expect(c, contains('full-path="OEBPS/content.opf"'));
      expect(a.findFile('OEBPS/content.opf'), isNotNull);
    });

    test('opf 里有书名、作者、以及每章一个 itemref', () {
      final bytes = buildEpubBytes(
        title: '银龙王女',
        author: '某作者',
        intro: '简介',
        chapters: _chapters(5),
      );
      final a = ZipDecoder().decodeBytes(bytes);
      final opf = _text(a, 'OEBPS/content.opf');
      expect(opf, contains('<dc:title>银龙王女</dc:title>'));
      expect(opf, contains('<dc:creator>某作者</dc:creator>'));
      expect(RegExp('<itemref ').allMatches(opf).length, 5);
      expect(opf, contains('properties="nav"'));
    });

    test('nav 里每章一条，且按顺序', () {
      final bytes = buildEpubBytes(title: '测试书', chapters: _chapters(4));
      final a = ZipDecoder().decodeBytes(bytes);
      final nav = _text(a, 'OEBPS/nav.xhtml');
      expect('<li>'.allMatches(nav).length, 4);
      expect(nav.indexOf('第 1 章'), lessThan(nav.indexOf('第 4 章')));
    });

    test('章节 XHTML 把每行包成 <p>，并转义特殊字符', () {
      final bytes = buildEpubBytes(title: '测试书', chapters: _chapters(1));
      final a = ZipDecoder().decodeBytes(bytes);
      final x = _text(a, 'OEBPS/text/ch0000.xhtml');
      expect('<p>第一段</p>'.allMatches(x).length, 1);
      // 空行不生成空段落
      expect('<p></p>', isNot(contains(x)));
      expect(x, contains('&amp;'));
      expect(x, contains('&lt;特殊&gt;'));
      expect(x, isNot(contains('<特殊>')));
    });

    test('没有章节也能产出一个能打开的文件（不能崩）', () {
      final bytes = buildEpubBytes(title: '空书');
      final a = ZipDecoder().decodeBytes(bytes);
      expect(a.findFile('OEBPS/content.opf'), isNotNull);
      expect(_text(a, 'OEBPS/text/ch0000.xhtml'), contains('没有正文'));
    });

    test('书名里的 & 与 < 被转义（否则 opf 是坏 XML，整本打不开）', () {
      final bytes = buildEpubBytes(title: 'A & B <c>', chapters: _chapters(1));
      final a = ZipDecoder().decodeBytes(bytes);
      final opf = _text(a, 'OEBPS/content.opf');
      expect(opf, contains('A &amp; B &lt;c&gt;'));
    });
  });

  test('每个 XML 部件都是合法 XML（不合法的话阅读器直接报书损坏）', () {
    // 标题里故意塞 & < > 引号，逼所有拼接点都做过转义。
    final bytes = buildEpubBytes(
      title: '书名 & <标签> "引号"',
      author: '作者 & 合著',
      intro: '简介 <b>不该是标签</b>',
      chapters: [
        const ConvertChapter('第 1 章 & <测试>', ['正文 & < > "q"']),
        const ConvertChapter('第 2 章 正常', ['正文']),
      ],
    );
    final a = ZipDecoder().decodeBytes(bytes);
    var parsed = 0;
    for (final f in a.files) {
      if (!(f.name.endsWith('.xml') ||
          f.name.endsWith('.opf') ||
          f.name.endsWith('.xhtml'))) {
        continue;
      }
      final doc = XmlDocument.parse(_text(a, f.name));
      expect(doc.rootElement.name.local, isNotEmpty, reason: f.name);
      parsed++;
    }
    // container + opf + nav + 2 章 = 5；少于 5 说明有部件没生成
    expect(parsed, 5);
  });

  group('TXT 输出', () {
    test('首行是书名，作者与章节都在', () {
      final t = buildTxtText(
        title: '银龙王女',
        author: '某作者',
        chapters: _chapters(2),
      );
      expect(t.startsWith('《银龙王女》'), isTrue);
      expect(t, contains('作者：某作者'));
      expect(t, contains('第 1 章 标题0'));
      expect(t, contains('第二段 & <特殊> 字符'));
    });

    test('没有作者时不写空行', () {
      final t = buildTxtText(title: '书', chapters: _chapters(1));
      expect(t, isNot(contains('作者：')));
    });
  });

  group('文件名', () {
    test('去掉路径分隔符与非法字符，并截断', () {
      expect(safeFileBase('a/b:c*d?e'), 'a_b_c_d_e');
      expect(safeFileBase('   '), '未命名');
      expect(safeFileBase('长' * 100).length, 60);
    });

    test('中文书名原样保留', () {
      expect(safeFileBase('遭银龙王女变成幼龙姬的我'), '遭银龙王女变成幼龙姬的我');
    });
  });
}
