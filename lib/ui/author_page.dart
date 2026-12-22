/// 作者主页：这位作者在人人书库有哪些书、书架里有没有在读。
///
/// 数据只有两条来源：人人书库的按作者搜索（`/v1/search?type=author`）
/// 与本地书架。搜索接口只给一个关键词，回来的是「作者命中的书」，所以
/// 这里再按作者名归一后过滤一次 —— 不然会把同名的另一位作者混进来。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../core/ios27.dart';
import '../core/theme.dart';
import '../data/models.dart';
import '../data/renren_api.dart';
import '../data/renren_store.dart';
import '../main.dart';
import 'detail_page.dart';
import 'ios27/icons.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'widgets.dart';

class AuthorPage extends StatefulWidget {
  const AuthorPage({super.key, required this.name, this.seed});

  /// 作者名（详情页那一栏的原文）。
  final String name;

  /// 从哪本书点进来的：用于「在读这本」高亮，也用于排除自身重复。
  final Book? seed;

  @override
  State<AuthorPage> createState() => _AuthorPageState();
}

class _AuthorPageState extends State<AuthorPage> {
  List<Book> _books = const [];
  bool _loading = true;
  String? _error;

  static final RegExp _kNormWsRe = RegExp(r'\s+');
  String _want = '';

  @override
  void initState() {
    super.initState();
    _want = _norm(widget.name);
    // 从作者页点进详情加入/移出书架后返回，书架区与「在书架里」数量要立刻刷新。
    app.addListener(_onShelfChanged);
    unawaited(_load());
  }

  @override
  void dispose() {
    app.removeListener(_onShelfChanged);
    super.dispose();
  }

  void _onShelfChanged() {
    if (mounted) setState(() {});
  }

  static String _norm(String s) =>
      s.replaceAll(_kNormWsRe, '').trim().toLowerCase();

  Future<void> _load() async {
    final want = _want;
    if (want.isEmpty) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    final out = <Book>[];
    final seen = <String>{};
    String? err;
    try {
      final raw = await RenrenApi.instance.search(
        widget.name.trim(),
        type: 'author',
      );
      for (final j in raw) {
        final b = RenrenStore.bookOf(j);
        if (b.name.isEmpty) continue;
        if (_norm(b.author) != want) continue;
        if (!seen.add('${b.name}\u0000${b.author}')) continue;
        out.add(b);
      }
    } catch (e) {
      err = e.toString().replaceFirst('RenrenException: ', '');
    }
    if (!mounted) return;
    setState(() {
      _books = out;
      _loading = false;
      _error = err;
    });
  }

  List<Book> get _shelfBooks {
    final want = _want;
    if (want.isEmpty) return const [];
    final out = <Book>[];
    final seen = <String>{};
    for (final it in app.shelf) {
      if (_norm(it.book.author) != want) continue;
      if (!seen.add(it.book.name)) continue;
      out.add(it.book);
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final shelf = _shelfBooks;
    final count = _books.length;
    const headH = 52.0;
    final topInset = PageChrome.topInsetOf(context, headH);
    return PageChrome(
      headerHeight: headH,
      background: AppColors.bg,
      header: _navBar(context),
      content: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(child: SizedBox(height: topInset)),
          SliverToBoxAdapter(child: _head(shelf.length, count)),
                  if (shelf.isNotEmpty) ...[
                    const SliverToBoxAdapter(child: SizedBox(height: 6)),
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(20, 10, 20, 6),
                        child: Text('在书架里', style: T.section),
                      ),
                    ),
                    SliverToBoxAdapter(
                      child: SizedBox(
                        height: 118,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(horizontal: 20),
                          itemCount: shelf.length,
                          separatorBuilder: (_, _) => const SizedBox(width: 10),
                          itemBuilder: (context, i) => _ShelfChip(book: shelf[i]),
                        ),
                      ),
                    ),
                  ],
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(20, 16, 20, 6),
                      child: Row(
                        children: [
                          Text('人人书库作品', style: T.section),
                          const SizedBox(width: 8),
                          Text(
                            _loading ? '检索中…' : '$count 本',
                            style: T.caption,
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (_loading)
                    const SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.symmetric(vertical: 30),
                        child: Center(
                          child: SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        ),
                      ),
                    )
                  else if (_books.isEmpty)
                    SliverToBoxAdapter(child: _empty())
                  else
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(20, 2, 20, 30),
                      sliver: SliverLayoutBuilder(
                        builder: (context, constraints) {
                          final w = constraints.crossAxisExtent;
                          final cols = w >= 640 ? 5 : 3;
                          final cell = (w - (cols - 1) * 12) / cols;
                          return SliverGrid(
                            gridDelegate:
                                SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: cols,
                                  mainAxisSpacing: 16,
                                  crossAxisSpacing: 12,
                                  // 封面 3:4 + 两行书名。
                                  mainAxisExtent: cell * 4 / 3 + 40,
                                ),
                            delegate: SliverChildBuilderDelegate(
                              (context, i) => _BookTile(book: _books[i]),
                              childCount: _books.length,
                            ),
                          );
                        },
                      ),
                    ),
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
          Text('作者', style: T.title),
        ],
      ),
    );
  }

  Widget _head(int shelfCount, int bookCount) {
    final initial = widget.name.trim().isEmpty
        ? '?'
        : widget.name.trim().characters.first;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 6, 20, 4),
      child: Row(
        children: [
          Container(
            width: 58,
            height: 58,
            alignment: Alignment.center,
            decoration: ShapeDecoration(
              color: AppColors.accentSoft,
              shape: Ios27Radii.shape(Ios27Radii.pill),
            ),
            child: Text(
              initial,
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.w700,
                color: AppColors.accent,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.name.trim().isEmpty ? '佚名' : widget.name.trim(),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: T.title,
                ),
                const SizedBox(height: 3),
                Text(
                  shelfCount > 0
                      ? '书架 $shelfCount 本 · 书库 $bookCount 本'
                      : '书库 $bookCount 本',
                  style: T.caption,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _empty() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 40),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
        decoration: ShapeDecoration(
          color: AppColors.surfaceAlt,
          shape: Ios27Radii.shape(Ios27Radii.md),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(IosIcons.person_outline_rounded, size: 16, color: AppColors.inkSoft),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _error ?? '书库里没检索到这位作者的更多作品。',
                style: T.caption,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ShelfChip extends StatelessWidget {
  const _ShelfChip({required this.book});

  final Book book;

  @override
  Widget build(BuildContext context) {
    return Pressable(
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => DetailPage(book: book)),
      ),
      child: SizedBox(
        width: 72,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Cover(
              url: book.coverUrl,
              title: book.name,
              width: 72,
              height: 96,
              referer: book.sourceUrl,
            ),
            const SizedBox(height: 4),
            Text(
              book.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 11,
                fontWeight: FontWeight.w500),
            ),
          ],
        ),
      ),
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
