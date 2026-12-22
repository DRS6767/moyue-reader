import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:moyue_reader/assistant/search/page_nav_native.dart';
import 'package:moyue_reader/assistant/search/toc_reader.dart';

PageNavScan _scanFromDom(String html) {
  final doc = html_parser.parse(html);
  return PageNavScan(
    h1: doc.querySelector('h1')?.text ?? '',
    title: doc.querySelector('title')?.text ?? '',
    anchors: [
      for (final a in doc.querySelectorAll('a[href]'))
        PageNavAnchor(href: a.attributes['href'] ?? '', text: a.text),
    ],
  );
}

const _chapterHtml = '''
<html><head><title>第12章 风起_某站</title></head><body>
<h1>  第12章 风起  </h1>
<a href="/book/1/">目录</a>
<a href="/book/1/13.html">下一章</a>
<a href="/book/1/11.html">上一章</a>
<a href="/book/1/1.html">开始阅读</a>
<a href="https://other.com/book/1">返回目录</a>
<a href="javascript:void(0)">目录</a>
<a href="#top">目录</a>
<a href="/book/1/">这是一个超过十二个字长度的导航链接文本</a>
<a href="/book/1/">   </a>
<a href="/book/2/">书籍详情</a>
<a href="/book/1/list/">查看完整目录</a>
</body></html>''';

const _base = 'https://www.example.com/book/1/12.html';

void main() {
  tearDown(() {
    PageNavNative.debugScanOverride = null;
    PageNavNative.debugClearCache();
  });

  group('PageNavNative.scan 安全回落', () {
    test('非 Android（无 libhanmap.so）返回 null，不抛异常', () {
      expect(PageNavNative.scan(''), isNull);
      expect(PageNavNative.scan(_chapterHtml), isNull);
      expect(PageNavNative.scan('<div><a href="/b/1.html">第1章</a></div>'), isNull);
    });

    test('debugScanOverride 抛异常或返回 null 时回落 DOM 路径', () {
      PageNavNative.debugScanOverride = (_) => throw StateError('boom');
      expect(PageNavNative.scan(_chapterHtml), isNull);
      final hint = readChapterPage(_chapterHtml, baseUrl: _base);
      expect(hint.isChapterPage, isTrue);
      expect(hint.tocUrl, 'https://www.example.com/book/1/');
      expect(hint.prevUrl, 'https://www.example.com/book/1/11.html');

      PageNavNative.debugScanOverride = (_) => null;
      expect(
        findBookPageLink(_chapterHtml, baseUrl: _base),
        isNotNull,
      );
    });
  });

  group('原生导航扫描 → Dart 装配路径（debugScanOverride）', () {
    test('readChapterPage 与 Dart DOM 路径逐字段一致', () {
      final domHint = readChapterPage(_chapterHtml, baseUrl: _base);
      expect(domHint.isChapterPage, isTrue);
      expect(domHint.tocUrl, 'https://www.example.com/book/1/');
      expect(domHint.firstUrl, 'https://www.example.com/book/1/1.html');
      expect(domHint.prevUrl, 'https://www.example.com/book/1/11.html');

      final scan = _scanFromDom(_chapterHtml);
      PageNavNative.debugScanOverride = (html) => identical(html, _chapterHtml) ? scan : null;
      final nativeHint = readChapterPage(_chapterHtml, baseUrl: _base);
      expect(nativeHint.isChapterPage, domHint.isChapterPage);
      expect(nativeHint.tocUrl, domHint.tocUrl);
      expect(nativeHint.firstUrl, domHint.firstUrl);
      expect(nativeHint.prevUrl, domHint.prevUrl);
    });

    test('findBookPageLink / findTocEntryLink / findFirstChapterLink 与 DOM 一致', () {
      final domBook = findBookPageLink(_chapterHtml, baseUrl: _base);
      final domToc = findTocEntryLink(_chapterHtml, baseUrl: _base);
      final domFirst = findFirstChapterLink(_chapterHtml, baseUrl: _base);
      expect(domBook, isNotNull);
      expect(domToc, isNotNull);
      expect(domFirst, 'https://www.example.com/book/1/1.html');

      final scan = _scanFromDom(_chapterHtml);
      PageNavNative.debugScanOverride = (_) => scan;
      expect(findBookPageLink(_chapterHtml, baseUrl: _base), domBook);
      expect(findTocEntryLink(_chapterHtml, baseUrl: _base), domToc);
      expect(findFirstChapterLink(_chapterHtml, baseUrl: _base), domFirst);
    });

    test('空/纯空白 h1 回落 title 判章序号（原生路径）', () {
      const html = '''
<html><head><title>第237章 归来_某站</title></head>
<body><h1>   </h1><a href="/book/1/">目录</a></body></html>''';
      final scan = _scanFromDom(html);
      PageNavNative.debugScanOverride = (_) => scan;
      final hint = readChapterPage(
        html,
        baseUrl: 'http://www.example.com/book/1/237.html',
      );
      expect(hint.tocUrl, 'http://www.example.com/book/1/');
      expect(hint.isChapterPage, isTrue);
    });

    test('非法 baseUrl：原生路径不抛异常，与 DOM 路径一致', () {
      const html = '<html><body><h1>第3章 x</h1>'
          '<a href="/book/1/">目录</a></body></html>';
      final domHint = readChapterPage(html, baseUrl: 'http://[bad');
      final scan = _scanFromDom(html);
      PageNavNative.debugScanOverride = (_) => scan;
      final nativeHint = readChapterPage(html, baseUrl: 'http://[bad');
      expect(nativeHint.isChapterPage, domHint.isChapterPage);
      expect(nativeHint.tocUrl, isNull);
      expect(findBookPageLink(html, baseUrl: 'http://[bad'), isNull);
      expect(findFirstChapterLink(html, baseUrl: 'http://[bad'), isNull);
      expect(findTocEntryLink(html, baseUrl: 'http://[bad'), isNull);
    });

    test('先筛后解析：exact 标签 URL 跨站/非法时不挡后面的 loose 有效地址', () {
      const html = '''
<html><body>
<a href="https://other.com/book/1/list/">查看完整目录</a>
<a href="javascript:void(0)">全部章节</a>
<a href="/book/1/list/">完整目录入口</a>
<a href="/book/1/">返回目录</a>
</body></html>''';
      final domToc = findTocEntryLink(html, baseUrl: _base);
      expect(domToc, 'https://www.example.com/book/1/list/');
      final scan = _scanFromDom(html);
      PageNavNative.debugScanOverride = (_) => scan;
      expect(findTocEntryLink(html, baseUrl: _base), domToc);
      final domHint = readChapterPage(html, baseUrl: _base);
      expect(domHint.tocUrl, 'https://www.example.com/book/1/');
      final nativeHint = readChapterPage(html, baseUrl: _base);
      expect(nativeHint.tocUrl, domHint.tocUrl);
      expect(nativeHint.isChapterPage, domHint.isChapterPage);
    });

    test('readChapterPage 同页缓存按 scan 对象失效', () {
      const html = '<html><body><h1>第3章 x</h1>'
          '<a href="/book/1/">目录</a></body></html>';
      final scan1 = _scanFromDom(html);
      PageNavNative.debugScanOverride = (_) => scan1;
      final h1 = readChapterPage(html, baseUrl: _base);
      expect(h1.tocUrl, 'https://www.example.com/book/1/');

      // 同一 html 换成另一份扫描结果（例如测试注入变化）：不能吃旧缓存。
      final scan2 = const PageNavScan(h1: '', title: '', anchors: []);
      PageNavNative.debugScanOverride = (_) => scan2;
      final h2 = readChapterPage(html, baseUrl: _base);
      expect(h2.tocUrl, isNull);
      expect(h2.isChapterPage, isFalse);
    });

    test('原生 anchors 为空 → 结果与空页面 DOM 一致', () {
      const html = '<html><body>纯文本</body></html>';
      PageNavNative.debugScanOverride =
          (_) => const PageNavScan(h1: '', title: '', anchors: []);
      final hint = readChapterPage(html, baseUrl: _base);
      expect(hint.isChapterPage, isFalse);
      expect(hint.tocUrl, isNull);
      expect(findBookPageLink(html, baseUrl: _base), isNull);
      expect(findFirstChapterLink(html, baseUrl: _base), isNull);
      expect(findTocEntryLink(html, baseUrl: _base), isNull);
    });
  });
}