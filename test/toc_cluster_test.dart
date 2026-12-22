/// 目录识别：一页两簇、混排章名、选择器圈错块。
///
/// 这组测试守的是**一件事**：抓出来的书必须从序章开始。
/// 真实事故：`shubennet` 的目录页顶部挂着「最新章节」倒序块，工具把它当成了
/// 目录 —— 第 1 章成了「第六卷 11~教廷的反应」（本该是末章），全书倒着排。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/toc_reader.dart';

/// 一页两簇：顶部「最新章节」13 条（倒序，与完整目录的最后 13 章同 URL）+
/// 下面完整目录 823 条（正序：序章 + 1~822）。
String _twoBlockPage() {
  final latest = [
    for (var i = 822; i > 809; i--)
      '<dd><a href="/ONPK-$i.html">第六卷 ${i - 811}~标题$i</a></dd>',
  ].join();
  final full = [
    '<dd><a href="/ONPK-0.html">序章</a></dd>',
    for (var i = 1; i <= 822; i++) '<dd><a href="/ONPK-$i.html">$i~标题$i</a></dd>',
  ].join();
  return '''
<html><head><title>《恶役少爷怎么可能会是圣女？》最新章节列表</title></head>
<body>
<div class="latest"><h3>最新章节</h3><dl>$latest</dl></div>
<div id="list"><h3>章节目录</h3><dl>$full</dl></div>
</body></html>
''';
}

void main() {
  group('一页两簇：顶部「最新章节」倒序块必须被跳过', () {
    test('只取下面完整目录，第一条是序章', () {
      final r = readTocFull(_twoBlockPage(), baseUrl: 'http://x.com/book/100/ONPK.html');
      expect(r.entries.length, 823);
      expect(r.entries.first.title, '序章');
      expect(r.entries.first.url, 'http://x.com/ONPK-0.html');
      expect(r.entries[1].title, '1~标题1');
      expect(r.entries.last.title, '822~标题822');
      expect(r.skipped, 1);
      expect(r.trusted, isTrue);
    });

    test('readToc 与 readTocFull 结果一致（旧调用点不用改）', () {
      final a = readToc(_twoBlockPage(), baseUrl: 'http://x.com/book/100/ONPK.html');
      final b = readTocFull(_twoBlockPage(), baseUrl: 'http://x.com/book/100/ONPK.html');
      expect(a.map((e) => e.url).toList(), b.entries.map((e) => e.url).toList());
    });

    test('倒序块没有被拼到开头（第 2 条必须是「1~标题1」）', () {
      final r = readTocFull(_twoBlockPage(), baseUrl: 'http://x.com/book/100/ONPK.html');
      expect(r.entries[1].title, '1~标题1');
      expect(r.entries.where((e) => e.title.startsWith('第六卷')), isEmpty);
    });
  });

  group('chapter_selector 圈到了预览块', () {
    test('只圈到 9 条短块 → 改用页面上的完整目录，并报出来', () {
      final r = readTocFull(
        _twoBlockPage(),
        baseUrl: 'http://x.com/book/100/ONPK.html',
        selector: '.latest dd a',
      );
      expect(r.overrodeSelector, isTrue);
      expect(r.entries.first.title, '序章');
      expect(r.entries.length, greaterThan(50));
    });

    test('圈到的就是完整目录 → 照旧只用它', () {
      final r = readTocFull(
        _twoBlockPage(),
        baseUrl: 'http://x.com/book/100/ONPK.html',
        selector: '#list dd a',
      );
      expect(r.overrodeSelector, isFalse);
      expect(r.entries.length, 823);
      expect(r.entries.first.title, '序章');
    });
  });

  group('混排章名：不能被序号解析带偏', () {
    test('正序目录第一条是序章 → 不做方向翻转', () {
      final titles = [
        '序章',
        '1~德行？',
        '2~第二夜',
        '第五卷 207~院长的亲笔信',
        '第五卷 208~教廷',
        '第66章 番外',
        '上架感言',
        '终幕',
      ];
      final html = [
        '<html><body><div id="list"><dl>',
        for (var i = 0; i < titles.length; i++)
          '<dd><a href="/b/$i.html">${titles[i]}</a></dd>',
        '</dl></div></body></html>',
      ].join();
      final r = readTocFull(html, baseUrl: 'http://x.com/b/1/');
      expect(r.entries.map((e) => e.title).toList(), titles);
    });

    test('「第五卷 207~xxx」是章不是卷', () {
      expect(isVolumeTitle('第五卷 207~院长的亲笔信'), isFalse);
      expect(chapterOrdinal('第五卷 207~院长的亲笔信'), 207);
      // 真卷名照旧
      expect(isVolumeTitle('第五卷'), isTrue);
      expect(isVolumeTitle('第三卷 第三章 相遇'), isTrue);
    });

    test('倒序的「第X章」目录仍然会被翻正（不能因为新判据就废掉旧能力）', () {
      final html = [
        '<html><body><div><dl>',
        for (var i = 10; i >= 1; i--)
          '<dd><a href="/b/$i.html">第$i章 标题$i</a></dd>',
        '</dl></div></body></html>',
      ].join();
      final r = readTocFull(html, baseUrl: 'http://x.com/b/1/');
      expect(r.entries.first.title, '第1章 标题1');
      expect(r.entries.last.title, '第10章 标题10');
      expect(r.trusted, isFalse);
    });
  });

  group('页面上还混着别的书的「最新章」', () {
    test('URL 目录不同的那块被排掉', () {
      final mine = [
        for (var i = 0; i < 40; i++) '<dd><a href="/book/100/$i.html">第$i章 我</a></dd>',
      ].join();
      final other = [
        for (var i = 0; i < 6; i++) '<dd><a href="/book/777/$i.html">第$i章 别的书</a></dd>',
      ].join();
      final html =
          '<html><body><div><dl>$mine</dl></div><div class="hot"><dl>$other</dl></div></body></html>';
      final r = readTocFull(html, baseUrl: 'http://x.com/book/100/');
      expect(r.entries.length, 40);
      expect(r.entries.every((e) => e.url.contains('/book/100/')), isTrue);
    });
  });
}
