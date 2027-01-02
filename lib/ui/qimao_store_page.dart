/// 七猫书城：榜单、分类与搜索（只读公开接口，匿名签名可用）。
///
/// 账号登录 / 云端书架 / 阅读进度 / 划线：截至 2026-12 未找到可匿名验证的
/// 官方接口，参考开源项目也未实现，因此这里不伪造账号入口；阅读仍走本 App
/// 本地书架与进度，书籍从榜单/分类/搜索点进复用现有 [DetailPage]。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../core/ios27.dart';
import '../core/layout.dart';
import '../core/theme.dart';
import '../data/models.dart';
import '../data/qimao_client.dart';
import '../data/qimao_store_api.dart';
import '../main.dart';
import 'detail_page.dart';
import 'ios27/components.dart';
import 'ios27/icons.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'widgets.dart';

class QimaoStorePage extends StatefulWidget {
  const QimaoStorePage({super.key, this.embedded = false});

  /// 嵌入式模式：由统一「书城」页承载，不画自己的 PageChrome / 返回键。
  final bool embedded;

  @override
  State<QimaoStorePage> createState() => _QimaoStorePageState();
}

class _QimaoStorePageState extends State<QimaoStorePage> {
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  final QimaoStoreApi _api = QimaoStoreApi(client: QimaoClient());

  int _tab = 0;

  // 榜单
  int _rankGender = 1;
  String _rankType = 'must_read_list';
  bool _rankLoading = true;
  String? _rankError;
  List<QimaoRankType> _rankTypes = const <QimaoRankType>[];
  List<QimaoBookItem> _rankBooks = const <QimaoBookItem>[];
  int _rankSeq = 0;

  // 分类
  int _catGender = 1;
  bool _catLoading = true;
  String? _catError;
  List<QimaoCategoryGroup> _catGroups = const <QimaoCategoryGroup>[];
  int _catGroupIndex = 0;
  QimaoCategory? _catSelected;
  bool _catBooksLoading = false;
  bool _catLoadingMore = false;
  bool _catLoadMoreError = false;
  String? _catBooksError;
  List<QimaoBookItem> _catBooks = const <QimaoBookItem>[];
  String _catAnnotation = '';
  int _catPage = 1;
  bool _catHasMore = false;
  int _catSeq = 0;

  // 搜索
  bool _hotLoading = true;
  List<QimaoHotWord> _hotWords = const <QimaoHotWord>[];
  String _query = '';
  String _lastSubmittedQuery = '';
  bool _searching = false;
  bool _hasSearched = false;
  String? _searchError;
  List<Book> _searchResults = const <Book>[];
  int _searchSeq = 0;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _searchController.addListener(_onSearchChanged);
    unawaited(_loadRanks());
    unawaited(_loadHotWords());
    unawaited(_loadCategories());
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _searchController.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_tab != 1 ||
        !_catHasMore ||
        _catLoadingMore ||
        _catBooksLoading ||
        _catLoadMoreError) {
      return;
    }
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (pos.pixels >= pos.maxScrollExtent - 280) {
      unawaited(_loadMoreCategoryBooks());
    }
  }

  void _onSearchChanged() {
    final q = _searchController.text.trim();
    if (q == _query) return;
    setState(() {
      _query = q;
      // 修改关键词后回到热搜/提示态，等用户回车后再展示新结果。
      if (_hasSearched && q != _lastSubmittedQuery) {
        _hasSearched = false;
        _searching = false;
      }
    });
  }

  // ---------------------------------------------------------------------------
  // 榜单
  // ---------------------------------------------------------------------------

  Future<void> _loadRanks({String? rankType}) async {
    final type = rankType ?? _rankType;
    final gender = _rankGender;
    final seq = ++_rankSeq;
    setState(() {
      _rankType = type;
      _rankLoading = true;
      _rankError = null;
    });
    try {
      final board = await _api.rankBoard(rankType: type, genderTab: gender);
      if (!mounted || seq != _rankSeq) return;
      setState(() {
        _rankTypes = board.types;
        _rankBooks = board.books;
        _rankLoading = false;
      });
    } catch (e) {
      if (!mounted || seq != _rankSeq) return;
      setState(() {
        _rankError = '$e';
        _rankLoading = false;
      });
    }
  }

  void _selectRankGender(int gender) {
    if (_rankGender == gender) return;
    _rankGender = gender;
    // 出版频道没有 must_read_list，回落到推荐榜。
    if (gender == 3 && _rankType == 'must_read_list') {
      _rankType = 'rec_list';
    }
    unawaited(_loadRanks());
  }

  // ---------------------------------------------------------------------------
  // 分类
  // ---------------------------------------------------------------------------

  Future<void> _loadCategories() async {
    final gender = _catGender;
    final seq = ++_catSeq;
    setState(() {
      _catLoading = true;
      _catError = null;
    });
    try {
      final groups = await _api.categoryGroups(genderTab: gender);
      if (!mounted || seq != _catSeq) return;
      setState(() {
        _catGroups = groups;
        _catGroupIndex = 0;
        _catSelected = groups.isEmpty || groups.first.items.isEmpty
            ? null
            : groups.first.items.first;
        _catLoading = false;
        _catBooks = const <QimaoBookItem>[];
        _catAnnotation = '';
        _catPage = 1;
        _catHasMore = false;
        _catLoadingMore = false;
        _catLoadMoreError = false;
        _catBooksError = null;
      });
      final pick = _catSelected;
      if (pick != null) unawaited(_loadCategoryBooks());
    } catch (e) {
      if (!mounted || seq != _catSeq) return;
      setState(() {
        _catError = '$e';
        _catLoading = false;
      });
    }
  }

  void _selectCatGender(int gender) {
    if (_catGender == gender) return;
    _catGender = gender;
    unawaited(_loadCategories());
  }

  void _selectCatGroup(int index) {
    if (_catGroupIndex == index) return;
    setState(() => _catGroupIndex = index);
  }

  void _selectCategory(QimaoCategory c) {
    if (_catSelected?.id == c.id && _catSelected?.type == c.type) return;
    setState(() {
      _catSelected = c;
      _catBooks = const <QimaoBookItem>[];
      _catAnnotation = '';
      _catPage = 1;
      _catHasMore = false;
      _catLoadingMore = false;
      _catLoadMoreError = false;
      _catBooksError = null;
    });
    unawaited(_loadCategoryBooks());
  }

  Future<void> _loadCategoryBooks() async {
    final cat = _catSelected;
    if (cat == null) return;
    final gender = _catGender;
    final seq = ++_catSeq;
    setState(() {
      _catBooksLoading = true;
      _catLoadingMore = false;
      _catLoadMoreError = false;
      _catBooksError = null;
    });
    try {
      final page = await _api.categoryBooks(
        genderTab: gender,
        categoryId: cat.id,
        categoryType: cat.type,
        page: 1,
      );
      if (!mounted || seq != _catSeq) return;
      setState(() {
        _catBooks = page.books;
        _catAnnotation = page.annotation;
        _catPage = page.page;
        _catHasMore = page.hasMore;
        _catBooksLoading = false;
      });
    } catch (e) {
      if (!mounted || seq != _catSeq) return;
      setState(() {
        _catBooksError = '$e';
        _catBooksLoading = false;
      });
    }
  }

  Future<void> _loadMoreCategoryBooks({bool retry = false}) async {
    final cat = _catSelected;
    if (cat == null || _catLoadingMore || !_catHasMore) return;
    if (_catLoadMoreError && !retry) return;
    final gender = _catGender;
    final seq = _catSeq;
    final next = _catPage + 1;
    setState(() {
      _catLoadingMore = true;
      _catLoadMoreError = false;
    });
    try {
      final page = await _api.categoryBooks(
        genderTab: gender,
        categoryId: cat.id,
        categoryType: cat.type,
        page: next,
      );
      if (!mounted || seq != _catSeq) return;
      final seen = _catBooks.map((e) => e.id).toSet();
      setState(() {
        _catBooks = <QimaoBookItem>[
          ..._catBooks,
          ...page.books.where((e) => seen.add(e.id)),
        ];
        _catPage = page.page < next ? next : page.page;
        _catHasMore = page.hasMore && page.books.isNotEmpty;
        _catLoadingMore = false;
      });
    } catch (_) {
      if (!mounted || seq != _catSeq) return;
      // 停在失败态，等用户点「重试」；否则滚动监听会在每次触底时反复打接口。
      setState(() {
        _catLoadingMore = false;
        _catLoadMoreError = true;
      });
    }
  }

  // ---------------------------------------------------------------------------
  // 搜索 / 热搜
  // ---------------------------------------------------------------------------

  Future<void> _loadHotWords() async {
    try {
      final words = await _api.hotWords();
      if (!mounted) return;
      setState(() {
        _hotWords = words;
        _hotLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _hotLoading = false);
    }
  }

  Future<void> _submitSearch([String? keyword]) async {
    final kw = (keyword ?? _searchController.text).trim();
    if (_searching && kw == _lastSubmittedQuery) return;
    if (kw.isEmpty) return;
    if (keyword != null && _searchController.text != keyword) {
      _searchController.text = keyword;
    }
    FocusScope.of(context).unfocus();
    final seq = ++_searchSeq;
    setState(() {
      _query = kw;
      _lastSubmittedQuery = kw;
      _searching = true;
      _hasSearched = true;
      _searchError = null;
    });
    try {
      final res = await qimaoRepo.search(kw);
      if (!mounted || seq != _searchSeq) return;
      setState(() {
        _searchResults = res;
        _searching = false;
      });
    } catch (e) {
      if (!mounted || seq != _searchSeq) return;
      setState(() {
        _searchError = '$e';
        _searching = false;
      });
    }
  }

  // ---------------------------------------------------------------------------
  // 交互
  // ---------------------------------------------------------------------------

  void _openItem(QimaoBookItem item) {
    if (item.id.isEmpty) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DetailPage(book: item.toBook()),
      ),
    );
  }

  void _openBook(Book book) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DetailPage(book: book),
      ),
    );
  }

  void _switchTab(int i) {
    if (_tab == i) return;
    setState(() => _tab = i);
  }

  Future<void> _refreshCurrent() async {
    if (_tab == 0) {
      await Future.wait<void>([_loadRanks(), _loadHotWords()]);
    } else if (_tab == 1) {
      await _loadCategories();
    } else if (_lastSubmittedQuery.isNotEmpty) {
      await _submitSearch(_lastSubmittedQuery);
    }
  }

  // ---------------------------------------------------------------------------
  // UI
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
                Expanded(child: Text('七猫书城', style: T.title)),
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
            values: const <int>[0, 1, 2],
            groupValue: _tab,
            label: (i) => const <String>['榜单', '分类', '搜索'][i],
            onChanged: _switchTab,
          ),
        ),
      ],
    );
    final body = RefreshIndicator(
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

  Widget _buildSearchField() {
    return Container(
      height: 42,
      decoration: ShapeDecoration(
        color: AppColors.surfaceAlt,
        shape: Ios27Radii.shape(14).copyWith(side: BorderSide(color: AppColors.line.withValues(alpha: 0.45))),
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
                hintText: '书名 / 作者 / 书号（3~12 位数字）',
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
        return _rankContent(padding);
      case 1:
        return _categoryContent(padding);
      default:
        return _searchContent(padding);
    }
  }

  // ---------------------------------------------------------------------------
  // 榜单页
  // ---------------------------------------------------------------------------

  Widget _rankContent(EdgeInsets padding) {
    return ListView(
      controller: _scrollController,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: padding,
      children: <Widget>[
        IosSegmented<int>(
          values: const <int>[1, 2, 3],
          groupValue: _rankGender,
          label: (i) => const <String>['男频', '女频', '出版'][i - 1],
          onChanged: _selectRankGender,
        ),
        const SizedBox(height: 12),
        if (_rankTypes.isNotEmpty)
          SizedBox(
            height: 36,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _rankTypes.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, i) {
                final t = _rankTypes[i];
                return _QmChip(
                  label: t.title,
                  selected: t.type == _rankType,
                  onTap: () => _loadRanks(rankType: t.type),
                );
              },
            ),
          ),
        const SizedBox(height: 14),
        if (_rankLoading)
          const _QmLoadingBox(height: 260)
        else if (_rankError != null)
          EmptyHint(
            icon: IosIcons.cloud_off_rounded,
            title: '七猫榜单加载失败',
            hint: _rankError,
            action: GhostButton(
              label: '重试',
              icon: IosIcons.refresh_rounded,
              onTap: _loadRanks,
            ),
          )
        else if (_rankBooks.isEmpty)
          const EmptyHint(
            icon: IosIcons.leaderboard_outlined,
            title: '这个榜单暂时没有书',
            hint: '换个频道或榜单试试。',
          )
        else ...<Widget>[
          Text(
            '共 ${_rankBooks.length} 本 · 匿名接口每榜最多返回约 50 本',
            style: T.caption,
          ),
          const SizedBox(height: 12),
          _QmBookGrid(books: _rankBooks, onTap: _openItem),
        ],
        const SizedBox(height: 22),
        _buildLimitNote(),
      ],
    );
  }

  Widget _buildLimitNote() {
    return Container(
      padding: const EdgeInsets.all(13),
      decoration: ShapeDecoration(
        color: AppColors.accentSoft,
        shape: Ios27Radii.shape(14),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(IosIcons.info_outline_rounded, size: 18, color: AppColors.accent),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              '七猫账号登录、云端书架与进度同步暂无可验证的公开接口，'
              '因此未提供扫码入口；加入书架与阅读进度由本 App 本地管理。',
              style: T.caption.copyWith(
                color: AppColors.accent,
                height: 1.45,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 分类页
  // ---------------------------------------------------------------------------

  Widget _categoryContent(EdgeInsets padding) {
    final group = _catGroups.isEmpty
        ? null
        : _catGroups[_catGroupIndex.clamp(0, _catGroups.length - 1)];
    return ListView(
      controller: _scrollController,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: padding,
      children: <Widget>[
        IosSegmented<int>(
          values: const <int>[1, 2, 3],
          groupValue: _catGender,
          label: (i) => const <String>['男频', '女频', '出版'][i - 1],
          onChanged: _selectCatGender,
        ),
        const SizedBox(height: 14),
        if (_catLoading)
          const _QmLoadingBox(height: 140)
        else if (_catError != null)
          EmptyHint(
            icon: IosIcons.cloud_off_rounded,
            title: '七猫分类加载失败',
            hint: _catError,
            action: GhostButton(
              label: '重试',
              icon: IosIcons.refresh_rounded,
              onTap: _loadCategories,
            ),
          )
        else if (_catGroups.isEmpty)
          const EmptyHint(
            icon: IosIcons.category_outlined,
            title: '这个频道暂无分类',
            hint: '换个频道试试。',
          )
        else ...<Widget>[
          SizedBox(
            height: 36,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _catGroups.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, i) => _QmChip(
                label: _catGroups[i].title,
                selected: i == _catGroupIndex,
                onTap: () => _selectCatGroup(i),
              ),
            ),
          ),
          const SizedBox(height: 12),
          if (group != null)
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: group.items
                  .map(
                    (c) => _QmChip(
                      label: c.corner.isEmpty ? c.title : '${c.title} · ${c.corner}',
                      selected:
                          _catSelected?.id == c.id &&
                          _catSelected?.type == c.type,
                      onTap: () => _selectCategory(c),
                    ),
                  )
                  .toList(),
            ),
          const SizedBox(height: 16),
          if (_catAnnotation.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text(_catAnnotation, style: T.caption),
            ),
          if (_catBooksLoading)
            const _QmLoadingBox(height: 200)
          else if (_catBooksError != null)
            EmptyHint(
              icon: IosIcons.error_outline_rounded,
              title: '分类书单加载失败',
              hint: _catBooksError,
              action: GhostButton(
                label: '重试',
                onTap: _loadCategoryBooks,
              ),
            )
          else if (_catBooks.isEmpty)
            const EmptyHint(
              icon: IosIcons.menu_book_outlined,
              title: '该分类暂时没有书',
              hint: '换个分类试试。',
            )
          else ...<Widget>[
            _QmBookGrid(books: _catBooks, onTap: _openItem),
            if (_catLoadingMore)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 14),
                child: Center(
                  child: SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              )
            else if (_catLoadMoreError)
              Padding(
                padding: const EdgeInsets.only(top: 14),
                child: Center(
                  child: GhostButton(
                    label: '加载更多失败，点此重试',
                    icon: IosIcons.refresh_rounded,
                    onTap: () => _loadMoreCategoryBooks(retry: true),
                  ),
                ),
              )
            else if (_catHasMore)
              Padding(
                padding: const EdgeInsets.only(top: 14),
                child: Center(
                  child: GhostButton(
                    label: '加载更多',
                    icon: IosIcons.expand_more_rounded,
                    onTap: () => _loadMoreCategoryBooks(),
                  ),
                ),
              )
            else
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Center(child: Text('已经到底啦', style: T.caption)),
              ),
          ],
        ],
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // 搜索页
  // ---------------------------------------------------------------------------

  Widget _searchContent(EdgeInsets padding) {
    return ListView(
      controller: _scrollController,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: padding,
      children: <Widget>[
        if (!_hasSearched) _searchSuggestions() else _buildSearchResults(),
      ],
    );
  }

  Widget _searchSuggestions() {
    if (_hotLoading) return const _QmLoadingBox(height: 160);
    if (_hotWords.isEmpty) {
      return const EmptyHint(
        icon: IosIcons.local_fire_department_outlined,
        title: '输入书名、作者或书号',
        hint: '支持多页搜索、精确书名优先与纯数字书号直查。',
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text('七猫热搜', style: T.section),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: _hotWords
              .map(
                (w) => _QmChip(
                  label: w.title,
                  onTap: () => _submitSearch(w.title),
                ),
              )
              .toList(),
        ),
        const SizedBox(height: 16),
        Text(
          '提示：搜索会并发翻多页并按书号去重；输入纯数字书号可直接定位到书。',
          style: T.caption,
        ),
      ],
    );
  }

  Widget _buildSearchResults() {
    if (_searching && _searchResults.isEmpty) {
      return const _QmLoadingBox(height: 220);
    }
    if (_searchError != null && _searchResults.isEmpty) {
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
    if (_searchResults.isEmpty) {
      return EmptyHint(
        icon: IosIcons.manage_search_rounded,
        title: '没有找到相关书籍',
        hint: '换一个关键词或书号试试。',
        action: GhostButton(
          label: '重新搜索',
          onTap: () => _submitSearch(),
        ),
      );
    }
    return Column(
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              '“$_lastSubmittedQuery” 共找到 ${_searchResults.length} 本',
              style: T.caption,
            ),
          ),
        ),
        ..._searchResults.map(
          (b) => Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _QmBookRow(book: b, onTap: () => _openBook(b)),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Text('匿名搜索合并 App + 网页结果，最多展示约 70 本', style: T.caption),
        ),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// 小组件
// -----------------------------------------------------------------------------

class _QmLoadingBox extends StatelessWidget {
  const _QmLoadingBox({this.height = 160});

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

class _QmChip extends StatelessWidget {
  const _QmChip({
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
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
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

class _QmBookGrid extends StatelessWidget {
  const _QmBookGrid({required this.books, required this.onTap});

  final List<QimaoBookItem> books;
  final ValueChanged<QimaoBookItem> onTap;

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
            final b = books[index];
            return Pressable(
              onTap: () => onTap(b),
              child: SizedBox(
                width: coverWidth,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Cover(
                      url: b.coverUrl,
                      width: coverWidth,
                      height: coverWidth * 4 / 3,
                      radius: 12,
                      title: b.name,
                    ),
                    const SizedBox(height: 7),
                    Text(
                      b.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: T.caption.copyWith(
                        fontSize: 12.5,
                        height: 1.28,
                        color: AppColors.ink,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (b.author.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 3),
                      Text(
                        b.author,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: T.caption.copyWith(fontSize: 11),
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class _QmBookRow extends StatelessWidget {
  const _QmBookRow({required this.book, required this.onTap});

  final Book book;
  final VoidCallback onTap;

  static String _wordLabel(String raw) {
    final t = raw.trim();
    if (t.isEmpty) return '';
    if (t.endsWith('字')) return t;
    return '$t字';
  }

  @override
  Widget build(BuildContext context) {
    return Pressable(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: ShapeDecoration(
          color: AppColors.surface,
          shape: Ios27Radii.shape(18).copyWith(side: BorderSide(color: AppColors.line.withValues(alpha: 0.42))),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Cover(url: book.coverUrl, width: 62, height: 84, radius: 9, title: book.name),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    book.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: T.body.copyWith(fontSize: 15, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    <String>[
                      if (book.author.isNotEmpty) book.author,
                      if (book.kind.isNotEmpty) book.kind,
                      if (book.status.isNotEmpty) book.status,
                      if (book.wordCount.isNotEmpty) _wordLabel(book.wordCount),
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
                      style: T.caption.copyWith(fontSize: 12, height: 1.42),
                    ),
                  ],
                  if (book.rating.isNotEmpty || book.heat.isNotEmpty || book.lastChapter.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 6),
                    Text(
                      <String>[
                        if (book.rating.isNotEmpty) '评分 ${book.rating}',
                        if (book.heat.isNotEmpty) book.heat,
                        if (book.lastChapter.isNotEmpty) book.lastChapter,
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: T.caption.copyWith(fontSize: 11.5),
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