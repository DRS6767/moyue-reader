/// 工具集热补丁：数据、生效逻辑、可撤销性。
///
/// 这组守的是「AI 改工具集」这件事的三条底线：
///   · 改完真的生效（停用就真的看不见，改说明就真的换掉，别名真的转发）；
///   · 改不动的东西改不动（执行代码、`tool_patch` 自己）；
///   · 每一条都记得住、删得掉、能一键清空。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/tools/patch_tools.dart';
import 'package:moyue_reader/assistant/tools/tool.dart';
import 'package:moyue_reader/assistant/tools/tool_patch.dart';

/// 记录被调用时拿到的参数，用来验「别名真的转发 + 预置参数真的合进去」。
class _FakeTool extends Tool {
  _FakeTool(
    this.name, {
    this.description = '原说明',
    this.schema = const {
      'type': 'object',
      'properties': {
        'q': {'type': 'string'},
      },
    },
    this.onRun,
  });

  @override
  final String name;
  @override
  final String description;
  final Map<String, dynamic> schema;
  final OpResult Function(ToolArgs)? onRun;

  Map<String, dynamic>? lastArgs;

  @override
  Map<String, dynamic> get parametersSchema => schema;

  @override
  Future<OpResult> run(ToolArgs args) async {
    lastArgs = Map<String, dynamic>.from(args.raw);
    return onRun?.call(args) ?? OpResult.ok('ran $name');
  }
}

List<Tool> _base() => [
  _FakeTool('web_fetch', description: '抓一个页面'),
  _FakeTool('book_search'),
  _FakeTool('tool_patch'),
];

ToolPatch _patch({
  String id = 'p1',
  ToolPatchKind kind = ToolPatchKind.disable,
  String target = '',
  String name = '',
  String description = '',
  Map<String, dynamic>? schema,
  String method = 'GET',
  String url = '',
  String body = '',
  Map<String, String> headers = const {},
  Map<String, dynamic> preset = const {},
}) => ToolPatch(
  id: id,
  kind: kind,
  target: target,
  name: name,
  description: description,
  schema: schema,
  method: method,
  url: url,
  body: body,
  headers: headers,
  preset: preset,
  at: 1700000000000,
);

Set<String> _names(List<Tool> ts) => {for (final t in ts) t.name};

void main() {
  group('applyToolPatches：停用', () {
    test('停用后工具不在列表里，其它工具不受影响', () {
      final r = applyToolPatches(_base(), [
        _patch(target: 'book_search'),
      ]);
      expect(_names(r.tools), {'web_fetch', 'tool_patch'});
      expect(r.notes, isEmpty);
    });

    test('停用不存在的工具：跳过并留一条说明（不静默成功）', () {
      final r = applyToolPatches(_base(), [
        _patch(target: 'nope'),
      ]);
      expect(r.tools.length, 3);
      expect(r.notes.single, contains('没有这个工具'));
    });

    test('tool_patch 自己不能停用 —— 否则 AI 把自己锁死', () {
      final r = applyToolPatches(_base(), [
        _patch(target: 'tool_patch'),
      ]);
      expect(_names(r.tools), contains('tool_patch'));
      expect(r.notes.single, contains('不能停'));
      // 校验层也拦一次（AI 收到的是「失败」，不是「成功但没生效」）。
      expect(
        validatePatch(_patch(target: 'tool_patch'), {'tool_patch'}),
        isNotNull,
      );
    });
  });

  group('applyToolPatches：改说明 / 改参数', () {
    test('说明被替换，执行仍走原工具', () async {
      final base = _base();
      final r = applyToolPatches(base, [
        _patch(kind: ToolPatchKind.describe, target: 'web_fetch', description: '新说明：整页抓'),
      ]);
      final t = r.byName('web_fetch')!;
      expect(t.description, '新说明：整页抓');
      expect((base.first as _FakeTool).lastArgs, isNull);
      await t.run(ToolArgs({'q': 'x'}));
      expect((base.first as _FakeTool).lastArgs, {'q': 'x'});
    });

    test('参数 schema 整份替换', () {
      final r = applyToolPatches(_base(), [
        _patch(
          kind: ToolPatchKind.schema,
          target: 'book_search',
          schema: const {
            'type': 'object',
            'properties': {
              'keyword': {'type': 'string'},
              'limit': {'type': 'integer'},
            },
          },
        ),
      ]);
      final props = r.byName('book_search')!.parametersSchema['properties'];
      expect((props as Map).keys, ['keyword', 'limit']);
    });

    test('schema 不合法（properties 不是对象）被校验挡下', () {
      final p = _patch(
        kind: ToolPatchKind.schema,
        target: 'book_search',
        schema: const {'type': 'object', 'properties': 'oops'},
      );
      expect(validatePatch(p, {'book_search'}), contains('properties'));
    });
  });

  group('applyToolPatches：别名工具', () {
    test('预置参数会合进去，模型给的值覆盖预置', () async {
      final base = _base();
      final r = applyToolPatches(base, [
        _patch(
          kind: ToolPatchKind.alias,
          target: 'web_fetch',
          name: 'fetch_douban',
          description: '抓豆瓣',
          schema: const {
            'type': 'object',
            'properties': {'q': {'type': 'string'}},
          },
          preset: {'site': 'douban', 'q': '默认'},
        ),
      ]);
      final alias = r.byName('fetch_douban')!;
      expect(alias.description, '抓豆瓣');
      await alias.run(ToolArgs({'q': '三体'}));
      expect((base.first as _FakeTool).lastArgs, {'site': 'douban', 'q': '三体'});
    });

    test('别名指向不存在的工具：跳过并说明', () {
      final r = applyToolPatches(_base(), [
        _patch(kind: ToolPatchKind.alias, target: 'nope', name: 'x', url: ''),
      ]);
      expect(r.byName('x'), isNull);
      expect(r.notes.single, contains('找不到'));
    });

    test('别名不能和已有工具重名（校验层拦）', () {
      expect(
        validatePatch(
          _patch(kind: ToolPatchKind.alias, target: 'web_fetch', name: 'book_search'),
          {'web_fetch', 'book_search'},
        ),
        contains('已经有一个'),
      );
    });
  });

  group('applyToolPatches：HTTP 工具', () {
    test('新工具出现在列表里，带自己的说明与参数', () {
      final r = applyToolPatches(_base(), [
        _patch(
          kind: ToolPatchKind.http,
          name: 'api_lookup',
          url: 'https://api.example.com/s?q={q}',
          description: '查接口',
          schema: const {
            'type': 'object',
            'properties': {'q': {'type': 'string'}},
          },
        ),
      ]);
      final t = r.byName('api_lookup')!;
      expect(t.description, '查接口');
      expect(t.parametersSchema['properties'], contains('q'));
    });

    test('url 不是 http(s) 被校验挡下', () {
      final p = _patch(kind: ToolPatchKind.http, name: 'x', url: 'ftp://a/b');
      expect(validatePatch(p, const {}), contains('http'));
    });

    test('模板替换会做 URL 编码，缺的占位符原样留着', () {
      expect(
        renderUrlTemplate('https://a.com/s?q={q}&p={page}', {
          'q': '三体 全集',
          'page': 2,
        }),
        'https://a.com/s?q=%E4%B8%89%E4%BD%93%20%E5%85%A8%E9%9B%86&p=2',
      );
      expect(renderUrlTemplate('https://a.com/{missing}', const {}), 'https://a.com/{missing}');
      // body 用原值（JSON 体不能被 URL 编码）。
      expect(renderRawTemplate('{"k":"{q}"}', {'q': '三体'}), '{"k":"三体"}');
    });
  });

  group('ToolPatchBook：记得住、删得掉、能清空', () {
    test('同一工具的同一种改动只留最新一条', () async {
      final book = ToolPatchBook.forTest();
      await book.add(
        _patch(id: 'a', kind: ToolPatchKind.describe, target: 'web_fetch', description: '第一版'),
        known: {'web_fetch'},
      );
      await book.add(
        _patch(id: 'b', kind: ToolPatchKind.describe, target: 'web_fetch', description: '第二版'),
        known: {'web_fetch'},
      );
      expect(book.length, 1);
      expect(book.patches.single.description, '第二版');
      expect(book.revision, greaterThan(0));
    });

    test('不同工具 / 不同类型的补丁并存', () async {
      final book = ToolPatchBook.forTest();
      await book.add(_patch(id: 'a', target: 'web_fetch'), known: {'web_fetch'});
      await book.add(
        _patch(id: 'b', kind: ToolPatchKind.describe, target: 'web_fetch', description: 'x'),
        known: {'web_fetch'},
      );
      await book.add(_patch(id: 'c', target: 'book_search'), known: {'book_search'});
      expect(book.length, 3);
    });

    test('remove 按 id；clear 一次清空并返回条数', () async {
      final book = ToolPatchBook.forTest();
      await book.add(_patch(id: 'a', target: 'web_fetch'), known: {'web_fetch'});
      await book.add(_patch(id: 'b', target: 'book_search'), known: {'book_search'});
      expect(await book.remove('a'), isTrue);
      expect(await book.remove('a'), isFalse);
      expect(book.length, 1);
      expect(await book.clear(), 1);
      expect(book.isEmpty, isTrue);
      expect(await book.clear(), 0);
    });

    test('校验不过的不入库', () async {
      final book = ToolPatchBook.forTest();
      final err = await book.add(_patch(target: 'nope'), known: {'web_fetch'});
      expect(err, contains('没有叫'));
      expect(book.isEmpty, isTrue);
    });

    test('上限 30 条', () async {
      final book = ToolPatchBook.forTest();
      for (var i = 0; i < ToolPatchBook.maxPatches; i++) {
        await book.add(
          _patch(
            id: 'p$i',
            kind: ToolPatchKind.http,
            name: 'api_$i',
            url: 'https://a.com/$i',
            schema: const {'type': 'object', 'properties': <String, dynamic>{}},
          ),
          known: const {},
        );
      }
      expect(book.length, ToolPatchBook.maxPatches);
      final err = await book.add(
        _patch(
          id: 'over',
          kind: ToolPatchKind.http,
          name: 'api_over',
          url: 'https://a.com/over',
          schema: const {'type': 'object', 'properties': <String, dynamic>{}},
        ),
        known: const {},
      );
      expect(err, contains('上限'));
    });

    test('落盘 / 读盘 roundtrip 不丢字段', () {
      final p = _patch(
        kind: ToolPatchKind.http,
        name: 'api_x',
        url: 'https://a.com/s?q={q}',
        method: 'POST',
        body: '{"q":"{q}"}',
        headers: const {'Accept': 'application/json'},
        preset: const {'q': '三体'},
        description: '说明',
        schema: const {
          'type': 'object',
          'properties': {'q': {'type': 'string'}},
        },
      );
      final back = ToolPatch.fromJson(p.toJson())!;
      expect(back.kind, ToolPatchKind.http);
      expect(back.name, 'api_x');
      expect(back.method, 'POST');
      expect(back.body, '{"q":"{q}"}');
      expect(back.headers['Accept'], 'application/json');
      expect(back.preset['q'], '三体');
      expect(back.schema?['properties'], contains('q'));
      expect(back.at, p.at);
    });

    test('坏数据（缺 id / 未知 kind）不抛异常，丢掉那一条', () {
      expect(ToolPatch.fromJson({'kind': 'disable'}), isNull);
      expect(ToolPatch.fromJson({'id': 'x', 'kind': '乱写'}), isNull);
      expect(ToolPatch.fromJson('不是对象'), isNull);
      expect(ToolPatch.fromJson(null), isNull);
    });
  });

  group('tool_patch 工具本身', () {
    test('list：报出当前工具，没有补丁时说明是默认状态', () async {
      // 单例里此刻可能已有别的用例留下的补丁，先清空。
      await ToolPatchBook.instance.clear();
      final tool = ToolPatchTools.all().single;
      final r = await tool.run(
        ToolArgs({'action': 'list'}, knownTools: {'web_fetch', 'book_search'}),
      );
      expect(r.ok, isTrue);
      expect(r.message, contains('web_fetch'));
      expect(r.message, contains('没有'));
    });

    test('disable：写进补丁表，list 能看到', () async {
      await ToolPatchBook.instance.clear();
      final tool = ToolPatchTools.all().single;
      final r = await tool.run(
        ToolArgs(
          {'action': 'disable', 'tool': 'book_search'},
          knownTools: {'web_fetch', 'book_search'},
        ),
      );
      expect(r.ok, isTrue);
      expect(r.message, contains('停用'));
      expect(ToolPatchBook.instance.length, 1);

      final list = await tool.run(
        ToolArgs({'action': 'list'}, knownTools: {'web_fetch'}),
      );
      expect(list.message, contains('book_search'));
      await ToolPatchBook.instance.clear();
    });

    test('disable 不存在的工具：直接返回失败（不让 AI 以为改成了）', () async {
      await ToolPatchBook.instance.clear();
      final tool = ToolPatchTools.all().single;
      final r = await tool.run(
        ToolArgs({'action': 'disable', 'tool': 'nope'}, knownTools: {'web_fetch'}),
      );
      expect(r.ok, isFalse);
      expect(r.message, contains('没有叫'));
      expect(ToolPatchBook.instance.isEmpty, isTrue);
    });

    test('enable：把停用补丁撤掉', () async {
      await ToolPatchBook.instance.clear();
      final tool = ToolPatchTools.all().single;
      await tool.run(
        ToolArgs(
          {'action': 'disable', 'tool': 'book_search'},
          knownTools: {'web_fetch', 'book_search'},
        ),
      );
      final r = await tool.run(ToolArgs({'action': 'enable', 'tool': 'book_search'}));
      expect(r.ok, isTrue);
      expect(ToolPatchBook.instance.isEmpty, isTrue);
    });

    test('reset：清空全部并说明条数', () async {
      await ToolPatchBook.instance.clear();
      final tool = ToolPatchTools.all().single;
      await tool.run(
        ToolArgs(
          {'action': 'describe', 'tool': 'web_fetch', 'description': 'x'},
          knownTools: {'web_fetch'},
        ),
      );
      final r = await tool.run(ToolArgs({'action': 'reset'}));
      expect(r.ok, isTrue);
      expect(r.message, contains('1 条'));
      expect(ToolPatchBook.instance.isEmpty, isTrue);
    });

    test('add_alias：preset 从字符串 JSON 也能解析（模型常这么传）', () async {
      await ToolPatchBook.instance.clear();
      final tool = ToolPatchTools.all().single;
      final r = await tool.run(
        ToolArgs(
          {
            'action': 'add_alias',
            'tool': 'web_fetch',
            'name': 'fetch_douban',
            'preset': '{"site":"douban"}',
          },
          knownTools: {'web_fetch'},
        ),
      );
      expect(r.ok, isTrue, reason: r.message);
      expect(ToolPatchBook.instance.patches.single.preset['site'], 'douban');
      await ToolPatchBook.instance.clear();
    });

    test('不认识的 action：给出可用清单', () async {
      final tool = ToolPatchTools.all().single;
      final r = await tool.run(ToolArgs({'action': '乱写'}));
      expect(r.ok, isFalse);
      expect(r.message, contains('list'));
    });
  });

  group('extract：AI 自造「抓 URL + CSS 抽正文」工具', () {
    const sample = '''
<html><body>
  <div class="nav"><a href="/1.html">第一章</a><a href="/2.html">第二章</a></div>
  <div class="ad">广告位招租</div>
  <div id="content">
    <p>第一段正文，足够长到不被当成噪声。</p>
    <p>第二段正文，讲了一个完整的故事。</p>
    <script>alert(1)</script>
  </div>
</body></html>''';

    test('text：圈选择器 + strip 删噪声，抽到正文，丢了广告与脚本', () {
      final r = extractFromHtml(
        sample,
        selector: '#content',
        attr: 'text',
        strip: const ['.ad'],
      );
      expect(r.matched, 1);
      expect(r.text, contains('第一段正文'));
      expect(r.text, contains('第二段正文'));
      expect(r.text, isNot(contains('广告位')));
      expect(r.text, isNot(contains('alert')));
    });

    test('all + href：一次抽整串章节链接，并解析成绝对地址', () {
      final r = extractFromHtml(
        sample,
        selector: '.nav a',
        attr: 'href',
        all: true,
        baseUrl: 'https://book.example.com/x/index.html',
      );
      expect(r.matched, 2);
      final lines = r.text.split('\n');
      expect(lines, [
        'https://book.example.com/1.html',
        'https://book.example.com/2.html',
      ]);
    });

    test('html：取节点内部 HTML（保留标签，但脚本仍被默认剃掉）', () {
      final r = extractFromHtml(sample, selector: '#content', attr: 'html');
      expect(r.text, contains('<p>第一段正文'));
      expect(r.text, isNot(contains('<script>'))); // script 永远先剃，不让脚本进输出
    });

    test('选择器没命中：matched=0、text 为空（不抛异常）', () {
      final r = extractFromHtml(sample, selector: '.does-not-exist');
      expect(r.matched, 0);
      expect(r.text, isEmpty);
    });

    test('validatePatch：extract 缺 selector / attr 非法都拦下', () {
      ToolPatch mk({String sel = '.c', String attr = 'text', String url = 'https://a.com/x'}) =>
          ToolPatch(
            id: 'e1',
            kind: ToolPatchKind.http,
            name: 'ch',
            url: url,
            isExtract: true,
            selector: sel,
            attr: attr,
            schema: const {'type': 'object', 'properties': <String, dynamic>{}},
          );
      expect(validatePatch(mk(sel: ''), const {}), contains('selector'));
      expect(validatePatch(mk(attr: 'oops'), const {}), contains('attr'));
      expect(validatePatch(mk(), const {}), isNull);
    });

    test('applyToolPatches：extract 补丁产出一条新工具', () {
      final r = applyToolPatches(_base(), [
        ToolPatch(
          id: 'e2',
          kind: ToolPatchKind.http,
          name: 'qimao_chapter',
          url: 'https://www.qimao.com/chapter/{book_id}/{chapter_id}',
          isExtract: true,
          selector: '#content',
          attr: 'text',
          strip: const ['.ad'],
          schema: const {
            'type': 'object',
            'properties': {
              'book_id': {'type': 'string'},
              'chapter_id': {'type': 'string'},
            },
          },
        ),
      ]);
      final t = r.byName('qimao_chapter');
      expect(t, isNotNull);
      expect(t!.parametersSchema['properties'], contains('book_id'));
    });

    test('落盘 / 读盘：extract 的 kind / selector / strip / all 不丢', () {
      final p = ToolPatch(
        id: 'e3',
        kind: ToolPatchKind.http,
        name: 'toc_links',
        url: 'https://a.com/index/{id}',
        isExtract: true,
        selector: '#list a',
        attr: 'href',
        strip: const ['script', '.ad'],
        all: true,
        join: '\n',
        schema: const {'type': 'object', 'properties': <String, dynamic>{}},
      );
      final json = p.toJson();
      expect(json['kind'], 'extract'); // 落盘写 extract，一眼可辨
      final back = ToolPatch.fromJson(json)!;
      expect(back.kind, ToolPatchKind.http); // 内部仍是 http 语义
      expect(back.isExtract, isTrue);
      expect(back.selector, '#list a');
      expect(back.attr, 'href');
      expect(back.strip, ['script', '.ad']);
      expect(back.all, isTrue);
      expect(back.join, '\n');
      expect(back.toJson()['kind'], 'extract'); // 再落盘仍是 extract
    });

    test('tool_patch 的 add_extract：写进补丁表且 kind=extract', () async {
      await ToolPatchBook.instance.clear();
      final tool = ToolPatchTools.all().single;
      final r = await tool.run(
        ToolArgs(
          {
            'action': 'add_extract',
            'name': 'site_chapter',
            'url': 'https://site.com/{id}.html',
            'selector': '.content',
            'attr': 'text',
            'strip': 'script,style,.ad',
            'description': '抽这个站的章节正文',
          },
          knownTools: {'web_fetch'},
        ),
      );
      expect(r.ok, isTrue, reason: r.message);
      final p = ToolPatchBook.instance.patches.single;
      expect(p.kind, ToolPatchKind.http);
      expect(p.isExtract, isTrue);
      expect(p.selector, '.content');
      expect(p.strip, ['script', 'style', '.ad']);
      await ToolPatchBook.instance.clear();
    });
  });
}
