/// 分类 / 标签书单：人人书库里某一类或某个标签下的书，按网格翻页看。
///
/// 入口两处：详情页的标签（→ 标签）与搜索页「按分类找」（→ 分类）。
/// 数据走 [RenrenStore] 的 loadCategory / loadTag / loadMore。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../core/ios27.dart';
import '../core/theme.dart';
import '../data/models.dart';
import '../data/renren_store.dart';
import 'detail_page.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'widgets.dart';

class BrowseBooksPage extends StatefulWidget {
  const BrowseBooksPage({
    super.key,
    required this.title,
    this.category,
    this.tag,
    this.subtitle = '',
  }) : assert(category != null || tag != null);

  /// 页面标题（分类名 / 标签词）。
  final String title;

  /// 按分类看（与 tag 二选一）。
  final RenrenCategory? category;

  /// 按标签看（与 category 二选一）。
  final String? tag;

  /// 头部副文案；空则显示「共 N 本」。
  final String subtitle;

  @override
  State<BrowseBooksPage> createState() => _BrowseBooksPageState();
}

/// 标签可选的排序：值即 /v1/tagbooks 的 sort 参数。
const List<(String, String)> _kTagSorts = [
  ('hot', '热门'),
  ('new', '新书'),
  ('words', '字数'),
  ('full', '完结'),
];

class _BrowseBooksPageState extends State<BrowseBooksPage> {
  RenrenBlock? _block;
  String _sort = 'hot';
  bool _loading = true;
  bool _more = false;
  String? _error;
  int _gen = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  bool get _isTag => widget.category == null;

  Future<void> _load() async {
    final gen = ++_gen;
    setState(() {
      _loading = true;
      _error = null;
      _block = null;
      _more = false;
    });
    try {
      final RenrenCategory? cat = widget.category;
      final RenrenBlock? b = cat != null
          ? await RenrenStore.instance.loadCategory(cat)
          : await RenrenStore.instance.loadTag(widget.tag!, sort: _sort);
      if (!mounted || gen != _gen) return;
      setState(() {
        _block = b;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || gen != _gen) return;
      setState(() {
        _error = e.toString().replaceFirst('RenrenException: ', '');
        _loading = false;
      });
    }
  }

  Future<void> _loadMore() async {
    final gen = _gen;
    final b = _block;
    if (b == null || _more || !b.hasMore) return;
    setState(() => _more = true);
    try {
      await RenrenStore.instance.loadMore(b);
      if (!mounted || gen != _gen) return;
      setState(() {});
    } catch (e) {
      if (!mounted || gen != _gen) return;
      final msg = e.toString().replaceFirst('RenrenException: ', '');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('加载失败：$msg')),
      );
    } finally {
      if (mounted && gen == _gen) setState(() => _more = false);
    }
  }

  void _pickSort(String s) {
    if (_sort == s) return;
    _sort = s;
    unawaited(_load());
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    const headH = 52.0;
    final topInset = PageChrome.topInsetOf(context, headH);
    return PageChrome(
      headerHeight: headH,
      background: AppColors.bg,
      header: _navBar(context),
      content: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(child: SizedBox(height: topInset)),
          SliverToBoxAdapter(child: _head()),
          if (_loading)
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: 40),
                child: Center(
                  child: SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              ),
            )
          else if (_block == null || _block!.books.isEmpty)
            SliverToBoxAdapter(child: _empty())
          else ...[
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(20, 2, 20, 12),
              sliver: SliverLayoutBuilder(
                builder: (context, constraints) {
                  final w = constraints.crossAxisExtent;
                  final cols = w >= 640 ? 5 : 3;
                  final cell = (w - (cols - 1) * 12) / cols;
                  final books = _block!.books;
                  return SliverGrid(
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: cols,
                      mainAxisSpacing: 16,
                      crossAxisSpacing: 12,
                      // 封面 3:4 + 两行书名；与搜索/书架同一比例，
                      // 别再拿窄格宽去乘 1.42 把封面压成横条。
                      mainAxisExtent: cell * 4 / 3 + 40,
                    ),
                    delegate: SliverChildBuilderDelegate(
                      (context, i) => _BookTile(book: books[i]),
                      childCount: books.length,
                    ),
                  );
                },
              ),
            ),
            SliverToBoxAdapter(child: _footer()),
          ],
        ],
      ),
    );
  }

  Widget _navBar(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 4, 20, 4),
      child: Row(
        children: [
          const NavBack(),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              widget.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: T.title,
            ),
          ),
        ],
      ),
    );
  }

  Widget _head() {
    final b = _block;
    final count = b == null ? 0 : (b.total > 0 ? b.total : b.books.length);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _loading
                ? '加载中…'
                : (widget.subtitle.isNotEmpty ? widget.subtitle : '共 $count 本'),
            style: T.caption,
          ),
          if (_isTag) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final s in _kTagSorts) _sortChip(s.$1, s.$2),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _sortChip(String value, String label) {
    final on = _sort == value;
    return Pressable(
      onTap: () => _pickSort(value),
      scale: 0.96,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: ShapeDecoration(
          color: on ? AppColors.accentSoft : AppColors.surfaceAlt,
          shape: Ios27Radii.shape(Ios27Radii.pill),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: on ? FontWeight.w600 : FontWeight.w400,
            color: on ? AppColors.accent : AppColors.inkSoft,
          ),
        ),
      ),
    );
  }

  Widget _empty() {
    final msg = _error ?? '书库里这个${_isTag ? '标签' : '分类'}暂时没有书。';
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 24, 20, 30),
      child: Column(
        children: [
          Text(msg, textAlign: TextAlign.center, style: T.caption),
          if (_error != null) ...[
            const SizedBox(height: 12),
            GhostButton(label: '重试', dense: true, onTap: _load),
          ],
        ],
      ),
    );
  }

  Widget _footer() {
    final b = _block;
    if (b == null) return const SizedBox.shrink();
    if (b.hasMore) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 30),
        child: Center(
          child: GhostButton(
            label: _more ? '加载中…' : '加载更多',
            dense: true,
            onTap: _more ? null : _loadMore,
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 30),
      child: Center(child: Text('没有更多了', style: T.caption)),
    );
  }
}

class _BookTile extends StatelessWidget {
  const _BookTile({required this.book});

  final Book book;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        // 格宽已经是单格宽度，直接按 3:4 算高；再除一次列数会把封面压扁。
        final h = c.maxWidth * 4 / 3;
        final tag = 'book-cover:${book.id}';
        return Pressable(
          onTap: () {
            unawaited(
              prefetchHeroCover(context, book.coverUrl, kBookDetailCoverWidth),
            );
            Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => DetailPage(book: book)),
            );
          },
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Hero(
                tag: tag,
                flightShuttleBuilder: heroFlightCover,
                createRectTween: heroCoverRectTween(tag),
                child: Cover(
                  url: book.coverUrl,
                  title: book.name,
                  width: c.maxWidth,
                  height: h,
                  referer: book.sourceUrl,
                ),
              ),
              const SizedBox(height: 5),
              Text(
                book.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, height: 1.25),
              ),
            ],
          ),
        );
      },
    );
  }
}
