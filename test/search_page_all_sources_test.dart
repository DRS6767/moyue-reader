/// 聚合搜索「全源」回归测试。
///
/// 旧版把 18s 当硬预算：到点直接取消整轮流，排队中的源再也不会被派发，
/// 默认启用 280+ 个小说源时用户只能搜到几十个。这里锁定三件事：
///   1. 过了 18s 整轮继续跑，分批回来的源能把 40 个源全部搜完；
///   2. 18s 后提示语换成「仍在继续搜索剩余来源」，且搜索中始终有「停止搜索」；
///   3. 手动停止后：保留已有结果、未返回的源计入「未返回」、不再派发也不
///      接收迟到结果。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/theme.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/source_repo.dart';
import 'package:moyue_reader/main.dart' as m;
import 'package:moyue_reader/ui/search_disclaimer.dart';
import 'package:moyue_reader/ui/search_page.dart';

/// 可控书源仓库：每个源的搜索都挂起，测试按派发顺序逐个结算。
class _GateRepo extends SourceRepo {
  _GateRepo(this._srcs);

  List<BookSource> _srcs;

  /// 换一批书源并清空上一测试的派发记录。
  ///
  /// `m.sources` 是顶层 late final，整个测试文件只能赋一次值；所以仓库只建
  /// 一个实例，各测试开跑前用这里重置。
  void reset(List<BookSource> next) {
    _srcs = next;
    gates.clear();
    started.clear();
  }

  /// 按派发顺序记录的门闩；`started[i]` 与 `gates[i]` 同序号。
  final List<Completer<List<Book>>> gates = [];
  final List<String> started = [];

  @override
  List<BookSource> get enabled => _srcs;

  @override
  List<BookSource> enabledOf(MediaKind kind) => _srcs;

  @override
  Future<List<Book>> performSearch(BookSource s, String keyword) {
    final c = Completer<List<Book>>();
    gates.add(c);
    started.add(s.url);
    return c.future;
  }

  /// 让第 [i] 个被派发的源返回一本含关键词「剑来」的书。
  void reply(int i) {
    final url = started[i];
    final src = _srcs.firstWhere((s) => s.url == url);
    gates[i].complete([
      Book(
        name: '剑来$i',
        author: '作者$i',
        bookUrl: '$url/book/$i',
        sourceUrl: url,
        sourceName: src.name,
      ),
    ]);
  }
}

List<BookSource> _sources(int n) => [
  for (var i = 0; i < n; i++)
    BookSource(
      name: '测试源$i',
      url: 'https://s$i.example.com',
      type: MediaKind.novel,
      enabled: true,
      searchUrl: 'https://s$i.example.com/search?q=%s',
      ruleSearch: const {'bookList': 'ul li'},
    ),
];

Future<void> _open(WidgetTester tester) async {
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(theme: AppTheme.build(), home: const SearchPage()),
  );
  await tester.pump();
  await tester.enterText(find.byType(TextField).first, '剑来');
  // 立刻回车：不推进假时钟，450ms 的联想防抖计时器不会触发（只跑正式搜索）。
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 1));
}

void main() {
  late final _GateRepo _repo;

  setUpAll(() async {
    m.app = AppState();
    _repo = _GateRepo(const []);
    m.sources = _repo;
    await SearchDisclaimer.instance.markShown();
  });

  testWidgets('超过 18 秒不截断：40 个源分 4 波全部搜完', (tester) async {
    _repo.reset(_sources(40));
    await _open(tester);
    final repo = _repo;
    expect(repo.started.length, 12, reason: '并发 12：第一波派发 12 个源');
    expect(find.text('停止搜索'), findsOneWidget);

    // 第 1 波：t=0 派发，t=14s 回来（< 15s 单源超时）→ 立刻补派 12 个。
    await tester.pump(const Duration(seconds: 14));
    for (var i = 0; i < 12; i++) {
      repo.reply(i);
    }
    await tester.pump();
    await tester.pump();
    expect(repo.started.length, 24);
    expect(find.text('停止搜索'), findsOneWidget);
    expect(find.text('找到 12 本书 · 已查 12 个来源'), findsNothing);

    // 第 2 波：t=14 派发，t=19s 回来 —— 已过旧版的 18s 截断点。
    await tester.pump(const Duration(seconds: 5));
    for (var i = 12; i < 24; i++) {
      repo.reply(i);
    }
    await tester.pump();
    await tester.pump();
    expect(repo.started.length, 36);
    expect(find.text('仍在继续搜索剩余来源，结果会陆续出现'), findsOneWidget);
    expect(find.text('停止搜索'), findsOneWidget);
    expect(find.textContaining('个来源未返回'), findsNothing);
    expect(find.text('找到 12 本书 · 已查 12 个来源'), findsNothing);

    // 第 3 波：t=19 派发，t=22s 回来 → 补派最后 4 个。
    await tester.pump(const Duration(seconds: 3));
    for (var i = 24; i < 36; i++) {
      repo.reply(i);
    }
    await tester.pump();
    await tester.pump();
    expect(repo.started.length, 40);

    // 第 4 波：t=22 派发，t=24s 回来 → 流关闭，整轮正常结束。
    await tester.pump(const Duration(seconds: 2));
    for (var i = 36; i < 40; i++) {
      repo.reply(i);
    }
    await tester.pump();
    await tester.pump();
    expect(find.text('找到 40 本书 · 已查 40 个来源'), findsOneWidget);
    expect(find.text('停止搜索'), findsNothing);
    expect(find.textContaining('未返回'), findsNothing);
    expect(tester.takeException(), isNull);

    // 让 SourceRepo 的成功统计节流计时器（3s）落地，避免测试结束仍挂起定时器。
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('点「停止搜索」：保留已有结果，未返回的源如实计数，迟到结果不上屏', (tester) async {
    _repo.reset(_sources(30));
    await _open(tester);
    final repo = _repo;
    expect(repo.started.length, 12);

    // 先回来 5 个源：每回来一个就补派下一个（派发数 12 → 17）。
    for (var i = 0; i < 5; i++) {
      repo.reply(i);
    }
    await tester.pump();
    await tester.pump();
    expect(repo.started.length, 17);

    await tester.tap(find.text('停止搜索'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('停止搜索'), findsNothing);
    expect(find.text('找到 5 本书 · 已查 5 个来源'), findsOneWidget);
    expect(find.text('25 个来源未返回'), findsOneWidget);
    expect(repo.started.length, 17, reason: '停止后不再派发新源');

    // 还在挂起的请求后来全部返回：结果 / 计数 / 派发数都不能再变。
    final before = repo.started.length;
    for (var i = 0; i < before; i++) {
      if (!repo.gates[i].isCompleted) repo.reply(i);
    }
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('找到 5 本书 · 已查 5 个来源'), findsOneWidget);
    expect(find.text('25 个来源未返回'), findsOneWidget);
    expect(repo.started.length, before);
    expect(tester.takeException(), isNull);

    // 让此前成功结果的统计节流计时器（3s）落地，避免测试结束仍挂起定时器。
    await tester.pump(const Duration(seconds: 4));
  });
}
