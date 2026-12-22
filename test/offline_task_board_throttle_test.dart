/// A4：任务看板与下载进度共用同一次限频判断。
///
/// 以前 `_emit` 已经按 100ms 合并进度通知，但每次 `emit` 仍然无条件调
/// `TaskBoard.begin`（内部 `notifyListeners`），还会把失败集合复制排序一遍。
/// 「一万章已缓存」的同步循环里，进度只推了两次，任务看板却被推了一万次。
///
/// 这里用真实的 `OfflineCenter.downloadChapters` 加可控时钟数次数。
/// 全部是普通 `test()`（真实微任务）：重试间隔通过注入的 `sleep` 立即返回。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/export_format.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/offline.dart';
import 'package:moyue_reader/data/source_repo.dart';
import 'package:moyue_reader/data/task_board.dart';
import 'package:moyue_reader/main.dart' as m;

class _Clock {
  DateTime now = DateTime(2026, 12, 20, 12);
  DateTime call() => now;
}

class _FakeApp extends AppState {
  final Set<int> cached = <int>{};
  Object? exportError;

  @override
  Future<ShelfItem> ensureToc(ShelfItem item) async => item;

  @override
  Future<Set<int>> cachedIndexSet(ShelfItem item, {List<int>? only}) async {
    if (only == null) return <int>{...cached};
    return {for (final i in only) if (cached.contains(i)) i};
  }

  @override
  Future<bool> hasCached(ShelfItem item, int index) async =>
      cached.contains(index);

  @override
  Future<bool> writeCached(
    ShelfItem item,
    int index,
    List<String> lines,
  ) async {
    cached.add(index);
    return true;
  }

  @override
  Future<List<String>?> readCached(ShelfItem item, int index) async => null;

  @override
  Future<void> markDownloaded(ShelfItem item, Iterable<int> indexes) async {}

  @override
  Future<File> exportChapters(
    ShelfItem item,
    List<int> indexes, {
    ExportFormat format = ExportFormat.txt,
  }) async {
    if (exportError != null) throw exportError!;
    return File('export-test.txt');
  }
}

class _FakeSources extends SourceRepo {
  final BookSource src = BookSource(
    name: '测试源',
    url: 'https://example.com',
  );
  int loads = 0;
  bool failAll = false;

  /// 到第 [blockAt] 次请求时停住，等 [gate] 放行。
  int blockAt = 0;
  final gate = Completer<void>();
  Completer<void> reached = Completer<void>();

  @override
  BookSource? sourceByUrl(String? url) => src;

  @override
  Future<List<String>> loadContent(Chapter ch, BookSource src) async {
    loads++;
    if (blockAt > 0 && loads >= blockAt) {
      if (!reached.isCompleted) reached.complete();
      await gate.future;
    }
    if (failAll) throw StateError('网络断了');
    return ['第一段。', '第二段。', '第三段。'];
  }
}

ShelfItem _item(int chapters) => ShelfItem(
  book: const Book(
    name: '限频测试',
    author: '测试作者',
    bookUrl: 'https://example.com/book/1',
    sourceUrl: 'https://example.com',
    sourceName: '测试源',
  ),
  chapters: [
    for (var i = 0; i < chapters; i++) Chapter(name: '第 $i 章', url: 'u$i'),
  ],
  chapterCount: chapters,
  chapterIndex: 0,
);

/// 一次假合成：回调 [times] 次，每次让时钟走 [stepMs]。
WarmChapterAudio _warm(_Clock clock, int times, {int stepMs = 0}) =>
    (segments, {onProgress, cancelled}) async {
      for (var i = 1; i <= times; i++) {
        clock.now = clock.now.add(Duration(milliseconds: stepMs));
        onProgress?.call(i, times);
      }
    };

void main() {
  final clock = _Clock();
  final app = _FakeApp();
  final sources = _FakeSources();
  late OfflineCenter offline;
  var notes = 0;
  late final void Function() listener;

  setUpAll(() {
    m.app = app;
    m.sources = sources;
    listener = () => notes++;
    TaskBoard.instance.addListener(listener);
  });

  tearDownAll(() => TaskBoard.instance.removeListener(listener));

  setUp(() {
    TaskBoard.instance.reset();
    notes = 0;
    clock.now = DateTime(2026, 12, 20, 12);
    app
      ..cached.clear()
      ..exportError = null;
    sources
      ..loads = 0
      ..failAll = false
      ..blockAt = 0;
    offline = OfflineCenter(
      now: clock.call,
      warmAudio: _warm(clock, 0),
      sleep: (_) async {},
    );
  });

  String tid(ShelfItem item) => 'download:${item.book.id}';

  test('一万章全部已缓存、不导出：任务看板只被推 3 次', () async {
    const n = 10000;
    final item = _item(n);
    app.cached.addAll(List<int>.generate(n, (i) => i));
    final file = await offline.downloadChapters(
      item,
      indexes: List<int>.generate(n, (i) => i),
    );
    expect(file, isNull);

    final board = TaskBoard.instance;
    expect(notes, 4, reason: '登记 1 次 + 进入「已下载，跳过」阶段 1 次 + 收尾 2 次');
    expect(board.debugBegins, 1, reason: '每个任务只登记一次');
    expect(board.debugUpdates, 2, reason: '阶段切换一次，收尾一次');
    expect(board.debugFinishes, 1);
    expect(board.debugSweeps, 1);
    expect(sources.loads, 0, reason: '已缓存的章不发请求');

    // 终态逐字段核对
    final t = board.byId(tid(item))!;
    expect(t.title, '限频测试');
    expect(t.kind, '下载');
    expect(t.finished, isTrue);
    expect(t.cancelled, isFalse);
    expect(t.error, isNull);
    expect(t.done, n);
    expect(t.total, n);
    expect(t.detail, '完成');
    final p = offline.progress!;
    expect(p.phase, '完成');
    expect(p.chapter, n);
    expect(p.chapters, n);
    expect(p.finished, isTrue);
    expect(p.error, isNull);
    expect(p.failedIndexes, isEmpty);
  });

  test('同一章 1000 个音频回调、时钟不动：看板只在阶段变化与结束时更新', () async {
    final item = _item(1);
    List<int>? seen;
    offline = OfflineCenter(
      now: clock.call,
      sleep: (_) async {},
      warmAudio: (segments, {onProgress, cancelled}) async {
        for (var i = 1; i <= 1000; i++) {
          onProgress?.call(i, 1000);
          if (i == 500) seen = [offline.progress!.doneInChapter, notes];
        }
      },
    );
    await offline.downloadChapters(item, indexes: const [0], audio: true);

    // 每个回调仍然更新内部最新进度；看板没有被逐段推送
    // （到这里只推过 2 次：登记一次 + 进入「缓存音频」阶段一次）
    expect(seen, [500, 2]);
    final board = TaskBoard.instance;
    expect(board.debugBegins, 1);
    expect(board.debugUpdates, 2, reason: '阶段变化一次，收尾一次');
    expect(board.debugFinishes, 1);
    expect(notes, 4);
    expect(board.byId(tid(item))!.kind, '合成音频');
  });

  test('音频回调每 50ms 一次：进度照常每 100ms 发布，看板字段没变就不推', () async {
    final item = _item(1);
    var progressNotes = 0;
    offline = OfflineCenter(
      now: clock.call,
      warmAudio: _warm(clock, 1000, stepMs: 50),
      sleep: (_) async {},
    );
    offline.addListener(() => progressNotes++);
    await offline.downloadChapters(item, indexes: const [0], audio: true);
    // 进度本身没有被放慢：每两段发一次（500），加上准备中、阶段切换与完成
    expect(progressNotes, 503);
    expect(TaskBoard.instance.debugUpdates, 2, reason: '看板只显示第几章和阶段');
    expect(TaskBoard.instance.debugBegins, 1);
    expect(notes, 4);
  });

  test('连续失败：终态保留完整失败清单，不被限频吞掉', () async {
    final item = _item(3);
    sources.failAll = true;
    await offline.downloadChapters(item, indexes: const [0, 1, 2]);

    final p = offline.progress!;
    expect(p.finished, isTrue);
    expect(p.phase, '完成');
    expect(p.failedIndexes, [0, 1, 2]);
    expect(p.skipped, 3);
    expect(sources.loads, 9);
    final t = TaskBoard.instance.byId(tid(item))!;
    expect(t.finished, isTrue);
    expect(t.done, 3);
    expect(t.detail, '完成');
    expect(t.error, isNull);
    expect(notes, lessThan(30));
  });

  test('用户取消：立刻以「已取消」收尾，看板记为主动停止', () async {
    final item = _item(50);
    sources.blockAt = 2;
    final run = offline.downloadChapters(
      item,
      indexes: List<int>.generate(50, (i) => i),
    );
    await sources.reached.future;
    expect(sources.loads, 2, reason: '第 2 次请求停住');

    offline.cancel();
    sources.gate.complete();
    expect(await run, isNull);
    expect(offline.running, isFalse);

    final p = offline.progress!;
    expect(p.phase, '已取消');
    expect(p.finished, isTrue);
    final t = TaskBoard.instance.byId(tid(item))!;
    expect(t.cancelled, isTrue);
    expect(t.finished, isTrue);
    expect(t.error, isNull);
    expect(t.detail, '已取消');
    expect(TaskBoard.instance.debugFinishes, 1);
  });

  test('导出抛错记为失败；同一本书重试时清掉旧错误与结束态', () async {
    final item = _item(2);
    app.exportError = StateError('磁盘已满');
    await offline.downloadChapters(
      item,
      indexes: const [0, 1],
      exportFormat: ExportFormat.txt,
    );
    final board = TaskBoard.instance;
    var t = board.byId(tid(item))!;
    expect(t.finished, isTrue);
    expect(t.error, contains('磁盘已满'));
    expect(notes, lessThanOrEqualTo(14));
    expect(offline.progress!.phase, '失败');

    app.exportError = null;
    await offline.downloadChapters(
      item,
      indexes: const [0, 1],
      exportFormat: ExportFormat.txt,
    );
    t = board.byId(tid(item))!;
    expect(t.error, isNull, reason: '重新开始同一个任务要清掉上一次的错误');
    expect(t.finished, isTrue);
    expect(t.cancelled, isFalse);
    expect(t.detail, '完成');
    expect(board.debugBegins, 2, reason: '两次任务各登记一次');
    expect(offline.progress!.phase, '完成');
    expect(offline.progress!.chapter, 2);
  });
}
