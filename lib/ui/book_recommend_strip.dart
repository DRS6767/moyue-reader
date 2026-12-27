/// 详情页的「同类热门」：按这本书在人人书库的分类，拉一页人气最高的。
///
/// 只在书来自人人书库时才有（书 URL 里带 `/v1/book/<id>`）；别的源拿不到
/// 分类 id，整块直接不渲染 —— 不猜、不用书名硬匹配。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../core/theme.dart';
import '../data/models.dart';
import '../data/qimao_client.dart';
import '../data/renren_api.dart';
import '../data/renren_store.dart';
import 'detail_page.dart';
import 'widgets.dart';

class BookRecommendStrip extends StatefulWidget {
  const BookRecommendStrip({super.key, required this.book});

  final Book book;

  @override
  State<BookRecommendStrip> createState() => _BookRecommendStripState();
}

class _BookRecommendStripState extends State<BookRecommendStrip> {
  List<Book> _books = const [];
  String _category = '';
  String _title = '同类热门';
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final qmId = QimaoRepository.bookIdOf(widget.book);
    if (qmId.isNotEmpty && widget.book.bookUrl.contains('qimao.com')) {
      var out = const <Book>[];
      try {
        out = await QimaoRepository(QimaoClient()).recommend(qmId);
      } catch (_) {
        // 拉不到就整块不显示：详情页主体信息不依赖它。
      }
      if (!mounted) return;
      setState(() {
        _title = '相关推荐';
        _category = '';
        _books = out.take(12).toList();
        _loading = false;
      });
      return;
    }
    final id = RenrenApi.bookIdOf(widget.book.bookUrl);
    if (id <= 0) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    var out = const <Book>[];
    var cat = '';
    try {
      final detail = await RenrenApi.instance.bookDetail(id);
      final cid = (detail['category_id'] as num?)?.toInt() ?? 0;
      if (cid > 0) {
        final page = await RenrenApi.instance.books(sortid: cid);
        out = [
          for (final b in RenrenStore.booksOf(page.list))
            if (b.name != widget.book.name) b,
        ].take(12).toList();
      }
      // 分类名：书库里没有单独的分类接口字段就用 id 兜底，不编名字。
      final n = detail['category_name'];
      if (n is String) cat = n.trim();
    } catch (_) {
      // 拉不到就整块不显示：详情页主体信息不依赖它。
    }
    if (!mounted) return;
    setState(() {
      _books = out;
      _category = cat;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    if (_loading) return const SizedBox.shrink();
    if (_books.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 18, bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Row(
              children: [
                Text(_title, style: T.section),
                const SizedBox(width: 8),
                if (_category.isNotEmpty)
                  Text(_category, style: T.caption)
                else
                  Text('按分类人气', style: T.caption),
              ],
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 186,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 20),
              itemCount: _books.length,
              separatorBuilder: (_, _) => const SizedBox(width: 12),
              itemBuilder: (context, i) => _Tile(book: _books[i]),
            ),
          ),
        ],
      ),
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({required this.book});

  final Book book;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Pressable(
      onTap: () {
        unawaited(
          prefetchHeroCover(context, book.coverUrl, kBookDetailCoverWidth),
        );
        Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => DetailPage(book: book)),
        );
      },
      child: SizedBox(
        width: 96,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Hero(
              tag: 'book-cover:${book.id}',
              flightShuttleBuilder: heroFlightCover,
              createRectTween: heroCoverRectTween('book-cover:${book.id}'),
              child: Cover(
                url: book.coverUrl,
                title: book.name,
                width: 96,
                height: 128,
                referer: book.sourceUrl,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              book.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, height: 1.25),
            ),
            const SizedBox(height: 2),
            Text(
              book.author,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 10.5, color: AppColors.inkSoft),
            ),
          ],
        ),
      ),
    );
  }
}
