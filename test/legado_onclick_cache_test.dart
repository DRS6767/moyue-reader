import 'package:flutter_test/flutter_test.dart';
import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:moyue_reader/data/legado_rule.dart';

/// onclick 章节地址兜底（Dart 回落路径）与 Legado 模板热路径回归测试。
void main() {
  Document doc(String body, {String head = ''}) =>
      html_parser.parse('<html><head>$head</head><body>$body</body></html>');

  group('href 缺失时的 onclick 脚本兜底', () {
    const head = '''
<script>
var read_aid='43215';
var read_bid='43';
var read_rewrite='/{bid}/{aid}/{cid}.html';
</script>''';

    test('同一页多个 onclick 章节各自取自己的 cid（脚本上下文缓存不串号）', () {
      final d = doc('''
        <ul class="list">
          <li><a onclick="read_tz(26751809);">第一章</a></li>
          <li><a onclick="read_tz(26751810);">第二章</a></li>
          <li><a href="/plain/1.html">普通链接</a></li>
        </ul>''', head: head);
      final nodes = LegadoRule.selectNodes('class.list@tag.li', d);
      expect(nodes.length, 3);
      expect(LegadoRule.extract('tag.a@href', nodes[0], ''), '/43/43215/26751809.html');
      expect(LegadoRule.extract('tag.a@href', nodes[1], ''), '/43/43215/26751810.html');
      expect(LegadoRule.extract('tag.a@href', nodes[2], ''), '/plain/1.html');
    });

    test('没有 read_rewrite 时退到任意含 {cid} 的字符串模板', () {
      final d = doc(
        '<a onclick="go(7)">章节</a>',
        head: "<script>var tpl='https://x.test/c/{cid}.html';</script>",
      );
      expect(LegadoRule.extract('tag.a@href', d, ''), 'https://x.test/c/7.html');
    });

    test('read_rewrite 优先于其他脚本里的含 {cid} 字符串', () {
      final d = doc(
        '<a onclick="go(9)">章节</a>',
        head: '''
<script>var read_aid='5'; var other='https://no/{cid}.html';</script>
<script>var read_rewrite='/a/{aid}/{cid}.html';</script>''',
      );
      expect(LegadoRule.extract('tag.a@href', d, ''), '/a/5/9.html');
    });

    test('带点号的变量名按末段短名注册（与 Rust 原生实现同口径）', () {
      final d = doc(
        '<a onclick="go(9)">章节</a>',
        head: "<script>var cfg.aid='7'; var read_rewrite='/{aid}/{cid}.html';</script>",
      );
      expect(LegadoRule.extract('tag.a@href', d, ''), '/7/9.html');
    });

    test('后缀变量歧义时放弃，不猜地址', () {
      final d = doc(
        '<a onclick="go(9)">章节</a>',
        head: '''
<script>
var read_aid='1'; var foo_aid='2';
var read_rewrite='/{aid}/{cid}.html';
</script>''',
      );
      expect(LegadoRule.extract('tag.a@href', d, ''), '');
    });

    test('模板占位符缺变量或残留未替换占位符时返回空串', () {
      final missing = doc(
        '<a onclick="go(9)">章节</a>',
        head: "<script>var read_rewrite='/{aid}/{cid}.html';</script>",
      );
      expect(LegadoRule.extract('tag.a@href', missing, ''), '');
      final leftover = doc(
        '<a onclick="go(9)">章节</a>',
        head: "<script>var read_aid='1'; var read_rewrite='/{aid}/{cid}-{x}.html';</script>",
      );
      expect(LegadoRule.extract('tag.a@href', leftover, ''), '');
    });

    test('页面没有 <script> 或 onclick 不是函数调用时返回空串', () {
      final d = doc('<a onclick="javascript:void(0)">章节</a>');
      expect(LegadoRule.extract('tag.a@href', d, ''), '');
    });
  });

  group('模板/请求头热路径', () {
    test('fillTemplate 去掉 baseUrl 尾部多个斜杠', () {
      expect(
        LegadoRule.fillTemplate(
          '{{baseUrl}}/search?q={{key}}',
          key: 'abc',
          baseUrl: 'https://example.com///',
        ),
        'https://example.com/search?q=abc',
      );
    });

    test('headersOf 的 host/baseUrl 占位展开不受多个请求头影响', () {
      final h = LegadoRule.headersOf(
        'tag.img@src@Header:{Referer:host, Origin:baseUrl}',
        baseUrl: 'https://example.com///',
      );
      expect(h['Referer'], 'example.com');
      expect(h['Origin'], 'https://example.com');
    });
  });
}