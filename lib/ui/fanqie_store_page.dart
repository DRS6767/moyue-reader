/// 番茄书城：榜单、分类、多类型搜索、登录状态与书架/进度/划线。
///
/// 登录/扫码/退出统一放在「账号管理」页，本页只展示登录状态与账号数据。
///
/// 小说结果复用现有 [DetailPage]；听书、漫画、短剧当前只展示元数据，
/// 不伪造播放、阅读或下载入口。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../core/ios27.dart';
import '../core/layout.dart';
import '../core/native.dart';
import '../core/theme.dart';
import '../data/fanqie_store_api.dart';
import '../main.dart';
import 'accounts_page.dart';
import 'detail_page.dart';
import 'ios27/components.dart';
import 'ios27/icons.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'widgets.dart';

class FanqieStorePage extends StatefulWidget {
  const FanqieStorePage({super.key, this.embedded = false});

  /// 嵌入式模式：由统一「书城」页承载，不画自己的 PageChrome / 返回键。
  final bool embedded;

  @override
  State<FanqieStorePage> createState() => _FanqieStorePageState();
}

class _FanqieStorePageState extends State<FanqieStorePage> {
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocus = FocusNode();

  // 非 final：初始化中途失败后「重试」会重新赋值，不能触发
  // LateInitializationError（late final 只允许赋值一次）。
  late FanqieStoreApi _api;
  bool _apiReady = false;
  String? _initError;

  int _tab = 0;
  Timer? _suggestTimer;
  int _searchSeq = 0;
  int _bookmarkLoadSeq = 0;

  // 榜单
  bool _maleLoading = true;
  bool _femaleLoading = true;
  bool _recentLoading = true;
  String? _maleError;
  String? _femaleError;
  String? _recentError;
  List<FanqieBookItem> _maleBooks = const <FanqieBookItem>[];
  List<FanqieBookItem> _femaleBooks = const <FanqieBookItem>[];
  List<FanqieBookItem> _recentBooks = const <FanqieBookItem>[];

  // 分类
  static const List<String> _categoryGroups = <String>[
    '男频',
    '女频',
    '出版',
    '听书',
  ];
  static const List<String> _categoryKeys = <String>[
    'male',
    'female',
    'publish',
    'audio',
  ];
  int _categoryGroup = 0;
  String _categoryId = '';
  String _categoryDesc = '';
  bool _categoryLoading = true;
  bool _categoryBooksLoading = false;
  int _categorySeq = 0;
  String? _categoryError;
  Map<String, List<FanqieCategory>> _categories =
      <String, List<FanqieCategory>>{};
  List<FanqieBookItem> _categoryBooks = const <FanqieBookItem>[];

  // 搜索
  int _searchType = 3;
  String _query = '';
  String _lastSubmittedQuery = '';
  bool _searching = false;
  bool _loadingMore = false;
  bool _loadMoreError = false;
  bool _hasSearched = false;
  String? _searchError;
  List<String> _hotWords = const <String>[];
  List<String> _suggestions = const <String>[];
  List<FanqieBookItem> _results = const <FanqieBookItem>[];
  String _cursor = '';
  int _offset = 0;
  bool _hasMore = false;

  // 账号（登录/扫码/退出统一到 AccountsPage；这里只读本地登录态与账号数据）
  bool _loggedIn = false;
  bool _sessionExpired = false;
  String? _shelfError;
  String? _summaryError;
  bool _shelfLoading = false;
  bool _summaryLoading = false;
  List<FanqieShelfBook> _shelf = const <FanqieShelfBook>[];
  List<FanqieReadingProgress> _progress =
      const <FanqieReadingProgress>[];
  List<FanqieBookmarkSummary> _summaries =
      const <FanqieBookmarkSummary>[];
  final Set<String> _expandedBookmarks = <String>{};
  final Map<String, FanqiePagedList<FanqieBookmark>> _bookmarkPages =
      <String, FanqiePagedList<FanqieBookmark>>{};
  final Map<String, bool> _bookmarkLoading = <String, bool>{};
  final Map<String, String> _bookmarkErrors = <String, String>{};

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _searchController.addListener(_onSearchChanged);
    _initialize();
  }

  @override
  void dispose() {
    _suggestTimer?.cancel();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _searchController.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  Future<void> _initialize() async {
    try {
      final filesDir = await Native.filesDir();
      _api = FanqieStoreApi(
        tabSearcher: (
          String keyword, {
          int tabType = 3,
          int offset = 0,
          String? cursor,
          int count = 20,
        }) {
          return fanqieRepo.client.searchTabRaw(
            keyword,
            tabType: tabType,
            offset: offset,
            cursor: cursor,
            count: count,
          );
        },
        accountFile: File('$filesDir${Platform.pathSeparator}fanqie_account.json'),
      );
      _loggedIn = await _api.restoreSession();
      if (!mounted) return;
      setState(() {
        _apiReady = true;
      });
      unawaited(_loadRanks());
      unawaited(_loadHotWords());
      unawaited(_loadCategories());
      if (_loggedIn) unawaited(_loadAccount());
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _initError = '$e';
        _apiReady = true;
      });
    }
  }

  Future<void> _retryInit() async {
    setState(() {
      _initError = null;
      _apiReady = false;
    });
    await _initialize();
  }

  void _onScroll() {
    if (_tab != 2 || !_hasMore || _loadingMore || _loadMoreError || _searching) {
      return;
    }
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (pos.pixels >= pos.maxScrollExtent - 280) {
      unawaited(_loadMoreResults());
    }
  }

  // ---------------------------------------------------------------------------
  // 榜单与分类
  // ---------------------------------------------------------------------------

  Future<void> _loadHotWords() async {
    try {
      final items = await _api.hotWords();
      if (!mounted) return;
      setState(() {
        _hotWords = items
            .map((e) => e.name)
            .where((e) => e.isNotEmpty)
            .take(12)
            .toList();
      });
    } catch (_) {
      // 热搜失败时搜索框仍可使用，静默保留空态。
    }
  }

  Future<void> _loadRanks() async {
    setState(() {
      _maleLoading = true;
      _femaleLoading = true;
      _recentLoading = true;
      _maleError = null;
      _femaleError = null;
      _recentError = null;
    });
    await Future.wait<void>([
      _loadRank(
        gender: 0,
        loading: (v) => _maleLoading = v,
        error: (v) => _maleError = v,
        data: (v) => _maleBooks = v,
      ),
      _loadRank(
        gender: 1,
        loading: (v) => _femaleLoading = v,
        error: (v) => _femaleError = v,
        data: (v) => _femaleBooks = v,
      ),
      _loadRecent(),
    ]);
  }

  Future<void> _loadRank({
    required int gender,
    required void Function(bool) loading,
    required void Function(String?) error,
    required void Function(List<FanqieBookItem>) data,
  }) async {
    try {
      final items = await _api.rankRecommend(gender);
      if (!mounted) return;
      setState(() {
        loading(false);
        data(items);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        loading(false);
        error(_errorText(e));
      });
    }
  }

  Future<void> _loadRecent() async {
    try {
      final items = await _api.recentUpdates();
      if (!mounted) return;
      setState(() {
        _recentLoading = false;
        _recentBooks = items;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _recentLoading = false;
        _recentError = _errorText(e);
      });
    }
  }

  Future<void> _loadCategories() async {
    setState(() {
      _categoryLoading = true;
      _categoryError = null;
    });
    try {
      final groups = await _api.categories();
      if (!mounted) return;
      final firstId = groups[_categoryKeys[_categoryGroup]]
              ?.firstWhere(
                (c) => c.id.isNotEmpty,
                orElse: () => const FanqieCategory(id: '', name: ''),
              )
              .id ??
          '';
      setState(() {
        _categories = groups;
        _categoryLoading = false;
        _categoryId = firstId;
      });
      if (firstId.isNotEmpty) await _loadCategoryBooks(firstId);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _categoryLoading = false;
        _categoryError = _errorText(e);
      });
    }
  }

  Future<void> _selectCategoryGroup(int index) async {
    if (index == _categoryGroup) return;
    final id = _categories[_categoryKeys[index]]
            ?.firstWhere(
              (c) => c.id.isNotEmpty,
              orElse: () => const FanqieCategory(id: '', name: ''),
            )
            .id ??
        '';
    setState(() {
      _categoryGroup = index;
      _categoryId = id;
      _categoryBooks = const <FanqieBookItem>[];
      _categoryDesc = '';
    });
    if (id.isNotEmpty) await _loadCategoryBooks(id);
  }

  Future<void> _selectCategory(FanqieCategory category) async {
    if (category.id == _categoryId) return;
    setState(() {
      _categoryId = category.id;
      _categoryBooks = const <FanqieBookItem>[];
      _categoryDesc = '';
    });
    await _loadCategoryBooks(category.id);
  }

  Future<void> _loadCategoryBooks(String id) async {
    final seq = ++_categorySeq;
    if (id.isEmpty) return;
    setState(() {
      _categoryBooksLoading = true;
      _categoryError = null;
    });
    try {
      final page = await _api.categoryBooks(id);
      if (!mounted || seq != _categorySeq) return;
      setState(() {
        _categoryBooksLoading = false;
        _categoryBooks = page.books;
        _categoryDesc = page.description;
      });
    } catch (e) {
      if (!mounted || seq != _categorySeq) return;
      setState(() {
        _categoryBooksLoading = false;
        _categoryError = _errorText(e);
      });
    }
  }

  // ---------------------------------------------------------------------------
  // 搜索
  // ---------------------------------------------------------------------------

  void _onSearchChanged() {
    final text = _searchController.text.trim();
    _query = text;
    _suggestTimer?.cancel();
    if (text.isEmpty) {
      setState(() {
        _suggestions = const <String>[];
        _hasSearched = false;
      });
      return;
    }
    // 已搜索后继续改关键词：切回联想态，否则用户只能看到上一次的结果。
    if (_hasSearched && text != _lastSubmittedQuery) {
      setState(() {
        _hasSearched = false;
        _suggestions = const <String>[];
      });
    } else if (!_hasSearched) {
      setState(() {});
    }
    _suggestTimer = Timer(const Duration(milliseconds: 280), () async {
      final seq = _searchSeq;
      try {
        final items = await _api.suggestions(text);
        if (!mounted || seq != _searchSeq || _query != text) return;
        setState(() {
          _suggestions = items
              .map((e) => e.name)
              .where((e) => e.isNotEmpty)
              .toSet()
              .take(12)
              .toList();
        });
      } catch (_) {
        if (mounted) setState(() => _suggestions = const <String>[]);
      }
    });
  }

  Future<void> _submitSearch([String? keyword]) async {
    final q = (keyword ?? _searchController.text).trim();
    if (_searching && q == _lastSubmittedQuery) return;
    if (q.isEmpty) return;
    _suggestTimer?.cancel();
    _searchController.text = q;
    _searchController.selection =
        TextSelection(baseOffset: q.length, extentOffset: q.length);
    _searchFocus.unfocus();
    setState(() {
      _query = q;
      _lastSubmittedQuery = q;
      _suggestions = const <String>[];
      _hasSearched = true;
      _searching = true;
      _searchError = null;
      _loadMoreError = false;
      _results = const <FanqieBookItem>[];
      _cursor = '';
      _offset = 0;
      _hasMore = false;
    });
    // 上面改控制器文本会触发 _onSearchChanged 重新排一个联想定时器，
    // 提交搜索后不应再打联想接口。
    _suggestTimer?.cancel();
    await _searchPage(offset: 0, cursor: null, replace: true);
  }

  Future<void> _loadMoreResults() async {
    if (!_hasMore || _loadingMore || _searching) return;
    setState(() {
      _loadingMore = true;
      _loadMoreError = false;
    });
    await _searchPage(offset: _offset, cursor: _cursor, replace: false);
  }

  Future<void> _searchPage({
    required int offset,
    required String? cursor,
    required bool replace,
  }) async {
    final seq = ++_searchSeq;
    try {
      final page = await _api.searchByType(
        _query,
        tabType: _searchType,
        offset: offset,
        cursor: cursor?.isNotEmpty == true ? cursor : null,
      );
      if (!mounted || seq != _searchSeq) return;
      setState(() {
        _results = replace
            ? page.items
            : <FanqieBookItem>[..._results, ...page.items];
        _cursor = page.cursor;
        _offset = page.offset == 0 ? offset + page.items.length : page.offset;
        _hasMore = page.hasMore;
        _searching = false;
        _loadingMore = false;
        _loadMoreError = false;
        _searchError = null;
      });
    } catch (e) {
      if (!mounted || seq != _searchSeq) return;
      setState(() {
        _searching = false;
        _loadingMore = false;
        _loadMoreError = !replace;
        _searchError = _errorText(e);
      });
    }
  }

  Future<void> _switchSearchType(int type) async {
    if (type == _searchType) return;
    setState(() {
      _searchSeq++;
      _loadingMore = false;
      _searching = false;
      _searchType = type;
      _results = const <FanqieBookItem>[];
      _cursor = '';
      _offset = 0;
      _hasMore = false;
      _loadMoreError = false;
      _searchError = null;
      _hasSearched = _lastSubmittedQuery.isNotEmpty;
    });
    if (_lastSubmittedQuery.isNotEmpty) {
      await _submitSearch(_lastSubmittedQuery);
    }
  }

  // ---------------------------------------------------------------------------
  // 账号
  // ---------------------------------------------------------------------------

  Future<void> _switchTab(int index) async {
    setState(() => _tab = index);
    if (index == 3) {
      if (!_loggedIn) {
        await _refreshSession();
      } else if (!_shelfLoading &&
          _shelf.isEmpty &&
          _shelfError == null) {
        unawaited(_loadShelf());
      }
    }
  }

  /// 从「账号管理」页返回后重新读取本机 Cookie 会话。
  Future<void> _refreshSession() async {
    if (!_apiReady) return;
    bool ok;
    try {
      ok = await _api.restoreSession();
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    setState(() {
      _loggedIn = ok;
      if (ok) _sessionExpired = false;
      if (!ok) {
        _shelf = const <FanqieShelfBook>[];
        _progress = const <FanqieReadingProgress>[];
        _summaries = const <FanqieBookmarkSummary>[];
        _bookmarkPages.clear();
        _expandedBookmarks.clear();
      }
    });
    if (ok) await _loadAccount();
  }

  /// 打开统一的「账号管理」页（番茄扫码/退出都在那里）。
  Future<void> _openAccounts() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const AccountsPage(focus: 'fanqie'),
      ),
    );
    if (!mounted) return;
    await _refreshSession();
  }

  Future<void> _loadAccount() async {
    setState(() {
      _shelfError = null;
      _summaryError = null;
    });
    await Future.wait<void>([
      _loadShelf(),
      _loadBookmarkSummaries(),
    ]);
  }

  Future<void> _loadShelf() async {
    setState(() {
      _shelfLoading = true;
      _shelfError = null;
    });
    try {
      final progress = await _api.getProgress();
      final shelf = await _api.getShelf();
      final detailed = await _api.getBookDetails(
        shelf,
        progress: progress,
      );
      if (!mounted) return;
      setState(() {
        _progress = progress;
        _shelf = detailed;
        _shelfLoading = false;
      });
    } on FanqieAuthException {
      await _handleAuthExpired();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _shelfLoading = false;
        _shelfError = _errorText(e);
      });
    }
  }

  Future<void> _loadBookmarkSummaries() async {
    setState(() {
      _summaryLoading = true;
      _summaryError = null;
    });
    try {
      final page = await _api.getBookmarkSummaries();
      if (!mounted) return;
      setState(() {
        _summaries = page.items;
        _summaryLoading = false;
      });
    } on FanqieAuthException {
      await _handleAuthExpired();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _summaryLoading = false;
        _summaryError = _errorText(e);
      });
    }
  }

  Future<void> _handleAuthExpired() async {
    if (!mounted) return;
    setState(() {
      _loggedIn = false;
      _sessionExpired = true;
      _shelfLoading = false;
      _summaryLoading = false;
      _shelf = const <FanqieShelfBook>[];
      _progress = const <FanqieReadingProgress>[];
      _summaries = const <FanqieBookmarkSummary>[];
      _bookmarkPages.clear();
      _expandedBookmarks.clear();
    });
  }

  Future<void> _toggleBookmarks(FanqieBookmarkSummary summary) async {
    final id = summary.bookId;
    if (_expandedBookmarks.contains(id)) {
      setState(() => _expandedBookmarks.remove(id));
      return;
    }
    setState(() {
      _expandedBookmarks.add(id);
      _bookmarkLoading[id] = true;
      _bookmarkErrors.remove(id);
    });
    final seq = ++_bookmarkLoadSeq;
    try {
      final existing = _bookmarkPages[id];
      final page = await _api.getBookmarks(
        id,
        offset: existing?.nextOffset ?? 0,
        nextId: existing?.nextId ?? '0',
      );
      if (!mounted || seq != _bookmarkLoadSeq) return;
      setState(() {
        _bookmarkPages[id] = existing == null
            ? page
            : FanqiePagedList<FanqieBookmark>(
                items: <FanqieBookmark>[...existing.items, ...page.items],
                hasMore: page.hasMore,
                nextOffset: page.nextOffset,
                nextId: page.nextId,
              );
        _bookmarkLoading[id] = false;
      });
    } catch (e) {
      if (!mounted || seq != _bookmarkLoadSeq) return;
      setState(() {
        _bookmarkLoading[id] = false;
        _bookmarkErrors[id] = _errorText(e);
      });
    }
  }

  Future<void> _loadMoreBookmarks(FanqieBookmarkSummary summary) async {
    final id = summary.bookId;
    final existing = _bookmarkPages[id];
    if (existing == null || !existing.hasMore || _bookmarkLoading[id] == true) {
      return;
    }
    await _toggleBookmarks(summary);
  }

  // ---------------------------------------------------------------------------
  // 跳转
  // ---------------------------------------------------------------------------

  void _openFanqieBook(FanqieBookItem item) {
    if (item.id.isEmpty) {
      showSheet<void>(
        context,
        _MetaSheet(
          title: item.name,
          author: item.author,
          cover: item.cover,
          category: item.category,
          intro: item.intro,
          meta: <String>[
            if (item.lastChapter.isNotEmpty) item.lastChapter,
            if (item.wordCountText.isNotEmpty) item.wordCountText,
            if (item.statusText.isNotEmpty) item.statusText,
          ].join(' · '),
        ),
      );
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DetailPage(book: item.toBook()),
      ),
    );
  }

  void _openShelfBook(FanqieShelfBook book) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DetailPage(book: book.toBook()),
      ),
    );
  }

  void _openMetadata(FanqieBookItem item, int type) {
    showSheet<void>(
      context,
      _MetaSheet(
        title: item.name,
        author: item.author,
        cover: item.cover,
        category: '${_searchTypeLabel(type)}${item.category.isEmpty ? '' : ' · ${item.category}'}',
        intro: item.intro,
        meta: <String>[
          if (item.lastChapter.isNotEmpty) item.lastChapter,
          if (item.wordCountText.isNotEmpty) item.wordCountText,
          if (item.statusText.isNotEmpty) item.statusText,
        ].join(' · '),
      ),
    );
  }

  String _searchTypeLabel(int type) {
    switch (type) {
      case 2:
        return '听书';
      case 8:
        return '漫画';
      case 11:
        return '短剧';
      default:
        return '小说';
    }
  }

  String _errorText(Object error) {
    final text = '$error';
    return text
        .replaceAll('FanqieApiException(', '')
        .replaceAll('FanqieAuthException(', '')
        .replaceAll('FanqieFormatException(', '')
        .replaceAll(')', '');
  }

  String _formatTime(int seconds) {
    if (seconds <= 0) return '';
    final ms = seconds > 1000000000000 ? seconds : seconds * 1000;
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int v) => v.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)}';
  }

  // ---------------------------------------------------------------------------
  // 页面骨架
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final side = tabletSideInset(context);
    final searchH = _tab == 2 ? 42.0 : 0.0;
    final headerHeight =
        (widget.embedded ? 0.0 : 52.0) + 8 + searchH + 8 + 38 + 10;
    final topInset = widget.embedded
        ? 0.0
        : PageChrome.topInsetOf(context, headerHeight);

    final header = Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (!widget.embedded)
          SizedBox(
            height: 52,
            child: Row(
              children: <Widget>[
                const NavBack(),
                const SizedBox(width: 4),
                Expanded(
                  child: Text('番茄书城', style: T.title),
                ),
                if (_tab == 0 || _tab == 1 || _tab == 3)
                  IconButton(
                    tooltip: '刷新',
                    onPressed: _refreshCurrent,
                    icon: const Icon(IosIcons.refresh_rounded, size: 21),
                    color: AppColors.inkSoft,
                  ),
              ],
            ),
          ),
        if (_tab == 2)
          Padding(
            padding: EdgeInsets.fromLTRB(16 + side, 0, 16 + side, 8),
            child: _buildSearchField(),
          ),
        Padding(
          padding: EdgeInsets.fromLTRB(16 + side, 0, 16 + side, 10),
          child: IosSegmented<int>(
            values: const <int>[0, 1, 2, 3],
            groupValue: _tab,
            label: (i) => const <String>['榜单', '分类', '搜索', '我的'][i],
            onChanged: _switchTab,
          ),
        ),
      ],
    );

    final body = !_apiReady
        ? Padding(
            padding: EdgeInsets.only(top: topInset + 80),
            child: const Center(child: CircularProgressIndicator()),
          )
        : _initError != null
            ? ListView(
                padding: EdgeInsets.fromLTRB(
                  16 + side,
                  topInset + 40,
                  16 + side,
                  32,
                ),
                children: <Widget>[
                  EmptyHint(
                    icon: IosIcons.cloud_off_rounded,
                    title: '番茄书城初始化失败',
                    hint: _initError,
                    action: GhostButton(
                      label: '重试',
                      icon: IosIcons.refresh_rounded,
                      onTap: _retryInit,
                    ),
                  ),
                ],
              )
            : RefreshIndicator(
                color: AppColors.accent,
                onRefresh: _refreshCurrent,
                child: _buildCurrentContent(side, topInset),
              );

    if (widget.embedded) {
      return Column(
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: header,
          ),
          Expanded(child: body),
        ],
      );
    }

    return PageChrome(
      headerHeight: headerHeight,
      background: AppColors.bg,
      contentMaxWidth: Layout.contentMaxWidthForSize(
        MediaQuery.sizeOf(context),
        dense: true,
      ),
      scrollController: _scrollController,
      header: header,
      content: body,
    );
  }

  Future<void> _refreshCurrent() async {
    if (_tab == 0) {
      await Future.wait<void>([
        _loadRanks(),
        _loadHotWords(),
      ]);
    } else if (_tab == 1) {
      await _loadCategories();
    } else if (_tab == 2) {
      if (_lastSubmittedQuery.isNotEmpty) {
        await _submitSearch(_lastSubmittedQuery);
      }
    } else {
      await _refreshSession();
    }
  }

  Widget _buildSearchField() {
    return Container(
      height: 42,
      decoration: BoxDecoration(
        color: AppColors.surfaceAlt,
        borderRadius: Ios27Radii.radius(14),
        border: Border.all(
          color: AppColors.line.withValues(alpha: 0.45),
        ),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: <Widget>[
          Icon(IosIcons.search_rounded, size: 19, color: AppColors.inkFaint),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: _searchController,
              focusNode: _searchFocus,
              textInputAction: TextInputAction.search,
              onSubmitted: _submitSearch,
              style: T.body.copyWith(fontSize: 14),
              decoration: InputDecoration(
                isDense: true,
                filled: false,
                border: InputBorder.none,
                focusedBorder: InputBorder.none,
                enabledBorder: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                hintText: '小说 / 听书 / 漫画 / 短剧',
                hintStyle: T.caption.copyWith(fontSize: 14),
                contentPadding: const EdgeInsets.symmetric(vertical: 10),
              ),
            ),
          ),
          if (_query.isNotEmpty)
            Pressable(
              onTap: () {
                _searchController.clear();
                _searchFocus.requestFocus();
              },
              child: Icon(
                IosIcons.cancel_rounded,
                size: 18,
                color: AppColors.inkFaint,
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildCurrentContent(double side, double topInset) {
    final padding = EdgeInsets.fromLTRB(
      16 + side,
      topInset + 6,
      16 + side,
      34,
    );
    switch (_tab) {
      case 0:
        return ListView(
          controller: _scrollController,
          physics: const AlwaysScrollableScrollPhysics(),
          padding: padding,
          children: <Widget>[
            _rankSection(
              title: '男频推荐',
              loading: _maleLoading,
              error: _maleError,
              books: _maleBooks,
              onRetry: _loadRanks,
            ),
            const SizedBox(height: 22),
            _rankSection(
              title: '女频推荐',
              loading: _femaleLoading,
              error: _femaleError,
              books: _femaleBooks,
              onRetry: _loadRanks,
            ),
            const SizedBox(height: 22),
            _recentSection(),
          ],
        );
      case 1:
        return ListView(
          controller: _scrollController,
          physics: const AlwaysScrollableScrollPhysics(),
          padding: padding,
          children: <Widget>[
            _categoryGroupBar(),
            const SizedBox(height: 14),
            if (_categoryLoading)
              const _LoadingBox(height: 120)
            else if (_categoryError != null)
              EmptyHint(
                icon: IosIcons.error_outline_rounded,
                title: '分类加载失败',
                hint: _categoryError,
                action: GhostButton(
                  label: '重试',
                  onTap: _loadCategories,
                ),
              )
            else ...<Widget>[
              _categoryChips(),
              const SizedBox(height: 16),
              if (_categoryDesc.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text(_categoryDesc, style: T.caption),
                ),
              if (_categoryBooksLoading)
                const _LoadingBox(height: 180)
              else if (_categoryError != null)
                EmptyHint(
                  icon: IosIcons.error_outline_rounded,
                  title: '分类书单加载失败',
                  hint: _categoryError,
                  action: GhostButton(
                    label: '重试',
                    onTap: () => _loadCategoryBooks(_categoryId),
                  ),
                )
              else if (_categoryBooks.isEmpty)
                const EmptyHint(
                  icon: IosIcons.menu_book_outlined,
                  title: '该分类暂时没有书单',
                  hint: '番茄分类接口当前不支持翻页，换个分类试试。',
                )
              else
                _BookGrid(
                  books: _categoryBooks,
                  onTap: _openFanqieBook,
                ),
            ],
          ],
        );
      case 2:
        return ListView(
          controller: _scrollController,
          physics: const AlwaysScrollableScrollPhysics(),
          padding: padding,
          children: <Widget>[
            _searchTypeBar(),
            const SizedBox(height: 14),
            if (!_hasSearched) _searchSuggestions() else _searchResults(),
          ],
        );
      default:
        return ListView(
          controller: _scrollController,
          physics: const AlwaysScrollableScrollPhysics(),
          padding: padding,
          children: <Widget>[
            if (!_loggedIn) _loginCard() else _accountHeader(),
            if (_loggedIn) ...<Widget>[
              const SizedBox(height: 22),
              _shelfSection(),
              const SizedBox(height: 22),
              _progressSection(),
              const SizedBox(height: 22),
              _bookmarkSection(),
            ],
          ],
        );
    }
  }

  // ---------------------------------------------------------------------------
  // 榜单组件
  // ---------------------------------------------------------------------------

  Widget _rankSection({
    required String title,
    required bool loading,
    required String? error,
    required List<FanqieBookItem> books,
    required VoidCallback onRetry,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _sectionTitle(title),
        const SizedBox(height: 12),
        if (loading)
          const _LoadingBox(height: 178)
        else if (error != null)
          EmptyHint(
            icon: IosIcons.error_outline_rounded,
            title: '加载失败',
            hint: error,
            action: GhostButton(label: '重试', onTap: onRetry),
          )
        else if (books.isEmpty)
          const EmptyHint(
            icon: IosIcons.menu_book_outlined,
            title: '暂无榜单数据',
          )
        else
          SizedBox(
            height: 184,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: books.length,
              separatorBuilder: (_, _) => const SizedBox(width: 12),
              itemBuilder: (context, index) {
                final book = books[index];
                return _BookCard(
                  book: book,
                  width: 92,
                  onTap: () => _openFanqieBook(book),
                );
              },
            ),
          ),
      ],
    );
  }

  Widget _recentSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _sectionTitle('最近更新'),
        const SizedBox(height: 12),
        if (_recentLoading)
          const _LoadingBox(height: 220)
        else if (_recentError != null)
          EmptyHint(
            icon: IosIcons.error_outline_rounded,
            title: '更新列表加载失败',
            hint: _recentError,
            action: GhostButton(label: '重试', onTap: _loadRecent),
          )
        else if (_recentBooks.isEmpty)
          const EmptyHint(
            icon: IosIcons.history_rounded,
            title: '暂无更新记录',
          )
        else
          ..._recentBooks.take(10).map(
                (book) => Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: _BookRow(
                    book: book,
                    onTap: () => _openFanqieBook(book),
                    trailing: book.lastChapter.isEmpty
                        ? null
                        : Text(
                            book.lastChapter,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: T.caption.copyWith(fontSize: 12),
                          ),
                  ),
                ),
              ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // 分类组件
  // ---------------------------------------------------------------------------

  Widget _categoryGroupBar() {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: List<Widget>.generate(_categoryGroups.length, (i) {
        final selected = i == _categoryGroup;
        return _Chip(
          label: _categoryGroups[i],
          selected: selected,
          onTap: () => _selectCategoryGroup(i),
        );
      }),
    );
  }

  Widget _categoryChips() {
    final list = _categories[_categoryKeys[_categoryGroup]] ??
        const <FanqieCategory>[];
    if (list.isEmpty) {
      return Text('该分类暂无子标签', style: T.caption);
    }
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: list.map((category) {
        return _Chip(
          label: category.name,
          selected: category.id == _categoryId,
          onTap: () => _selectCategory(category),
        );
      }).toList(),
    );
  }

  // ---------------------------------------------------------------------------
  // 搜索组件
  // ---------------------------------------------------------------------------

  Widget _searchTypeBar() {
    const types = <int>[3, 2, 8, 11];
    return SizedBox(
      height: 36,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: types.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, i) {
          final type = types[i];
          return _Chip(
            label: _searchTypeLabel(type),
            selected: type == _searchType,
            onTap: () => _switchSearchType(type),
          );
        },
      ),
    );
  }

  Widget _searchSuggestions() {
    if (_searching) return const _LoadingBox(height: 180);
    if (_query.isEmpty) {
      if (_hotWords.isEmpty) {
        return EmptyHint(
          icon: IosIcons.local_fire_department_outlined,
          title: '输入书名、作者或关键词',
          hint: '可搜索小说、听书、漫画和短剧；热搜词会在联网后展示。',
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _sectionTitle('番茄热搜'),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: _hotWords
                .map((word) => _Chip(
                      label: word,
                      onTap: () => _submitSearch(word),
                    ))
                .toList(),
          ),
        ],
      );
    }
    if (_suggestions.isEmpty) {
      return EmptyHint(
        icon: IosIcons.search_rounded,
        title: '没有联想词',
        hint: '回车可直接搜索“$_query”。',
      );
    }
    return _Card(
      padding: EdgeInsets.zero,
      child: Column(
        children: _suggestions
            .map(
              (word) => ListTile(
                dense: true,
                leading: const Icon(IosIcons.search_rounded, size: 18),
                title: Text(word, style: T.body.copyWith(fontSize: 14)),
                onTap: () => _submitSearch(word),
              ),
            )
            .toList(),
      ),
    );
  }

  Widget _searchResults() {
    if (_searching && _results.isEmpty) {
      return const _LoadingBox(height: 240);
    }
    if (_searchError != null && _results.isEmpty) {
      return EmptyHint(
        icon: IosIcons.search_off_rounded,
        title: '搜索失败',
        hint: _searchError,
        action: GhostButton(
          label: '重试',
          onTap: () => _submitSearch(_lastSubmittedQuery),
        ),
      );
    }
    if (_results.isEmpty) {
      return EmptyHint(
        icon: IosIcons.manage_search_rounded,
        title: '没有找到相关内容',
        hint: _searchType == 3
            ? '可尝试更换关键词，或检查书源与网络。'
            : '番茄该类型可能缺少精确匹配，结果可能混入推荐内容。',
        action: GhostButton(
          label: '重新搜索',
          onTap: () => _submitSearch(),
        ),
      );
    }
    final authorMatches = _results
        .where((b) => b.authorMatched)
        .map((b) => b.author)
        .where((a) => a.isNotEmpty)
        .toSet();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (authorMatches.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: ShapeDecoration(
                color: AppColors.accentSoft,
                shape: Ios27Radii.shape(10),
              ),
              child: Text(
                '已匹配作者「${authorMatches.take(2).join('、')}」，优先展示其作品',
                style: T.caption.copyWith(fontSize: 12, height: 1.4),
              ),
            ),
          ),
        ..._results.map(
          (book) => Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _BookRow(
              book: book,
              onTap: () => _searchType == 3
                  ? _openFanqieBook(book)
                  : _openMetadata(book, _searchType),
              trailing: _searchType == 3
                  ? (book.authorMatched
                        ? const _TypeBadge(label: '作者作品')
                        : null)
                  : _TypeBadge(label: _searchTypeLabel(_searchType)),
            ),
          ),
        ),
        if (_loadingMore)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 14),
            child: SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          )
        else if (_loadMoreError)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Center(
              child: GhostButton(
                label: '加载更多失败，点此重试',
                icon: IosIcons.refresh_rounded,
                onTap: _loadMoreResults,
              ),
            ),
          )
        else if (!_hasMore)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text('已经到底啦', style: T.caption),
          ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // 账号组件
  // ---------------------------------------------------------------------------

  Widget _loginCard() {
    return _Card(
      padding: const EdgeInsets.all(20),
      child: Column(
        children: <Widget>[
          Container(
            width: 58,
            height: 58,
            decoration: ShapeDecoration(
              color: AppColors.accentSoft,
              shape: Ios27Radii.shape(18),
            ),
            child: Icon(IosIcons.qr_code_2_rounded,
                color: AppColors.accent, size: 30),
          ),
          const SizedBox(height: 14),
          Text(
            _sessionExpired ? '番茄登录已失效' : '未登录番茄账号',
            style: T.section,
          ),
          const SizedBox(height: 8),
          Text(
            _sessionExpired
                ? '本机保存的登录态已过期，请到「设置 · 账号管理」重新扫码登录。'
                : '番茄扫码登录统一在「设置 · 账号管理」中管理。登录后可同步书架、阅读进度与划线；Cookie 仅保存在本机应用私有目录。',
            textAlign: TextAlign.center,
            style: T.caption.copyWith(height: 1.5),
          ),
          const SizedBox(height: 18),
          GhostButton(
            label: '前往设置 · 账号管理',
            icon: IosIcons.manage_accounts_rounded,
            onTap: _openAccounts,
          ),
        ],
      ),
    );
  }

  Widget _accountHeader() {
    return _Card(
      padding: const EdgeInsets.fromLTRB(16, 14, 10, 14),
      child: Row(
        children: <Widget>[
          Container(
            width: 44,
            height: 44,
            decoration: ShapeDecoration(
              color: AppColors.accentSoft,
              shape: Ios27Radii.shape(14),
            ),
            child: Icon(IosIcons.person_rounded,
                color: AppColors.accent, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text('番茄账号已登录', style: T.section),
                const SizedBox(height: 3),
                Text(
                  '书架、进度和划线可在本机缓存查看',
                  style: T.caption,
                ),
              ],
            ),
          ),
          TextButton(
            onPressed: _openAccounts,
            child: Text('账号管理', style: T.body),
          ),
        ],
      ),
    );
  }

  Widget _shelfSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _sectionTitle('书架', action: Text('${_shelf.length} 本', style: T.caption)),
        const SizedBox(height: 12),
        if (_shelfLoading)
          const _LoadingBox(height: 180)
        else if (_shelfError != null)
          EmptyHint(
            icon: IosIcons.cloud_off_rounded,
            title: '书架加载失败',
            hint: _shelfError,
            action: GhostButton(label: '重试', onTap: _loadShelf),
          )
        else if (_shelf.isEmpty)
          const EmptyHint(
            icon: IosIcons.menu_book_outlined,
            title: '书架为空',
            hint: '在番茄 App 加入书架后，可在此同步；当前接口不支持直接加书。',
          )
        else
          ..._shelf.map(
            (book) => Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: _BookRow(
                book: FanqieBookItem(
                  id: book.bookId,
                  name: book.name,
                  author: book.author,
                  cover: book.cover,
                  lastChapter: book.currentChapter,
                  progress: book.progress,
                  updateTime: _formatTime(book.addedAt),
                ),
                onTap: () => _openShelfBook(book),
                trailing: _ProgressBadge(
                  percent: book.progress,
                  chapter: book.currentChapter,
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _progressSection() {
    final sorted = [..._progress]
      ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _sectionTitle('阅读进度',
            action: Text('${sorted.length} 条', style: T.caption)),
        const SizedBox(height: 12),
        if (_shelfLoading && sorted.isEmpty)
          const _LoadingBox(height: 100)
        else if (sorted.isEmpty)
          const EmptyHint(
            icon: IosIcons.bookmark_border_rounded,
            title: '暂无阅读进度',
            hint: '在番茄 App 阅读后，进度会通过账号接口同步。',
          )
        else
          ...sorted.take(8).map((p) {
            final name = _shelf
                .firstWhere(
                  (b) => b.bookId == p.bookId,
                  orElse: () => FanqieShelfBook(bookId: p.bookId),
                )
                .name;
            return Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _Card(
                padding: const EdgeInsets.symmetric(
                    horizontal: 14, vertical: 12),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            name.isEmpty ? '书籍 ${p.bookId}' : name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: T.body.copyWith(
                                fontSize: 14, fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '第 ${p.index} 章 · ${p.progressPercent}'
                            '${p.timestamp > 0 ? ' · ${_formatTime(p.timestamp)}' : ''}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: T.caption,
                          ),
                        ],
                      ),
                    ),
                    Icon(IosIcons.chevron_right_rounded,
                        color: AppColors.inkFaint),
                  ],
                ),
              ),
            );
          }),
      ],
    );
  }

  Widget _bookmarkSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _sectionTitle('划线书籍',
            action: Text('${_summaries.length} 本', style: T.caption)),
        const SizedBox(height: 12),
        if (_summaryLoading)
          const _LoadingBox(height: 120)
        else if (_summaryError != null)
          EmptyHint(
            icon: IosIcons.edit_note_rounded,
            title: '划线列表加载失败',
            hint: _summaryError,
            action: GhostButton(
              label: '重试',
              onTap: _loadBookmarkSummaries,
            ),
          )
        else if (_summaries.isEmpty)
          const EmptyHint(
            icon: IosIcons.format_quote_rounded,
            title: '暂无划线',
            hint: '在番茄小说中划线后，可在这里按书查看。',
          )
        else
          ..._summaries.map(_bookmarkSummaryCard),
      ],
    );
  }

  Widget _bookmarkSummaryCard(FanqieBookmarkSummary summary) {
    final expanded = _expandedBookmarks.contains(summary.bookId);
    final loading = _bookmarkLoading[summary.bookId] == true;
    final error = _bookmarkErrors[summary.bookId];
    final page = _bookmarkPages[summary.bookId];
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: _Card(
        padding: const EdgeInsets.all(14),
        child: Column(
          children: <Widget>[
            Pressable(
              onTap: () => _toggleBookmarks(summary),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          summary.bookName.isEmpty
                              ? '书籍 ${summary.bookId}'
                              : summary.bookName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: T.body.copyWith(
                              fontSize: 15, fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '${summary.author.isEmpty ? '未知作者' : summary.author}'
                          ' · ${summary.underlineCount} 条划线'
                          '${summary.noteCount > 0 ? ' · ${summary.noteCount} 条笔记' : ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: T.caption,
                        ),
                      ],
                    ),
                  ),
                  AnimatedRotation(
                    turns: expanded ? 0.5 : 0,
                    duration: const Duration(milliseconds: 180),
                    child: Icon(IosIcons.expand_more_rounded,
                        color: AppColors.inkFaint),
                  ),
                ],
              ),
            ),
            if (expanded) ...<Widget>[
              const Divider(height: 22),
              if (loading)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16),
                  child: Center(
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                )
              else if (error != null)
                Column(
                  children: <Widget>[
                    Text(error, style: T.caption),
                    const SizedBox(height: 8),
                    GhostButton(
                      label: '重试',
                      onTap: () => _toggleBookmarks(summary),
                    ),
                  ],
                )
              else if (page == null || page.items.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text('这本书没有可展示的划线内容', style: T.caption),
                )
              else
                ...page.items.map(
                  (bm) => Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Pressable(
                      onTap: () => _openFanqieBook(
                        FanqieBookItem(
                          id: summary.bookId,
                          name: summary.bookName,
                          author: summary.author,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          if (bm.chapterTitle.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 4),
                              child: Text(
                                bm.chapterTitle,
                                style: T.caption.copyWith(fontSize: 12),
                              ),
                            ),
                          Text(
                            bm.content,
                            style: T.body.copyWith(height: 1.55),
                          ),
                          if (_formatTime(bm.modifyTime).isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 5),
                              child: Text(
                                _formatTime(bm.modifyTime),
                                style: T.caption.copyWith(fontSize: 11),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              if (page != null && page.hasMore && !loading)
                Align(
                  alignment: Alignment.centerLeft,
                  child: GhostButton(
                    label: '加载更多划线',
                    dense: true,
                    onTap: () => _loadMoreBookmarks(summary),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _sectionTitle(String text, {Widget? action}) {
    return Row(
      children: <Widget>[
        Expanded(
          child: Text(text, style: T.section),
        ),
        ?action,
      ],
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.child, this.padding});

  final Widget child;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: padding ?? const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: Ios27Radii.radius(18),
        border: Border.all(
          color: AppColors.line.withValues(alpha: 0.42),
        ),
      ),
      child: child,
    );
  }
}

class _LoadingBox extends StatelessWidget {
  const _LoadingBox({this.height = 160});

  final double height;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: height,
      decoration: ShapeDecoration(
        color: AppColors.surface.withValues(alpha: 0.55),
        shape: Ios27Radii.shape(18),
      ),
      child: const Center(
        child: SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({
    required this.label,
    required this.onTap,
    this.selected = false,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Pressable(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? AppColors.accent : AppColors.surfaceAlt,
          borderRadius: Ios27Radii.radius(999),
          border: Border.all(
            color: selected
                ? AppColors.accent
                : AppColors.line.withValues(alpha: 0.45),
          ),
        ),
        child: Text(
          label,
          style: T.caption.copyWith(
            fontSize: 13,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? Colors.white : AppColors.inkSoft,
          ),
        ),
      ),
    );
  }
}

class _TypeBadge extends StatelessWidget {
  const _TypeBadge({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: ShapeDecoration(
        color: AppColors.accentSoft,
        shape: Ios27Radii.shape(8),
      ),
      child: Text(
        label,
        style: T.caption.copyWith(
          fontSize: 11,
          color: AppColors.accent,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _ProgressBadge extends StatelessWidget {
  const _ProgressBadge({required this.percent, this.chapter});

  final double percent;
  final String? chapter;

  @override
  Widget build(BuildContext context) {
    final text = percent <= 0
        ? (chapter?.isNotEmpty == true ? '未读' : '')
        : '${(percent <= 1 ? percent * 100 : percent).clamp(0, 100).toStringAsFixed(0)}%';
    if (text.isEmpty) return const SizedBox.shrink();
    return Text(
      text,
      style: T.caption.copyWith(
        fontSize: 12,
        color: AppColors.accent,
        fontWeight: FontWeight.w700,
      ),
    );
  }
}

class _BookCard extends StatelessWidget {
  const _BookCard({
    required this.book,
    required this.width,
    required this.onTap,
  });

  final FanqieBookItem book;
  final double width;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final coverH = width * 4 / 3;
    return Pressable(
      onTap: onTap,
      child: SizedBox(
        width: width,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Cover(
              url: book.cover,
              width: width,
              height: coverH,
              radius: 12,
              title: book.name,
            ),
            const SizedBox(height: 7),
            Text(
              book.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: T.caption.copyWith(
                fontSize: 12.5,
                height: 1.28,
                color: AppColors.ink,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (book.author.isNotEmpty) ...<Widget>[
              const SizedBox(height: 3),
              Text(
                book.author,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: T.caption.copyWith(fontSize: 11),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _BookRow extends StatelessWidget {
  const _BookRow({
    required this.book,
    required this.onTap,
    this.trailing,
  });

  final FanqieBookItem book;
  final VoidCallback onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Pressable(
      onTap: onTap,
      child: _Card(
        padding: const EdgeInsets.all(12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Cover(
              url: book.cover,
              width: 62,
              height: 84,
              radius: 9,
              title: book.name,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    book.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: T.body.copyWith(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    <String>[
                      if (book.author.isNotEmpty) book.author,
                      if (book.category.isNotEmpty) book.category,
                      if (book.statusText.isNotEmpty) book.statusText,
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: T.caption.copyWith(fontSize: 12),
                  ),
                  if (book.intro.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 5),
                    Text(
                      book.intro,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: T.caption.copyWith(
                        fontSize: 12,
                        height: 1.42,
                      ),
                    ),
                  ],
                  if (book.lastChapter.isNotEmpty || trailing != null) ...<Widget>[
                    const SizedBox(height: 7),
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: Text(
                            book.lastChapter,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: T.caption.copyWith(fontSize: 11.5),
                          ),
                        ),
                        if (trailing != null) ...<Widget>[
                          const SizedBox(width: 8),
                          trailing!,
                        ],
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BookGrid extends StatelessWidget {
  const _BookGrid({required this.books, required this.onTap});

  final List<FanqieBookItem> books;
  final ValueChanged<FanqieBookItem> onTap;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = (constraints.maxWidth / 108).floor().clamp(3, 6);
        final spacing = 12.0;
        final coverWidth =
            (constraints.maxWidth - spacing * (columns - 1)) / columns;
        return GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: books.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            mainAxisSpacing: 16,
            crossAxisSpacing: spacing,
            childAspectRatio: coverWidth / (coverWidth * 4 / 3 + 48),
          ),
          itemBuilder: (context, index) {
            final book = books[index];
            return _BookCard(
              book: book,
              width: coverWidth,
              onTap: () => onTap(book),
            );
          },
        );
      },
    );
  }
}

class _MetaSheet extends StatelessWidget {
  const _MetaSheet({
    required this.title,
    this.author = '',
    this.cover = '',
    this.category = '',
    this.intro = '',
    this.meta = '',
  });

  final String title;
  final String author;
  final String cover;
  final String category;
  final String intro;
  final String meta;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 26),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Center(
            child: Container(
              width: 42,
              height: 5,
              decoration: ShapeDecoration(
                color: AppColors.line,
                shape: Ios27Radii.shape(999),
              ),
            ),
          ),
          const SizedBox(height: 18),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Cover(url: cover, width: 72, height: 98, radius: 10, title: title),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(title,
                        style: T.section.copyWith(fontSize: 18)),
                    const SizedBox(height: 7),
                    if (author.isNotEmpty)
                      Text(author, style: T.caption),
                    if (category.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 4),
                      Text(category, style: T.caption),
                    ],
                    if (meta.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 7),
                      Text(meta,
                          style: T.caption.copyWith(fontSize: 12)),
                    ],
                  ],
                ),
              ),
            ],
          ),
          if (intro.isNotEmpty) ...<Widget>[
            const SizedBox(height: 16),
            Text(intro, style: T.body.copyWith(height: 1.6)),
          ],
          const SizedBox(height: 18),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(13),
            decoration: ShapeDecoration(
              color: AppColors.accentSoft,
              shape: Ios27Radii.shape(14),
            ),
            child: Row(
              children: <Widget>[
                Icon(IosIcons.info_outline_rounded,
                    size: 18, color: AppColors.accent),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    '番茄 App 独占能力，本 App 仅提供元数据/搜索。',
                    style: T.caption.copyWith(
                      color: AppColors.accent,
                      height: 1.45,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
