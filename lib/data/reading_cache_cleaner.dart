/// 未加入书架、只在历史里读过的书：阅读结束 5 小时后清掉临时缓存。
///
/// 清理范围是正文 txt、图片章目录、漫画章节缓存和下载清单；历史记录和
/// 章节表保留，方便下次从历史按原进度续读。只在应用启动和前台定时检查，
/// 不在阅读过程中删除正在读的书。
///
/// 性能卡 B1：以前每本候选书调用一次 `clearEphemeralBookCache`，每次都把
/// 正文根 / 图片根整目录扫一遍（100 本 × 2 万条 = 200 万次访问）。现在：
///  1. 先按历史快照筛出候选书键（O(候选数)），同键多本 / 受保护书冲突跳过；
///  2. 只读清单 [AppState.planEphemeralCacheClear] 一次遍历两个根；
///  3. 真正删除前逐本重新核对最新历史时间、在架、在读、下载中、在途写入，
///     并和同书缓存写入互斥；异步等待期间条件变了就推迟到下一轮；
///  4. 只有整本全部删成功才记 `_cleanedStamp`，失败 / 推迟下次重试。
library;

import 'dart:async';

import 'package:flutter/widgets.dart';

import '../main.dart';
import 'app_history.dart';
import 'app_state.dart';
import 'models.dart';
import 'task_board.dart';

class ReadingCacheCleaner {
  ReadingCacheCleaner._();

  static const Duration retention = Duration(hours: 5);
  static const Duration interval = Duration(minutes: 5);

  static Timer? _timer;
  static bool _running = false;
  static final Map<String, int> _cleanedStamp = <String, int>{};
  static final Map<String, int> _active = <String, int>{};
  static final Map<String, Book> _activeBooks = <String, Book>{};

  /// 测试用：替换历史来源与「正在下载」判断；以及重置内部状态。
  @visibleForTesting
  static List<HistoryEntry> Function()? debugEntries;
  @visibleForTesting
  static bool Function(Book book)? debugIsDownloading;
  @visibleForTesting
  static bool get debugRunning => _running;
  @visibleForTesting
  static int cleanedStampOf(String id) => _cleanedStamp[id] ?? 0;
  @visibleForTesting
  static void resetForTest() {
    _cleanedStamp.clear();
    _active.clear();
    _activeBooks.clear();
    _running = false;
    _timer?.cancel();
    _timer = null;
  }

  /// 阅读器 / 漫画页打开时登记；正在读的书绝不能被定时任务清掉缓存。
  static void enter(Book book) {
    _active[book.id] = (_active[book.id] ?? 0) + 1;
    _activeBooks[book.id] = book;
  }

  static void leave(Book book) {
    final left = (_active[book.id] ?? 0) - 1;
    if (left <= 0) {
      _active.remove(book.id);
      _activeBooks.remove(book.id);
    } else {
      _active[book.id] = left;
    }
  }

  static bool _isActive(String bookId) => (_active[bookId] ?? 0) > 0;

  static bool _isDownloading(Book book) {
    final hook = debugIsDownloading;
    if (hook != null) return hook(book);
    final t = TaskBoard.instance.byId('download:${book.id}');
    return t != null && !t.finished;
  }

  static List<HistoryEntry> _entries() =>
      debugEntries?.call() ?? AppHistory.instance.entries;

  static void start() {
    if (_timer != null) return;
    // 退后台 / 锁屏 / 挂后台听书时必须停手：清理要遍历历史与两个缓存目录，
    // 在后台每 5 分钟扫一次盘只会抢 I/O、白耗电；回到前台后下一拍自然补上。
    _timer = Timer.periodic(interval, (_) {
      final lc = WidgetsBinding.instance.lifecycleState;
      if (lc != null && lc != AppLifecycleState.resumed) return;
      unawaited(runOnce());
    });
    unawaited(runOnce());
  }

  static Future<void> runOnce({DateTime? now, AppState? state}) async {
    if (_running) return;
    _running = true;
    final a = state ?? app;
    try {
      final cutoff = (now ?? DateTime.now())
          .subtract(retention)
          .millisecondsSinceEpoch;

      // 1) 历史快照：受保护键（在架 / 在读 / PDF）与过期候选条目。
      //    在架书和在读书记录之外也要纳入受保护键：同键另一本书即使不在
      //    历史里，也可能和候选撞键（哈希冲突），归属不确定就不能删。
      final protectedKeys = <String>{
        for (final it in a.shelf) a.bookKeyOf(it.book),
        for (final b in _activeBooks.values) a.bookKeyOf(b),
      };
      final candidates = <HistoryEntry>[];
      for (final entry in _entries()) {
        final book = entry.book;
        if (book == null) continue;
        final key = a.bookKeyOf(book);
        if (a.contains(book)) {
          // 后来主动加入书架了：取消清理标记，以后移出书架仍会重新清理。
          _cleanedStamp.remove(entry.id);
          protectedKeys.add(key);
          continue;
        }
        if (_isActive(book.id) || entry.kind == HistoryKind.pdf) {
          protectedKeys.add(key);
          continue;
        }
        if (entry.updatedAt <= 0 || entry.updatedAt >= cutoff) continue;
        if (_cleanedStamp[entry.id] == entry.updatedAt) continue;
        candidates.add(entry);
      }
      if (candidates.isEmpty) return;

      // 2) 按书键归组。同键出现不同 book.id（哈希撞键）、或与受保护书同键：
      //    归属不确定，整键跳过。
      final byKey = <String, List<HistoryEntry>>{};
      for (final e in candidates) {
        final key = a.bookKeyOf(e.book!);
        (byKey[key] ??= <HistoryEntry>[]).add(e);
      }
      final work = <String, List<HistoryEntry>>{};
      byKey.forEach((key, list) {
        if (protectedKeys.contains(key)) return;
        final ids = <String>{for (final e in list) e.book!.id};
        if (ids.length != 1) return;
        work[key] = list;
      });
      if (work.isEmpty) return;

      // 3) 一次遍历拿到只读清单（候选为空时上面已 return，0 次枚举）。
      final plan = await a.planEphemeralCacheClear(work.keys.toSet());
      if (plan.isEmpty) return;

      // 4) 真删前复核用：这本书在所有历史里的最新时间。
      int latestAt(String bookId) {
        var t = 0;
        for (final e in _entries()) {
          if (e.book?.id == bookId &&
              e.kind != HistoryKind.pdf &&
              e.updatedAt > t) {
            t = e.updatedAt;
          }
        }
        return t;
      }

      final bookIdOf = <String, String>{
        for (final e in work.entries) e.key: e.value.first.book!.id,
      };
      final snapLatest = <String, int>{
        for (final e in bookIdOf.entries) e.key: latestAt(e.value),
      };

      bool canProceed(String key) {
        final list = work[key];
        if (list == null) return false;
        final book = list.first.book!;
        if (a.contains(book)) return false;
        if (_isActive(book.id)) return false;
        if (_isDownloading(book)) return false;
        if (a.isCacheWritingFor(key)) return false;
        // 最新历史时间变了（重新打开 / 听书 / 新进度）或已经不再过期 → 不删。
        final latest = latestAt(book.id);
        if (latest != snapLatest[key] || latest >= cutoff) return false;
        // 历史条目被删掉 / 时间被改写也不授权。
        final live = _entries();
        for (final e in list) {
          if (!live.any((x) => x.id == e.id && x.updatedAt == e.updatedAt)) {
            return false;
          }
        }
        return true;
      }

      // 5) 执行删除：每本书逐项复核、与写入互斥、失败不记戳。
      final report = await a.executeEphemeralCacheClear(
        plan,
        work.keys.toSet(),
        canProceed: canProceed,
        isBusy: (key) {
          final id = bookIdOf[key];
          if (id == null) return true;
          for (final e in work[key]!) {
            if (_isDownloading(e.book!)) return true;
          }
          return false;
        },
      );

      for (final key in report.clearedKeys) {
        for (final e in work[key]!) {
          _cleanedStamp[e.id] = e.updatedAt;
        }
      }
      for (final key in report.failedKeys) {
        // 部分删除失败：不记戳，下一轮继续把剩下的删完。
        for (final e in work[key]!) {
          _cleanedStamp.remove(e.id);
        }
      }
      // deferredKeys：条件变化 / 在途写入 / 下载中，不记戳，下一轮再评估。
    } catch (_) {
      // 目录遍历失败等：本轮放弃，不动任何「已清理」标记，下一轮重试。
    } finally {
      _running = false;
    }
  }
}