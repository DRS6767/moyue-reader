/// 书架更新检查：进应用后跑一次，看看每本书有没有新章。
///
/// 为什么不放进 `AppState`：这里要用 `sources` 联网、要控并发、要吞掉所有
/// 单本失败，和「存盘 / 读盘」是两件事。放独立文件也方便以后加手动刷新。
library;

import '../data/models.dart';
import '../main.dart';

/// 同一本书两次检查之间至少隔这么久。
///
/// 用户一天开关十几次应用时，不该每次都把二十几本书全打一遍网络；
/// 20 分钟以内的重复启动直接跳过，超过就重新看一遍。
const Duration kShelfCheckGap = Duration(minutes: 20);

class ShelfSync {
  ShelfSync._();

  static bool _running = false;

  /// 正在检查的标记，页面要显示「检查中」时可以读。
  static bool get running => _running;

  /// 跑一次全量检查，返回「发现新章」的本数。
  ///
  /// [force] 给平板上那个「检查更新」按钮用：手动点的就别管 20 分钟节流。
  ///
  /// 失败静默：没网、书源被删、站点改版都不该在启动阶段弹错，
  /// 顶多是这次没查到，下次进应用再来。
  static Future<int> runOnce({int concurrency = 3, bool force = false}) async {
    if (_running) return 0;
    _running = true;
    var freshCount = 0;
    try {
      final now = DateTime.now().millisecondsSinceEpoch;
      final targets = <ShelfItem>[
        for (final it in app.shelf)
          if (!it.book.isLocal &&
              (force ||
                  it.checkedAt == 0 ||
                  now - it.checkedAt >= kShelfCheckGap.inMilliseconds))
            it,
      ];
      if (targets.isEmpty) return 0;

      var next = 0;
      Future<void> worker() async {
        while (next < targets.length) {
          final item = targets[next++];
          if (await _checkOne(item)) freshCount++;
        }
      }

      final n = concurrency < 1 ? 1 : concurrency;
      await Future.wait<void>([
        for (var i = 0; i < n && i < targets.length; i++) worker(),
      ]);
      // applyShelfCheck / markShelfChecked 走的是静默落盘（见 AppState 注释：
      // 逐本 notify 会把书架重建二三十遍）。整轮检查在这里一次性收尾通知。
      app.flushShelfCheckNotices();
    } finally {
      _running = false;
    }
    return freshCount;
  }

  static Future<bool> _checkOne(ShelfItem item) async {
    final BookSource? src = sources.sourceByUrl(item.book.sourceUrl);
    if (src == null) {
      await app.markShelfChecked(item.book);
      return false;
    }
    try {
      final info = await sources
          .loadBookInfo(item.book, src)
          .timeout(const Duration(seconds: 20));
      var toc = <Chapter>[];
      // 详情页的最后章节名变了，或者本地压根没目录，才值得再拉一次目录。
      final lastChanged =
          info.lastChapter.isNotEmpty &&
          info.lastChapter != item.book.lastChapter;
      if (lastChanged || item.totalChapters == 0) {
        try {
          toc = await sources
              .loadToc(info, src)
              .timeout(const Duration(seconds: 30));
        } catch (_) {
          toc = const [];
        }
      }
      final grew = toc.length > item.totalChapters && item.totalChapters > 0;
      await app.applyShelfCheck(
        info,
        chapters: toc.isEmpty ? null : toc,
        fresh: grew,
      );
      return grew;
    } catch (_) {
      await app.markShelfChecked(item.book);
      return false;
    }
  }
}
