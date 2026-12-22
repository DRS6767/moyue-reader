import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:moyue_reader/data/legado_rule.dart';

void main() {
  group('批 80：text. 关键词跨节点匹配与空白关键词短路修正', () {
    test('关键词跨多个文本节点拼接仍能精确命中', () {
      final d = html_parser.parse(
        '<html><body>'
        '<a href="/three">开<span>始</span>阅<span>读</span></a>'
        '</body></html>',
      );
      expect(LegadoRule.extract('text.开始阅读@href', d, ''), '/three');
    });

    test('UTF-8 多字节关键词逐字节跨节点断开也能拼回命中', () {
      final d = html_parser.parse(
        '<html><body>'
        '<a href="/byte">开<b>始</b>阅<b>读</b></a>'
        '</body></html>',
      );
      expect(LegadoRule.extract('text.开始阅读@href', d, ''), '/byte');
    });

    test('关键词自带连续空格时 raw==kw 不能跳过空白折叠', () {
      final d = html_parser.parse(
        '<html><body>'
        '<a href="/raw">开始  阅读</a>'
        '<a href="/norm">开始 阅读</a>'
        '</body></html>',
      );
      expect(LegadoRule.extract('text.开始  阅读@href', d, ''), '');
      expect(LegadoRule.extract('text.开始 阅读@href', d, ''), '/raw');
    });

    test('跨节点未命中时不误命中', () {
      final d = html_parser.parse(
        '<html><body>'
        '<a href="/a">开始</a><a href="/b">阅读</a>'
        '</body></html>',
      );
      expect(LegadoRule.extract('text.开始阅读@href', d, ''), '');
    });
  });
}