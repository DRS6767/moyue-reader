import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/go_html_native.dart';

void main() {
  group('批 86：目录链接原生抽取协议', () {
    test('decodeGoLinksPayload 解析多组四字段', () {
      final raw = '0\u0000'
          '/b/1.html\u0000go(1)\u0000 第一章 &amp; 开始 \u0000isvip x\u0000'
          '/b/2.html\u0000\u0000第二章\u0000\u0000';
      final links = decodeGoLinksPayload(raw);
      expect(links, isNotNull);
      expect(links!.length, 2);
      expect(links[0].href, '/b/1.html');
      expect(links[0].onclick, 'go(1)');
      expect(links[0].text, ' 第一章 &amp; 开始 ');
      expect(links[0].klass, 'isvip x');
      expect(links[1].href, '/b/2.html');
      expect(links[1].onclick, '');
      expect(links[1].text, '第二章');
      expect(links[1].klass, '');
    });

    test('空结果与协议不符返回 null 或空表', () {
      expect(decodeGoLinksPayload('0\u0000')!.isEmpty, isTrue);
      // 缺末尾 NUL
      expect(decodeGoLinksPayload('0\u0000/b/1.html\u0000\u0000t\u0000c'), isNull);
      // 字段数不是 4 的倍数
      expect(decodeGoLinksPayload('0\u0000/b/1.html\u0000t\u0000'), isNull);
      // status 非 0
      expect(decodeGoLinksPayload('1\u0000'), isNull);
      expect(decodeGoLinksPayload(''), isNull);
    });

    test('非 Android 环境 links 安全回落 null，旧 so 不影响 extract', () {
      final html =
          '<html><body><div class="book_list2"><a href="/b/1.html">第一章</a></div></body></html>';
      expect(
        GoHtmlNative.links(html, requireAncestorClasses: const ['book_list2']),
        isNull,
      );
      expect(
        GoHtmlNative.links(
          html,
          scopeSelector: '#ml',
          requireAncestorClasses: const ['a,b'],
        ),
        isNull,
      );
      expect(
        GoHtmlNative.extract(
          html,
          mode: GoExtractMode.elementsBlocks,
          selector: 'a',
        ),
        isNull,
      );
    });
  });
}