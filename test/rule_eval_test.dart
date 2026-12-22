// 规则求值总入口测试：HTML / JSONPath 两条通路 + 回落语义
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/rule_eval.dart';

import 'quickjs_preload.dart';

const _html = '''
<html><body>
<ul class="list">
  <li><a href="/book/1" title="斗罗大陆">斗罗大陆</a><span class="author">唐家三少</span></li>
  <li><a href="/book/2" title="遮天">遮天</a><span class="author">辰东</span></li>
</ul>
<div id="content"><p>第一段</p><p>第二段</p></div>
</body></html>
''';

void main() {
  setUpAll(preloadQuickJs);

  group('HTML 通路', () {
    test('列表按选择器取节点', () async {
      final doc = RuleDoc(raw: _html, baseUrl: 'https://a.com');
      final items = await RuleEval.list('class.list@tag.li', doc);
      expect(items.length, 2);
      final name = await RuleEval.str('tag.a@text', items.first);
      expect(name, '斗罗大陆');
      final href = await RuleEval.str('tag.a@href', items.first);
      expect(href, '/book/1');
    });

    test('单个字段与净化正则', () async {
      final doc = RuleDoc(raw: _html, baseUrl: 'https://a.com');
      final v = await RuleEval.strOfDoc('id.content@tag.p@text', doc);
      // 多个 <p> 会按空格拼接（与老的 LegadoRule 行为一致）
      expect(v, '第一段 第二段');
    });

    test('##正则 不带替换串也要净化（与 LegadoRule 一致）', () async {
      final doc = RuleDoc(raw: _html, baseUrl: 'https://a.com');
      final v = await RuleEval.strOfDoc(r'id.content@tag.p@text##第二段', doc);
      expect(v, '第一段');
      final v2 = await RuleEval.strOfDoc(
        r'id.content@tag.p@text##第一段##甲',
        doc,
      );
      expect(v2, '甲 第二段');
    });

    test('|| 回落：第一个取不到就用第二个', () async {
      final doc = RuleDoc(raw: _html, baseUrl: 'https://a.com');
      final v = await RuleEval.strOfDoc(
        'id.nope@text||id.content@tag.p@text',
        doc,
      );
      expect(v, '第一段 第二段');
    });

    test('strGrid 批量矩阵每格与逐格 str 完全一致（含净化/空规则/||）', () async {
      final doc = RuleDoc(raw: _html, baseUrl: 'https://a.com');
      final items = await RuleEval.list('class.list@tag.li', doc);
      const rules = [
        'tag.a@text',
        'tag.a@href',
        'tag.a@text##斗罗##斗',
        '',
        'id.nope@text||tag.a@title',
      ];
      final grid = await RuleEval.strGrid(items, rules);
      expect(grid.length, items.length);
      for (var i = 0; i < items.length; i++) {
        for (var j = 0; j < rules.length; j++) {
          expect(grid[i][j], await RuleEval.str(rules[j], items[i]));
        }
      }
      expect(grid[1][0], '遮天');
      expect(await RuleEval.strGrid(const [], rules), isEmpty);

      // 整页根（docItem，对应 kRuleDocRootNode）也能进网格，且与 strOfDoc 一致
      final rootGrid = await RuleEval.strGrid(
        [RuleEval.docItem(doc)],
        const [
          'id.content@tag.p@text',
          'id.content@tag.p@text##第二段',
          '',
          'id.nope@text||tag.ul@text',
        ],
      );
      expect(rootGrid.first[0], await RuleEval.strOfDoc('id.content@tag.p@text', doc));
      expect(rootGrid.first[1], '第一段');
      expect(rootGrid.first[2], '');
      expect(
        rootGrid.first[3],
        await RuleEval.strOfDoc('id.nope@text||tag.ul@text', doc),
      );
    });
  });

  group('JSONPath 通路', () {
    const body = '{"data":{"list":[{"n":"A","id":1},{"n":"B","id":2}]}}';

    test('列表取 JSON 数组', () async {
      final doc = RuleDoc(raw: body, baseUrl: 'https://a.com');
      final items = await RuleEval.list(r'$.data.list[*]', doc);
      expect(items.length, 2);
      expect(await RuleEval.str(r'$.n', items[0]), 'A');
      expect(await RuleEval.str(r'$.id', items[1]), '2');
    });

    test('单个字段走 JSONPath', () async {
      final doc = RuleDoc(raw: body, baseUrl: 'https://a.com');
      expect(await RuleEval.strOfDoc(r'$.data.list[0].n', doc), 'A');
    });

    test('HTML 取不到时回落到 JSONPath', () async {
      final doc = RuleDoc(raw: body, baseUrl: 'https://a.com');
      final v = await RuleEval.strOfDoc(
        r'id.nope@text||$.data.list[1].n',
        doc,
      );
      expect(v, 'B');
    });

    test('响应不是 JSON 时 JSONPath 返回空', () async {
      final doc = RuleDoc(raw: '<html></html>', baseUrl: 'https://a.com');
      expect(await RuleEval.strOfDoc(r'$.a.b', doc), '');
    });

    test('strGrid JSON 同步快路径：回落/净化/脚本混合与逐格 str 一致', () async {
      final doc = RuleDoc(raw: body, baseUrl: 'https://a.com');
      final items = await RuleEval.list(r'$.data.list[*]', doc);
      const rules = [
        r'$.n',
        r'$.missing||$.n',
        r'$.n##A##甲',
        r'$.id@js:result+"!"',
        '<js>result</js>',
        r'id.nope@text||$.n',
      ];
      final grid = await RuleEval.strGrid(items, rules);
      for (var i = 0; i < items.length; i++) {
        for (var j = 0; j < rules.length; j++) {
          expect(grid[i][j], await RuleEval.str(rules[j], items[i]));
        }
      }
      expect(grid[0][0], 'A');
      expect(grid[0][1], 'A');
      expect(grid[0][2], '甲');
      expect(grid[0][3], '1!');
      expect(grid[1][3], '2!');
      // JSON 项上脚本的 result 是该项的 JSON 文本
      expect(grid[1][4], contains('"n":"B"'));
      // 非 JSONPath 的 HTML 分支在 JSON 项上回落到 asText(整项)
      expect(grid[0][5], contains('"n":"A"'));
    });
  });

  group('脚本规则在关闭引擎时安全降级', () {
    test('关闭后 @js: 与 <js> 都返回空，不抛异常', () async {
      RuleEval.jsEnabled = false;
      addTearDown(() => RuleEval.jsEnabled = true);

      final doc = RuleDoc(raw: _html, baseUrl: 'https://a.com');
      expect(await RuleEval.strOfDoc('<js>result</js>', doc), '');
      expect(await RuleEval.strOfDoc('id.content@text@js:result', doc), '');
    });
  });

  group('加密源', () {
    test(':_H006_ 直接判空，不误当选择器', () async {
      final doc = RuleDoc(raw: _html, baseUrl: 'https://a.com');
      expect(await RuleEval.list(':_H006_abcdef==', doc), isEmpty);
      expect(await RuleEval.strOfDoc(':_H006_abcdef==', doc), '');
    });
  });

  group('jsLib 预置库', () {
    test('脚本能调用 jsLib 里定义的函数', () async {
      final doc = RuleDoc(
        raw: _html,
        baseUrl: 'https://a.com',
        prelude: 'function tzs(s) { return "[" + s + "]"; }',
      );
      // 页面级脚本的 result 是原始响应；这里只验证 jsLib 里的函数能被调到
      expect(await RuleEval.strOfDoc('<js>tzs("x")</js>', doc), '[x]');
    });
  });

  group('地址模板', () {
    test('{{page}} 在表达式里是数字，(page-1)*20 不会拼成字符串', () async {
      final url = await RuleEval.fillTemplate(
        'https://a.com/list?start={{(page-1)*20}}&p={{page}}',
        key: '书',
        page: '3',
        baseUrl: 'https://a.com',
      );
      expect(url, 'https://a.com/list?start=40&p=3');
    });

    test('{{source.key}} 等价于 baseUrl', () async {
      final url = await RuleEval.fillTemplate(
        '{{source.key}}/search.php?keyword={{key}}&page={{page}}',
        key: '斗罗',
        page: '1',
        baseUrl: 'https://api-x.shrtxs.cn/qd/',
      );
      expect(url, 'https://api-x.shrtxs.cn/qd/search.php?keyword=%E6%96%97%E7%BD%97&page=1');
    });

    test('脚本里能读 source.key', () async {
      final url = await RuleEval.fillTemplate(
        '{{source.key + "/x"}}',
        key: 'k',
        page: '1',
        baseUrl: 'https://b.com',
      );
      expect(url, 'https://b.com/x');
    });

    test('认不出的 {{}} 清空，可选段整段丢弃', () async {
      final url = await RuleEval.fillTemplate(
        'https://a.com/?q={{key}}<&p={{page}}&x={{nope.thing}}>',
        key: 'k',
        page: '2',
        baseUrl: 'https://a.com',
      );
      // 可选段里的 {{nope.thing}} 求值失败 → 整段丢弃（而不是拼出 &x=）
      expect(url, 'https://a.com/?q=k');
    });
  });
}
