/// AI 助手 · 阅读器适配实现（宿主侧唯一的新增业务代码）
///
/// ## 为什么单独一个文件
///
/// `_ReaderPageState` 的当前章 / 页码 / 分页结果 / 滚动偏移全是私有字段，
/// 任何跨进程方案都拿不到。所以阅读页必须**自己**实现 [ReaderOps]，
/// 但实现体塞进 reader_page.dart 会让那个 3000 行的文件再长 200 行。
///
/// 这里拆成两个部分：
///  1. 本文件 = 命令 → 语义的映射逻辑（纯 Dart，不依赖 UI，可单测）；
///  2. reader_page.dart 里只加一个 `_HostOps extends ReaderHostOps`，
///     把 10 个「原语」定向到已有的 `_go` / `_turn` / `_load` / `_gotoPage` /
///     `_openToc` / `_persistNow` / `_addBookmark` 上，**一行已有方法体都不改**。
///
/// 这样职责清楚：本文件负责「AI 说的跳第 3 章是什么意思」，宿主只负责
/// 「按我的私有状态真的跳过去」。
library;

import '../bridge/reader_bridge.dart';
import '../tools/tool.dart';

/// 宿主（阅读页）只需实现这 10 个原语，命令语义全部在本文件里。
abstract class ReaderHostOps implements ReaderOps {
  // ---- 宿主必须提供 ----

  /// 当前实时状态快照（由阅读页从私有字段拼出来）
  ReaderState? get snapshot;

  /// 是否已加载完目录（没目录时跳章一律失败）
  bool get hasChapters;

  /// 章节总数
  int get chapterCount;

  /// 当前章序号（0 基）
  int get currentChapter;

  /// 当前页序号（0 基，滚动模式下为 0）
  int get currentPage;

  /// 当前章总页数（滚动模式下为 1）
  int get currentPageCount;

  /// 章节名（0 基）
  String chapterNameAt(int index);

  /// 在目录里按关键词找章（返回 0 基序号，找不到 null）
  int? findChapterByName(String keyword);

  /// 跳章：index 0 基；toLast 表示跳到该章最后一页
  Future<void> jumpToChapter(int index, {bool toLast = false});

  /// 章内跳页：page 0 基
  Future<void> jumpToPage(int page);

  /// 前进/后退一页（跨章由宿主处理，语义同点击翻页区）
  Future<void> turnPage(int dir);

  /// 打开目录面板
  Future<void> openTocPanel();

  /// 在当前阅读位置加书签（复用阅读页自己的 toast 与去重逻辑）
  Future<OpResult> bookmarkHere();

  /// 在当前阅读位置写批注
  Future<OpResult> noteHere(String text);

  /// 立即把当前进度落盘
  Future<void> persistNow();

  // ---- 通用实现（阅读页不用重复写） ----

  @override
  ReaderState? get state => snapshot;

  @override
  Future<OpResult> handle(ReaderCommand c) async {
    if (_busy) return OpResult.fail('上一个操作还在执行，请稍等。');
    _busy = true;
    try {
      return await _dispatch(c);
    } finally {
      _busy = false;
    }
  }

  bool _busy = false;

  Future<OpResult> _dispatch(ReaderCommand c) async {
    switch (c.method) {
      // ---------------- 导航 ----------------
      case 'nextPage':
        await turnPage(1);
        await persistNow();
        return OpResult.ok(_where());

      case 'prevPage':
        await turnPage(-1);
        await persistNow();
        return OpResult.ok(_where());

      case 'nextChapter':
        return _gotoChapter(currentChapter + 1);

      case 'prevChapter':
        return _gotoChapter(currentChapter - 1);

      case 'gotoChapter':
        final n = c.integer('chapter');
        final name = c.str('name');
        if (n == null && name == null) {
          return OpResult.fail('要跳到第几章，或给我一个章节名。');
        }
        var target = n == null ? null : n - 1;
        if (target == null && name != null) {
          target = findChapterByName(name);
          if (target == null) {
            return OpResult.fail('目录里没有名字包含「$name」的章节。');
          }
        }
        return _gotoChapter(target!);

      case 'gotoPage':
        final p = c.integer('page');
        if (p == null) return OpResult.fail('要跳到第几页？');
        if (p < 1 || p > currentPageCount) {
          return OpResult.fail('本章只有 $currentPageCount 页，第 $p 页不存在。');
        }
        await jumpToPage(p - 1);
        await persistNow();
        return OpResult.ok(_where());

      case 'gotoPosition':
        final ratio = c.number('ratio');
        if (ratio == null) return OpResult.fail('要跳到全书的百分之几？给我 0.0~1.0 的数字。');
        if (!hasChapters || chapterCount <= 0) {
          return OpResult.fail('这本书还没有目录，无法按比例定位。');
        }
        final r = ratio.clamp(0.0, 1.0);
        final idx = (r * chapterCount).floor().clamp(0, chapterCount - 1);
        return _gotoChapter(
          idx,
          note: '全书 ${(r * 100).toStringAsFixed(0)}% 的位置',
        );

      case 'openToc':
        await openTocPanel();
        return OpResult.ok('目录已打开。');

      case 'resumeLast':
        // 上次进度就在 app 里；阅读页打开时已经恢复过，这里直接把状态报回去，
        // 避免重复加载打断当前阅读。
        return OpResult.ok('当前就在上次的阅读位置：${_where()}');

      // ---------------- 设置（阅读页内即时生效） ----------------
      case 'setFontSize':
        return _setFontSize(c);

      case 'setLineHeight':
        return _setLineHeight(c);

      case 'setPageMode':
        return _setPageMode(c);

      case 'setFont':
        return OpResult.fail(
          '自定义字体还不支持：本项目正文统一用系统字体渲染，'
          '换字体需要改动阅读器排版核心，暂不做。可以改用字号/行距调节。',
        );

      // ---------------- 书签 / 批注 ----------------
      case 'addBookmark':
        return bookmarkHere();

      case 'addNote':
        final t = c.str('text');
        if (t == null) return OpResult.fail('批注内容不能为空。');
        return noteHere(t);

      case 'recordProgress':
        await persistNow();
        return OpResult.ok('已记录进度：${_where()}');

      default:
        return OpResult.fail('阅读器不支持这个操作（${c.method}）。');
    }
  }

  // ---------------- 内部 ----------------

  Future<OpResult> _gotoChapter(int index, {String? note}) async {
    if (!hasChapters || chapterCount <= 0) {
      return OpResult.fail('这本书还没有目录，跳不了章。');
    }
    if (index < 0) return OpResult.fail('已经是第一章了。');
    if (index >= chapterCount) {
      return OpResult.fail('已经是最后一章了（全书 $chapterCount 章）。');
    }
    if (index == currentChapter) {
      final n0 = index + 1;
      return OpResult.ok('本来就在第 $n0 章「${chapterNameAt(index)}」。');
    }
    await jumpToChapter(index);
    final name = chapterNameAt(index);
    final n1 = index + 1;
    return OpResult.ok(
      note == null
          ? '已跳到第 $n1/$chapterCount 章「$name」。'
          : '已跳到第 $n1/$chapterCount 章「$name」（$note）。',
    );
  }

  Future<OpResult> _setFontSize(ReaderCommand c) async {
    final size = c.number('size');
    final delta = c.number('delta');
    if (size == null && delta == null) return OpResult.fail('要调成多少号字？');
    final cur = snapshot?.fontSize.toDouble() ?? 18;
    final target = (size ?? cur + (delta ?? 0)).clamp(12.0, 44.0).toDouble();
    if ((target - cur).abs() < 0.01)
      return OpResult.ok('字号已经是 ${_n(target)} 了。');
    await applyFontSize(target);
    return OpResult.ok('字号已调到 ${_n(target)}。');
  }

  Future<OpResult> _setLineHeight(ReaderCommand c) async {
    final v = c.number('value');
    final d = c.number('delta');
    if (v == null && d == null) return OpResult.fail('要调成多少倍行距？');
    final cur = snapshot?.lineHeight ?? 1.75;
    final target = (v ?? cur + (d ?? 0)).clamp(1.1, 3.0).toDouble();
    if ((target - cur).abs() < 0.005) {
      return OpResult.ok('行距已经是 ${target.toStringAsFixed(2)} 了。');
    }
    await applyLineHeight(target);
    return OpResult.ok('行距已调到 ${target.toStringAsFixed(2)}。');
  }

  Future<OpResult> _setPageMode(ReaderCommand c) async {
    final m = c.str('mode');
    if (m == null) return OpResult.fail('要换成哪种翻页模式？');
    final idx = pageModeIndexOf(m);
    if (idx == null) {
      return OpResult.fail(
        '不认识的翻页模式「$m」。可用：滚动 / 左右滑动 / 覆盖 / 无动画 / 书本翻页。',
      );
    }
    await applyPageMode(idx);
    return OpResult.ok('翻页模式已切换为「${pageModeLabel(idx)}」。');
  }

  /// 字号即时生效（宿主调用 app.updateSettings + 重排）
  Future<void> applyFontSize(double size);

  /// 行距即时生效
  Future<void> applyLineHeight(double value);

  /// 翻页模式即时生效
  Future<void> applyPageMode(int index);

  String _where() {
    final s = snapshot;
    if (s == null) return '阅读器状态读取中。';
    if (s.pageCount <= 1) {
      return '第 ${s.chapterIndex + 1}/${s.chapterCount} 章「${s.chapterName}」'
          '（全书 ${(s.progress * 100).toStringAsFixed(1)}%）。';
    }
    return '第 ${s.chapterIndex + 1}/${s.chapterCount} 章「${s.chapterName}」'
        '第 ${s.pageIndex + 1}/${s.pageCount} 页'
        '（全书 ${(s.progress * 100).toStringAsFixed(1)}%）。';
  }

  static String _n(double v) =>
      v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(1);

  static int? pageModeIndexOf(String key) {
    final k = key.trim().toLowerCase();
    const named = {
      'scroll': 0,
      '滚动': 0,
      '上下滚动': 0,
      'vertical': 0,
      'slide': 1,
      '左右滑动': 1,
      '滑动': 1,
      'horizontal': 1,
      'cover': 2,
      '覆盖': 2,
      '左右覆盖': 2,
      'none': 3,
      '无动画': 3,
      '直接切换': 3,
      'instant': 3,
      // 4 = 书本翻页（原版 harism/android_page_curl 卷曲）。旧的「仿真卷曲 /
      // 仿真翻页」两档已删，词都指到这里 —— 助手侧的老叫法不至于报错。
      'book': 4,
      'bookcurl': 4,
      '书本翻页': 4,
      '书本': 4,
      '摊开': 4,
      'curl': 4,
      '仿真卷曲': 4,
      '卷曲': 4,
      'flip': 4,
      '仿真翻页': 4,
      '仿真': 4,
      '仿真书页': 4,
    };
    if (named.containsKey(k)) return named[k];
    final i = int.tryParse(k);
    if (i != null && i >= 0 && i <= 4) return i;
    return null;
  }

  static String pageModeLabel(int idx) => switch (idx) {
    0 => '上下滚动',
    1 => '左右滑动',
    2 => '左右覆盖',
    3 => '无动画',
    _ => '书本翻页',
  };
}
