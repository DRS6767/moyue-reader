import 'package:moyue_reader/core/ios27.dart';
import 'package:moyue_reader/ui/ios27/icons.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../assistant/assistant.dart';
import '../core/bus.dart';
import '../core/layout.dart';
import '../core/theme.dart';
import '../data/models.dart';
import '../data/adult_gate.dart';
import '../data/reading_stats.dart';
import '../data/renren_store.dart';
import '../data/source_repo.dart';
import '../assistant/search/novel_query.dart';
import '../main.dart';
import '../manga/manga_models.dart';
import 'android/material_search.dart';
import 'detail_page.dart';
import 'lit_page.dart';
import 'listen_book_page.dart';
import 'ios27/components.dart';
import 'browse_books_page.dart';
import 'search_hot_panel.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'manga/manga_detail_page.dart';
import 'manga/manga_result_order.dart';
import 'motion/rolling_number.dart';
import 'motion/stagger.dart';
import 'search_disclaimer.dart';
import 'search_history.dart';
import 'search_feedback.dart';
import 'search_merge.dart';
import 'search_result_index.dart';
import 'search_sort.dart';
import 'widgets.dart';

class SearchPage extends StatefulWidget {
  const SearchPage({
    super.key,
    this.initialOnlyUrl,
    this.initialSourceName,
    this.initialKind = MediaKind.novel,
    this.lockSingleSource = false,
  });

  /// 从书城指定某个书源进入时，打开即锁定该源。
  final String? initialOnlyUrl;
  final String? initialSourceName;
  final MediaKind initialKind;

  /// 锁定时选择器只列出该源、不提供「全部」聚合项。
  final bool lockSingleSource;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

/// 一条结果按「书名+作者」聚合、去重、排序的逻辑见 `search_merge.dart`
/// （纯函数，便于单测；搜索结果卡片共用其中的 [BookGroup]）。
class _SearchPageState extends State<SearchPage>
    with RouteAware, WidgetsBindingObserver {
  final _controller = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();
  SearchResultIndex _results = SearchResultIndex('');
  StreamSubscription<SourceSearchResult>? _sub;
  String _draft = '';

  /// 上一次 [_onType] 看到的是否为输入法预编辑（拼音下划线还没上屏）。
  /// 用来在「预编辑 → 上屏」且文字恰好没变时补发一次联想。
  bool _draftComposing = false;

  int _runId = 0;
  Timer? _slowTimer;
  Timer? _elapsedTimer;

  /// 「搜得久」的提示阈值计时器：到 18s 只把 [_pastBudget] 置真换一句提示
  /// 文案，绝不取消搜索流。
  ///
  /// 【全源搜索修复】旧版把 18s 当硬预算：到点直接取消整轮流，排队中的源
  /// 再也不会被派发。默认启用 280+ 个小说源、并发 12、单源超时 15s，18s 内
  /// 根本跑不完 —— 用户只能看到「已查几十个 + 两百多个未返回」。现在 18s
  /// 只是提示阈值，整轮会继续跑到每个源都给出结果（成功 / 空 / 失败 / 单源
  /// 超时）；只有到了 [_searchHardBudget] 仍未结束才强制收口。
  Timer? _budgetTimer;

  /// 绝对兜底计时器：正常路径走不到，纯防御（见 [_searchHardBudget]）。
  Timer? _hardTimer;

  /// 过多久还没搜完就切到「仍在继续搜索剩余来源」的提示（不取消整轮）。
  static const Duration _searchBudget = Duration(seconds: 18);

  /// 单轮搜索的绝对兜底：每源最迟 15s 收尾，281 个源 12 并发最坏约 6 分钟。
  static const Duration _searchHardBudget = Duration(minutes: 10);

  bool _searching = false;
  bool _slow = false;

  /// 已经过了 18s 提示阈值还在搜（只影响慢提示文案）。
  bool _pastBudget = false;
  int _done = 0;
  int _total = 0;
  int _failed = 0;

  /// 用户手动停止、或到了绝对兜底时还没返回的源。
  int _totalTimedOut = 0;
  String _keyword = '';
  DateTime? _startedAt;

  /// 这一轮搜索「根本没跑起来」的原因（没有启用的源 / 全在失败冷却里）。
  ///
  /// `SourceSearchResult.empty` 带的就是这句，以前界面直接丢掉，用户看到的是
  /// 「没有找到『某书』，换个关键词」—— 实际上一个源都没发请求。
  String? _note;

  /// 【v1.30.6】这一轮是「降级重搜」用的哪个写法。
  ///
  /// 用户报的「搜一本书只搜到前面几个字」多数不是 App 拆字，而是**源站**
  /// 自己的搜索按子串/分词匹配：整串送进去一张结果都没有，去掉「（全本）」
  /// 「全文阅读」这类尾缀、去掉书名号与标点之后才命中。所以第一轮全空时
  /// 用 [NovelQuery.variants] 的第二档自动再搜一次，并在状态行说清楚
  /// 「换成了哪个写法」——用户看得见这一轮搜的不是他原话。
  String _relaxedFrom = '';

  // 输入联想的在线候选：停顿 450ms 后问前几个源，谁先回就先显示谁。
  Timer? _liveTimer;
  Timer? _liveStop;
  StreamSubscription<SourceSearchResult>? _liveSub;
  final List<Book> _live = [];
  String _liveQuery = '';
  String _livePending = '';
  bool _liveLoading = false;
  int _liveGen = 0;

  // 漫画模式：走内置图源，不再走通用「漫画类型书源」。
  List<MangaBrief> _mangaResults = const [];
  String? _mangaError;
  String? _mangaErrorDetail;
  String? _mangaSourceId; // null = 全部图源

  /// 漫画结果网格的展示顺序、稳定键与滚动锚点（性能卡 A1）。
  final _mangaOrder = MangaResultOrder();
  final _mangaAnchor = MangaGridAnchor();
  final _mangaGridKey = GlobalKey();

  /// 搜小说还是搜漫画
  MediaKind _kind = MediaKind.novel;

  /// 只搜这个书源（`BookSource.url`）；null = 全部启用源。
  /// 默认 null —— 用户要的「默认选择所有书源」。
  String? _onlyUrl;

  /// 搜索结果排序：默认按「相关度」——搜「蛊真人」时书名精确命中的正主
  /// 排最前，其次才是「蛊真人xxx」与二创；同档正规平台靠前。
  SearchSortMode _sort = SearchSortMode.relevance;

  /// 漫画分支只认时间档（图源没有书名相关性字段）：小说/听书里选的
  /// 「相关度」落到漫画上时按时间正序处理，不把未知档位塞给漫画排序器。
  SearchSortMode get _mangaSort =>
      _sort == SearchSortMode.relevance ? SearchSortMode.timeAsc : _sort;

  int? _mangaTimeOf(MangaBrief b) {
    if (b.updateAt <= 0) return null;
    return b.updateAt > 100000000000 ? b.updateAt : b.updateAt * 1000;
  }

  @override
  void initState() {
    super.initState();
    _kind = widget.initialKind;
    _onlyUrl = widget.initialOnlyUrl;
    // 输入过程中要实时刷新联想，所以监听输入框
    _controller.addListener(_onType);
    _focus.addListener(_onFocusChanged);
    WidgetsBinding.instance.addObserver(this);
    searchPageActive.addListener(_onActiveChanged);
  }

  /// 搜书输入框的焦点不该「跨页面存活」。
  ///
  /// 【v1.26.33】用户：「搜书的输入框，当用户去其他功能了就关掉，不要一直在
  /// 前台闪导致其他功能老是弹出手机输入键盘」。四个 tab 是常驻 `PageView`
  /// （KeepAlive），搜索页的 `FocusNode` 一直活着：用户点开输入框后切去书架 /
  /// 探索 / 设置，焦点仍在那个隐藏的输入框上，系统软键盘于是被反复拉起、
  /// 盖住别的页面。这里在三种「离开搜索页」的时机统一 `unfocus` 收键盘：
  ///   ① 切到别的 tab（Shell 通过全局 `searchPageActive` 通知）；
  ///   ② 从搜索页 push 了别的页面（如详情 / 文献库 / 漫画书城）；
  ///   ③ App 退到后台。
  /// 只是收起软键盘，不清输入内容 —— 用户切回来还想接着看原来的词。
  bool _routeSubscribed = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_routeSubscribed) return;
    final route = ModalRoute.of(context);
    if (route != null) {
      appRouteObserver.subscribe(this, route);
      _routeSubscribed = true;
    }
  }

  /// 搜索页当前的 tab 是否在台前。由 Shell 在切页时更新（见 main.dart）。
  void _onActiveChanged() {
    if (!mounted) return;
    // 不在台前就收键盘；回来时不动焦点（用户要输入会自己点）。
    if (!searchPageActive.value) _focus.unfocus();
  }

  @override
  void didPushNext() {
    // 搜索页之上压了新页面（详情 / 文献库 / 漫画书城…）→ 收起键盘
    _focus.unfocus();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 退到后台：有些 ROM 不会主动收键盘，这里明确收一下，回来时不会突兀弹出
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _focus.unfocus();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    searchPageActive.removeListener(_onActiveChanged);
    if (_routeSubscribed) appRouteObserver.unsubscribe(this);
    // 离开搜索页时若键盘还开着，主动收掉（防「返回后输入法盖住别的页」）
    _focus.removeListener(_onFocusChanged);
    _focus.unfocus();
    _stopLive(clear: true);
    _sub?.cancel();
    _slowTimer?.cancel();
    _elapsedTimer?.cancel();
    _budgetTimer?.cancel();
    _hardTimer?.cancel();
    _controller.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onFocusChanged() {
    if (mounted) setState(() {});
  }

  void _onType() {
    if (!mounted) return;
    final value = _controller.value;
    // 中文/日文输入法的预编辑串（如正在敲拼音「nihao」、还没选词上屏）：
    // 此时不能拿去联网联想，否则每敲一个字母都会打一轮书源。
    final composing =
        value.isComposingRangeValid && !value.composing.isCollapsed;
    final q = value.text.trim();
    // 移动光标、切换输入法并没有改词。真正改词时，不能让旧结果继续
    // 出现在新输入下面，包括用退格键删空和首次搜索提示仍在等待的情况。
    if (q == _draft) {
      if (composing) {
        // 预编辑中文字恰好没变：撤掉还没触发的联想计时器，别把拼音送出去。
        _liveTimer?.cancel();
        _liveTimer = null;
        _livePending = '';
        return;
      }
      // 刚从预编辑上屏、文字恰好与预编辑串一致（如直接提交原文）：
      // 文字没变但 composing 结束了，补发起一次联想。
      if (_draftComposing) {
        _draftComposing = false;
        if (q.isNotEmpty && _keyword.isEmpty) _scheduleLive(q);
      }
      return;
    }
    _draftComposing = composing;
    _draft = q;
    _clearResults();
    if (composing) {
      // 预编辑阶段只清旧结果和旧联想，等上屏后再发新的在线联想。
      _stopLive(clear: true);
    } else {
      _scheduleLive(q);
    }
    setState(() {});
  }

  /// 清空按钮：无条件撤销旧联想与结果（即使输入框本来就没变，比如只有空格
  /// 或预编辑串被清掉）。不收焦点 —— 空文本时仍在输入框内，主体回退到
  /// 历史记录（失焦时才回退到热词/发现），不会乱跳。
  void _clearInput() {
    _draft = '';
    _draftComposing = false;
    _stopLive(clear: true);
    _clearResults();
    if (mounted) setState(() {});
  }

  void _clearResults() {
    _cancelRun();
    _keyword = '';
    _relaxedFrom = '';
    _results = SearchResultIndex('');
    _mangaResults = const [];
    _mangaError = null;
    _mangaErrorDetail = null;
    _note = null;
  }

  /// 输入停顿后才联网：每敲一个字都发一轮会把 8 个源打爆。
  void _scheduleLive(String q) {
    if (q.length < 2 || _keyword.isNotEmpty || _kind == MediaKind.comic) {
      _stopLive(clear: true);
      return;
    }
    // 新词不能继续跑旧词的在线联想：否则旧回调会改加载态、占网络，
    // 450ms 后还会和新请求叠加。退格回到同一个词时才保留已有请求。
    if (q != _liveQuery && _liveQuery.isNotEmpty) {
      _liveSub?.cancel();
      _liveSub = null;
      _liveStop?.cancel();
      _liveStop = null;
      _liveGen++;
      _liveLoading = false;
      _live.clear();
      _liveQuery = '';
    }
    // 同一个词已在等待：光标移动也会触发 controller 回调，不能重开计时器。
    if (q == _livePending) return;
    // 退格回到已经发过请求的词：必须撤掉旧词还没触发的计时器，否则
    // 输入框已经显示旧词，450ms 后旧词的请求却会盖上来。
    if (q == _liveQuery) {
      _liveTimer?.cancel();
      _liveTimer = null;
      _livePending = '';
      return;
    }
    _liveTimer?.cancel();
    _livePending = q;
    _liveTimer = Timer(const Duration(milliseconds: 450), () {
      _liveTimer = null;
      _runLive(q);
    });
  }

  void _stopLive({bool clear = false}) {
    _liveTimer?.cancel();
    _liveTimer = null;
    _liveStop?.cancel();
    _liveStop = null;
    _liveSub?.cancel();
    _liveSub = null;
    _liveGen++;
    _liveLoading = false;
    _livePending = '';
    if (clear) {
      _live.clear();
      _liveQuery = '';
    }
  }

  /// 取消订阅，并让仍在等待首次提示、漫画请求或自动重搜的旧回调失效。
  void _cancelRun() {
    _sub?.cancel();
    _sub = null;
    _slowTimer?.cancel();
    _slowTimer = null;
    _elapsedTimer?.cancel();
    _elapsedTimer = null;
    _budgetTimer?.cancel();
    _budgetTimer = null;
    _hardTimer?.cancel();
    _hardTimer = null;
    _runId++;
    _searching = false;
    _slow = false;
    _pastBudget = false;
  }

  /// 用户手动停止本轮搜索：保留已上屏的结果和计数，不再继续查询剩余书源。
  ///
  /// 与 [_cancelRun] 的区别：后者是改词 / 换源 / 离开页面时的「清场」，会把
  /// 状态复位；这里只是把「还在搜」收尾成「已完成」，并让仍在等待首次提示、
  /// 自动换词重搜的旧回调失效（_runId++）。
  void _stopSearch() {
    if (!_searching) return;
    _sub?.cancel();
    _sub = null;
    _slowTimer?.cancel();
    _slowTimer = null;
    _elapsedTimer?.cancel();
    _elapsedTimer = null;
    _budgetTimer?.cancel();
    _budgetTimer = null;
    _hardTimer?.cancel();
    _hardTimer = null;
    _runId++;
    setState(() {
      _totalTimedOut = _total - _done - _failed;
      if (_totalTimedOut < 0) _totalTimedOut = 0;
      _searching = false;
      _slow = false;
      _pastBudget = false;
    });
  }

  void _startElapsedTicker() {
    _elapsedTimer?.cancel();
    _elapsedTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      // 秒数只画在等待态上；漫画结果已经流式出来了就别再每秒重建一次整页。
      final showingManga = _kind == MediaKind.comic && _mangaResults.isNotEmpty;
      if (mounted && _searching && !showingManga) {
        setState(() {});
      } else {
        _elapsedTimer?.cancel();
        _elapsedTimer = null;
      }
    });
  }

  /// 漫画聚合搜索的流式进度：先回来的图源先上屏（性能卡 A1）。
  void _onMangaProgress(int gen, List<MangaBrief> list, int done, int total) {
    if (!mounted || gen != _runId || !_searching) return;
    _mangaAnchor.capture(_mangaGridKey, _mangaOrder);
    _mangaOrder.update(list, _mangaSort, _mangaTimeOf);
    setState(() {
      _mangaResults = list;
      _done = done;
    });
    _mangaAnchor.restore(_mangaGridKey, _mangaOrder);
  }

  /// 边打边出：只问权重最高的 8 个源（番茄打头），3 秒没新东西就收手。
  void _runLive(String q) {
    _liveSub?.cancel();
    _liveStop?.cancel();
    final gen = ++_liveGen;
    _liveQuery = q;
    _livePending = '';
    setState(() {
      _live.clear();
      _liveLoading = true;
    });
    _liveSub = sources
        .search(
          q,
          kind: _kind,
          onlySource: _effectiveOnlyUrl,
          concurrency: 8,
          maxSources: 8,
        )
        .listen(
          (r) {
            if (!mounted || gen != _liveGen) return;
            if (r.failed || r.source == null || r.books.isEmpty) return;
            final merged = SourceRepo.rankBooks(q, [
              ..._live,
              ...r.books,
            ], limit: 6);
            setState(() {
              _live
                ..clear()
                ..addAll(merged);
            });
          },
          onError: (_) {},
          onDone: () {
            if (gen != _liveGen) return;
            _liveStop?.cancel();
            _liveStop = null;
            if (mounted) setState(() => _liveLoading = false);
          },
        );
    _liveStop = Timer(const Duration(seconds: 3), () {
      if (gen != _liveGen) return;
      _liveSub?.cancel();
      if (mounted) setState(() => _liveLoading = false);
    });
  }

  Future<void> _searchManga(String key) async {
    final gen = ++_runId;
    _slowTimer?.cancel();
    _slowTimer = null;
    _elapsedTimer?.cancel();
    _elapsedTimer = null;
    final searchable = manga.visibleSources.where((s) => s.canSearch).toList();
    final selectedId = searchable.any((s) => s.id == _mangaSourceId)
        ? _mangaSourceId
        : null;
    setState(() {
      _keyword = key;
      _results = SearchResultIndex(key);
      _searching = searchable.isNotEmpty;
      _slow = false;
      _done = 0;
      _failed = 0;
      _totalTimedOut = 0;
      _note = null;
      _total = selectedId == null ? searchable.length : 1;
      _startedAt = DateTime.now();
      _mangaResults = const [];
      _mangaError = searchable.isEmpty ? '还没有可用的漫画图源' : null;
      _mangaErrorDetail = searchable.isEmpty
          ? '请到「设置 → 漫画 → 漫画书城」启用或导入可搜索的图源。'
          : null;
      if (_scroll.hasClients) _scroll.jumpTo(0);
    });
    if (searchable.isEmpty) return;
    _slowTimer = Timer(const Duration(milliseconds: 2500), () {
      if (mounted && gen == _runId && _searching) {
        setState(() => _slow = true);
      }
    });
    _startElapsedTicker();
    try {
      final id = searchable.any((s) => s.id == _mangaSourceId)
          ? _mangaSourceId
          : null;
      final src = id == null
          ? null
          : searchable.where((s) => s.id == id).firstOrNull;
      final list = src == null
          ? await manga.searchAllLive(
              key,
              // 本轮是否仍然有效：改词、切模式、清空都会让 _runId 变。
              isLive: () => mounted && gen == _runId,
              onProgress: (partial, done, total) =>
                  _onMangaProgress(gen, partial, done, total),
            )
          : await src.search(key).timeout(const Duration(seconds: 10));
      if (!mounted || gen != _runId) return;
      _slowTimer?.cancel();
      _slowTimer = null;
      _elapsedTimer?.cancel();
      _elapsedTimer = null;
      // 最终提交用的是与旧版完全一致的合并结果。
      setState(() {
        _mangaResults = list;
        _searching = false;
        _slow = false;
        _done = _total;
      });
    } on MangaException catch (e) {
      if (!mounted || gen != _runId) return;
      _slowTimer?.cancel();
      _slowTimer = null;
      _elapsedTimer?.cancel();
      _elapsedTimer = null;
      setState(() {
        _searching = false;
        _slow = false;
        _mangaError = e.message;
        _mangaErrorDetail = e.detail;
      });
    } catch (e) {
      if (!mounted || gen != _runId) return;
      _slowTimer?.cancel();
      _slowTimer = null;
      _elapsedTimer?.cancel();
      _elapsedTimer = null;
      setState(() {
        _searching = false;
        _slow = false;
        _mangaError = '搜索失败：$e';
      });
    }
  }

  Future<void> _search(String kw, {bool relaxed = false}) async {
    final key = kw.trim();
    if (key.isEmpty) return;
    _stopLive(clear: true);
    _cancelRun();
    final run = _runId;
    _focus.unfocus();
    await ensureSearchDisclaimer(context);
    if (!mounted || run != _runId) return;
    // 【v1.26.36】整页只写 `novel` 那一栏（含漫画分段）——
    // 这一页对用户来说是「找书」一个地方，两个分段共用一个历史。
    // 独立的另一处是「漫画书城」页（它自己的 `comic` 栏）。
    // 【v1.30.6】降级重搜不再写历史：那是同一句话的两种写法，
    // 记两条等于把历史列表刷满重复项。
    if (!relaxed) app.addHistory(key, scope: SearchScope.novel);

    if (_kind == MediaKind.comic) {
      _searchManga(key);
      return;
    }

    setState(() {
      _keyword = key;
      _results = SearchResultIndex(key);
      _searching = true;
      _slow = false;
      _pastBudget = false;
      _done = 0;
      _failed = 0;
      _totalTimedOut = 0;
      _note = null;
      // 降级重搜时把「原话」留下来给状态行用，正常搜索则清空。
      if (!relaxed) _relaxedFrom = '';
      _total = 0;
      _startedAt = DateTime.now();
      if (_scroll.hasClients) _scroll.jumpTo(0);
    });

    // 2.5 秒后仍未结束 → 给出耐心提示
    _slowTimer = Timer(const Duration(milliseconds: 2500), () {
      if (mounted && _searching) setState(() => _slow = true);
    });
    _startElapsedTicker();

    // 18 秒只是提示阈值：到点不取消整轮，只把慢提示换成「仍在继续搜索剩余
    // 来源，结果会陆续出现」。
    _budgetTimer = Timer(_searchBudget, () {
      if (mounted && _searching) setState(() => _pastBudget = true);
    });

    // 绝对兜底：正常路径走不到这里。每个源都会在单源超时（15s）或更早以
    // 成功 / 失败收尾，流在全部 targets 结算后自行 onDone；只有适配层真的
    // 卡死（连 timeout 都兜不住）时，才到点强制收口，把没回来的源记进
    // _totalTimedOut 交给状态行。
    _hardTimer = Timer(_searchHardBudget, () {
      if (!mounted || !_searching) return;
      _sub?.cancel();
      _sub = null;
      _elapsedTimer?.cancel();
      _elapsedTimer = null;
      setState(() {
        _totalTimedOut = _total - _done - _failed;
        if (_totalTimedOut < 0) _totalTimedOut = 0;
        _searching = false;
        _slow = false;
        _pastBudget = false;
      });
    });

    // 【v1.35.24】并发 12 → 24：实网逐源实测（348 个启用源、并发 12）整轮
    // 约 98–100s，单源耗时 p50≈1.8s、p90≈8.3s，但尾部有一批 8–15s 的慢源，
    // 整轮耗时 = 全部单源耗时之和 ÷ 并发数（实测 1066s 槽位时间 ÷ 12 ≈ 89s）。
    // 并发 24 同机复测 85s（本机出口已出现争用，单源 p50 抬到 3.8s；32 并发
    // 掉源更多，没取）；延迟/带宽更好的手机上收益应接近线性。
    // 单源仍有 15s 单请求超时（就爱读等 8–15s 的慢站要靠它跑完，不能再砍）；
    // 整轮不按 18s 截断，跑到所有 targets 都结算为止，18s 后只是换提示语，
    // 用户可随时点「停止搜索」提前收工。
    //
    // 这里只包住「拿到流」这一段：源数据/适配层在派发前同步抛错时，旧实现会
    // 让搜索态与全部计时器一直挂着（最长等到 10 分钟硬兜底），界面停在转圈且
    // 没有重试入口。失败时立即收口成可重试的空态；若期间已换词/换源（run 失效），
    // 本轮不再触碰新轮的状态。
    Stream<SourceSearchResult> stream;
    try {
      stream = sources.search(
        key,
        kind: _kind,
        onlySource: _effectiveOnlyUrl,
        concurrency: 24,
        onTargetCount: (count) => _total = count,
      );
    } catch (e) {
      if (!mounted || run != _runId) return;
      debugPrint('聚合搜索启动失败：$e');
      _cancelRun();
      setState(() {
        _note = '搜索暂时无法启动，请稍后重试。';
      });
      return;
    }
    _sub = stream.listen(
      (r) {
        if (r.failed) {
          if (mounted) setState(() => _failed++);
          return;
        }
        if (r.source == null) {
          // 一个源都没跑起来（没有启用的源 / 全在失败冷却里）：
          // 把这句原因留给空态用，别让用户以为是「搜不到这本书」。
          final note = r.note;
          if (note != null && mounted) setState(() => _note = note);
          return;
        }
        if (!mounted) return;
        setState(() {
          _results.add(r.books);
          _done++;
        });
      },
      onError: (_) {
        if (mounted) setState(() => _failed++);
      },
      onDone: () {
        if (!mounted) return;
        _slowTimer?.cancel();
        _elapsedTimer?.cancel();
        _elapsedTimer = null;
        _budgetTimer?.cancel();
        _budgetTimer = null;
        _hardTimer?.cancel();
        _hardTimer = null;
        setState(() {
          _searching = false;
          _slow = false;
          _pastBudget = false;
        });
        // 【v1.30.6】整串一条都没搜到 → 换个写法自动再搜一次。
        //
        // 三个前置条件缺一不可：
        //   · 不是降级轮（避免无限递归）；
        //   · 有源真的跑过、且不是「全部源都失败」（那说明是网络问题，
        //     换个关键词也救不回来，重搜只是再白烧一遍时间）；
        //   · 没有源被总预算掐断（还在后台跑的那些可能马上就出结果，
        //     这时候换词重搜等于把它们的活白干了）。
        if (relaxed ||
            _results.isNotEmpty ||
            _total <= 0 ||
            _failed >= _total ||
            _totalTimedOut > 0) {
          return;
        }
        final next = NovelQuery.variants(key)
            .where((v) => NovelQuery.norm(v) != NovelQuery.norm(key))
            .toList();
        if (next.isEmpty) return;
        final alt = next.first;
        _relaxedFrom = key;
        // microtask：onDone 还在 stream 的回调栈上，这里直接再发一轮
        // 会把 `_sub` / 计时器在错误的时刻换掉。
        Future.microtask(() {
          if (mounted && run == _runId) _search(alt, relaxed: true);
        });
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    // 顶部标题随系统字号变化。为筛选入口留足 44dp 点击区域。
    final scale = MediaQuery.textScalerOf(context);
    final title = T.display;
    final titleHeight = scale.scale(title.fontSize!) * title.height!;
    final filterHeight = math.max(
      Ios27Sizes.touchTarget,
      scale.scale(T.caption.fontSize!) * T.caption.height! + 12,
    );
    final headH =
        22 +
        math.max(titleHeight, Ios27Sizes.capsule) +
        Ios27Sizes.searchBar +
        12 +
        filterHeight +
        10;
    final topInset = PageChrome.topInsetOf(context, headH);
    return PageChrome(
      headerHeight: headH,
      // 【v1.26.35】不再按「列表 / 网格」二选一写死宽度。
      //
      // 原来小说走 `Layout.listMaxWidth`(720)、漫画走 null（铺满），结果是
      // 平板上小说那半边全挤在中间一条、漫画又拉到两端，两个分段看起来不像
      // 同一个页面。现在统一交给 `Layout.contentMaxWidth`：手机返回 null
      // （本来就是满宽），平板返回一个随屏宽温和增长的上限，网格列数在
      // 这个宽度里算，行与行、列与列都不再一边挤一边散。
      contentMaxWidth: Layout.contentMaxWidthForSize(
        MediaQuery.sizeOf(context),
        dense: _kind == MediaKind.comic,
      ),
      header: Column(
        // header 只占自身高度，否则会把整页点击吃掉。
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 12),
            child: Row(
              children: [
                // 【v1.33.1 用户口径】「找书」标题回到左上角，AI 与「文献库」
                // 两个入口回到右上角（v1.33.0 曾把胶囊挪到标题左边）。
                //
                // 这行 header 是整屏宽的，手机与平板共用同一处 Row —— 改这里
                // 两端同时生效，平板端不必另写一份。
                //
                // Expanded 让标题吃掉除胶囊外的全部宽度（文字默认左对齐 →
                // 贴在左缘），两个固定宽胶囊自然被推到最右。窄屏 + 系统大字号
                // 时由标题省略号让位，绝不反过来挤胶囊（release 下 Row 溢出
                // 是直接裁切，用户只会看到胶囊少了一半）。
                Expanded(
                  child: Text(
                    '找书',
                    style: T.display,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 12),
                GlasmioCapsuleAction(
                  label: 'AI',
                  // 与设置页「AI 助手」同一个图标（Cupertino sparkles），
                  // 让两处入口一眼认得出是同一个东西。
                  icon: IosIcons.cleaning_services_outlined,
                  onTap: _openAi,
                ),
                const SizedBox(width: 8),
                GlasmioCapsuleAction(
                  label: '文献库',
                  icon: IosIcons.library_books_outlined,
                  onTap: _openLit,
                ),
              ],
            ),
          ),
          // 【v1.26.39】搜索框与分段行跟着**内容列**收窄，标题行保持整屏宽。
          // PageChrome 让 header 恒为整屏宽（返回键贴左，见其注释），但搜索框
          // 是「内容型控件」——它必须和下方结果网格同宽同左缘，否则平板上
          // 「搜索框从 0 开始、书卡从 140 开始」，一眼就是两页拼起来的。
          // 做法与 lit_page 一致：标题行整屏宽，控件列套 TabletFrame 居中对齐。
          TabletFrame(
            maxWidth: Layout.contentMaxWidthForSize(
              MediaQuery.sizeOf(context),
              dense: _kind == MediaKind.comic,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: GlasmioSearchBar(
                    controller: _controller,
                    focusNode: _focus,
                    hintText: '书名 / 作者',
                    onSubmit: _search,
                    // 清空按钮与键盘退格都走 _onType；这里再显式清一次，
                    // 兜住输入文本本来就和 _draft 相同（空格 / 纯预编辑）时
                    // 监听里提前返回、旧联想与旧结果没被撤掉的情况。
                    onClear: _clearInput,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                  child: Row(
                    children: [
                      // 【v1.31.1】三档固定 180 宽（每档 60）：以前是 Flexible +
                      // 212 上限，漫画档多一个书城按钮时会被压窄、切档位时
                      // 整行宽度跟着跳。宽度写死后，切换只动指示胶囊。
                      SizedBox(
                        width: 180,
                        child: IosSegmented<MediaKind>(
                          values: const [
                            MediaKind.novel,
                            MediaKind.comic,
                            MediaKind.audio,
                          ],
                          groupValue: _kind,
                          label: (k) => switch (k) {
                            MediaKind.comic => '漫画',
                            MediaKind.audio => '听书',
                            _ => '小说',
                          },
                          onChanged: (k) {
                            if (_kind == k) return;
                            setState(() {
                              _stopLive(clear: true);
                              _clearResults();
                              _kind = k;
                              _onlyUrl = null;
                              _scheduleLive(_draft);
                            });
                          },
                        ),
                      ),
                      const SizedBox(width: 10),
                      // 【v1.31.1】分段宽度写死 180（三档各 60），右边交给
                      // Expanded 右对齐：切档位时整行宽度不变，分段不会被
                      // 书源选择器的长短带着一起缩放。
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: _sourcePicker(),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
        ],
      ),
      content: _body(topInset),
    );
  }

  /// 文献库：检索 / 下载 / 阅读（PDF 等交给系统应用）
  void _openLit() {
    Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => const LitPage()));
  }

  /// 【v1.26.35】AI 对话入口。
  ///
  /// `preset` 非空时预填到输入框（不自动发送）：用户是带着「帮我找这本书」
  /// 的具体意图点进来的，空框等于让他把书名再打一遍。
  void _openAi({String? preset}) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => AssistantChatPage(initialPrompt: preset),
      ),
    );
  }

  /// 书源选择入口：默认「全部书源」，点开是系统弹层里可上下滑动的源列表。
  Widget _sourcePicker() {
    if (_kind == MediaKind.comic) {
      final searchable = manga.visibleSources
          .where((s) => s.canSearch)
          .toList();
      final selected = searchable.any((s) => s.id == _mangaSourceId)
          ? _mangaSourceId
          : null;
      return AndroidSourcePicker(
        optionsBuilder: () => [
          for (final s in searchable)
            AndroidSourceOption(
              id: s.id,
              name: s.name,
              subtitle: _hostOf(s.baseUrl),
            ),
        ],
        selected: selected,
        allLabel: '全部图源',
        sourceLabel: '图源',
        onChanged: (v) {
          if (v == _mangaSourceId) return;
          setState(() => _mangaSourceId = v);
          if (_keyword.isNotEmpty) _searchManga(_keyword);
        },
      );
    }
    final effectiveOnly = _effectiveOnlyUrl;
    final current = effectiveOnly == null
        ? null
        : sources.sourceByUrl(effectiveOnly);
    final lockSingle = widget.lockSingleSource && effectiveOnly != null;
    return AndroidSourcePicker(
      optionsBuilder: () => [
        if (lockSingle && current != null)
          AndroidSourceOption(
            id: current.url,
            name: current.name,
            subtitle: _hostOf(current.url),
            group: current.group,
          )
        else
          for (final s in sources.enabledOf(_kind))
            AndroidSourceOption(
              id: s.url,
              name: s.name,
              subtitle: _hostOf(s.url),
              group: s.group,
            ),
      ],
      selected: effectiveOnly,
      selectedName:
          current?.name ??
          (effectiveOnly != null ? widget.initialSourceName : null),
      allLabel: _kind == MediaKind.audio ? '全部听书源' : '全部书源',
      sourceLabel: _kind == MediaKind.audio ? '听书源' : '书源',
      showAllOption: !lockSingle,
      onChanged: (v) {
        if (v == _onlyUrl) return;
        setState(() {
          _onlyUrl = v;
          _stopLive(clear: true);
        });
        // 切换范围始终使用原始输入。联想也必须换源，不能继续显示上一个源的书。
        if (_keyword.isNotEmpty) {
          _search(_draft);
        } else {
          _scheduleLive(_draft);
        }
      },
    );
  }

  /// 已停用、切换类型或不再可搜索的书源按“全部来源”处理，避免页面显示旧源
  /// 名称、真正搜索却仍把失效地址传给 SourceRepo。
  String? get _effectiveOnlyUrl {
    final only = _onlyUrl;
    if (only == null) return null;
    final current = sources.sourceByUrl(only);
    final valid =
        current != null &&
        current.url == only &&
        current.enabled &&
        current.canSearch &&
        current.type == _kind &&
        (sources.adultUnlocked || !current.isAdult);
    return valid ? only : null;
  }

  static String _hostOf(String url) {
    final i = url.indexOf('://');
    final rest = i >= 0 ? url.substring(i + 3) : url;
    final j = rest.indexOf('/');
    return j >= 0 ? rest.substring(0, j) : rest;
  }

  /// 空闲态分两层：没点搜索框时看「大家都在搜 / 按分类找」；
  /// 点了搜索框（获得焦点）才看本机历史记录，两者不同时出现。
  Widget _idle(double topInset) {
    const scope = SearchScope.novel;
    final h = app.historyOf(scope);
    final bottom = PageChrome.bottomInsetOf(context);

    // 搜索框聚焦：只显示历史记录。
    if (_focus.hasFocus) {
      return ListView(
        padding: EdgeInsets.fromLTRB(20, topInset + 2, 20, bottom),
        children: [
          if (h.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 26),
              child: Center(child: Text('还没有搜索记录', style: T.caption)),
            )
          else
            SearchHistoryBoard(
              scope: scope,
              onPick: (k) {
                _controller.text = k;
                _search(k);
              },
              onChanged: () {
                if (mounted) setState(() {});
              },
            ),
        ],
      );
    }

    // 未聚焦：只显示热词与分类；没有任何历史时再补一段怎么用的提示。
    final hot = SearchHotPanel(
      onPick: (k) {
        _controller.text = k;
        _search(k);
      },
      onCategory: (c) => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => BrowseBooksPage(
            title: c.name,
            category: c,
            subtitle: '分类书库 · 共 ${c.count} 本',
          ),
        ),
      ),
    );
    if (h.isNotEmpty) {
      return ListView(
        padding: EdgeInsets.fromLTRB(0, topInset + 2, 0, bottom),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: hot,
          ),
        ],
      );
    }
    final n = _kind == MediaKind.comic
        ? manga.visibleSources.length
        : sources.enabledOf(_kind).length;
    return ListView(
      padding: EdgeInsets.only(top: topInset, bottom: bottom),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: hot,
        ),
        Padding(
          padding: const EdgeInsets.only(top: 18),
          child: EmptyHint(
            icon: switch (_kind) {
              MediaKind.comic => IosIcons.photo_library_outlined,
              MediaKind.audio => IosIcons.headphones_rounded,
              _ => IosIcons.travel_explore_rounded,
            },
            title: switch (_kind) {
              MediaKind.comic => '搜一部漫画试试',
              MediaKind.audio => '搜一个专辑试试',
              _ => '搜一个书名试试',
            },
            hint: n == 0
                ? _kind == MediaKind.comic
                      ? '还没有可用的漫画图源。\n'
                            '书城在「设置 → 漫画 → 漫画书城」，那里能搜索和看图；\n'
                            '也可以在「设置 → 书源管理」导入自定义漫画源。'
                      : _kind == MediaKind.audio
                      ? '还没有启用听书源。\n'
                            '去「设置 → 书源管理 → 音频」导入或开启一条。'
                      : '还没有启用小说源。\n去「设置 → 书源管理」开启，或导入 Legado 书源。'
                : null,
          ),
        ),
      ],
    );
  }

  List<String> _match(String q) {
    // 本地联想的来源：搜索历史 + 书架书名/作者 + 最近读过的书 +
    // 人人书库发现页书名与分类名。全部取自内存，不发任何网络请求。
    final hotTitles = <String>[];
    final cats = <String>[];
    for (final b in RenrenStore.instance.blocks) {
      for (final x in b.books) {
        hotTitles.add(x.name);
      }
    }
    for (final c in RenrenStore.instance.categories) {
      cats.add(c.name);
    }
    final recent = ReadingStats.instance.recentBooks().map((e) => e.key);
    return SourceRepo.rankSuggestions(
      q,
      // 与 `_idle` 同一栏：这一页两个分段共用一个历史。
      history: [...app.historyOf(SearchScope.novel), ...recent],
      shelf: app.shelf.map((it) => it.book),
      extraTitles: hotTitles,
      extraTerms: cats,
      limit: 10,
    );
  }

  /// 输入中的联想：先放真实书源里搜到的书（点名字直接进详情），
  /// 再放本地历史 / 书架命中，最后才是「搜索」动作。
  Widget _suggestions(String q, double topInset) {
    final list = _match(q);
    final live = _liveQuery == q ? _live : const <Book>[];
    return ListView(
      padding: EdgeInsets.only(
        top: topInset,
        bottom: PageChrome.bottomInsetOf(context),
      ),
      children: [
        if (live.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 6),
            child: Text('书源里找到', style: T.caption),
          ),
          for (final b in live)
            BookRow(
              book: b,
              // 与详情页封面共用 `book-cover:<id>`：点进去时 62×86 的小封面
              // 放大飞到详情页 92×128 的位子上。
              heroTag: 'book-cover:${b.id}',
              subtitle: [
                b.author.isEmpty ? '佚名' : b.author,
                b.sourceName,
              ].join(' · '),
              onTap: () {
                if (b.mediaType == MediaKind.audio) {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => ListenBookPage(
                        book: b,
                        source: sources.sourceByUrl(b.sourceUrl),
                      ),
                    ),
                  );
                  return;
                }
                unawaited(
                  prefetchHeroCover(context, b.coverUrl, kBookDetailCoverWidth),
                );
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => DetailPage(book: b, alternatives: [b]),
                  ),
                );
              },
            ),
          const SizedBox(height: 6),
        ],
        _sugRow('搜索「$q」', q, highlight: live.isEmpty),
        if (_liveLoading && live.isEmpty) _liveLoadingRow(),
        for (final s in list) _sugRow(s, s),
      ],
    );
  }

  Widget _liveLoadingRow() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
      child: Row(
        children: [
          const SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 11),
          Flexible(child: Text('正在查找匹配的书…', style: T.caption)),
        ],
      ),
    );
  }

  Widget _sugRow(String label, String value, {bool highlight = false}) {
    return Pressable(
      scale: 0.99,
      onTap: () {
        _controller.text = value;
        _search(value);
      },
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, 13, 20, 13),
        child: Row(
          children: [
            Icon(
              highlight ? IosIcons.search_rounded : IosIcons.history_rounded,
              size: 17,
              color: highlight ? AppColors.accent : AppColors.inkFaint,
            ),
            SizedBox(width: 11),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14.5,
                  color: highlight ? AppColors.ink : AppColors.inkSoft,
                  fontWeight: highlight ? FontWeight.w500 : FontWeight.w400,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _mangaBody(double topInset) {
    final bottom = PageChrome.bottomInsetOf(context);
    // 只有「还在搜且一条结果都没有」才铺骨架；先回来的图源已经带回结果
    // 就先把列表亮出来，搜索照旧在后台收尾。
    if (_searching && _mangaResults.isEmpty) {
      final cols = _mangaColumns();
      final secs = _startedAt == null
          ? 0.0
          : DateTime.now().difference(_startedAt!).inMilliseconds / 1000;
      final elapsed = secs >= 1 ? ' · ${secs.toStringAsFixed(1)}s' : '';
      return CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(16, topInset + 4, 16, 12),
              child: Wrap(
                spacing: Ios27Spacing.tight,
                runSpacing: Ios27Spacing.unit,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.7,
                      valueColor: AlwaysStoppedAnimation(AppColors.inkFaint),
                    ),
                  ),
                  Text('正在同时查找 $_total 个图源$elapsed…', style: T.caption),
                  if (_slow)
                    Text(
                      '部分图源响应较慢，找到后会立即显示',
                      style: T.caption.copyWith(color: AppColors.inkSoft),
                    ),
                ],
              ),
            ),
          ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, bottom),
            sliver: SliverGrid(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: cols,
                mainAxisSpacing: 14,
                crossAxisSpacing: 12,
                childAspectRatio: 0.52,
              ),
              delegate: SliverChildBuilderDelegate(
                (_, i) => TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0.35, end: 0.75),
                  duration: Duration(milliseconds: 700 + (i % 3) * 130),
                  curve: Curves.easeInOut,
                  builder: (_, v, child) => Opacity(opacity: v, child: child),
                  child: DecoratedBox(
                    decoration: ShapeDecoration(
                      color: AppColors.surfaceAlt,
                      shape: Ios27Radii.shape(Ios27Radii.sm),
                    ),
                  ),
                ),
                childCount: cols * 2,
              ),
            ),
          ),
        ],
      );
    }
    if (_mangaError != null) {
      return SearchFeedback(
        top: topInset,
        bottom: bottom,
        icon: IosIcons.wifi_off_rounded,
        title: _mangaError!,
        hint: _mangaErrorDetail ?? '换个图源或稍后再试',
        retry: () => _search(_draft),
      );
    }
    if (_mangaResults.isEmpty) {
      return SearchFeedback(
        top: topInset,
        bottom: bottom,
        icon: IosIcons.search_off_rounded,
        title: '没有找到漫画',
        hint: '换个关键词或图源再试。',
        retry: () => _search(_keyword),
        action: GhostButton(
          label: '让 AI 帮找',
          onTap: () => _openAi(preset: '帮我找一部漫画：$_keyword'),
        ),
      );
    }
    final cols = _mangaColumns();
    _mangaOrder.update(_mangaResults, _mangaSort, _mangaTimeOf);
    final sorted = _mangaOrder.sorted;
    final keys = _mangaOrder.keys;
    final keyIndex = _mangaOrder.indexByKey;
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(16, topInset + 4, 16, 6),
            child: SearchResultHeader(
              summary: _searching
                  ? '已找到 ${sorted.length} 部漫画 · 已查 $_done/$_total 个图源'
                  : '找到 ${sorted.length} 部漫画 · 已查 $_done 个图源',
              value: _mangaSort,
              allowHot: false,
              onChanged: (m) => setState(() => _sort = m),
            ),
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(16, 0, 16, bottom),
          sliver: SliverGrid(
            key: _mangaGridKey,
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: cols,
              mainAxisSpacing: 14,
              crossAxisSpacing: 12,
              childAspectRatio: 0.52,
            ),
            delegate: SliverChildBuilderDelegate(
              // 稳定键：流式阶段新结果插进来，已在屏上的卡片跟着键挪位置。
              // 只有头 12 格参与入场（与 StaggerItem.maybe 的默认一致），
              // 滚回来不重播；始终套着 StaggerItem 是为了让包装层在条目
              // 换位置时不增不减，封面状态不丢。
              (_, i) => StaggerItem(
                key: keys[i],
                index: i,
                group: 'search:manga:$_keyword',
                enabled: i < 12,
                child: _mangaCard(sorted[i]),
              ),
              childCount: sorted.length,
              findChildIndexCallback: (k) => keyIndex[k],
            ),
          ),
        ),
      ],
    );
  }

  Widget _mangaCard(MangaBrief b) {
    final src = manga.sources[b.sourceId];
    return Pressable(
      scale: 0.96,
      onTap: () {
        unawaited(prefetchHeroCover(context, b.cover, kMangaDetailCoverWidth));
        Navigator.of(context)
            .push(MaterialPageRoute(builder: (_) => MangaDetailPage(brief: b)));
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Hero(
              tag: 'manga-cover:${b.id}',
              flightShuttleBuilder: heroFlightCover,
              createRectTween: heroCoverRectTween('manga-cover:${b.id}'),
              child: ClipRRect(
                borderRadius: Ios27Radii.radius(Ios27Radii.sm),
                child: Cover(
                  url: b.cover,
                  title: b.title,
                  width: double.infinity,
                  height: double.infinity,
                  referer: src?.baseUrl,
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            b.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12.8, fontWeight: FontWeight.w600),
          ),
          Text(
            [
              if (b.latest.trim().isNotEmpty) b.latest.trim(),
              if (src != null) src.name,
            ].join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: T.caption,
          ),
        ],
      ),
    );
  }

  Widget _body(double topInset) {
    if (_kind == MediaKind.comic && _keyword.isNotEmpty) {
      return _mangaBody(topInset);
    }
    final typed = _controller.text.trim();
    if (_keyword.isEmpty) {
      if (typed.isNotEmpty) return _suggestions(typed, topInset);
      return _idle(topInset);
    }

    final groups = _results.sorted(_sort);
    final bottom = PageChrome.bottomInsetOf(context);
    if (groups.isEmpty) {
      // 首个来源返回前也必须给出明确反馈。以前这里把整块主体换成
      // `SizedBox.shrink()`，只剩顶部栏，用户会以为搜索没启动或页面卡死。
      // 进度行标明已查完多少个来源，等待卡片说明结果会陆续出现；同时用
      // 可滚动容器承托，大字体或横屏下不会被裁掉。
      if (_searching) {
        return ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.only(top: topInset, bottom: bottom + 20),
          children: [
            _statusRow(),
            SearchWaitingHint(keyword: _keyword, sourceCount: _total),
          ],
        );
      }
      final original = _relaxedFrom.isEmpty ? _keyword : _relaxedFrom;
      final incomplete = _failed > 0 || _totalTimedOut > 0 || _note != null;
      final unavailable = incomplete && _done == 0;
      final hint =
          _note ??
          (incomplete
              ? [
                  if (_failed > 0) '$_failed 个来源请求失败',
                  if (_totalTimedOut > 0) '$_totalTimedOut 个来源尚未返回',
                  '请检查网络或稍后重试。',
                ].join('，')
              : _relaxedFrom.isNotEmpty
              ? '已换成「$_keyword」再搜过一轮，仍然没有结果。'
              : '换个关键词，或在「设置 → 书源管理」开启更多来源。');
      return SearchFeedback(
        top: topInset,
        bottom: bottom,
        icon: unavailable
            ? IosIcons.wifi_off_rounded
            : IosIcons.search_off_rounded,
        title: unavailable ? '搜索未完成' : '没有找到「$original」',
        hint: hint,
        // 失败、超时、没跑起来，以及「全部来源都成功但没有命中」都给出
        // 可点的重试入口；重试复用 _search，按原词/原写法重跑一轮。
        retry: () => _search(original),
        action: GhostButton(
          label: '让 AI 帮找',
          onTap: () => _openAi(
            preset: _kind == MediaKind.audio
                ? '帮我找一个听书专辑：$original'
                : '帮我找一本书：$original',
          ),
        ),
      );
    }
    // 【v1.26.58】结果网格也挂同一根细滚动条：几十上百条结果时
    // 拖滑块比连着甩五六屏快得多。悬浮绘制，不吃列宽。
    return IosScrollbar(
      controller: _scroll,
      child: CustomScrollView(
        controller: _scroll,
        slivers: [
          SliverPadding(
            padding: EdgeInsets.only(top: topInset),
            sliver: SliverToBoxAdapter(child: _statusRow()),
          ),
          const SliverToBoxAdapter(child: SizedBox(height: 4)),
          // 【v1.26.35】结果从「一行一书」改成「3 列 × n 行」的封面网格
          // （用户要求）。
          //
          // 【v1.26.36】列数不能再写死 3。手机上「3 列」正好（格宽 ≈101），
          // 但平板的内容区是 720/1000 宽：3 列时格宽到 325，而格高由
          // `childAspectRatio` 定死为「格宽 / 0.58 ≈ 560」—— 封面被拉成一条
          // 瘦长竖条，比原来的列表还难看。现在按 `Layout.bookGridColumnsFor`
          // 用「一格至少 104 宽」反推列数：手机仍是 3，平板自然变 4～6 列。
          // 列数变了以后格宽回到 100~180 区间，`_searchCardAspect` 才是对的。
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            sliver: SliverGrid(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: _resultColumns(),
                mainAxisSpacing: 16,
                crossAxisSpacing: 12,
                // 封面 3:4 + 两行字（书名 + 作者）：格高 = 格宽 × 4/3 + 42。
                childAspectRatio: _searchCardAspect,
              ),
              delegate: SliverChildBuilderDelegate(
                // 【v1.32.6 修「下滑加载出来的封面加载完闪一下」】
                //
                // 以前每格包 `EnterIn`（`StaggerItem(track: false)`）：格子进出
                // 视口被回收、重建一次就重播一遍「淡入 + 上移」。下滑翻出新行
                // 时正好是「封面刚排队出图」的那几帧，入场动画又把它从 0 淡到
                // 1；已经渲染好、用户已经看到过的封面，滚回来还要再来一次。
                //
                // 现在用 `StaggerItem.maybe`：只有**头 12 格**参与入场（首屏
                // 才需要交代「这一页有哪些结果」），且记进 [StaggerRegistry]，
                // 回收重建不重播。后续加载出来的格子原样出现，闪动消失。
                (context, i) => StaggerItem.maybe(
                  index: i,
                  group: 'search:novel:$_keyword',
                  child: _bookCard(groups[i]),
                ),
                childCount: groups.length,
              ),
            ),
          ),
          SliverToBoxAdapter(child: SizedBox(height: bottom)),
        ],
      ),
    );
  }

  /// 内容区的实际宽度（估算）。
  ///
  /// `CustomScrollView` / `GridView` 内部拿不到内容区宽度（前者是无限高的
  /// 画布，后者只知道自己那层的约束），所以按「屏宽 − 两侧 16 内边距」
  /// 再受 [Layout.contentMaxWidthForSize] 夹一次 —— 和 `PageChrome` 对内容区做
  /// 的约束是同一套算术。**漫画分段必须用 dense 口径**，否则它按 1000 算列数、
  /// 实际只给 900，最后一列会被裁掉半个。
  double _contentWidth({bool dense = false}) {
    final screen = MediaQuery.sizeOf(context).width;
    final cap = Layout.contentMaxWidthForSize(
      MediaQuery.sizeOf(context),
      dense: dense,
    );
    return (cap == null ? screen : math.min(screen, cap)) - 32;
  }

  /// 当前内容宽度下该用几列（小说结果）。
  int _resultColumns() => Layout.bookGridColumnsFor(_contentWidth());

  /// 漫画分段的列数：同一套「至少 104 宽」的规矩，但按 dense 上限算宽度。
  ///
  /// 必须用 [Layout.gridColumnsForGaps]（计入 12dp 列间隙）：老的
  /// `gridColumnsFor` 在 8 列时会把每格算成 94 宽，而实际扣掉间隙只有 84，
  /// 最后一列会被裁掉半个。
  int _mangaColumns() => Layout.gridColumnsForGaps(
    _contentWidth(dense: true),
    minCell: 104,
    gap: 12,
    max: 8,
  );

  /// 书卡宽高比：封面 3:4 之上再留两行文字。
  ///
  /// 手机上格宽约 (360−32−24)/3 ≈ 101，格高 = 101/0.58 ≈ 174 ——
  /// 封面 134 + 书名 20 + 作者 18，正好。写 0.58 而不是按某个固定宽度算，
  /// 是因为平板格宽变大时比例不变，字与封面的间隙也不会变形。
  static const double _searchCardAspect = 0.58;

  /// 找书结果的一张书卡（三列网格用）。
  Widget _bookCard(BookGroup g) {
    final b = g.items.first;
    return Pressable(
      scale: 0.96,
      onTap: () {
        // 【v1.31.0】听书分段：结果是音频源的专辑，点开进播放页，
        // 不能走小说详情页 —— 那里整页围绕「正文文本 + 章节目录」，
        // 音频条目进去只会显示一个空的简介和对不上的目录。
        if (_kind == MediaKind.audio || b.mediaType == MediaKind.audio) {
          Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => ListenBookPage(
                book: b,
                source: sources.sourceByUrl(b.sourceUrl),
              ),
            ),
          );
          return;
        }
        unawaited(
          prefetchHeroCover(context, b.coverUrl, kBookDetailCoverWidth),
        );
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => DetailPage(book: b, alternatives: g.items),
          ),
        );
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Hero(
              // 与详情页封面配对：从卡片整块封面放大飞到 92×128。
              tag: 'book-cover:${b.id}',
              flightShuttleBuilder: heroFlightCover,
              createRectTween: heroCoverRectTween('book-cover:${b.id}'),
              child: ClipRRect(
                borderRadius: Ios27Radii.radius(Ios27Radii.sm),
                child: Cover(
                  url: b.coverUrl,
                  title: b.name,
                  width: double.infinity,
                  height: double.infinity,
                  referer: b.bookUrl,
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            b.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13,
              height: 1.25,
              fontWeight: FontWeight.w600,
              color: AppColors.ink,
            ),
          ),
          const SizedBox(height: 1),
          Text(
            [
              g.author.isEmpty ? '佚名' : g.author,
              if (g.items.any((e) => e.authorMatched)) '作者匹配',
              // 多个来源时装在同行右端，不占第二行高度
              if (g.items.length > 1) '${g.items.length} 源',
            ].join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: T.caption.copyWith(fontSize: 11.5),
          ),
        ],
      ),
    );
  }

  Widget _statusRow() {
    final secs = _startedAt == null
        ? 0
        : DateTime.now().difference(_startedAt!).inMilliseconds / 1000;

    if (!_searching && !_slow) {
      final unit = _kind == MediaKind.audio ? '个专辑' : '本书';
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SearchResultHeader(
              summary: '找到 ${_results.length} $unit · 已查 $_done 个来源',
              value: _sort,
              // 小说/听书：相关度（默认）+ 时间正序 + 时间倒序 + 热度评分。
              modes: SearchSortMode.values,
              onChanged: (m) => setState(() => _sort = m),
            ),
            if (_relaxedFrom.isNotEmpty || _totalTimedOut > 0 || _failed > 0)
              Text(
                [
                  if (_relaxedFrom.isNotEmpty) '已按「$_keyword」重搜',
                  if (_totalTimedOut > 0) '$_totalTimedOut 个来源未返回',
                  if (_failed > 0) '$_failed 个来源失败',
                ].join(' · '),
                style: T.caption,
              ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
          child: Row(
            children: [
              SizedBox(
                width: 11,
                height: 11,
                child: CircularProgressIndicator(
                  strokeWidth: 1.6,
                  valueColor: AlwaysStoppedAnimation(AppColors.inkFaint),
                ),
              ),
              SizedBox(width: 8),
              // 【v1.32.0 数字滚动】进度计数逐位滚。
              Flexible(
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    Text('正在搜索 ', style: T.caption),
                    RollingNumber(value: _done + _failed, style: T.caption),
                    Text('/', style: T.caption),
                    RollingNumber(value: _total, style: T.caption),
                    Text(' 个来源', style: T.caption),
                    if (secs >= 1)
                      Text(' · ${secs.toStringAsFixed(1)}s', style: T.caption),
                    // 停止按钮放在 Wrap 里：大字号时跟着进度文字一起折行，不挤爆 Row。
                    TextButton(
                      onPressed: _stopSearch,
                      style: TextButton.styleFrom(
                        foregroundColor: AppColors.accent,
                        minimumSize: const Size(48, 36),
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        visualDensity: VisualDensity.compact,
                      ),
                      child: Text(
                        '停止搜索',
                        style: T.caption.copyWith(
                          color: AppColors.accent,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        // 2.5s 后先提示耐心等待；过了 18s 阈值改成「仍在继续补全剩余来源」。
        AnimatedSize(
          duration: Motion.base,
          curve: Motion.easeOut,
          alignment: Alignment.topCenter,
          child: _slow
              ? Container(
                  margin: EdgeInsets.fromLTRB(20, 0, 20, 8),
                  padding: EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                  decoration: ShapeDecoration(
                    color: AppColors.surfaceAlt,
                    shape: Ios27Radii.shape(Ios27Radii.md),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        IosIcons.hourglass_bottom_rounded,
                        size: 16,
                        color: AppColors.inkSoft,
                      ),
                      SizedBox(width: 9),
                      Expanded(
                        child: Text(
                          _pastBudget ? '仍在继续搜索剩余来源，结果会陆续出现' : '搜索比较慢，请耐心等待',
                          style: TextStyle(
                            fontSize: 13,
                            height: 1.4,
                            color: AppColors.inkSoft,
                          ),
                        ),
                      ),
                    ],
                  ),
                )
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }
}

/// 搜索发起后、首个来源返回前的等待卡片。
///
/// 顶部状态行负责展示实时来源进度；这里补足大块空白，让用户明确知道搜索
/// 已经开始、结果会按到达顺序出现，而不是看到一个像卡死的空页面。
class SearchWaitingHint extends StatelessWidget {
  const SearchWaitingHint({
    super.key,
    required this.keyword,
    required this.sourceCount,
  });

  final String keyword;
  final int sourceCount;

  @override
  Widget build(BuildContext context) {
    final query = keyword.trim();
    final title = query.isEmpty ? '正在搜索' : '正在搜索「$query」';
    final hint = sourceCount > 0
        ? '结果会按书源陆续出现，先返回的先显示。'
        : '正在连接书源，找到后会立即显示在这里。';
    return Semantics(
      liveRegion: true,
      label: '$title。$hint',
      child: EmptyHint(
        icon: IosIcons.travel_explore_rounded,
        title: title,
        hint: hint,
      ),
    );
  }
}
