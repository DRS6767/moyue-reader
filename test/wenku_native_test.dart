import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/wenku/wenku_native.dart';
import 'package:moyue_reader/wenku/wenku_parser.dart';

const _chapterHtml = '''
<div id="title">第一章 起始之日</div>
<div id="content">
第一段正文。<br />
第二段正文。<br /><br /><br />
<div class="divimage"><img src="http://img.wenku8.com/image/1/1234/1234_1.jpg" /></div>
第三段正文。
<ul id="contentdp"><li>轻小说文库水印</li></ul>
</div>
<div id="footlink"></div>''';

void main() {
  tearDown(() {
    WenkuNative.debugParseOverride = null;
    WenkuNative.debugTocOverride = null;
    WenkuNative.debugBookIdsOverride = null;
  });

  group('WenkuNative.parseChapter 安全回落', () {
    test('非 Android（无 libhanmap.so）返回 null，不抛异常', () {
      expect(WenkuNative.parseChapter(''), isNull);
      expect(WenkuNative.parseChapter(_chapterHtml), isNull);
    });

    test('debugParseOverride 抛异常或返回 null 时回落 Dart 实现', () {
      WenkuNative.debugParseOverride = (_) => throw StateError('boom');
      var c = WenkuParser.parseChapter(_chapterHtml);
      expect(c.title, '第一章 起始之日');
      expect(c.text, contains('第一段正文'));
      expect(c.images, ['https://img.wenku8.com/image/1/1234/1234_1.jpg']);

      WenkuNative.debugParseOverride = (_) => null;
      c = WenkuParser.parseChapter(_chapterHtml);
      expect(c.title, '第一章 起始之日');
    });

    test('debugParseOverride 非空时 parseChapter 直接采用原生结果', () {
      WenkuNative.debugParseOverride = (html) => (
        title: '原生标题',
        text: '原生正文\n第二行',
        images: const ['https://img.wenku8.com/a.jpg'],
      );
      final c = WenkuParser.parseChapter('<div id="content">dart 不该跑到</div>');
      expect(c.title, '原生标题');
      expect(c.text, '原生正文\n第二行');
      expect(c.images, ['https://img.wenku8.com/a.jpg']);
    });
  });

  group('WenkuNative.parseToc 安全回落', () {
    const tocHtml = '<td class="vcss">第一卷</td>'
        '<td class="ccss"><a href="/novel/9/1234/1001.htm">第一章</a></td>';

    test('非 Android 返回 null，不抛异常', () {
      expect(WenkuNative.parseToc(''), isNull);
      expect(WenkuNative.parseToc(tocHtml), isNull);
    });

    test('debugTocOverride 抛异常或返回 null 时回落 Dart 实现', () {
      WenkuNative.debugTocOverride = (_) => throw StateError('boom');
      final vols = WenkuParser.parseToc(tocHtml);
      expect(vols.length, 1);
      expect(vols.single.name, '第一卷');
      expect(vols.single.chapters.single.id, 1001);

      WenkuNative.debugTocOverride = (_) => null;
      expect(WenkuParser.parseToc(tocHtml).single.chapters.single.name, '第一章');
    });

    test('debugTocOverride 非空时 parseToc 直接采用原生结果并补 volume', () {
      WenkuNative.debugTocOverride = (_) => [
        (
          name: '原生卷',
          chapters: [
            (id: 7, name: '原生章一'),
            (id: 8, name: '原生章二'),
          ],
        ),
      ];
      final vols = WenkuParser.parseToc('<td class="vcss">dart 不该跑到</td>');
      expect(vols.single.name, '原生卷');
      expect(vols.single.chapters.map((c) => c.id).toList(), [7, 8]);
      expect(vols.single.chapters.map((c) => c.volume).toSet(), {'原生卷'});
    });
  });

  group('WenkuNative.bookIds 安全回落', () {
    const idsHtml = '<a href="/novel/9/1234/1001.htm">章</a>'
        '<a href="https://x.com/novel/8/5678/index.htm">书</a>';

    test('非 Android 返回 null，不抛异常', () {
      expect(WenkuNative.bookIds(''), isNull);
      expect(WenkuNative.bookIds(idsHtml), isNull);
    });

    test('debugBookIdsOverride 抛异常或返回 null 时回落 Dart 实现', () {
      WenkuNative.debugBookIdsOverride = (_) => throw StateError('boom');
      expect(WenkuParser.bookIdsIn(idsHtml), {1234, 5678});

      WenkuNative.debugBookIdsOverride = (_) => null;
      expect(WenkuParser.bookIdsIn(idsHtml), {1234, 5678});
    });

    test('override 非空（含空列表）时直接采用原生结果', () {
      WenkuNative.debugBookIdsOverride = (_) => [7, 8];
      expect(WenkuParser.bookIdsIn(idsHtml), {7, 8});
      WenkuNative.debugBookIdsOverride = (_) => const [];
      expect(WenkuParser.bookIdsIn(idsHtml), isEmpty);
    });

    test('Dart 兜底正则边界：必须斜杠前缀、相对/绝对、任意引号、超大数字跳过', () {
      expect(WenkuParser.bookIdsIn('<a href="novel/12/345/">'), {345});
      expect(WenkuParser.bookIdsIn('<a href="xnovel/1/2/">'), isEmpty);
      expect(WenkuParser.bookIdsIn('<a href="/novel/x/novel/5/6/">'), {6});
      expect(
        WenkuParser.bookIdsIn(
          '<a href="/novel/1/20/"><a href="/novel/2/30/">'
          '<a href="/novel/3/20/">',
        ),
        {20, 30},
      );
      expect(
        WenkuParser.bookIdsIn(
          '<a href="/novel/1/999999999999999999999999">'
          '<a href="/novel/999999999999999999999999999/12/">',
        ),
        {12},
      );
    });
  });

  group('章节解析 bug 回归', () {
    test('大写 <BR /> / <BR> 也换行（不再被当普通标签吃掉）', () {
      const html = '<div id="title">第1章</div>'
          '<div id="content">甲<BR />乙<BR>丙</P>丁</div>';
      final c = WenkuParser.parseChapter(html);
      expect(c.text, '甲\n乙\n丙\n丁');
    });

    test('非法数字实体不再抛 RangeError，越界/代理项原样保留', () {
      const html = '<div id="title">&#9999999; &#1114112; &#55296; 标题</div>'
          '<div id="content">甲&#9999999;乙&#55296;丙&#20013;丁</div>';
      final c = WenkuParser.parseChapter(html);
      expect(c.title, '&#9999999; &#1114112; &#55296; 标题');
      expect(c.text, '甲&#9999999;乙&#55296;丙中丁');
    });
  });
}