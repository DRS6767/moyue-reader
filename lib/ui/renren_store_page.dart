/// 人人书城：推荐、分类与站内搜索（只读，不聚合其它书源）。
///
/// 数据复用启动时已初始化的 [RenrenStore]（首页区块 / 分类缓存）与
/// [RenrenApi]（站内搜索）。点书走原有 [DetailPage]，点分类进入
/// [BrowseBooksPage] 按分类翻页；不在这里维护独立的登录流程。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../core/ios27.dart';
import '../core/layout.dart';
import '../core/theme.dart';
import '../data/models.dart';
import '../data/renren_api.dart';
import '../data/renren_store.dart';
import 'browse_books_page.dart';
import 'detail_page.dart';
import 'ios27/components.dart';
import 'ios27/icons.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'widgets.dart';

class RenrenStorePage extends StatefulWidget {
  const RenrenStorePage({super.key, this.embedded = false});

  /// 嵌入式模式：由统一「书城」页承载，不画自己的 PageChrome / 返回键。
  final bool embedded;

  @override
  State<RenrenStorePage> createState() => _RenrenStorePageState();
}

class _RenrenStorePageState extends State<RenrenStorePage> {
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  final ScrollController _searchScroll = ScrollController();

  final RenrenStore _store = RenrenStore.instance;

  int _tab = 0;
  int _channel = 1; // 分类频道：1 男频 / 2 女频

  // 站内搜索
  String _query = '';
  String _lastSubmittedQuery = '';
  bool _searching = false;
  bool _searched = false;
  bool _loadingMore = false;
  bool _loadMoreError = false;
  String? _searchError;
  String? _searchNotice;
  int _searchSeq = 0;
  int _page = 1;
  bool _hasMore = false;
  List<Book> _results = const <Book>[];

  @override
  void initState() {
    super.initState();
    _store.addListener(_onStoreChanged);
    _searchScroll.addListener(_onSearchScroll);
    _searchController.addListener(_onQueryChanged);
    unawaited(_store.ensureFresh());
  }

  @override
  void dispose() {
    _store.removeListener(_onStoreChanged);
    _searchScroll.removeListener(_onSearchScroll);
    _searchScroll.dispose();
    _searchController.removeListener(_onQueryChanged);
    _searchController.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _onStoreChanged() {
    if (mounted) setState(() {});
  }

  void _onQueryChanged() {
    if (mounted) setState(() {});
  }

  void _onSearchScroll() {
    if (_tab != 2 || _searching || _loadingMore || _loadMoreError || !_hasMore) {
      return;
    }
    if (!_searchScroll.hasClients) return;
    final pos = _searchScroll.position;
    if (pos.maxScrollExtent > 0 && pos.pixels >= pos.maxScrollExtent - 240) {
      unawaited(_loadMore());
    }
  }

  void _switchTab(int index) {
    if (_tab == index) return;
    setState(() => _tab = index);
  }

  void _switchChannel(int channel) {
    if (_channel == channel) return;
    setState(() => _channel = channel);
  }

  Future<void> _refreshCurrent() async {
    if (_tab == 0 || _tab == 1) {
      await _store.refresh();
    } else if (_lastSubmittedQuery.isNotEmpty) {
      await _submitSearch(_lastSubmittedQuery);
    }
  }

  // ---------------------------------------------------------------------------
  // 站内搜索
  // ---------------------------------------------------------------------------

  Future<void> _submitSearch([String? keyword]) async {
    final key = (keyword ?? _searchController.text).trim();
    if (_searching && key == _lastSubmittedQuery) return;
    if (key.length < 2) {
      ++_searchSeq;
      _searching = false;
      _loadingMore = false;
    }
    if (key.isEmpty) {
      setState(() {
        _searchNotice = '请输入作者或书名';
        _searchError = null;
      });
      return;
    }
    if (key.length < 2) {
      setState(() {
        _searched = false;
        _results = const <Book>[];
        _hasMore = false;
        _searchError = null;
        _searchNotice = '人人书库站内搜索至少需要 2 个字';
      });
      return;
    }
    FocusScope.of(context).unfocus();
    final seq = ++_searchSeq;
    setState(() {
      _searching = true;
      _searched = true;
      _searchError = null;
      _searchNotice = null;
      _lastSubmittedQuery = key;
      _query = key;
      _results = const <Book>[];
      _hasMore = false;
      _loadMoreError = false;
      _loadingMore = false;
      _page = 1;
    });
    if (_searchScroll.hasClients) _searchScroll.jumpTo(0);
    try {
      final list = await RenrenApi.instance.search(key, page: 1, type: 'all');
      if (!mounted || seq != _searchSeq) return;
      final books = _toBooks(list);
      setState(() {
        _results = books;
        _searching = false;
        _hasMore = books.length >= 20;
      });
    } catch (e) {
      if (!mounted || seq != _searchSeq) return;
      setState(() {
        _searching = false;
        _searchError = '人人书库搜索失败：$e';
      });
    }
  }

  Future<void> _loadMore() async {
    if (_searching || _loadingMore || !_hasMore) return;
    final seq = _searchSeq;
    final nextPage = _page + 1;
    setState(() {
      _loadingMore = true;
      _loadMoreError = false;
    });
    try {
      final list = await RenrenApi.instance.search(
        _lastSubmittedQuery,
        page: nextPage,
        type: 'all',
      );
      if (!mounted || seq != _searchSeq) return;
      final more = _toBooks(list);
      final seen = _results.map((b) => b.bookUrl).toSet();
      final fresh = more.where((b) => seen.add(b.bookUrl)).toList();
      setState(() {
        _loadingMore = false;
        _page = nextPage;
        _results = <Book>[..._results, ...fresh];
        _hasMore = list.length >= 20 && fresh.isNotEmpty;
      });
    } catch (_) {
      if (!mounted || seq != _searchSeq) return;
      setState(() {
        _loadingMore = false;
        _loadMoreError = true;
      });
    }
  }

  List<Book> _toBooks(List<Map<String, dynamic>> list) {
    final seen = <String>{};
    final out = <Book>[];
    for (final j in list) {
      final b = RenrenStore.bookOf(j);
      if (b.name.isEmpty || b.bookUrl.isEmpty) continue;
      if (seen.add(b.bookUrl)) out.add(b);
    }
    return out;
  }

  void _openBook(Book book) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => DetailPage(book: book)),
    );
  }

  void _openCategory(RenrenCategory c) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => BrowseBooksPage(title: c.name, category: c),
      ),
    );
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
                Expanded(child: Text('人人书城', style: T.title)),
                if (_tab != 2)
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
            label: (i) => const <String>['推荐', '分类', '搜索'][i],
            onChanged: _switchTab,
          ),
        ),
      ],
    );

    final body = RefreshIndicator(
      color: AppColors.accent,
      onRefresh: _refreshCurrent,
      child: _buildContent(side, topInset),
    );

    if (widget.embedded) {
      return Column(
        children: <Widget>[
          Padding(padding: const EdgeInsets.only(top: 4), child: header),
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
                hintText: '作者 / 书名（至少 2 个字）',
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

  Widget _buildContent(double side, double topInset) {
    final padding = EdgeInsets.fromLTRB(
      16 + side,
      topInset + 6,
      16 + side,
      34,
    );
    switch (_tab) {
      case 0:
        return _buildHome(padding);
      case 1:
        return _buildCategories(padding);
      default:
        return _buildSearch(padding);
    }
  }

  // ---------------------------------------------------------------------------
  // 推荐
  // ---------------------------------------------------------------------------

  Widget _buildHome(EdgeInsets padding) {
    if (_store.blocks.isEmpty) {
      if (_store.loading) {
        return ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: padding,
          children: const <Widget>[_RrLoadingBox(height: 220)],
        );
      }
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: padding,
        children: <Widget>[
          EmptyHint(
            icon: IosIcons.cloud_off_rounded,
            title: '人人书城推荐加载失败',
            hint: _store.error ?? '检查网络后重试',
            action: GhostButton(
              label: '重试',
              icon: IosIcons.refresh_rounded,
              onTap: () => unawaited(_store.refresh()),
            ),
          ),
        ],
      );
    }
    final blocks = _store.blocks;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: padding,
      children: <Widget>[
        for (var i = 0; i < blocks.length; i++) ...<Widget>[
          _sectionTitle(
            blocks[i].title,
            blocks[i].hint.isEmpty ? '${blocks[i].books.length} 本' : blocks[i].hint,
          ),
          const SizedBox(height: 12),
          _RrBookGrid(
            books: blocks[i].books,
            onTap: _openBook,
          ),
          if (i != blocks.length - 1) const SizedBox(height: 22),
        ],
      ],
    );
  }

  Widget _sectionTitle(String title, String trailing) {
    return Row(
      children: <Widget>[
        Expanded(child: Text(title, style: T.section)),
        Text(trailing, style: T.caption),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // 分类
  // ---------------------------------------------------------------------------

  Widget _buildCategories(EdgeInsets padding) {
    final cats = _store.categories
        .where((c) => c.isMale == (_channel == 1))
        .toList();
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: padding,
      children: <Widget>[
        IosSegmented<int>(
          values: const <int>[1, 2],
          groupValue: _channel,
          label: (i) => i == 1 ? '男频' : '女频',
          onChanged: _switchChannel,
        ),
        const SizedBox(height: 14),
        if (_store.categories.isEmpty && _store.loading)
          const _RrLoadingBox(height: 180)
        else if (cats.isEmpty)
          EmptyHint(
            icon: IosIcons.category_outlined,
            title: '分类暂时不可用',
            hint: _store.error ?? '人人书库分类还没有缓存，下拉或点重试刷新。',
            action: GhostButton(
              label: '重试',
              icon: IosIcons.refresh_rounded,
              onTap: () => unawaited(_store.refresh()),
            ),
          )
        else
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              for (final c in cats)
                Pressable(
                  onTap: () => _openCategory(c),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 13,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.surfaceAlt,
                      borderRadius: Ios27Radii.radius(999),
                      border: Border.all(
                        color: AppColors.line.withValues(alpha: 0.45),
                      ),
                    ),
                    child: Text(
                      c.count > 0 ? '${c.name} · ${c.count}' : c.name,
                      style: T.caption.copyWith(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AppColors.inkSoft,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        const SizedBox(height: 16),
        Text(
          '点分类进入该分类书库，详情、目录与正文沿用「人人书库」现有链路；'
          '这里只展示人人书库自己的内容，不聚和其它书源。',
          style: T.caption,
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // 搜索
  // ---------------------------------------------------------------------------

  Widget _buildSearch(EdgeInsets padding) {
    return ListView(
      controller: _searchScroll,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: padding,
      children: <Widget>[
        if (_searchNotice != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(_searchNotice!, style: T.caption),
          ),
        if (_searching && _results.isEmpty)
          const _RrLoadingBox(height: 220)
        else if (_searchError != null && _results.isEmpty)
          EmptyHint(
            icon: IosIcons.search_off_rounded,
            title: '搜索失败',
            hint: _searchError,
            action: GhostButton(
              label: '重试',
              onTap: () => _submitSearch(_lastSubmittedQuery),
            ),
          )
        else if (_searched && _results.isEmpty && _searchError == null)
          EmptyHint(
            icon: IosIcons.manage_search_rounded,
            title: '没有找到相关书籍',
            hint: '人人书库站内搜索至少输入 2 个字，换个关键词试试。',
          )
        else if (!_searched && _results.isEmpty)
          Column(
            children: <Widget>[
              const SizedBox(height: 40),
              EmptyHint(
                icon: IosIcons.travel_explore_rounded,
                title: '人人书城站内搜索',
                hint: '输入作者或书名（至少 2 个字），只在人人书库内查找，不聚合其它书源。',
              ),
            ],
          )
        else ...<Widget>[
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                '“$_lastSubmittedQuery” 已找到 ${_results.length} 本',
                style: T.caption,
              ),
            ),
          ),
          ..._results.map(
            (b) => Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: _RrBookRow(book: b, onTap: () => _openBook(b)),
            ),
          ),
          if (_loadingMore)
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
          else if (_loadMoreError)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Center(
                child: GhostButton(
                  label: '加载失败，点击重试',
                  icon: IosIcons.refresh_rounded,
                  onTap: _loadMore,
                ),
              ),
            )
          else if (_hasMore)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Center(
                child: GhostButton(
                  label: '加载更多',
                  icon: IosIcons.expand_more_rounded,
                  onTap: _loadMore,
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
    );
  }
}

// -----------------------------------------------------------------------------
// 小组件
// -----------------------------------------------------------------------------

class _RrLoadingBox extends StatelessWidget {
  const _RrLoadingBox({this.height = 160});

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

class _RrBookGrid extends StatelessWidget {
  const _RrBookGrid({required this.books, required this.onTap});

  final List<Book> books;
  final ValueChanged<Book> onTap;

  @override
  Widget build(BuildContext context) {
    if (books.isEmpty) {
      return const EmptyHint(
        icon: IosIcons.menu_book_outlined,
        title: '暂时没有书',
      );
    }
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

class _RrBookRow extends StatelessWidget {
  const _RrBookRow({required this.book, required this.onTap});

  final Book book;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final meta = <String>[
      if (book.author.isNotEmpty) book.author,
      if (book.status.isNotEmpty) book.status,
      if (book.wordCount.isNotEmpty) book.wordCount,
    ].join(' · ');
    return Pressable(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: ShapeDecoration(
          color: AppColors.surface,
          shape: Ios27Radii.shape(16).copyWith(side: BorderSide(color: AppColors.line.withValues(alpha: 0.35))),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Cover(
              url: book.coverUrl,
              width: 62,
              height: 84,
              radius: 10,
              title: book.name,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    book.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: T.body.copyWith(fontWeight: FontWeight.w600),
                  ),
                  if (meta.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 4),
                    Text(meta, style: T.caption),
                  ],
                  if (book.lastChapter.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 6),
                    Text(
                      '最新：${book.lastChapter}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: T.caption,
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