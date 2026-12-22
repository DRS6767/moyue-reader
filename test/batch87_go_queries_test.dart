/// 批 87：Go 详情批量查询协议 + 实体反转义边界回归。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/go_html_native.dart';
import 'package:moyue_reader/data/importer.dart' show unescape;

void main() {
  group('decodeGoQueriesPayload', () {
    test('解析多查询多值结果', () {
      const raw =
          '0\u0000'
          '3\u0000'
          '1\u0000书名\u0000'
          '0\u0000'
          '2\u0000作者甲\u0000简介一段\u0000';
      expect(decodeGoQueriesPayload(raw), [
        ['书名'],
        <String>[],
        ['作者甲', '简介一段'],
      ]);
    });

    test('空结果列表合法', () {
      expect(decodeGoQueriesPayload('0\u00000\u0000'), const <List<String>>[]);
    });

    test('协议不符返回 null', () {
      expect(decodeGoQueriesPayload('1\u00000\u0000'), isNull);
      expect(decodeGoQueriesPayload('0\u0000'), isNull);
      expect(decodeGoQueriesPayload('0\u00001\u0000x'), isNull);
      expect(decodeGoQueriesPayload('0\u00002\u00001\u0000x\u0000'), isNull);
      expect(decodeGoQueriesPayload('0\u00001\u00002\u0000x\u0000'), isNull);
      expect(decodeGoQueriesPayload('0\u0000x\u0000'), isNull);
      expect(decodeGoQueriesPayload('0\u0000-1\u0000'), isNull);
    });
  });

  test('GoQuery 构造器与 Rust op/arg 约定一致', () {
    const q = GoQuery.firstTextAttrPrefix('a', 'href', '/author/');
    expect(q.op, 'first_text_attr_prefix');
    expect(q.selector, 'a');
    expect(q.arg, 'href\u001f/author/');
    const m = GoQuery.meta('og:title');
    expect(m.op, 'meta');
    expect(m.selector, '');
    expect(m.arg, 'og:title');
  });

  group('importer.unescape 数字实体边界', () {
    test('合法十进制 / 十六进制 / 补充平面码点正常解码', () {
      expect(unescape('&#39;&#x4e2d;&#x1F600;'), "'中😀");
    });

    test('0 / 超范围 / 裸代理项原样保留，不抛错', () {
      expect(unescape('&#0;&#1114112;&#xD800;&#xDFFF;'), '&#0;&#1114112;&#xD800;&#xDFFF;');
    });
  });
}