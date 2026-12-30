/// 任务 03「聚合搜索体验与慢源治理」确定性实测。
///
/// 不依赖外网：所有书源由 [_GateRepo] 控制，搜索请求挂在 `Completer` 上，
/// 测试用假时钟（`tester.pump` 的推进时长）精确安排「第几毫秒回来」。
/// 每条用例把关键时序以 `[MEASURE]` 打印，并追加到
/// `../logs/measurements.csv`（相对包根目录 `app/`）。
///
/// 覆盖任务书要求的五项：
///   1. 首条可见时间 / 全部完成时间（快源先回、慢源超时收尾）；
///   2. 单源永不返回（15s 超时）时界面仍可用，停止后计数正确；
///   3. 换词 / 停止后旧轮迟到结果不串屏、不重复计数；
///   4. 取消后排队源不再派发（在途请求的底层中止边界如实记录）；
///   5. 同一本书多源重复时的卡片数与「N 源」标记；空作者边界。
/// 另含一条同步启动异常的兜底回归（修复前会永久转圈）。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/theme.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/source_repo.dart';
import 'package:moyue_reader/main.dart' as m;
import 'package:moyue_reader/ui/search_disclaimer.dart';
import 'package:moyue_reader/ui/search_page.dart';

/// 可控书源：[performSearch] 不发网络请求，而是按派发顺序挂起一个门闩。
class _GateRepo extends SourceRepo {
  _GateRepo(this._srcs);

  List<BookSource> _srcs;

  /// 每个被派发源对应的门闩；[started] 与 [gates] 同序。
  final List<Completer<List<Book>>> gates = [];
  final List<String> started = [];
  final List<String> queries = [];

  /// 非空时，[performSearch] 对该关键词同步抛错（模拟适配层启动异常）。
  String throwSyncFor = '';

  void reset(List<BookSource> next) {
    _srcs = next;
    gates.clear();
    started.clear();
    queries.clear();
    throwSyncFor = '';
  }

  @override
  List<BookSource> get enabled => _srcs;

  @override
  List<BookSource> enabledOf(MediaKind kind) => _srcs;

  @override
  Future<List<Book>> performSearch(BookSource s, String keyword) {
    if (throwSyncFor.isNotEmpty && keyword == throwSyncFor) {
      throw StateError('injected synchronous adapter failure');
    }
    queries.add(keyword);
    final c = Completer<List<Book>>();
    gates.add(c);
    started.add(s.url);
    return c.future;
  }

  /// 让第 [i] 个被派发的源返回一本指定书名 / 作者的书。
  void complete(
    int i, {
    String? title,
    String? author,
    String? sourceName,
  }) {
    final url = started[i];
    final src = _srcs.firstWhere((s) => s.url == url);
    gates[i].complete([
      Book(
        name: title ?? '书$i',
        author: author ?? '作者$i',
        bookUrl: '$url/book/$i',
        sourceUrl: url,
        sourceName: sourceName ?? src.name,
      ),
    ]);
  }

  /// 让第 [i] 个被派发的源返回空列表（成功但无结果）。
  void completeEmpty(int i) {
    gates[i].complete(<Book>[]);
  }
}

List<BookSource> _sources(int n, {String prefix = 'https://s'}) => [
  for (var i = 0; i < n; i++)
    BookSource(
      name: '测试源$i',
      url: '$prefix$i.example.com',
      type: MediaKind.novel,
      enabled: true,
      searchUrl: '$prefix$i.example.com/search?q=%s',
      ruleSearch: const {'bookList': 'ul li'},
    ),
];

Future<void> _open(WidgetTester tester, String keyword) async {
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(theme: AppTheme.build(), home: const SearchPage()),
  );
  await tester.pump();
  await tester.enterText(find.byType(TextField).first, keyword);
  // 立刻回车：不推进假时钟，450ms 联想防抖不触发（只跑正式搜索）。
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 1));
}

/// 累计我们主动推进的假时钟毫秒数（[DateTime.now] 在 fakeAsync 区内同样被冻结，
/// 用累加器最直观）。
class _Clock {
  int ms = 0;
  Future<void> pump(WidgetTester tester, Duration d) async {
    await tester.pump(d);
    ms += d.inMilliseconds;
  }

  Future<void> pumpFrames(WidgetTester tester) async {
    await tester.pump();
    await tester.pump();
  }
}

void _record(String scenario, {int? firstMs, int? totalMs, String note = ''}) {
  final row = [
    scenario,
    firstMs?.toString() ?? '',
    totalMs?.toString() ?? '',
    note.replaceAll(',', ';'),
  ].join(',');
  // ignore: avoid_print
  print('[MEASURE] $row');
  try {
    final f = File('../logs/measurements.csv');
    f.writeAsStringSync('$row\n', mode: FileMode.append);
  } catch (_) {
    // 日志落盘失败不影响测试结论（控制台仍有 [MEASURE]）。
  }
}

void main() {
  late final _GateRepo repo;

  setUpAll(() async {
    m.app = AppState();
    repo = _GateRepo(const []);
    m.sources = repo;
    await SearchDisclaimer.instance.markShown();
  });

  testWidgets('S1 快源先回：首条可见约 80ms，10 个源约 1200ms 全部完成',
      (tester) async {
    repo.reset(_sources(10));
    final clock = _Clock();
    await _open(tester, '剑来');
    expect(repo.started.length, 10, reason: '10 个源都在 12 并发内一次性派发');

    // t=80ms：第 0 个源返回。
    await clock.pump(tester, const Duration(milliseconds: 80));
    repo.complete(0, title: '剑来0');
    await clock.pumpFrames(tester);
    final firstMs = clock.ms;
    expect(find.text('剑来0'), findsOneWidget, reason: '首条结果应在首个源返回当帧上屏');
    // 进行中的计数是「正在搜索 1/10」滚动数字，结束后才出现「已查 N 个来源」。
    expect(find.text('停止搜索'), findsOneWidget);

    // t=1200ms：其余 9 个源全部返回。
    await clock.pump(tester, const Duration(milliseconds: 1120));
    for (var i = 1; i < 10; i++) {
      repo.complete(i, title: '剑来$i');
    }
    await clock.pumpFrames(tester);
    final totalMs = clock.ms;
    expect(find.text('找到 10 本书 · 已查 10 个来源'), findsOneWidget);
    _record('S1_fast_first_then_all',
        firstMs: firstMs, totalMs: totalMs, note: '10 sources, concurrency=12');

    // 统计节流计时器收尾。
    await clock.pump(tester, const Duration(seconds: 4));
  });

  testWidgets('S2 慢源拖尾：1 个快源 100ms 上屏，2 个卡死源 15s 超时计失败',
      (tester) async {
    repo.reset(_sources(3, prefix: 'https://slow'));
    final clock = _Clock();
    await _open(tester, '剑来');

    await clock.pump(tester, const Duration(milliseconds: 100));
    repo.complete(0, title: '剑来0');
    await clock.pumpFrames(tester);
    final firstMs = clock.ms;
    expect(find.text('剑来0'), findsOneWidget);

    // 另外两个源永不主动返回；推进到 15s 单源超时，失败事件落地。
    await clock.pump(tester, const Duration(milliseconds: 14900));
    await clock.pumpFrames(tester);
    final totalMs = clock.ms;

    expect(find.text('找到 1 本书 · 已查 1 个来源'), findsOneWidget);
    expect(find.textContaining('2 个来源失败'), findsOneWidget);
    expect(find.text('停止搜索'), findsNothing, reason: '整轮应在超时后自然结束');
    _record('S2_hang_timeout_tail',
        firstMs: firstMs,
        totalMs: totalMs,
        note: 'timeout=15000ms per source; 2 hang sources become failures');

    await clock.pump(tester, const Duration(seconds: 4));
  });

  testWidgets('S3 全部源都不返回：搜索中状态可用，停止后如实计入未返回',
      (tester) async {
    repo.reset(_sources(3, prefix: 'https://hang'));
    final clock = _Clock();
    await _open(tester, '剑来');

    // 2.5s 耐心提示出现，停止按钮仍可点。
    await clock.pump(tester, const Duration(milliseconds: 2600));
    expect(find.text('停止搜索'), findsOneWidget);
    expect(find.textContaining('搜索比较慢'), findsOneWidget);
    expect(find.textContaining('正在搜索'), findsWidgets);

    await tester.tap(find.text('停止搜索'));
    await clock.pumpFrames(tester);
    await clock.pump(tester, const Duration(milliseconds: 300));
    final stopMs = clock.ms;

    expect(find.text('停止搜索'), findsNothing);
    expect(find.text('搜索未完成'), findsOneWidget);
    expect(find.textContaining('3 个来源尚未返回'), findsWidgets);

    // 停止后迟到的源结果不能改变已收口的计数。
    for (var i = 0; i < 3; i++) {
      if (!repo.gates[i].isCompleted) {
        repo.complete(i, title: '迟到的书$i');
      }
    }
    await clock.pump(tester, const Duration(seconds: 1));
    expect(find.textContaining('3 个来源尚未返回'), findsWidgets);
    expect(find.textContaining('迟到的书'), findsNothing,
        reason: '停止后到达的结果不得上屏');
    _record('S3_manual_stop_all_hang',
        totalMs: stopMs, note: 'stop at ~2.9s; late results dropped');

    await clock.pump(tester, const Duration(seconds: 4));
  });

  testWidgets('S4 停止后排队源不再派发；在途请求无法底层中止（计数边界）',
      (tester) async {
    repo.reset(_sources(30, prefix: 'https://cancel'));
    final clock = _Clock();
    await _open(tester, '剑来');
    expect(repo.started.length, 12, reason: '12 并发第一波');

    for (var i = 0; i < 5; i++) {
      repo.complete(i, title: '剑来$i');
    }
    await clock.pumpFrames(tester);
    expect(repo.started.length, 17, reason: '5 个返回后补派 5 个');

    await tester.tap(find.text('停止搜索'));
    await clock.pumpFrames(tester);
    await clock.pump(tester, const Duration(milliseconds: 300));
    final dispatchedAtStop = repo.started.length;
    expect(dispatchedAtStop, 17);
    expect(find.text('找到 5 本书 · 已查 5 个来源'), findsOneWidget);
    expect(find.textContaining('25 个来源未返回'), findsOneWidget);

    // 再推进 2s：排队的 13 个源不得被派发。
    await clock.pump(tester, const Duration(seconds: 2));
    expect(repo.started.length, dispatchedAtStop);

    // 在途的 12 个源陆续结算：UI 计数与结果都不再变化（仓库级 cancelled 守卫）。
    for (var i = 5; i < dispatchedAtStop; i++) {
      if (!repo.gates[i].isCompleted) repo.complete(i, title: '迟到$i');
    }
    await clock.pump(tester, const Duration(seconds: 1));
    expect(find.text('找到 5 本书 · 已查 5 个来源'), findsOneWidget);
    expect(find.textContaining('25 个来源未返回'), findsOneWidget);
    expect(repo.started.length, dispatchedAtStop,
        reason: '取消后不再派发新请求；已发出的在途请求受 15s 超时/共享 Future 约束');
    _record('S4_cancel_dispatch_boundary',
        note: 'inFlightAtStop=12, queuedNeverDispatched=13, lateSettled=12; '
            'no HTTP abort token (bounded by 15s timeout)');

    await clock.pump(tester, const Duration(seconds: 4));
  });

  testWidgets('S5 换词后旧轮迟到结果不串入新轮，新轮正常流式上屏',
      (tester) async {
    repo.reset(_sources(6, prefix: 'https://word'));
    final clock = _Clock();
    await _open(tester, '剑来');

    repo.complete(0, title: '剑来0');
    await clock.pumpFrames(tester);
    expect(find.text('剑来0'), findsOneWidget);

    // 换词：输入新关键词并回车。旧轮取消、结果清空，新轮启动。
    await tester.enterText(find.byType(TextField).first, '斗破');
    await clock.pumpFrames(tester);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await clock.pumpFrames(tester);
    await clock.pump(tester, const Duration(milliseconds: 1));

    expect(repo.queries.where((q) => q == '斗破').length, 6,
        reason: '新关键词应重新派发 6 个源');
    final oldGates = repo.gates.length - 6;

    // 旧轮（剑来）的门闩在新轮开始后才结算：不得出现在斗破的结果里。
    for (var i = 0; i < oldGates; i++) {
      if (!repo.gates[i].isCompleted) repo.complete(i, title: '剑来$i');
    }
    await clock.pumpFrames(tester);
    expect(find.textContaining('剑来'), findsNothing,
        reason: '旧词结果被取消轮的迟到回调串入新词界面');
    expect(find.textContaining('正在搜索'), findsWidgets);

    // 新轮结果到达。
    for (var i = oldGates; i < repo.gates.length; i++) {
      repo.complete(i, title: '斗破${i - oldGates}');
    }
    await clock.pumpFrames(tester);
    expect(find.text('斗破0'), findsOneWidget);
    expect(find.text('找到 6 本书 · 已查 6 个来源'), findsOneWidget);
    _record('S5_keyword_switch_no_cross_talk',
        note: 'old run late events after keyword change dropped; new run 6/6');

    await clock.pump(tester, const Duration(seconds: 4));
  });

  testWidgets('D1 同一本书多源返回：合成一张卡并标注「8 源」',
      (tester) async {
    repo.reset(_sources(8, prefix: 'https://dedup'));
    final clock = _Clock();
    await _open(tester, '同名书');
    for (var i = 0; i < 8; i++) {
      repo.complete(i, title: '同名书', author: '同一作者', sourceName: '源$i');
    }
    await clock.pumpFrames(tester);

    // 书名在顶部搜索框（EditableText）里也存在，只统计结果网格中的卡片标题。
    final cardTitles = find.descendant(
      of: find.byType(SliverGrid),
      matching: find.text('同名书'),
    );
    expect(cardTitles, findsOneWidget, reason: '8 个源的同一本书只应是一张卡');
    expect(find.textContaining('8 源'), findsOneWidget);
    expect(find.text('找到 1 本书 · 已查 8 个来源'), findsOneWidget);
    _record('D1_cross_source_dedup', note: '8 sources same title+author -> 1 card, badge 8 源');

    await clock.pump(tester, const Duration(seconds: 4));
  });

  testWidgets('D2 边界：部分源缺作者时，同名唯一作者组并入空作者源（P3-3 修复）',
      (tester) async {
    // 3 个源给了作者，3 个源作者为空。空作者条目仅在书名下恰有一个非空
    // 作者组时并入它，因此同名同作者应合成一张「6 源」的卡，不再是两张。
    repo.reset(_sources(6, prefix: 'https://noauthor'));
    final clock = _Clock();
    await _open(tester, '同名书');
    for (var i = 0; i < 6; i++) {
      repo.complete(
        i,
        title: '同名书',
        author: i < 3 ? '同一作者' : '',
        sourceName: '源$i',
      );
    }
    await clock.pumpFrames(tester);

    final cardTitles = find.descendant(
      of: find.byType(SliverGrid),
      matching: find.text('同名书'),
    );
    expect(cardTitles, findsOneWidget,
        reason: '同名且只有一个作者组：空作者源并入，拆卡问题应消失');
    expect(find.textContaining('6 源'), findsOneWidget);
    expect(find.text('同一作者 · 6 源'), findsOneWidget,
        reason: '合并后的卡沿用非空作者，不再显示「佚名」');
    expect(find.textContaining('佚名'), findsNothing,
        reason: '没有独立空作者卡残留');
    expect(find.text('找到 1 本书 · 已查 6 个来源'), findsOneWidget);
    _record('D2_empty_author_merge',
        note: '3 named-author + 3 empty-author (same title) -> 1 card, 6 sources');

    await clock.pump(tester, const Duration(seconds: 4));
  });

  testWidgets('E1 搜索启动同步抛错：不永久转圈，给出失败反馈与重试',
      (tester) async {
    repo.reset(_sources(3, prefix: 'https://throw'));
    repo.throwSyncFor = '炸';
    final clock = _Clock();
    await _open(tester, '炸');
    await clock.pumpFrames(tester);

    // 修复前：_searching 一直为 true，界面停在「正在搜索」+ 停止按钮。
    expect(find.text('停止搜索'), findsNothing,
        reason: '启动异常应被收口，不能停留在可停止的搜索态');
    expect(find.text('搜索未完成'), findsOneWidget);
    expect(find.text('重新搜索'), findsOneWidget);
    expect(find.textContaining('搜索暂时无法启动'), findsOneWidget);
    _record('E1_sync_throw_recovery', note: 'injected performSearch throw at start');
  });
}
