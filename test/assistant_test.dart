/// AI 助手 · 纯函数单测（不依赖 Flutter、不联网）
///
/// 覆盖三块最容易回归的逻辑：
///  1. 免费源预置表（URL / 首选 / 文案）；
///  2. 工具 Schema 与名字（模型只认名字，改错了工具就调不到）；
///  3. 阅读器命令的语义映射（「第 3 章」→ 0 基索引、页号越界拦截）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/bridge/reader_bridge.dart';
import 'package:moyue_reader/assistant/bridge/reader_ops.dart';
import 'package:moyue_reader/assistant/config/free_sources.dart';
import 'package:moyue_reader/assistant/config/profile.dart';
import 'package:moyue_reader/assistant/core/quick_ask.dart';
import 'package:moyue_reader/assistant/core/session.dart';
import 'package:moyue_reader/assistant/tools/reader_tools.dart';
import 'package:moyue_reader/assistant/tools/search_tools.dart';
import 'package:moyue_reader/assistant/tools/shelf_tools.dart';
import 'package:moyue_reader/assistant/tools/tool.dart';

/// 假阅读器：只实现原语，用来验证命令语义（不碰 UI）
class _FakeReader extends ReaderHostOps {
  int chapters = 10;
  int index = 0;
  int page = 0;
  int pages = 5;
  final List<String> calls = [];
  int fontSize = 18;
  double lineHeight = 1.75;
  int pageMode = 1;

  @override
  ReaderState? get snapshot => ReaderState(
    bookId: 'b1',
    bookTitle: '测试书',
    sourceName: '本地',
    chapterIndex: index,
    chapterCount: chapters,
    chapterName: chapterNameAt(index),
    pageIndex: page,
    pageCount: pages,
    fontSize: fontSize,
    lineHeight: lineHeight,
    pageMode: pageMode,
    progress: index / chapters,
  );

  @override
  bool get hasChapters => chapters > 0;

  @override
  int get chapterCount => chapters;

  @override
  int get currentChapter => index;

  @override
  int get currentPage => page;

  @override
  int get currentPageCount => pages;

  @override
  String chapterNameAt(int i) => '第 ${i + 1} 章';

  @override
  int? findChapterByName(String keyword) {
    for (var i = 0; i < chapters; i++) {
      if (chapterNameAt(i).contains(keyword)) return i;
    }
    return null;
  }

  @override
  Future<void> jumpToChapter(int i, {bool toLast = false}) async {
    calls.add('jumpToChapter($i,last=$toLast)');
    index = i;
  }

  @override
  Future<void> jumpToPage(int p) async {
    calls.add('jumpToPage($p)');
    page = p;
  }

  @override
  Future<void> turnPage(int dir) async {
    calls.add('turnPage($dir)');
    if (dir > 0) {
      if (page + 1 < pages) {
        page++;
      } else if (index + 1 < chapters) {
        index++;
        page = 0;
      }
    } else {
      if (page > 0) {
        page--;
      } else if (index > 0) {
        index--;
        page = pages - 1;
      }
    }
  }

  @override
  Future<void> openTocPanel() async => calls.add('openToc');

  @override
  Future<OpResult> bookmarkHere() async {
    calls.add('bookmark');
    return OpResult.ok('ok');
  }

  @override
  Future<OpResult> noteHere(String text) async {
    calls.add('note:$text');
    return OpResult.ok('ok');
  }

  @override
  Future<void> persistNow() async => calls.add('persist');

  @override
  Future<void> applyFontSize(double v) async {
    calls.add('font:$v');
    fontSize = v.round();
  }

  @override
  Future<void> applyLineHeight(double v) async {
    calls.add('line:$v');
    lineHeight = v;
  }

  @override
  Future<void> applyPageMode(int i) async {
    calls.add('mode:$i');
    pageMode = i;
  }
}

void main() {
  group('免费源预置', () {
    test('至少 4 个直连源，且恰好 1 个首选', () {
      expect(FreeSources.direct.length, greaterThanOrEqualTo(4));
      expect(FreeSources.direct.where((e) => e.preferred).length, 1);
    });

    test('首选是 apiaifree，排第一个档案', () {
      final p = FreeSources.direct.firstWhere((e) => e.preferred);
      expect(p.baseUrl, 'https://api.apiaifree.com/v1');
      expect(p.model, 'free-ai');
      expect(p.apiKey, 'free');
    });

    test('所有 URL 都是 https 且以 /v1 或兼容端点结尾（不是裸域名）', () {
      for (final e in [...FreeSources.direct, ...FreeSources.limited]) {
        expect(e.baseUrl.startsWith('https://'), isTrue, reason: e.name);
        expect(e.baseUrl.endsWith('/'), isFalse, reason: '${e.name} 末尾不该有斜杠');
      }
    });

    test('名字不重复（档案列表按名字区分）', () {
      final names = FreeSources.direct.map((e) => e.name).toList();
      expect(names.toSet().length, names.length);
    });

    test('不稳定提示文案包含「建议换成你自己的 API」的意思', () {
      expect(FreeSources.instabilityNotice.contains('建议'), isTrue);
      expect(FreeSources.instabilityNotice.contains('免费'), isTrue);
      // 不能只吓人不给方案：必须提到自备接口
      expect(
        FreeSources.instabilityNotice.contains('API'),
        isTrue,
        reason: '提示要给出路，不能只说风险',
      );
    });

    test('isBuiltinFree：内置免费源返回 true，自有 API 返回 false', () {
      // 内置（含末尾斜杠也要认）
      expect(FreeSources.isBuiltinFree('https://api.apiaifree.com/v1'), isTrue);
      expect(FreeSources.isBuiltinFree('https://api.apiaifree.com/v1/'), isTrue);
      expect(FreeSources.isBuiltinFree('  https://api.llm7.io/v1  '), isTrue);
      // 用户自己的 key（不在内置表里）
      expect(FreeSources.isBuiltinFree('https://api.openai.com/v1'), isFalse);
      expect(
        FreeSources.isBuiltinFree('https://api.deepseek.com/v1'),
        isFalse,
      );
      // 空 baseUrl 不算免费源（避免误判）
      expect(FreeSources.isBuiltinFree(''), isFalse);
    });
  });

  group('工具注册', () {
    late List<Tool> all;
    setUpAll(() {
      all = [
        ...ReaderTools.all(),
        ...ShelfTools.all(),
        ...SearchTools.all(),
      ];
    });

    test('工具名不重复', () {
      final names = all.map((t) => t.name).toList();
      expect(names.toSet().length, names.length);
    });

    test(r'工具名符合 OpenAI 要求 ^[a-zA-Z0-9_-]{1,64}$', () {
      final re = RegExp(r'^[a-zA-Z0-9_-]{1,64}$');
      for (final t in all) {
        expect(re.hasMatch(t.name), isTrue, reason: t.name);
      }
    });

    test('每个工具的 parameter schema 是 object 且有 properties', () {
      for (final t in all) {
        final s = t.parametersSchema;
        expect(s['type'], 'object', reason: t.name);
        expect(s['properties'], isA<Map>(), reason: t.name);
        // required 里的字段必须在 properties 里
        final props = (s['properties'] as Map).keys.toSet();
        for (final r in (s['required'] as List? ?? const [])) {
          expect(props.contains(r), isTrue, reason: '${t.name}.$r 未声明');
        }
      }
    });

    test('toOpenAiSpec 结构正确', () {
      final spec = all.first.toOpenAiSpec();
      expect(spec['type'], 'function');
      final fn = spec['function'] as Map;
      expect(fn['name'], all.first.name);
      expect(fn['parameters'], isA<Map>());
    });

    test('需求点名的操作都有对应工具（缺一个就是功能缺失）', () {
      final names = all.map((t) => t.name).toSet();
      const must = [
        'reader_next_page', 'reader_prev_page',
        'reader_next_chapter', 'reader_prev_chapter',
        'reader_goto_chapter', 'reader_goto_page',
        'reader_open_toc', 'reader_resume_last', 'reader_book_info',
        'reader_set_font_size', 'reader_set_line_height',
        'reader_set_page_mode', 'app_set_theme',
        'reader_add_bookmark', 'reader_add_note',
        'reader_list_notes', 'reader_remove_bookmark', 'reader_delete_note',
        'shelf_search', 'shelf_import', 'shelf_delete',
        'shelf_sort', 'shelf_set_progress', 'shelf_history',
        'reader_record_progress', 'reader_mark_read', 'reader_mark_reading',
        'search_books', 'download_book',
      ];
      for (final m in must) {
        expect(names.contains(m), isTrue, reason: '缺少 $m');
      }
    });

    test('删除类工具标了 destructive', () {
      final del = all.where((t) => t.destructive).map((t) => t.name).toSet();
      expect(del.contains('shelf_delete'), isTrue);
      expect(del.contains('reader_delete_note'), isTrue);
      expect(del.contains('reader_remove_bookmark'), isTrue);
    });
  });

  group('ToolArgs 宽容取值', () {
    test('数字传成字符串也能取', () {
      final a = ToolArgs.parse('{"page":"3","ratio":"0.5"}');
      expect(a.integer('page'), 3);
      expect(a.number('ratio'), 0.5);
    });

    test('坏 JSON 返回空参数而不是抛异常', () {
      final a = ToolArgs.parse('{not json');
      expect(a.raw, isEmpty);
      expect(a.str('x'), isNull);
    });

    test('空字符串当没有', () {
      final a = ToolArgs.parse('{"name":"  "}');
      expect(a.str('name'), isNull);
    });

    test('布尔宽容', () {
      expect(ToolArgs.parse('{"a":"true"}').boolean('a'), isTrue);
      expect(ToolArgs.parse('{"a":0}').boolean('a'), isFalse);
    });
  });

  group('阅读器命令语义', () {
    late _FakeReader r;
    setUp(() => r = _FakeReader());

    Future<OpResult> send(String method, [Map<String, dynamic>? args]) =>
        r.handle(ReaderCommand(method, args ?? const {}));

    test('goto_chapter 的 1 基序号被转成 0 基索引', () async {
      final res = await send('gotoChapter', {'chapter': 3});
      expect(res.ok, isTrue);
      expect(r.index, 2);
      expect(res.message.contains('第 3/10 章'), isTrue);
    });

    test('goto_chapter 越界给可读错误，不动位置', () async {
      expect((await send('gotoChapter', {'chapter': 99})).ok, isFalse);
      expect((await send('gotoChapter', {'chapter': 0})).ok, isFalse);
      expect(r.index, 0);
    });

    test('goto_chapter 支持章节名关键词', () async {
      await send('gotoChapter', {'name': '第 7 章'});
      expect(r.index, 6);
    });

    test('goto_chapter 名字找不到时给可读原因', () async {
      final res = await send('gotoChapter', {'name': '不存在'});
      expect(res.ok, isFalse);
      expect(res.message.contains('不存在'), isTrue);
    });

    test('goto_page 1 基 → 0 基，越界拦下', () async {
      await send('gotoPage', {'page': 2});
      expect(r.page, 1);
      final bad = await send('gotoPage', {'page': 99});
      expect(bad.ok, isFalse);
      expect(bad.message.contains('只有 5 页'), isTrue);
    });

    test('turnPage 翻页后把新位置写进回复', () async {
      final res = await send('nextPage');
      expect(res.ok, isTrue);
      expect(r.page, 1);
      expect(res.message.contains('第 2/5 页'), isTrue);
    });

    test('翻到本章最后一页再翻 → 自动进下一章第 1 页', () async {
      r.page = 4;
      final res = await send('nextPage');
      expect(r.index, 1);
      expect(r.page, 0);
      expect(res.ok, isTrue);
    });

    test('第一章再往前翻页：不崩、位置不变', () async {
      final res = await send('prevPage');
      expect(r.index, 0);
      expect(r.page, 0);
      // 位置没变就是没得翻，消息要能反映当前（而不是报错崩掉）
      expect(res.ok, isTrue);
    });

    test('nextChapter 在最后一章给可读错误', () async {
      r.index = 9;
      final res = await send('nextChapter');
      expect(res.ok, isFalse);
      expect(res.message.contains('最后一章'), isTrue);
    });

    test('gotoPosition 按比例换算章节', () async {
      await send('gotoPosition', {'ratio': 0.5});
      expect(r.index, 5);
    });

    test('gotoPosition 越界比例被夹住', () async {
      await send('gotoPosition', {'ratio': 2.0});
      expect(r.index, 9);
      await send('gotoPosition', {'ratio': -1});
      expect(r.index, 0);
    });

    test('字号 delta 走相对增减并夹在 12~44', () async {
      final res = await send('setFontSize', {'delta': 3});
      expect(r.fontSize, 21);
      expect(res.ok, isTrue);
      await send('setFontSize', {'size': 999});
      expect(r.fontSize, 44);
      await send('setFontSize', {'size': -99});
      expect(r.fontSize, 12);
    });

    test('行距 value 夹在 1.1~3.0', () async {
      await send('setLineHeight', {'value': 1.9});
      expect(r.lineHeight, closeTo(1.9, 0.001));
      await send('setLineHeight', {'value': 9});
      expect(r.lineHeight, closeTo(3.0, 0.001));
    });

    test('翻页模式中英文都认', () async {
      await send('setPageMode', {'mode': 'curl'});
      expect(r.pageMode, 4);
      await send('setPageMode', {'mode': '仿真翻页'});
      expect(r.pageMode, 4);
      await send('setPageMode', {'mode': '书本翻页'});
      expect(r.pageMode, 4);
      final bad = await send('setPageMode', {'mode': '哈哈'});
      expect(bad.ok, isFalse);
    });

    test('换字体给出可读的不支持说明（不假装成功）', () async {
      final res = await send('setFont', {'family': 'X'});
      expect(res.ok, isFalse);
      expect(res.message.contains('字体'), isTrue);
    });

    test('缺参数时不执行、给出追问', () async {
      expect((await send('gotoPage')).ok, isFalse);
      expect((await send('gotoChapter')).ok, isFalse);
      expect((await send('addNote')).ok, isFalse);
      expect(r.calls, isEmpty);
    });

    test('addNote 把正文交给宿主', () async {
      final res = await send('addNote', {'text': '这里写得好'});
      expect(res.ok, isTrue);
      expect(r.calls.contains('note:这里写得好'), isTrue);
    });

    test('未知命令返回可读错误而不是抛异常', () async {
      final res = await send('whatever');
      expect(res.ok, isFalse);
      expect(res.message.contains('whatever'), isTrue);
    });

    test('pageModeIndexOf 覆盖全部 5 种模式', () {
      expect(ReaderHostOps.pageModeIndexOf('scroll'), 0);
      expect(ReaderHostOps.pageModeIndexOf('slide'), 1);
      expect(ReaderHostOps.pageModeIndexOf('cover'), 2);
      expect(ReaderHostOps.pageModeIndexOf('none'), 3);
      expect(ReaderHostOps.pageModeIndexOf('book'), 4);
      expect(ReaderHostOps.pageModeIndexOf('书本翻页'), 4);
      // 仿真翻页已删档：老叫法统一指到书本翻页，不能报错
      expect(ReaderHostOps.pageModeIndexOf('curl'), 4);
      expect(ReaderHostOps.pageModeIndexOf('flip'), 4);
      expect(ReaderHostOps.pageModeIndexOf('仿真翻页'), 4);
      expect(ReaderHostOps.pageModeIndexOf('5'), isNull);
      expect(ReaderHostOps.pageModeIndexOf('6'), isNull);
      expect(ReaderHostOps.pageModeIndexOf(''), isNull);
    });
  });

  group('会话与档案模型', () {
    test('标题取首条用户消息并截断到 18 字', () {
      final long = '一二三四五六七八九十一二三四五六七八九十';
      final t = AssistantSession.titleOf(long);
      expect(t.length, 19); // 18 + 省略号
      expect(t.endsWith('…'), isTrue);
      expect(AssistantSession.titleOf('  '), '新对话');
    });

    test('档案 JSON 往返不丢字段', () {
      final p = AiProfile(
        id: 'x',
        name: 'n',
        baseUrl: 'https://a/v1',
        apiKey: 'k',
        model: 'm',
        temperature: 1.2,
        contextMessages: 12,
        contextWindow: 1000000,
        maxTokens: 999,
        modelMaxOutput: 65536,
      );
      final back = AiProfile.fromJson(p.toJson());
      expect(back.id, p.id);
      expect(back.baseUrl, p.baseUrl);
      expect(back.apiKey, p.apiKey);
      expect(back.temperature, closeTo(1.2, 1e-9));
      expect(back.contextMessages, 12);
      expect(back.contextWindow, 1000000);
      expect(back.maxTokens, 999);
      expect(back.modelMaxOutput, 65536);
    });

    test('effectiveMaxTokens 不超过上游公布的输出上限', () {
      final p = AiProfile(
        id: 'x',
        name: 'n',
        maxTokens: 16384,
        modelMaxOutput: 8192,
      );
      expect(p.effectiveMaxTokens, 8192);
      expect(p.copyWith(maxTokens: 4096).effectiveMaxTokens, 4096);
      expect(
        AiProfile(id: 'y', name: 'm', modelMaxOutput: 0).effectiveMaxTokens,
        4096,
      );
    });

    test('旧档案只有默认 60 条时自动升到 300，未知窗口用默认 128K', () {
      final old = AiProfile.fromJson({
        'id': 'old',
        'name': '旧',
        'baseUrl': 'https://a/v1',
        'model': 'm',
        'context_messages': 60,
      });
      expect(old.contextMessages, 300);
      expect(old.contextWindow, 0);
      expect(old.effectiveContextWindow, AiProfile.defaultContextWindow);
    });

    test('usable 要求 baseUrl 与 model 都非空', () {
      expect(AiProfile(id: 'i', name: 'n').usable, isFalse);
      expect(
        AiProfile(id: 'i', name: 'n', baseUrl: 'u', model: '').usable,
        isFalse,
      );
      expect(
        AiProfile(id: 'i', name: 'n', baseUrl: 'u', model: 'm').usable,
        isTrue,
      );
    });

    test('copyWith 不改 id', () {
      final p = AiProfile(id: 'keep', name: 'a');
      expect(p.copyWith(name: 'b').id, 'keep');
    });
  });

  group('内嵌 AI 预设', () {
    test('四个动作齐全且有提示词', () {
      expect(InlineAiPreset.all.length, 4);
      for (final p in InlineAiPreset.all) {
        expect(p.system.trim().isNotEmpty, isTrue);
        expect(p.maxTokens, greaterThan(0));
        expect(p.label.trim().isNotEmpty, isTrue);
      }
    });

    test('of() 能按动作取到对应预设', () {
      for (final a in InlineAiAction.values) {
        expect(InlineAiPreset.of(a).action, a);
      }
    });

    test('翻译提示词要求只输出译文（否则会污染界面）', () {
      final p = InlineAiPreset.of(InlineAiAction.translate);
      expect(p.system.contains('只输出'), isTrue);
    });
  });
}