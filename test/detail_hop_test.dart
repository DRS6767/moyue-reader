/// 「给的是某一章」时回到书页的两条路。
///
/// 用户的原话是：「搜到某一章不是直接抓取，他自己会找去详情页，点详情页，
/// 点第一卷第一章开始扒，从第一章点下一章继续扒。」
///
/// 这里测的是那两个入口的识别：
///   · 章节页上的「书籍详情 / 作品详情 / 返回书页」→ 详情页；
///   · 详情页上的「开始阅读 / 第一章」→ 第一章正文（顺「下一章」的起点）。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:moyue_reader/assistant/search/toc_reader.dart';

String _page(String links) => '''
<html><body>
<div class="nav">$links</div>
<h1>第237章 夜行</h1>
<p>${'正文' * 100}</p>
</body></html>''';

void main() {
  const base = 'https://a.com/book/123/456.html';

  group('findBookPageLink', () {
    test('「书籍详情」能认出来', () {
      final html = _page('<a href="/book/123/">书籍详情</a>');
      expect(findBookPageLink(html, baseUrl: base), 'https://a.com/book/123/');
    });

    test('「作品详情」「返回书页」也能认', () {
      expect(
        findBookPageLink(
          _page('<a href="/book/123/">作品详情</a>'),
          baseUrl: base,
        ),
        'https://a.com/book/123/',
      );
      expect(
        findBookPageLink(
          _page('<a href="/book/123/">返回书页</a>'),
          baseUrl: base,
        ),
        'https://a.com/book/123/',
      );
    });

    test('外站链接不算（防止跳到广告站）', () {
      final html = _page('<a href="https://other.com/book/123/">书籍详情</a>');
      expect(findBookPageLink(html, baseUrl: base), isNull);
    });

    test('正文里提到「详情」不算', () {
      final html = _page('<a href="/x.html">详情见下</a>');
      expect(findBookPageLink(html, baseUrl: base), isNull);
    });

    test('没有这类入口时返回 null', () {
      expect(
        findBookPageLink(_page('<a href="/book/123/">上一章</a>'), baseUrl: base),
        isNull,
      );
    });
  });

  group('findFirstChapterLink', () {
    test('「开始阅读」能认出来', () {
      final html = _page('<a href="/book/123/1.html">开始阅读</a>');
      expect(
        findFirstChapterLink(html, baseUrl: base),
        'https://a.com/book/123/1.html',
      );
    });

    test('「第一章」也能认', () {
      final html = _page('<a href="/book/123/1.html">第一章</a>');
      expect(
        findFirstChapterLink(html, baseUrl: base),
        'https://a.com/book/123/1.html',
      );
    });

    test('找不到就 null，不要瞎指一个链接', () {
      final html = _page('<a href="/book/123/999.html">最新章节</a>');
      expect(findFirstChapterLink(html, baseUrl: base), isNull);
    });
  });
}
