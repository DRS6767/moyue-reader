/// 启动期封面预热：让书架第一屏（以及后面几屏）在「打开就有图」。
///
/// 用户报的是「书架的滑动加载书籍的图片封面就卡，先加载白封面（书名首字）
/// 再加载图片，能不能一步到位」。拆开其实是三件事：
///
/// ① **别画那个首字**：加载中只画底色，只有确认「真的没有封面」才写字
///    —— 这一条在 `Cover` 里（`_missed`），与本文件无关；
/// ② **打开应用就提前把字节备好**：进应用前几秒先把书架前若干本的封面字节
///    从磁盘 / 网络拿到 [CoverStore] 内存里，滚到那里时 `peek()` 同步命中，
///    不再「白块 → 图」；
/// ③ **实在没有封面就回源补一次**：书架里存的是很久以前抓到的地址，
///    站点换域名 / 换 CDN 之后那个地址 404，字节永远拿不到。这种书按
///    书源重新取一次详情，把新封面地址回写书架 —— 下次启动就正常了。
///
/// 三件事都只做「取字节 / 补地址」，不解码：解码宽度按格子实际像素算，
/// 只有书架自己知道（见 `shelf_page` 的 `_warmAhead`），在这里硬猜一个档位
/// 只会解出用不上的缓存条目。
library;

import 'dart:async';

import '../data/cover_store.dart';
import '../main.dart';
import 'models.dart';

class CoverWarm {
  CoverWarm._();

  static Future<void>? _task;

  /// 正在预热（设置页 / 诊断可以读）。
  static bool get running => _task != null;

  /// 本次会话已备好字节的本数。
  static int warmed = 0;

  /// 本次会话已回源补到封面的本数。
  static int repaired = 0;

  /// 起一次预热。重复调用直接返回（同一轮跑完才有下一轮）。
  ///
  /// 只在 `main` 的 `runApp` 之后调：预热会联网，不能压启动白屏。
  static void start({int limit = 60, int repairLimit = 8}) {
    if (_task != null) return;
    _task = _run(limit: limit, repairLimit: repairLimit).whenComplete(() {
      _task = null;
    });
  }

  static Future<void> _run({
    required int limit,
    required int repairLimit,
  }) async {
    // 先快照：预热过程中书架可能被同步 / 用户操作改动，逐项读会踩并发。
    final items = List<ShelfItem>.from(app.shelf);
    if (items.isEmpty) return;

    // 按顺序预热，优先把最先显示的封面送进内存。
    for (final it in items.take(limit.clamp(0, items.length))) {
      final b = it.book;
      final u = b.coverUrl.trim();
      if (u.isEmpty || u.startsWith('file://')) continue;
      if (CoverStore.instance.peek(u) != null || !app.contains(b)) continue;
      try {
        final bytes = await CoverStore.instance.load(u, referer: b.bookUrl);
        if (bytes != null) warmed++;
      } catch (_) {}
    }

    // ── ② 回源补地址：只补「地址为空或取不到字节」的那几本 ────────
    if (repairLimit <= 0) return;
    var budget = repairLimit;
    for (final it in items) {
      if (budget <= 0) break;
      if (!app.contains(it.book)) continue;
      final b = it.book;
      // 本地书（导入的 TXT / EPUB / 手工扒的书）与文献没有远端详情页可问。
      if (b.isLocal) continue;
      final u = b.coverUrl.trim();
      if (u.isNotEmpty && !u.startsWith('file://')) {
        // 内存命中 → 不用补。
        if (CoverStore.instance.peek(u) != null) continue;
        // 【关键】磁盘上已经有这张图 → 更不用补。
        //
        // 以前这里只查 `peek()`（内存）。冷启动内存必然是空的，于是每次打开
        // 应用都会给这几本**真的联网**去抓一遍书源详情 —— 用户报的「每次打开
        // 都重新取图」很大一部分就是它。查一下磁盘（本地一次 stat，几微秒），
        // 有图就彻底跳过回源。用户要求「只取一次图，一直保存在书架里」。
        if (await CoverStore.instance.hasDisk(u)) continue;
      }
      final src = sources.sourceByUrl(b.sourceUrl);
      if (src == null) continue;
      budget--;
      try {
        final info = await sources
            .loadBookInfo(b, src)
            .timeout(const Duration(seconds: 15));
        final fresh = info.coverUrl.trim();
        if (fresh.isEmpty || fresh == u) continue;
        // 回写书架：详情页同样走 `updateBookMeta`，这条路径已存在且会落盘。
        await app.updateBookMeta(
          b.copyWith(
            coverUrl: fresh,
            intro: info.intro.isNotEmpty ? info.intro : b.intro,
            author: info.author.isNotEmpty ? info.author : b.author,
          ),
        );
        await CoverStore.instance.load(fresh, referer: b.bookUrl);
        repaired++;
      } catch (_) {
        // 回源失败就维持现状：这本书继续用书名首字当封面。
      }
    }
  }
}
