/// 目录搜索轮次协调器（性能卡 D1）的单测。
///
/// 钉住两条规矩：
///  1. 输入变化 / 清空时旧轮立刻作废，不等防抖定时器到点；
///  2. 可信正文集合透传给下层；提供者出错时回退成 null（逐章探测）。
///
/// 定时器用假实现手动放行，搜索 Future 用 Completer 卡住，
/// 不用真等 120 / 350 ms。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/book_search.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/toc_search_coordinator.dart';

class _FakeTimer implements Timer {
  _FakeTimer(this.callback);
  final void Function() callback;
  bool _cancelled = false;
  bool _fired = false;

  @override
  bool get isActive => !_cancelled && !_fired;
  @override
  int get tick => 0;

  @override
  void cancel() => _cancelled = true;

  void fire() {
    if (!_cancelled && !_fired) {
      _fired = true;
      callback();
    }
  }
}

ShelfItem _book() => ShelfItem(
  book: const Book(
    name: '测试书',
    bookUrl: 'local://t',
    sourceUrl: 'local',
    sourceName: '本地',
  ),
  chapters: const [
    Chapter(name: '第一章', url: 'u0'),
    Chapter(name: '第二章', url: 'u1'),
    Chapter(name: '第三章', url: 'u2'),
  ],
);

BookSearchResult _result(String tag) => BookSearchResult(
  hits: const [],
  scanned: 1,
  cached: 1,
  total: 3,
  truncated: false,
  candidates: const {0},
);

class _Harness {
  _Harness({this.scopeProvider});

  final TocBodyScopeProvider? scopeProvider;
  final List<String> queries = <String>[];
  final List<TocSearchRequest> requests = <TocSearchRequest>[];
  final List<Completer<BookSearchResult>> completers =
      <Completer<BookSearchResult>>[];
  final List<int> rebuilds = <int>[];
  _FakeTimer? timer;

  late final TocSearchCoordinator coordinator;

  void setUp() {
    coordinator = TocSearchCoordinator(
      item: _book(),
      onChange: () => rebuilds.add(coordinator.running ? 1 : 0),
      bodyScopeProvider: scopeProvider,
      timerFactory: (delay, cb) => timer = _FakeTimer(cb),
      searcher: (req) {
        queries.add(req.query);
        requests.add(req);
        final c = Completer<BookSearchResult>();
        completers.add(c);
        return c.future;
      },
    );
  }

  /// 放行当前挂起的防抖定时器，并排空微任务让这一轮真正进到下层。
  Future<void> fireTimer() async {
    timer?.fire();
    await Future<void>.delayed(Duration.zero);
  }

  /// 让第 [index] 轮卡住的搜索结束并排空微任务。
  Future<void> complete(int index, BookSearchResult r) async {
    completers[index].complete(r);
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  group('输入变化 / 清空：旧轮立即作废', () {
    test('换词后旧轮结果不回写，也不等防抖就失效', () async {
      final h = _Harness()..setUp();

      h.coordinator.kick('李');
      await h.fireTimer();
      expect(h.queries, ['李']);

      // 旧轮还卡在 Future 上，用户紧接着改成「李七」。
      h.coordinator.kick('李七');
      expect(h.coordinator.result, isNull, reason: '旧结果立刻清掉，不留旧轮内容');
      expect(h.coordinator.running, isTrue);

      // 放行旧轮：它的结果必须被丢弃，不能盖掉新轮。
      await h.complete(0, _result('old'));
      expect(h.coordinator.result, isNull);
      expect(h.queries, ['李'], reason: '新轮的防抖还没到点，下层不该被再叫一次');

      // 新轮防抖到点 → 只跑新问句。
      await h.fireTimer();
      expect(h.queries, ['李', '李七']);
      await h.complete(1, _result('new'));
      expect(h.coordinator.result, isNotNull);
      expect(h.queries.last, '李七');
    });

    test('清空问句：旧结果清掉，收窄基线一并重置', () async {
      final h = _Harness()..setUp();

      h.coordinator.kick('雨');
      await h.fireTimer();
      await h.complete(0, _result('first'));
      expect(h.coordinator.result, isNotNull);
      expect(h.coordinator.hasBaseline, isTrue);

      h.coordinator.kick('   ');
      expect(h.coordinator.result, isNull);
      expect(h.coordinator.running, isFalse);
      expect(h.coordinator.hasBaseline, isFalse,
          reason: '清空后下一轮不能沿用上一轮收窄集');
    });

    test('销毁后在途搜索结束，结果不再回写', () async {
      final h = _Harness()..setUp();

      h.coordinator.kick('雨');
      await h.fireTimer();
      h.coordinator.dispose();
      await h.complete(0, _result('late'));
      expect(h.coordinator.result, isNull);
    });

    test('防抖未到点就换词：旧定时器取消，只排新定时器', () async {
      final h = _Harness()..setUp();
      h.coordinator.kick('雨');
      final firstTimer = h.timer;
      h.coordinator.kick('雨七');
      expect(firstTimer?.isActive, isFalse, reason: '旧防抖定时器被取消');
      await h.fireTimer();
      expect(h.queries, ['雨七']);
    });
  });

  group('可信正文集合透传', () {
    test('提供者返回集合：原样透传给下层收窄正文', () async {
      final h = _Harness(scopeProvider: (_) async => {1, 2})..setUp();
      h.coordinator.kick('雨');
      await h.fireTimer();
      await h.complete(0, _result('r'));

      expect(h.requests.single.cachedBodyIndexes, {1, 2});
      expect(h.requests.single.onlyChapters, isNull);
    });

    test('提供者抛错：集合不可靠，回退成 null 逐章探测', () async {
      final h = _Harness(
        scopeProvider: (_) => throw StateError('目录枚举失败'),
      )..setUp();
      h.coordinator.kick('雨');
      await h.fireTimer();
      await h.complete(0, _result('r'));

      expect(h.requests.single.cachedBodyIndexes, isNull);
    });

    test('没有提供者：不预设正文集合', () async {
      final h = _Harness()..setUp();
      h.coordinator.kick('雨');
      await h.fireTimer();
      await h.complete(0, _result('r'));

      expect(h.requests.single.cachedBodyIndexes, isNull);
    });
  });

  group('页面接线（读源码）', () {
    late String pane;

    setUp(() {
      pane = File('lib/ui/toc_search_pane.dart').readAsStringSync();
    });

    test('面板把协调器接上，正文集合来自真实文件核验而非下载清单', () {
      expect(pane, contains('TocSearchCoordinator('));
      expect(pane, contains('app.cachedIndexSet(item)'));
      expect(pane, isNot(contains('downloadedIndexSet')));
      expect(pane, isNot(contains('downloadedOfKey')));
    });

    test('换词 / 清空都走协调器的 kick，销毁释放协调器', () {
      expect(pane, contains('_c.kick(widget.query)'));
      expect(pane, contains('_c.dispose()'));
    });
  });
}
