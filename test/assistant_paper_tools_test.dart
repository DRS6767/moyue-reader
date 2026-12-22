/// 文献库这条路的三块「AI 能力缺口」（v1.26.38）：
///
///  1. 文献库页没有搜索历史 —— 用户搜过的论文名无处可点，得手打第二遍。
///  2. AI 只会「看到书名就搜网文」—— 系统提示里从来没有文献库与漫画这两条路，
///     而且明写「拿不准就先 search_novels」，等于把论文也往几百个网文站里送。
///  3. AI 手上根本没有文献工具 —— 提示词就算写了 `search_papers`，工具表里没有，
///     模型只能空转或者退回去搜网文。
///
/// 这个文件守的是 2 与 3：工具真的注册了、schema 合法、描述里把八源与 DOI 讲清了、
/// 提示词引用的工具名全部真实存在（不许再出现只存在于文案里的 `fetch_manga`）。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/tools/paper_tools.dart';
import 'package:moyue_reader/assistant/tools/search_tools.dart';

void main() {
  group('search_papers / download_paper 的形态', () {
    test('两个工具都在，名字合法、不重名', () {
      final all = PaperTools.all();
      expect(all.length, 2);
      final names = all.map((t) => t.name).toList();
      expect(names, containsAll(<String>['search_papers', 'download_paper']));
      expect(names.toSet().length, names.length);

      final re = RegExp(r'^[a-zA-Z0-9_-]{1,64}$');
      for (final t in all) {
        expect(re.hasMatch(t.name), isTrue, reason: t.name);
        expect(t.description.trim(), isNotEmpty, reason: t.name);
      }
    });

    test('和 search_tools 并在一起也不撞名', () {
      final names = <String>[
        for (final t in [...SearchTools.all(), ...PaperTools.all()]) t.name,
      ];
      expect(names.toSet().length, names.length);
    });

    test('search_papers 必填 query，且 limit 有上界说明', () {
      final t = PaperTools.all().firstWhere((e) => e.name == 'search_papers');
      final schema = t.parametersSchema;
      expect(schema['type'], 'object');
      final props = schema['properties'] as Map;
      expect(props.keys, containsAll(<String>['query', 'source', 'limit']));
      expect(schema['required'], contains('query'));
    });

    test('download_paper 必填 key', () {
      final t = PaperTools.all().firstWhere((e) => e.name == 'download_paper');
      final schema = t.parametersSchema;
      expect(schema['required'], contains('key'));
      final props = schema['properties'] as Map;
      expect(props.keys, contains('key'));
    });

    test('描述里八个源都有名字，DOI 的用法讲清了', () {
      final d = PaperTools.all()
          .firstWhere((e) => e.name == 'search_papers')
          .description;
      for (final id in <String>[
        'Libgen',
        '古登堡',
        '标准电子书',
        'arXiv',
        'Crossref',
        'Unpaywall',
        'Sci-Hub',
        'GitHub',
      ]) {
        expect(d.contains(id), isTrue, reason: '八个源里缺了 $id 的说明');
      }
      // 最容易踩的坑：拿书名去问 Sci-Hub / Unpaywall，它们只认 DOI。
      expect(d, contains('DOI'));
      // 反向：不能说「和 search_books 一样」，否则模型会随便挑一条路。
      expect(d.contains('不要') || d.contains('互斥'), isTrue);
    });

    test('工具都不是破坏性操作（搜索/下载可重复）', () {
      for (final t in PaperTools.all()) {
        expect(t.destructive, isFalse, reason: t.name);
      }
    });
  });

  group('下载走的是文献页那条口径', () {
    // 文献库页面下载完是 `lit://` + 「文献」标签（addLitEntry / importLocalFile
    // 带 sourceUrl:'lit'）。AI 若走 BookSearchService.downloadAndImport，落的是
    // 「本地导入」，同一条论文会多出一条书架记录、`lit://` 去重也失效。
    final src = File('lib/assistant/tools/paper_tools.dart').readAsStringSync();

    test('非 EPUB/TXT 走 app.addLitEntry', () {
      expect(src, contains('app.addLitEntry('));
    });

    test('EPUB/TXT 走 importLocalFile 并带 lit 标签', () {
      expect(src, contains('app.importLocalFile('));
      expect(RegExp(r"sourceUrl:\s*'lit'").hasMatch(src), isTrue);
      expect(src, contains("sourceName: '文献'"));
    });

    test('不自己拼下载链路（复用 LitRepo.download）', () {
      expect(src, contains('LitRepo.instance.download('));
      // 不用 downloadAndImport：那是「找书」那条路，入库口径不同。
      expect(src.contains('downloadAndImport'), isFalse);
    });
  });

  group('提示词与工具表必须对得上', () {
    final agent = File('lib/assistant/core/agent.dart').readAsStringSync();

    test('agent 真的注册了 PaperTools', () {
      expect(agent, contains("import '../tools/paper_tools.dart';"));
      expect(agent, contains('...PaperTools.all()'));
    });

    test('四条路都写进了提示词', () {
      for (final name in <String>[
        'search_novels',
        'search_books',
        'search_papers',
        'search_manga',
      ]) {
        expect(agent.contains(name), isTrue, reason: '提示词里少了 $name 这条路');
      }
      expect(agent, contains('四条路'));
      // 「互斥」是这条改动的核心：串着试会让论文在几百个网文站里白转十几分钟。
      expect(agent, contains('互斥'));
    });

    test('下载工具按类型分开写，且不再提到不存在的 fetch_manga', () {
      expect(agent, contains('download_paper'));
      expect(
        agent.contains('fetch_manga'),
        isFalse,
        reason: 'fetch_manga 从来没实现过 —— 提示词提到它，模型会去调一个不存在的工具',
      );
      // 漫画没有整部下载工具，得明说，否则模型会承诺「帮你把整部下下来」。
      expect(agent, contains('没有整部下载工具'));
    });

    test('付费章不再是「抓不到」的借口（_fillGaps 已内建）', () {
      expect(agent, contains('_fillGaps'));
      expect(agent.contains('跨源补章') || agent.contains('补章'), isTrue);
    });
  });
}
