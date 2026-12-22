import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:moyue_reader/assistant/core/llm_fc.dart';
import 'package:moyue_reader/data/legado_rule.dart';

void main() {
  group('text. 关键词选择（批 78 后序跳过/精确提前退出）', () {
    test('精确命中取文档序第一个并拿到属性', () {
      final d = html_parser.parse(
        '<html><body>'
        '<a href="/a">其他</a>'
        '<a href="/b">开始阅读</a>'
        '<a href="/c">开始阅读</a>'
        '</body></html>',
      );
      expect(LegadoRule.extract('text.开始阅读@href', d, ''), '/b');
    });

    test('精确优先于更早出现的包含命中', () {
      final d = html_parser.parse(
        '<html><body>'
        '<a href="/loose">开始阅读更多</a>'
        '<a href="/exact">开始阅读</a>'
        '</body></html>',
      );
      expect(LegadoRule.extract('text.开始阅读@href', d, ''), '/exact');
    });

    test('子节点精确命中时沿祖先链取 href（childHit 跳过父节点拼文本）', () {
      final d = html_parser.parse(
        '<html><body>'
        '<div><a href="/p"><span>开始阅读</span></a></div>'
        '</body></html>',
      );
      expect(LegadoRule.extract('text.开始阅读@href', d, ''), '/p');
    });

    test('空白折叠和 trim 与 Dart String.trim 一致', () {
      final d = html_parser.parse(
        '<html><body>'
        '<a href="/nbsp">\u00a0开始阅读\u3000</a>'
        '<a href="/sp">  开始阅读  </a>'
        '</body></html>',
      );
      expect(LegadoRule.extract('text.开始阅读@href', d, ''), '/nbsp');
    });

    test('完全没有命中返回空串', () {
      final d = html_parser.parse(
        '<html><body><a href="/a">上一章</a><a href="/b">下一章</a></body></html>',
      );
      expect(LegadoRule.extract('text.不存在的按钮@href', d, ''), '');
    });
  });

  test('LlmFcClient.parseModels 去重并排序（Set 去重后顺序稳定）', () {
    final out = LlmFcClient.parseModels(
      '{"data":[{"id":"zeta"},{"id":"alpha"},{"id":"zeta"},'
      '{"id":" alpha "},"beta",{"name":"gamma"},{"id":""}]}',
    );
    expect(out, ['alpha', 'beta', 'gamma', 'zeta']);
  });
}