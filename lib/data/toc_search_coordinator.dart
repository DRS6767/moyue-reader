/// 目录搜索面板的轮次协调（性能卡 D1）。
///
/// 从 `TocSearchPane` 的 State 抽出来，单测能塞可控定时器和可阻塞 Future，
/// 钉住两条规矩：
///  1. 输入一变（或清空），在跑的旧轮立刻作废，不等 120 / 350 ms 防抖结束；
///  2. 正文只读「真实文件核验过的章号集合」里的章，章名仍对全部候选章匹配。
///
/// 面板 State 只负责把这里的状态画出来；收窄判据复用 [narrowCandidates]。
library;

import 'dart:async';

import 'book_search.dart';
import 'models.dart';

/// 一轮搜索交给下层的全部接缝。
class TocSearchRequest {
  const TocSearchRequest({
    required this.query,
    required this.cache,
    this.onlyChapters,
    this.cachedBodyIndexes,
    this.onProgress,
    this.isCancelled,
  });

  final String query;
  final SearchTextCache cache;
  final Set<int>? onlyChapters;
  final Set<int>? cachedBodyIndexes;
  final void Function(int scanned, int cached)? onProgress;
  final bool Function()? isCancelled;
}

/// 真正执行一轮搜索（生产侧就是 `searchBook`）。
typedef TocSearcher = Future<BookSearchResult> Function(TocSearchRequest req);

/// 定时器工厂（测试换成可控假定时器）。
typedef TocTimerFactory = Timer Function(
  Duration delay,
  void Function() callback,
);

/// 取可信正文集合的提供者（生产侧 `app.cachedIndexSet`）。
///
/// 返回 null 表示「不预设哪些章有正文」，下层逐章探测；抛异常按不可靠处理，
/// 同样回退逐章探测。
typedef TocBodyScopeProvider = Future<Set<int>?> Function(ShelfItem item);

class TocSearchCoordinator {
  TocSearchCoordinator({
    required this.item,
    required this.searcher,
    required this.onChange,
    this.bodyScopeProvider,
    TocTimerFactory? timerFactory,
  }) : _timerFactory = timerFactory ?? Timer.new;

  final ShelfItem item;
  final TocSearcher searcher;
  final void Function() onChange;
  final TocBodyScopeProvider? bodyScopeProvider;
  final TocTimerFactory _timerFactory;

  /// 面板打开期间的章节原文缓存（与旧 State 同寿命）。
  final SearchTextCache cache = SearchTextCache();

  BookSearchResult? _result;
  bool _running = false;
  int _scanned = 0;
  int _cached = 0;
  int _scanTotal = 0;

  BookSearchResult? get result => _result;
  bool get running => _running;
  int get scanned => _scanned;
  int get cached => _cached;
  int get scanTotal => _scanTotal;

  /// 当前是否挂着上一轮完整跑完的收窄基线（测试 / 诊断用）。
  bool get hasBaseline => _narrowSet != null;

  String? _narrowQuery;
  Set<int>? _narrowSet;
  bool _narrowTruncated = false;

  int _seq = 0;
  Timer? _debounce;

  /// 可信正文集合（面板打开期间解析一次）。null = 逐章探测。
  Set<int>? _bodyScope;
  bool _bodyScopeResolved = false;

  /// 输入变化 / 清空：先作废旧轮，再按新问句排防抖。
  void kick(String query) {
    _debounce?.cancel();
    // 旧轮立刻失效：序号 +1，它的进度回调与最终结果都不再回写，
    // 不等这一轮的防抖定时器到点。
    _seq++;
    final q = query.trim();
    if (q.isEmpty) {
      // 清空：收窄基线一并重置，下一轮老老实实重扫全书。
      _narrowQuery = null;
      _narrowSet = null;
      _narrowTruncated = false;
      _publish(null, false, 0, 0, 0);
      return;
    }
    _publish(null, true, 0, 0, item.chapters.length);
    // 一个字的时候等久一点：单字查询几乎必然会被接着敲成两个字。
    // 两个字以上 120ms —— 差不多是一次输入法的上屏间隔。
    final wait = q.length <= 1 ? 350 : 120;
    _debounce = _timerFactory(Duration(milliseconds: wait), () => _run(q));
  }

  /// 面板销毁：取消未触发的防抖，在跑的旧轮结果一律丢弃。
  void dispose() {
    _debounce?.cancel();
    _seq++;
  }

  Set<int>? _narrowFor(String q) {
    final prev = _narrowQuery;
    final set = _narrowSet;
    if (prev == null || set == null) return null;
    return narrowCandidates(
      previousQuery: prev,
      previousCandidates: set,
      previousTruncated: _narrowTruncated,
      nextQuery: q,
      totalChapters: item.chapters.length,
    );
  }

  Future<Set<int>?> _resolveBodyScope() async {
    if (_bodyScopeResolved) return _bodyScope;
    _bodyScopeResolved = true;
    final provider = bodyScopeProvider;
    if (provider == null) return _bodyScope = null;
    try {
      _bodyScope = await provider(item);
    } catch (_) {
      // 集合不可靠（目录枚举失败 / 读不出清单等）→ 回退逐章探测，
      // 不能拿半截集合把真有正文的章挡在外面。
      _bodyScope = null;
    }
    return _bodyScope;
  }

  Future<void> _run(String q) async {
    final my = ++_seq;
    final narrow = _narrowFor(q);
    _publish(
      null,
      true,
      0,
      0,
      narrow?.length ?? item.chapters.length,
    );

    final scope = await _resolveBodyScope();
    if (_stale(my)) return;

    final r = await searcher(
      TocSearchRequest(
        query: q,
        cache: cache,
        onlyChapters: narrow,
        cachedBodyIndexes: scope,
        onProgress: (scanned, cached) {
          if (_stale(my)) return;
          _scanned = scanned;
          _cached = cached;
          onChange();
        },
        isCancelled: () => _stale(my),
      ),
    );
    if (_stale(my)) return;
    // 只有完整跑完的一次才能当下一轮的「短词」。走到这里说明没被取消，
    // 也就是说这次扫过的范围是完整的。
    _narrowQuery = q;
    _narrowSet = r.candidates;
    _narrowTruncated = r.truncated;
    _publish(r, false, _scanned, _cached, _scanTotal);
  }

  bool _stale(int my) => my != _seq;

  void _publish(
    BookSearchResult? result,
    bool running,
    int scanned,
    int cached,
    int scanTotal,
  ) {
    _result = result;
    _running = running;
    _scanned = scanned;
    _cached = cached;
    _scanTotal = scanTotal;
    onChange();
  }
}
