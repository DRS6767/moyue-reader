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
import '../manga/manga_source.dart' show MangaSource;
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
import 'manga/manga_search_page.dart' show MangaSearchPage;
import 'motion/rolling_number.dart';
import 'motion/stagger.dart';
import 'search_disclaimer.dart';
import 'search_history.dart';
import 'search_feedback.dart';
import 'search_merge.dart';
import 'search_result_index.dart';
import 'search_sort.dart';
import 'settings_page.dart' show SourcesPage;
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
  final _scroll = ScrollController(keepScrollOffset: false);
  SearchResultIndex _results = SearchResultIndex('');
  // 小说 / 听书：进度只刷新状态行；有书返回才刷新结果区（含状态行）。
  // 联想与漫画也只刷新各自的内容区，不重建输入框和筛选栏。
  // 排序仍放在构建时，同帧多批结果只需排一次。
  final _progressRevision = ValueNotifier<int>(0);
  final _resultsRevision = ValueNotifier<int>(0);
  StreamSubscription<SourceSearchResult>? _sub;
  String _draft = '';
  bool _composing = false;
  int _runId = 0;
  Future<void>? _disclaimer;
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
  bool _stopped = false;
  bool _noSources = false;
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
  bool _liveLoading = false;
  int _liveGen = 0;

  /// 漫画 / 进度两类内容区各自监听的刷新信号。
  ///
  /// 漫画搜索既会推进进度（`_progressRevision`：慢提示 / 计时），又会
  /// 流式吐出新结果（`_resultsRevision`），两个合并成一个监听省得嵌套。
  late final Listenable _mangaRevision = Listenable.merge([
    _progressRevision,
    _resultsRevision,
  ]);

  // 漫画模式：走内置图源，不再走通用「漫画类型书源」。
  List<MangaBrief> _mangaResults = const [];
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

  /// 漫画分段本次能搜的图源范围。
  ///
  /// 锁定单个图源时（[SearchPage.lockSingleSource] + 初始地址）只认那一个源，
  /// 并按 id 或站点根地址识别：初始标识可能是图源 id，也可能是管理页里
  /// 存下来的地址；锁定的源暂时不可见（如成人源未解锁）时列表为空，
  /// 由空态明确告知，不能悄悄退化成搜全部图源。
  ({List<MangaSource> options, MangaSource? selected}) get _mangaScope {
    final visible = manga.visibleSources
        .where((s) => s.canSearch)
        .toList(growable: false);
    MangaSource? find(String? raw) {
      final key = raw?.trim() ?? '';
      if (key.isEmpty) return null;
      for (final s in visible) {
        if (s.id == key) return s;
      }
      final normalized = key.endsWith('/')
          ? key.substring(0, key.length - 1)
          : key;
      for (final s in visible) {
        final base = s.baseUrl.endsWith('/')
            ? s.baseUrl.substring(0, s.baseUrl.length - 1)
            : s.baseUrl;
        if (base == normalized) return s;
      }
      return null;
    }

    if (_locked) {
      final locked = find(widget.initialOnlyUrl);
      if (locked == null) {
        return (options: const <MangaSource>[], selected: null);
      }
      return (options: <MangaSource>[locked], selected: locked);
    }
    return (options: visible, selected: find(_mangaSourceId));
  }

  @override
  void initState() {
    super.initState();
    _kind = widget.initialKind;
    _onlyUrl = widget.initialOnlyUrl;
    // 保留初始标识。锁定的图源暂不可见时，管理页恢复后仍能按 id / 地址找到它。
    if (_kind == MediaKind.comic) _mangaSourceId = _onlyUrl;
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
    _controller.removeListener(_onType);
    _focus.unfocus();
    _stopLive();
    _cancelRun();
    _progressRevision.dispose();
    _resultsRevision.dispose();
    _controller.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onFocusChanged() {
    // 搜索栏自己监听焦点。只有空输入时，正文才需要在历史和发现之间切换。
    if (mounted && _draft.isEmpty) setState(() {});
  }

  void _toTop() {
    if (_scroll.hasClients && _scroll.offset != 0) _scroll.jumpTo(0);
  }

  void _onType() {
    if (!mounted) return;
    final value = _controller.value;
    final q = value.text.trim();
    final composing =
        value.isComposingRangeValid && !value.composing.isCollapsed;
    // 光标移动不重搜。拼音预编辑要等上屏再联想；提交候选时文字可能原样
    // 不变，不能只比较 text。文本没有变化时（例如仅进入预编辑）绝不作废
    // 已经展示的结果页，否则候选上屏后原结果就回不来了。
    if (q == _draft && composing == _composing) return;
    _composing = composing;
    if (q != _draft) {
      _draft = q;
      _resetResults();
      _toTop();
    }
    _scheduleLive();
    setState(() {});
  }

  // 改词、退格删空、点叉、切范围和新一轮提交都作废上一轮，手动停止则保留结果。
  void _resetResults([String key = '']) {
    _cancelRun();
    if (_keyword.isNotEmpty || key.isNotEmpty) {
      _results = SearchResultIndex(key);
    }
    _keyword = key;
    _relaxedFrom = '';
    _mangaResults = const [];
    _startedAt = null;
    _stopped = false;
    _noSources = false;
    _done = _total = _failed = _totalTimedOut = 0;
    _note = null;
  }

  void _fill(String text, {bool selectAll = false}) {
    _controller.value = TextEditingValue(
      text: text,
      selection: TextSelection(
        baseOffset: selectAll ? 0 : text.length,
        extentOffset: text.length,
      ),
    );
  }

  void _pick(String text) {
    _fill(text);
    _search(text);
  }

  /// 清空按钮：无条件撤销旧结果与在线联想，并把焦点留在输入框。
  ///
  /// 组件在回调前已经执行了 `controller.clear()`；若原先草稿只有空格或
  /// 预编辑串，`_onType` 可能因 `q == _draft` 提前返回，所以这里再显式
  /// 清一次，保证旧结果 / 旧联想不会残留，焦点也不交给别的控件。
  void _clearInput() {
    _focus.requestFocus();
    _composing = false;
    _draft = '';
    _stopLive();
    _results = SearchResultIndex('');
    _resetResults();
    _toTop();
    if (mounted) setState(() {});
  }

  void _retry() => _search(_draft);

  void _changeScope(VoidCallback change) {
    // 只有已提交的词跟着范围复搜。输入中的草稿只换联想，不替用户提交。
    final repeat = _keyword.isNotEmpty && !_composing;
    _toTop();
    setState(() {
      change();
      _resetResults();
      if (!repeat) _scheduleLive();
    });
    if (repeat) _retry();
  }

  /// 从防抖开始就绑定这一轮，换源或 A → B → A 也不能复用旧回调。
  void _scheduleLive() {
    _stopLive();
    final q = _draft;
    if (_composing ||
        q.length < 2 ||
        _keyword.isNotEmpty ||
        _kind == MediaKind.comic) {
      return;
    }
    final gen = _liveGen;
    _liveTimer = Timer(const Duration(milliseconds: 450), () {
      if (!mounted || gen != _liveGen || _lockedSourceMissing) return;
      _runLive(q, gen);
    });
  }

  void _stopLive() {
    _liveGen++;
    _liveTimer?.cancel();
    _liveTimer = null;
    _liveStop?.cancel();
    _liveStop = null;
    _liveSub?.cancel();
    _liveSub = null;
    _liveLoading = false;
    _live.clear();
  }

  bool _active(int run) => mounted && run == _runId && _searching;

  /// 取消订阅，并让仍在等待首次提示、漫画请求或自动重搜的旧回调失效。
  void _cancelRun() {
    _runId++;
    _sub?.cancel();
    _endRun();
  }

  void _endRun() {
    _sub = null;
    _slowTimer?.cancel();
    _elapsedTimer?.cancel();
    _budgetTimer?.cancel();
    _hardTimer?.cancel();
    _searching = false;
    _slow = false;
    _pastBudget = false;
  }

  /// 停止只截断本轮，保留已经返回的书和计数。手动停止不归类为网络故障。
  void _stopSearch({bool timedOut = false}) {
    if (!_searching) return;
    _stopped = !timedOut;
    _totalTimedOut = math.max(0, _total - _done - _failed);
    _cancelRun();
    _notifyFinished();
  }

  void _notifyFinished() {
    // 已有书卡只把进度行换成排序栏；无结果时把等待页换成反馈页。
    if (_results.isNotEmpty) {
      _progressRevision.value++;
    } else {
      _resultsRevision.value++;
    }
  }

  void _startProgress(int run) {
    _slowTimer = Timer(const Duration(milliseconds: 2500), () {
      if (!_active(run)) return;
      _slow = true;
      _progressRevision.value++;
    });
    _elapsedTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!_active(run) || _mangaResults.isNotEmpty) {
        timer.cancel();
        return;
      }
      _progressRevision.value++;
    });
  }

  /// 漫画聚合搜索的流式进度：先回来的图源先上屏（性能卡 A1）。
  void _onMangaProgress(int gen, List<MangaBrief> list, int done, int total) {
    if (!_active(gen)) return;
    _done = done;
    _total = total;
    if (list.isEmpty && _mangaResults.isEmpty) {
      _progressRevision.value++;
      return;
    }
    _mangaAnchor.capture(_mangaGridKey, _mangaOrder);
    _mangaOrder.update(list, _mangaSort, _mangaTimeOf);
    _mangaResults = list;
    _resultsRevision.value++;
    _mangaAnchor.restore(_mangaGridKey, _mangaOrder);
  }

  /// 边打边出：只问权重最高的 8 个源（番茄打头），3 秒没新东西就收手。
  void _runLive(String q, int gen) {
    void finish() {
      if (!mounted || gen != _liveGen) return;
      _liveGen++;
      _liveStop?.cancel();
      _liveSub?.cancel();
      _liveSub = null;
      _liveLoading = false;
      _resultsRevision.value++;
    }

    _liveLoading = true;
    _resultsRevision.value++;
    _liveStop = Timer(const Duration(seconds: 3), finish);
    try {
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
              _live
                ..clear()
                ..addAll(merged);
              _resultsRevision.value++;
            },
            onError: (_) {},
            onDone: finish,
          );
    } catch (_) {
      // 联想启动失败不影响本地候选和正式搜索。
      finish();
    }
  }

  Future<void> _searchManga(String key, int run) async {
    final scope = _mangaScope;
    final src = scope.selected;
    _total = src == null ? scope.options.length : 1;
    if (_total == 0) {
      _noSources = true;
      _endRun();
      _notifyFinished();
      return;
    }
    _startProgress(run);
    try {
      final list = src == null
          ? await manga.searchAllLive(
              key,
              isLive: () => _active(run),
              onProgress: (partial, done, total) =>
                  _onMangaProgress(run, partial, done, total),
            )
          : await src.search(key).timeout(const Duration(seconds: 10));
      if (!_active(run)) return;
      _mangaResults = list;
      _done = _total;
    } catch (e) {
      if (!_active(run)) return;
      // 聚合无命中但有图源报错，也会抛异常；不能断言所有图源都失败了。
      // 未知类别的异常保留源站给出的具体说明（如「某某源搜索失败」）。
      _note = switch (e) {
        TimeoutException() ||
        MangaException(kind: MangaErrorKind.timeout) => '图源响应超时，请稍后重试。',
        MangaException(kind: MangaErrorKind.network) => '图源连接失败，请检查网络后重试。',
        MangaException(kind: MangaErrorKind.parse) => '暂时无法读取图源返回的内容。',
        MangaException(kind: MangaErrorKind.unknown, message: final m)
            when m.trim().isNotEmpty =>
          m.trim(),
        _ => '图源暂时无法完成搜索，请稍后重试。',
      };
    }
    _endRun();
    _notifyFinished();
  }

  Future<void> _search(String kw, {bool relaxed = false}) async {
    final key = kw.trim();
    if (key.isEmpty || _composing || (!relaxed && key != _draft)) return;
    _focus.unfocus();
    if (_searching && !relaxed && key == _keyword) return;
    _stopLive();
    _cancelRun();
    final run = _runId;
    // 首次告知还未关闭时的连续提交共用一次等待，只有最后一轮可以启动。
    // 弹窗失败不能卡死搜索，缓存也必须在这一轮结束后释放，避免之后复用
    // 一个已失败或已取消的 Future。
    final pending = _disclaimer ??= ensureSearchDisclaimer(context);
    try {
      await pending;
    } catch (e) {
      debugPrint('免责声明弹窗失败：$e');
    } finally {
      if (identical(_disclaimer, pending)) _disclaimer = null;
    }
    if (!mounted || run != _runId) return;
    // 【v1.26.36】整页只写 `novel` 那一栏（含漫画分段）——
    // 这一页对用户来说是「找书」一个地方，两个分段共用一个历史。
    // 独立的另一处是「漫画书城」页（它自己的 `comic` 栏）。
    // 【v1.30.6】降级重搜不再写历史：那是同一句话的两种写法，
    // 记两条等于把历史列表刷满重复项。
    if (!relaxed) app.addHistory(key, scope: SearchScope.novel);

    _toTop();
    setState(() {
      _keyword = key;
      _relaxedFrom = relaxed ? _draft : '';
      _results = SearchResultIndex(key);
      _mangaResults = const [];
      _searching = true;
      _stopped = false;
      _noSources = false;
      _done = 0;
      _failed = 0;
      _totalTimedOut = 0;
      _note = null;
      _total = 0;
      _startedAt = DateTime.now();
    });
    if (_kind == MediaKind.comic) {
      await _searchManga(key, run);
      return;
    }
    if (_lockedSourceMissing) {
      _noSources = true;
      _note = '锁定的$_sourceLabel当前不可用，请返回重新选择入口。';
      _endRun();
      _notifyFinished();
      return;
    }
    _startProgress(run);

    // 18 秒只是提示阈值：到点不取消整轮，只把慢提示换成「仍在继续搜索剩余
    // 来源，结果会陆续出现」。
    _budgetTimer = Timer(_searchBudget, () {
      if (!_active(run)) return;
      _pastBudget = true;
      _progressRevision.value++;
    });

    // 绝对兜底：正常路径走不到这里。每个源都会在单源超时（15s）或更早以
    // 成功 / 失败收尾，流在全部 targets 结算后自行 onDone；只有适配层真的
    // 卡死（连 timeout 都兜不住）时，才到点强制收口，把没回来的源记进
    // _totalTimedOut 交给状态行。
    _hardTimer = Timer(_searchHardBudget, () {
      if (_active(run)) _stopSearch(timedOut: true);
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
    // 取流或订阅时同步抛错也要收口，不能让用户一直等到硬超时。
    try {
      final stream = sources.search(
        key,
        kind: _kind,
        onlySource: _effectiveOnlyUrl,
        concurrency: 24,
        onTargetCount: (count) {
          if (!_active(run) || _total == count) return;
          _total = count;
          // 等待卡按来源数切换文案；无结果时它只监听 _resultsRevision。
          if (_results.length == 0) _resultsRevision.value++;
        },
      );
      _sub = stream.listen(
        (r) {
          if (!_active(run)) return;
          if (r.failed) {
            _failed++;
            _progressRevision.value++;
            return;
          }
          if (r.source == null) {
            // 没有启用的源 / 全在失败冷却里：收尾时在空态显示原因。
            _note = r.note ?? '当前没有可用来源，请稍后重试。';
            _noSources = sources.enabledOf(_kind).isEmpty;
            return;
          }
          _done++;
          if (r.books.isEmpty) {
            // 空批次无需重建合并索引，也不触发排序和书卡重建。
            _progressRevision.value++;
            return;
          }
          // 组数没变也可能更新首选来源、作者或排序键，不能只比较长度。
          _results.add(r.books);
          _resultsRevision.value++;
        },
        onError: (_) {
          if (!_active(run)) return;
          _failed++;
          _progressRevision.value++;
        },
        onDone: () {
          if (!_active(run)) return;
          _endRun();
          _notifyFinished();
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
              _note != null ||
              _done == 0 ||
              _total <= 0 ||
              _failed >= _total ||
              _totalTimedOut > 0) {
            return;
          }
          final alt = NovelQuery.variants(key)
              .where((v) => NovelQuery.norm(v) != NovelQuery.norm(key))
              .firstOrNull;
          if (alt == null) return;
          // 等旧流退出回调栈，切词、切源、停止都能作废这次复搜。
          scheduleMicrotask(() {
            if (mounted && run == _runId && key == _draft) {
              _search(alt, relaxed: true);
            }
          });
        },
      );
    } catch (e) {
      if (!_active(run)) return;
      debugPrint('聚合搜索启动失败：$e');
      _cancelRun();
      _note = '搜索暂时无法启动，请稍后重试。';
      _notifyFinished();
    }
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
    // 分段三档各两个汉字（字号 13）：每格至少容下两个字加内边距。
    final segWidth = math.max(180.0, 3 * (scale.scale(13) * 2 + 16));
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
                  child: Row(
                    children: [
                      Expanded(
                        child: GlasmioSearchBar(
                          controller: _controller,
                          focusNode: _focus,
                          hintText: switch (_kind) {
                            MediaKind.comic => '漫画名',
                            MediaKind.audio => '专辑名 / 主播',
                            _ => '书名 / 作者',
                          },
                          onSubmit: _search,
                          // 组件先 clear，退格与点叉共用 _onType；点叉再无条件撤销并交回焦点。
                          onClear: _clearInput,
                        ),
                      ),
                      if ((_draft.isNotEmpty || !_focus.hasFocus) &&
                          app.historyOf(SearchScope.novel).isNotEmpty)
                        _iconAction(
                          '搜索历史',
                          IosIcons.history_rounded,
                          _openHistory,
                        ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                  child: Row(
                    children: [
                      // 【v1.31.1】三档固定 180 宽（每档 60）：以前是 Flexible +
                      // 212 上限，漫画档多一个书城按钮时会被压窄、切档位时
                      // 整行宽度跟着跳。宽度写死后，切换只动指示胶囊。
                      if (_locked)
                        Flexible(
                          child: Text(
                            '仅搜当前$_sourceLabel',
                            style: T.caption,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        )
                      else
                        SizedBox(
                          // 三档等宽；大字号时跟着字宽放大，避免标签被裁切。
                          width: segWidth,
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
                              _changeScope(() {
                                _kind = k;
                                _onlyUrl = null;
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
      content: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(
          // 空输入时拖动历史列表不能使它因失焦而消失。
          keyboardDismissBehavior: _draft.isEmpty
              ? ScrollViewKeyboardDismissBehavior.manual
              : ScrollViewKeyboardDismissBehavior.onDrag,
        ),
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: _focus.unfocus,
          child: _body(topInset),
        ),
      ),
    );
  }

  Widget _iconAction(String label, IconData icon, VoidCallback action) =>
      Semantics(
        button: true,
        label: label,
        child: Pressable(
          onTap: action,
          child: SizedBox.square(
            dimension: Ios27Sizes.touchTarget,
            child: Icon(
              icon,
              size: Ios27Sizes.iconLg,
              color: AppColors.inkSoft,
            ),
          ),
        ),
      );

  /// 从结果页直接选历史，取消弹层不清空当前结果，也不打断搜索。
  Future<void> _openHistory() async {
    _focus.unfocus();
    final picked = await showIosSheet<String>(
      context,
      StatefulBuilder(
        builder: (sheet, refresh) => SingleChildScrollView(
          padding: const EdgeInsets.all(Ios27Spacing.cell),
          child: SearchHistoryBoard(
            scope: SearchScope.novel,
            onPick: (word) => Navigator.pop(sheet, word),
            onChanged: () {
              if (!sheet.mounted) return;
              if (app.historyOf(SearchScope.novel).isEmpty) {
                Navigator.maybePop(sheet);
              } else {
                refresh(() {});
              }
            },
          ),
        ),
      ),
    );
    if (!mounted) return;
    if (picked != null) {
      _pick(picked);
    } else {
      setState(() {});
    }
  }

  /// 文献库：检索 / 下载 / 阅读（PDF 等交给系统应用）
  void _openLit() {
    Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => const LitPage()));
  }

  /// 打开书源管理；返回后刷新空态（用户可能刚开启 / 导入了书源）。
  Future<void> _openSources() async {
    await Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => const SourcesPage()));
    if (mounted) setState(() {});
  }

  /// 打开漫画书城的图源管理；返回后刷新图源范围与空态。
  Future<void> _openMangaSources() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const MangaSearchPage(openSourceManager: true),
      ),
    );
    if (mounted) setState(() {});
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

  bool get _locked => widget.lockSingleSource && widget.initialOnlyUrl != null;
  bool get _lockedSourceMissing => _locked && _effectiveOnlyUrl == null;
  String get _sourceLabel => switch (_kind) {
    MediaKind.comic => '图源',
    MediaKind.audio => '听书源',
    _ => '书源',
  };

  void _selectSource(String? value) {
    if (_locked) return;
    if (_kind == MediaKind.comic) {
      if (value != _mangaSourceId) _changeScope(() => _mangaSourceId = value);
    } else if (value != _onlyUrl) {
      _changeScope(() => _onlyUrl = value);
    }
  }

  /// 书源选择入口：默认「全部书源」，点开是系统弹层里可上下滑动的源列表。
  Widget _sourcePicker() {
    if (_kind == MediaKind.comic) {
      final scope = _mangaScope;
      final selected = scope.selected;
      return AndroidSourcePicker(
        optionsBuilder: () => [
          for (final s in scope.options)
            AndroidSourceOption(
              id: s.id,
              name: s.name,
              subtitle: _hostOf(s.baseUrl),
            ),
        ],
        selected: selected?.id,
        selectedName:
            selected?.name ?? (_locked ? widget.initialSourceName : null),
        allLabel: _locked ? (widget.initialSourceName ?? '当前图源') : '全部图源',
        sourceLabel: '图源',
        showAllOption: !_locked,
        onChanged: _selectSource,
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
      onChanged: _selectSource,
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
    // 新设计下换词 / 清空都会立刻 _stopLive 清掉旧联想，_live 只属于当前
    // 草稿；仍校验一遍关键词为空且不在预编辑，避免任何过期内容露出来。
    final showLive = _keyword.isEmpty && !_composing && _draft == q;
    final live = showLive ? _live : const <Book>[];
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
        if (showLive && _liveLoading && live.isEmpty) _liveLoadingRow(),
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
        padding: EdgeInsets.fromLTRB(20, 14, 20, 14),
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
    if (_mangaResults.isEmpty) {
      if (_noSources) {
        return SearchFeedback(
          top: topInset,
          bottom: bottom,
          icon: IosIcons.photo_library_outlined,
          title: _locked ? '锁定的图源当前不可用' : '还没有可用的漫画图源',
          hint: _locked
              ? '请到「图源管理」确认该图源已启用，或返回重新选择入口。'
              : '请到「设置 → 漫画 → 漫画书城」启用或导入可搜索的图源。',
          retry: () => _search(_keyword),
          action: GhostButton(
            label: '图源管理',
            onTap: () => unawaited(_openMangaSources()),
          ),
        );
      }
      if (_note != null) {
        return SearchFeedback(
          top: topInset,
          bottom: bottom,
          icon: IosIcons.wifi_off_rounded,
          title: _note!,
          hint: '换个图源或稍后再试',
          retry: () => _search(_keyword),
          action: GhostButton(
            label: '图源管理',
            onTap: () => unawaited(_openMangaSources()),
          ),
        );
      }
      if (_stopped) {
        return SearchFeedback(
          top: topInset,
          bottom: bottom,
          icon: IosIcons.search_off_rounded,
          title: '已停止搜索',
          hint: _totalTimedOut > 0
              ? '$_totalTimedOut 个图源尚未返回，可以重新搜索。'
              : '可以重新搜索或换个图源再试。',
          retry: () => _search(_keyword),
          action: GhostButton(
            label: '图源管理',
            onTap: () => unawaited(_openMangaSources()),
          ),
        );
      }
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
      return ListenableBuilder(
        listenable: _mangaRevision,
        builder: (_, _) => _mangaBody(topInset),
      );
    }
    final typed = _controller.text.trim();
    if (_keyword.isEmpty) {
      if (typed.isNotEmpty) {
        return ListenableBuilder(
          listenable: _resultsRevision,
          builder: (_, _) => _suggestions(typed, topInset),
        );
      }
      return _idle(topInset);
    }

    final bottom = PageChrome.bottomInsetOf(context);
    return ListenableBuilder(
      listenable: _resultsRevision,
      builder: (_, _) => _bookResults(topInset, bottom),
    );
  }

  Widget _bookResults(double topInset, double bottom) {
    final groups = _results.sorted(_sort);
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
      if (_noSources) {
        final guide = _kind == MediaKind.audio
            ? '去「设置 → 书源管理 → 音频」导入或开启一条。'
            : '去「设置 → 书源管理」开启，或导入 Legado 书源。';
        return SearchFeedback(
          top: topInset,
          bottom: bottom,
          icon: IosIcons.library_books_outlined,
          title: _locked ? '锁定的$_sourceLabel当前不可用' : '还没有可用的$_sourceLabel',
          hint: _note == null ? guide : '$_note\n$guide',
          // 降级重搜时 _keyword 是变体写法，重试必须回到用户原词。
          retry: () => _search(original),
          action: GhostButton(
            label: _kind == MediaKind.audio ? '听书源管理' : '书源管理',
            onTap: () => unawaited(_openSources()),
          ),
        );
      }
      // 立即停止、还没有统计到任何未返回来源时，不要再套用「没有找到」
      // 的文案，直接说明是用户停下来的。
      if (_stopped && _failed == 0 && _totalTimedOut == 0 && _note == null) {
        return SearchFeedback(
          top: topInset,
          bottom: bottom,
          icon: IosIcons.search_off_rounded,
          title: '已停止搜索',
          hint: '还没有返回结果，可以重新搜索或换个关键词。',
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
      final incomplete = _failed > 0 || _totalTimedOut > 0 || _note != null;
      final unavailable = incomplete && _done == 0;
      final hint =
          _note ??
          (incomplete
              ? [
                  if (_stopped) '已停止搜索',
                  if (_failed > 0) '$_failed 个来源请求失败',
                  if (_totalTimedOut > 0) '$_totalTimedOut 个来源尚未返回',
                  if (!_stopped) '请检查网络或稍后重试。',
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
        title: unavailable ? '搜索未完成' : (_stopped ? '已停止搜索' : '没有找到「$original」'),
        hint: hint,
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

  Widget _statusRow() => ListenableBuilder(
    listenable: _progressRevision,
    builder: (_, _) => _buildStatusRow(),
  );

  Widget _buildStatusRow() {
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
                        minimumSize: const Size(48, 44),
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
