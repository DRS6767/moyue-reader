import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/theme.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/renren_store.dart';
import 'package:moyue_reader/data/source_repo.dart';
import 'package:moyue_reader/main.dart' as m;
import 'package:moyue_reader/manga/manga_repository.dart';
import 'package:moyue_reader/ui/android/material_search.dart';
import 'package:moyue_reader/ui/ios27/components.dart';
import 'package:moyue_reader/ui/ios27/icons.dart';
import 'package:moyue_reader/ui/search_disclaimer.dart';
import 'package:moyue_reader/ui/search_history.dart';
import 'package:moyue_reader/ui/search_page.dart';

import 'manga_fake_sources.dart';

// 保留 AppState 的真实历史逻辑，只去掉落盘。
class _MemoryApp extends AppState {
  @override
  Future<void> save() async {}
}

// 首帧 SearchHotPanel 会主动 ensureFresh，不能只替换搜索仓库。
class _HotCache extends Fake implements File {
  @override
  Future<bool> exists() async => true;

  @override
  Future<String> readAsString({Encoding encoding = utf8}) async => jsonEncode({
    'at': DateTime.now().millisecondsSinceEpoch,
    'blocks': [
      {
        'key': 'home:daily',
        'books': [
          {'name': '缓存热词'},
        ],
      },
    ],
  });
}

class _NoHttp extends HttpOverrides {
  int attempts = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    attempts++;
    throw StateError('离线搜索测试不允许创建 HTTP 客户端');
  }
}

class _OfflineSources extends SourceRepo {
  final source = BookSource(
    name: '离线书源',
    url: 'memory://books',
    searchUrl: 'memory://books/search',
  );
  final queries = <String>[];
  StreamController<SourceSearchResult>? pending;
  bool deferTargetCount = false;
  void Function(int count)? _lastOnTargetCount;

  @override
  List<BookSource> enabledOf(MediaKind kind) =>
      kind == MediaKind.novel ? [source] : const [];

  SourceSearchResult hit(String keyword) => SourceSearchResult(source, [
    Book(
      name: '${keyword}外传',
      author: '测试作者',
      bookUrl: '${source.url}/$keyword',
      sourceUrl: source.url,
      sourceName: source.name,
    ),
  ]);

  // 联想和正式搜索都截在流入口，不进真实调度、超时及统计写盘逻辑。
  @override
  Stream<SourceSearchResult> search(
    String keyword, {
    int concurrency = 6,
    MediaKind? kind,
    String? onlySource,
    bool onlyAdult = false,
    int maxSources = 0,
    Set<String> skipUrls = const {},
    bool includeDisabled = false,
    void Function(int count)? onTargetCount,
  }) {
    queries.add(keyword);
    if (deferTargetCount) {
      _lastOnTargetCount = onTargetCount;
    } else {
      onTargetCount?.call(1);
    }
    return pending?.stream ?? Stream.value(hit(keyword));
  }
}

final _bar = find.byType(GlasmioSearchBar);
final _field = find.descendant(of: _bar, matching: find.byType(TextField));
final _clear = find.descendant(
  of: _bar,
  matching: find.byIcon(IosIcons.close_rounded),
);
final _board = find.byType(SearchHistoryBoard);

Future<void> _open(
  WidgetTester tester, {
  SearchPage page = const SearchPage(),
}) async {
  addTearDown(tester.view.reset);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(320, 568);
  await tester.pumpWidget(MaterialApp(theme: AppTheme.build(), home: page));
  await tester.pump();
}

Future<void> _clearInput(WidgetTester tester) async {
  await tester.tap(_clear);
  await tester.pumpAndSettle();
  final field = tester.widget<TextField>(_field);
  expect(field.controller!.text, isEmpty);
  expect(field.focusNode!.hasFocus, isTrue);
  expect(_clear, findsNothing);
}

void main() {
  final repo = _OfflineSources();
  final http = _NoHttp();

  setUpAll(() async {
    final previous = HttpOverrides.current;
    HttpOverrides.global = http;
    addTearDown(() => HttpOverrides.global = previous);

    // main.dart 的 late final 每个测试文件只赋值一次，不启动应用。
    m.app = _MemoryApp();
    m.sources = repo;
    m.manga = MangaRepository();
    await SearchDisclaimer.instance.markShown();
    addTearDown(SearchDisclaimer.instance.resetForTest);
    await IOOverrides.runZoned(
      () => RenrenStore.instance.init(Directory('memory')),
      createFile: (_) => _HotCache(),
    );
    expect(RenrenStore.instance.blocks.single.books.single.name, '缓存热词');
    expect(RenrenStore.instance.updatedAt, isNotNull);
  });

  setUp(() {
    m.app.history.clear();
    m.app.searchHistoryByScope.clear();
    m.manga.sources.clear();
    repo.queries.clear();
    repo.pending = null;
    repo.deferTargetCount = false;
    repo._lastOnTargetCount = null;
  });

  // 即使业务层捕获了请求异常，也不能让误联网的用例通过。
  tearDown(() => expect(http.attempts, 0));

  testWidgets('小屏：聚焦从热词切到历史，点叉撤销草稿和待发联想', (tester) async {
    await m.app.addHistory('山海经');
    await _open(tester);
    expect(find.text('缓存热词'), findsOneWidget);
    expect(_board, findsNothing);
    expect(_clear, findsNothing);

    await tester.tap(_field);
    tester.view.viewInsets = const FakeViewPadding(bottom: 220);
    await tester.pumpAndSettle();
    expect(find.text('缓存热词'), findsNothing);
    expect(_board, findsOneWidget);
    expect(find.text('山海经'), findsOneWidget);

    await tester.enterText(_field, '山海');
    await tester.pump();
    expect(_board, findsNothing);
    expect(find.text('山海经'), findsOneWidget, reason: '本地历史应立即参与联想');
    expect(tester.getRect(_clear).bottom, lessThan(568 - 220));
    await _clearInput(tester);
    await tester.pump(const Duration(milliseconds: 600));
    expect(repo.queries, isEmpty);
    expect(_board, findsOneWidget);
    expect(m.app.historyOf(SearchScope.novel), ['山海经']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('小屏：键盘提交后点叉取消在途搜索，迟到结果不覆盖历史', (tester) async {
    final pending = StreamController<SourceSearchResult>();
    repo.pending = pending;
    await _open(tester);
    await tester.enterText(_field, '  星河  ');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    await tester.pump();
    expect(repo.queries, ['星河']);
    expect(pending.hasListener, isTrue);
    expect(find.text('停止搜索'), findsOneWidget);
    expect(tester.widget<TextField>(_field).focusNode!.hasFocus, isFalse);

    await _clearInput(tester);
    expect(pending.hasListener, isFalse);
    pending.add(repo.hit('星河'));
    // 取消订阅后控制器无人接收 done；在 fake async 里 await close() 会与
    // pump 的微任务队列互相等待，发起后交给后续 pump 推进即可。
    unawaited(pending.close());
    await tester.pump(const Duration(seconds: 3));
    expect(find.text('停止搜索'), findsNothing);
    expect(find.text('星河外传'), findsNothing);
    expect(find.widgetWithText(SearchHistoryBoard, '星河'), findsOneWidget);
    expect(repo.queries, ['星河']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('漫画：停止搜索保留已返回的漫画和计数，迟到结果不上屏', (tester) async {
    final fast = GateSource('fast', hits: [mangaBriefOf('fast', 'a', '星河正篇')]);
    final slow = GateSource('slow', hits: [mangaBriefOf('slow', 'b', '星河外篇')]);
    m.manga.sources
      ..[fast.id] = fast
      ..[slow.id] = slow;
    await _open(tester, page: const SearchPage(initialKind: MediaKind.comic));
    await tester.enterText(_field, '星河');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    fast.gate.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));
    expect(find.text('星河正篇'), findsOneWidget);
    expect(find.text('已找到 1 部漫画 · 已查 1/2 个图源'), findsOneWidget);

    await tester.tap(find.text('停止搜索'));
    await tester.pump();
    expect(find.text('停止搜索'), findsNothing);
    expect(find.text('已停止搜索 · 1 个图源尚未返回'), findsOneWidget);

    slow.gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('星河正篇'), findsOneWidget);
    expect(find.text('星河外篇'), findsNothing);
    expect(find.text('找到 1 部漫画 · 已查 1 个图源'), findsOneWidget);
    expect(find.text('已停止搜索 · 1 个图源尚未返回'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('漫画：单源在首条结果前停止，迟到的命中不能覆盖停止提示', (tester) async {
    // 单源直接等待 search，不经过聚合仓库的过期结果过滤。
    final slow = GateSource('slow', hits: [mangaBriefOf('slow', 'b', '星河外篇')]);
    m.manga.sources[slow.id] = slow;
    await _open(
      tester,
      page: SearchPage(
        initialKind: MediaKind.comic,
        initialOnlyUrl: slow.id,
        lockSingleSource: true,
      ),
    );
    expect(find.text(slow.name), findsOneWidget);
    await tester.enterText(_field, '星河');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    await tester.pump();
    await tester.tap(find.text('停止搜索'));
    await tester.pump();
    expect(find.text('已停止搜索'), findsOneWidget);

    slow.gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('星河外篇'), findsNothing);
    expect(find.text('已停止搜索'), findsOneWidget);
    expect(find.text('1 个图源尚未返回，可以重新搜索。'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final (kind, label) in const [
    (MediaKind.novel, '书源'),
    (MediaKind.comic, '图源'),
  ]) {
    testWidgets('锁定的$label失效时不显示选择器，联想和提交都不回退到全部来源', (tester) async {
      // 保留可命中的其他来源，避免仓库本身为空掩盖错误回退。
      if (kind == MediaKind.comic) {
        final other = GateSource(
          'other',
          hits: [mangaBriefOf('other', 'c', '星河番外')],
        );
        other.gate.complete();
        m.manga.sources[other.id] = other;
      }
      await _open(
        tester,
        page: SearchPage(
          initialKind: kind,
          initialOnlyUrl: 'memory://missing',
          initialSourceName: '旧源',
          lockSingleSource: true,
        ),
      );
      expect(find.text('仅搜当前$label'), findsOneWidget);
      expect(find.text('旧源不可用'), findsOneWidget);
      expect(find.byType(AndroidSourcePicker), findsNothing);
      expect(find.text('全部$label'), findsNothing);

      await tester.enterText(_field, '星河');
      await tester.pump(const Duration(milliseconds: 600));
      expect(repo.queries, isEmpty);
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(find.text('锁定的${label}当前不可用'), findsOneWidget);
      expect(find.byType(AndroidSourcePicker), findsNothing);
      expect(find.text('全部$label'), findsNothing);
      expect(find.text('星河番外'), findsNothing);
      expect(repo.queries, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('小屏：点历史词直接搜索并置顶，结果页可从历史弹层换词', (tester) async {
    await m.app.addHistory('青山');
    await m.app.addHistory('白云');
    await _open(tester);
    await tester.tap(_field);
    await tester.pumpAndSettle();
    await tester.tap(find.text('青山'));
    await tester.pumpAndSettle();
    expect(repo.queries, ['青山']);
    expect(tester.widget<TextField>(_field).controller!.text, '青山');
    expect(find.text('青山外传'), findsOneWidget);
    expect(m.app.historyOf(SearchScope.novel), ['青山', '白云']);

    await tester.tap(find.bySemanticsLabel('搜索历史'));
    await tester.pumpAndSettle();
    expect(_board, findsOneWidget);
    await tester.tap(find.text('白云'));
    await tester.pumpAndSettle();
    expect(_board, findsNothing);
    expect(repo.queries, ['青山', '白云']);
    expect(tester.widget<TextField>(_field).controller!.text, '白云');
    expect(find.text('青山外传'), findsNothing);
    expect(find.text('白云外传'), findsOneWidget);
    expect(m.app.historyOf(SearchScope.novel), ['白云', '青山']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('已提交的结果在输入法预编辑同文时不被清空，上屏后仍保留', (tester) async {
    await _open(tester);
    await tester.enterText(_field, '星河');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(repo.queries, ['星河']);
    expect(find.text('星河外传'), findsOneWidget);

    // 点回输入框，输入法把已有文字纳入预编辑区间（文字没变）。
    await tester.tap(_field);
    await tester.pump();
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '星河',
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange(start: 0, end: 2),
      ),
    );
    await tester.pump();
    expect(find.text('星河外传'), findsOneWidget, reason: '预编辑不应撤销已有结果');

    // 候选原样上屏：不应重复发起搜索，也不应退回联想页。
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '星河',
        selection: TextSelection.collapsed(offset: 2),
      ),
    );
    await tester.pumpAndSettle();
    expect(repo.queries, ['星河']);
    expect(find.text('星河外传'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('等待首个来源时，来源总数到达后等待卡文案随之切换', (tester) async {
    final pending = StreamController<SourceSearchResult>();
    repo
      ..pending = pending
      ..deferTargetCount = true;
    await _open(tester);
    await tester.enterText(_field, '星河');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    await tester.pump();
    expect(find.text('正在连接书源，找到后会立即显示在这里。'), findsOneWidget);

    repo._lastOnTargetCount?.call(3);
    await tester.pump();
    expect(find.text('结果会按书源陆续出现，先返回的先显示。'), findsOneWidget);
    expect(find.text('正在连接书源，找到后会立即显示在这里。'), findsNothing);

    unawaited(pending.close());
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('小屏：长按只删一条，清空只影响找书历史', (tester) async {
    await m.app.addHistory('青山');
    await m.app.addHistory('白云');
    await m.app.addHistory('青山', scope: SearchScope.comic);
    await _open(tester);
    await tester.tap(_field);
    await tester.pumpAndSettle();
    await tester.longPress(find.text('青山'));
    await tester.pumpAndSettle();
    expect(find.text('青山'), findsNothing);
    expect(find.text('白云'), findsOneWidget);
    expect(m.app.historyOf(SearchScope.novel), ['白云']);

    await tester.tap(find.text('清空'));
    await tester.pumpAndSettle();
    expect(_board, findsNothing);
    expect(find.text('还没有搜索记录'), findsOneWidget);
    expect(m.app.historyOf(SearchScope.novel), isEmpty);
    expect(m.app.historyOf(SearchScope.comic), ['青山']);
    expect(repo.queries, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
