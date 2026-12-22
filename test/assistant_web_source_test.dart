/// AI 助手 · 联网搜索 / Z-Library EAPI / 书源工具 的纯解析单测（不联网）。
///
/// 覆盖 v1.26.6 新增的三块最容易回归的逻辑：
///  1. `WebSearchService.parseBing`：Bing HTML → WebResult（含 ck/a 跳转解包）；
///  2. `ZlibEapi` 的 `parseLogin` / `parseSearch` / `parseFile`：EAPI JSON 信封；
///  3. 工具注册：`web_search` 仅联网开启时出现，`source_list` / `source_toggle`
///     常驻且 schema 合法、名字不重复。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/core/agent.dart';
import 'package:moyue_reader/assistant/core/turn_fetch_log.dart';
import 'package:moyue_reader/assistant/config/profile.dart';
import 'package:moyue_reader/assistant/search/web_search.dart';
import 'package:moyue_reader/assistant/search/zlib_eapi.dart';
import 'package:moyue_reader/assistant/tools/source_tools.dart';
import 'package:moyue_reader/assistant/tools/tool.dart';
import 'package:moyue_reader/assistant/tools/web_tools.dart';

void main() {
  group('Bing 结果页解析', () {
    // 一段贴近真实 Bing 结构的片段（含 ck/a 跳转 + 直链两种）
    const html = '''
<html><body><ol id="b_results">
<li class="b_algo">
  <h2><a href="https://www.bing.com/ck/a?!&&p=abc&u=a1aHR0cHM6Ly9leGFtcGxlLmNvbS9h&ntb=1">沙丘 小说 简介</a></h2>
  <div class="b_caption"><p>《沙丘》是弗兰克·赫伯特创作的科幻小说。</p></div>
</li>
<li class="b_algo">
  <h2><a href="https://zh.wikipedia.org/wiki/三体">三体 - 维基百科</a></h2>
  <div class="b_caption"><p>《三体》是刘慈欣的长篇科幻小说。</p></div>
</li>
</ol></body></html>
''';

    test('解析出标题 / 摘要 / 站点，并解包 ck/a 跳转', () {
      final hits = WebSearchService.parseBing(html);
      expect(hits.length, 2);
      expect(hits[0].title, '沙丘 小说 简介');
      // a1 前缀 + base64url("https://example.com/a") → 还原真实地址
      expect(hits[0].url, 'https://example.com/a');
      expect(hits[0].site, 'example.com');
      expect(hits[0].snippet.contains('弗兰克'), isTrue);
      expect(hits[1].url, 'https://zh.wikipedia.org/wiki/三体');
      expect(hits[1].site, 'zh.wikipedia.org');
    });

    test('limit 生效', () {
      final hits = WebSearchService.parseBing(html, limit: 1);
      expect(hits.length, 1);
    });

    test('空页面不抛，返回空列表', () {
      expect(WebSearchService.parseBing('<html></html>'), isEmpty);
    });

    test('WebResult 可 JSON 往返', () {
      final r = WebResult.fromJson(
        const WebResult(title: 't', url: 'https://a.com/x', snippet: 's', site: 'a.com')
            .toJson(),
      );
      expect(r.title, 't');
      expect(r.url, 'https://a.com/x');
    });
  });

  group('Z-Library EAPI 解析', () {
    test('parseLogin 正常返回凭证', () {
      final r = ZlibEapi.parseLogin(
        '{"success":1,"user":{"id":12345,"remix_userkey":"abcKEY"}}',
      );
      expect(r.userId, '12345');
      expect(r.userKey, 'abcKEY');
    });

    test('parseLogin success=0 抛「被拒」', () {
      expect(
        () => ZlibEapi.parseLogin('{"success":0,"error":"Invalid credentials"}'),
        throwsA(isA<ZlibEapiException>()),
      );
    });

    test('parseLogin 缺凭证抛异常', () {
      expect(
        () => ZlibEapi.parseLogin('{"success":1,"user":{"id":1}}'),
        throwsA(isA<ZlibEapiException>()),
      );
    });

    test('parseSearch 映射成 LitHit，id 为 id:hash', () {
      const body = '''
{"success":1,"books":[
  {"id":42,"hash":"HASH1","title":"Dune","author":"Frank Herbert",
   "extension":"epub","filesizeString":"2 MB","language":"english",
   "year":"1965","href":"/book/42/HASH1/dune.html","description":"经典"},
  {"id":43,"hash":"","title":"空 hash 应被跳过"}
]}
''';
      final hits = ZlibEapi.parseSearch(body, 'https://z-lib.gd');
      expect(hits.length, 1);
      expect(hits[0].id, '42:HASH1');
      expect(hits[0].source, 'zlib');
      expect(hits[0].title, 'Dune');
      expect(hits[0].ext, 'epub');
      expect(hits[0].size, '2 MB');
      expect(hits[0].detailUrl, 'https://z-lib.gd/book/42/HASH1/dune.html');
    });

    test('parseSearch 失败信封带 login 提示 needLogin', () {
      try {
        ZlibEapi.parseSearch('{"success":0,"error":"Please login"}', 'https://z-lib.gd');
        fail('应当抛异常');
      } on ZlibEapiException catch (e) {
        expect(e.needLogin, isTrue);
      }
    });

    test('parseFile 取 file.downloadLink', () {
      final link = ZlibEapi.parseFile(
        '{"success":1,"file":{"downloadLink":"https://cdn/z-lib.gd/dl/abc"}}',
      );
      expect(link, 'https://cdn/z-lib.gd/dl/abc');
    });

    test('parseFile 无链接返回空串', () {
      expect(ZlibEapi.parseFile('{"success":1,"file":{}}'), '');
    });
  });

  group('书源工具注册', () {
    test('source_list / source_toggle 常驻，schema 合法', () {
      final tools = SourceTools.all();
      final names = tools.map((t) => t.name).toList();
      expect(names, containsAll(['source_list', 'source_toggle']));
      expect(names.toSet().length, names.length);
      for (final t in tools) {
        expect(t.parametersSchema['type'], 'object');
        expect(t.parametersSchema['properties'], isA<Map>());
      }
      // toggle 是较重的操作，必须标 destructive（UI 据此做二次确认）
      final toggle = tools.firstWhere((t) => t.name == 'source_toggle');
      expect(toggle.destructive, isTrue);
    });
  });

  group('联网开关决定 web_search 是否进工具集', () {
    AiProfile profile() => AiProfile(
      id: 'p1',
      name: '测试',
      baseUrl: 'https://example.com/v1',
      model: 'x',
    );

    // 通过 AssistantAgent 的公开行为间接验证：工具集是私有的，但可以调
    // `run` 之外的方式拿不到；这里用 WebTools 单独验证 + Agent 构造不崩。
    test('WebTools 提供 web_search 且 schema 合法', () {
      final tools = WebTools.all();
      expect(tools.length, 1);
      final t = tools.single;
      expect(t.name, 'web_search');
      expect(t.parametersSchema['type'], 'object');
      final openAi = t.toOpenAiSpec();
      expect((openAi['function'] as Map)['name'], 'web_search');
    });

    test('AssistantAgent 两种开关都能正常构造', () {
      expect(() => AssistantAgent(profile: profile()), returnsNormally);
      expect(
        () => AssistantAgent(profile: profile(), webSearchEnabled: true),
        returnsNormally,
      );
    });

    test('同一个搜索词本轮只真搜一次（台账去重）', () async {
      final fake = _FakeSearch([
        const WebResult(title: 'a', url: 'https://a.com/1', snippet: 's', site: 'a.com'),
      ]);
      final log = TurnFetchLog();
      final tool = WebTools.all(service: fake, fetchLog: log).single;
      final args = ToolArgs({'query': '三体'});
      final r1 = await tool.run(args);
      final r2 = await tool.run(args); // 同一个词再搜一次
      expect(fake.calls, 1, reason: '第二次必须命中缓存，不能再打搜索引擎');
      expect(r1.ok && r2.ok, isTrue);
      expect(r2.message.contains('缓存'), isTrue, reason: '要让模型知道这是缓存、别重复搜');
    });
  });

  group('工具名全局唯一（含新工具）', () {
    test('web + source 工具并入后仍无重名', () {
      final all = <Tool>[
        ...WebTools.all(),
        ...SourceTools.all(),
      ];
      final names = all.map((t) => t.name).toList();
      expect(names.toSet().length, names.length);
      final re = RegExp(r'^[a-zA-Z0-9_-]{1,64}$');
      for (final t in all) {
        expect(re.hasMatch(t.name), isTrue, reason: t.name);
      }
    });
  });
}

/// 假搜索服务：不打网络，记录被调用了几次。
class _FakeSearch implements WebSearchApi {
  _FakeSearch(this.results);
  final List<WebResult> results;
  int calls = 0;
  @override
  Future<List<WebResult>> search(String query, {int limit = 8}) async {
    calls++;
    return results;
  }
}
