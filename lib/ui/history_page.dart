/// 全局历史记录：把小说、漫画、文献、PDF 与听书统一到一条时间线上。
library;

import 'dart:io';

import 'package:flutter/material.dart';

import '../core/bus.dart';
import '../core/ios27.dart';
import '../core/layout.dart';
import '../core/theme.dart';
import '../data/app_history.dart';
import '../data/models.dart';
import '../lit/lit_models.dart';
import '../main.dart';
import '../manga/manga_models.dart';
import '../manga/manga_repository.dart';
import 'detail_page.dart';
import 'ios27/components.dart' show IosPill;
import 'ios27/icons.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'listen_book_page.dart';
import 'lit_detail_page.dart';
import 'manga/manga_detail_page.dart';
import 'pdf_page.dart';
import 'widgets.dart';

import 'package:moyue_reader/ui/glass/glass_kit.dart';

class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key});

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  HistoryKind? _filter;
  bool _opening = false;

  Future<void> _openEntry(HistoryEntry entry) async {
    if (_opening) return;
    _opening = true;
    try {
      switch (entry.kind) {
        case HistoryKind.pdf:
          await _openPdf(entry);
        case HistoryKind.audio:
          await _openAudio(entry);
        case HistoryKind.comic:
          await _openComicDetail(entry);
        case HistoryKind.novel:
          await _openNovelDetail(entry);
        case HistoryKind.literature:
          await _openLitDetail(entry);
      }
    } catch (e) {
      if (mounted) _toast('打开失败：$e');
    } finally {
      _opening = false;
    }
    if (mounted) setState(() {});
  }

  Future<void> _openPdf(HistoryEntry entry) async {
    final exists = await File(entry.path).exists();
    if (!mounted) return;
    if (!exists) {
      _toast('PDF 原文件已移动或删除');
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PdfPage(
          path: entry.path,
          title: entry.title,
          author: entry.author,
          startIndex: entry.pageIndex,
          onPageChanged: (i) => app.updateLitProgress(entry.path, pageIndex: i),
          onPageCount: (n) => app.updateLitProgress(entry.path, pageCount: n),
        ),
      ),
    );
  }

  Future<void> _openAudio(HistoryEntry entry) async {
    final book = entry.book;
    if (book == null) {
      _toast('这条听书记录缺少书籍信息');
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ListenBookPage(
          book: book,
          source: sources.sourceByUrl(book.sourceUrl),
          startIndex: entry.chapterIndex,
          startPositionMs: entry.positionMs,
          resume: true,
        ),
      ),
    );
  }

  /// 历史记录只是「入口」：先回到原来的源详情页，让详情页重新拉源数据，
  /// 用户再从详情页点「开始阅读」时才加载正文/漫画。以前这里直接 push
  /// ReaderPage / ComicPage，源站改了目录或图片也看不到，用户也没机会先看
  /// 目录和换源。
  Future<void> _openNovelDetail(HistoryEntry entry) async {
    final book = entry.book;
    if (book == null) {
      _toast('这条记录缺少书籍信息');
      return;
    }
    await Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => DetailPage(book: book)));
  }

  /// 文献：本地文献有自己的详情页（能看摘要、重新加载文件、从「开始阅读」
  /// 进入）。`lit://<path>` 的 path 直接还原成 [LitFile]。
  Future<void> _openLitDetail(HistoryEntry entry) async {
    final book = entry.book;
    if (book == null) {
      _toast('这条记录缺少书籍信息');
      return;
    }
    final raw = book.bookUrl;
    if (!raw.startsWith('lit://')) {
      await _openNovelDetail(entry);
      return;
    }
    final path = raw.substring(6);
    if (path.isEmpty) {
      _toast('这条文献记录缺少文件路径');
      return;
    }
    var ext = book.kind.trim().toLowerCase();
    final dot = path.lastIndexOf('.');
    if (ext.isEmpty && dot >= 0 && dot < path.length - 1) {
      ext = path.substring(dot + 1).toLowerCase();
    }
    // 没下载过的文献，历史里存的是 `lit://<source>:<id>`（如 libgen:md5）。
    // 还原成 LitHit 仍进文献详情页；已下载的 `<path>` 走 LitFile。
    final colon = path.indexOf(':');
    final source = colon > 0 ? path.substring(0, colon) : '';
    const litSources = {'libgen', 'scihub', 'se', 'arxiv'};
    final Widget page;
    if (litSources.contains(source) && !path.contains('/')) {
      page = LitDetailPage(
        hit: LitHit(
          source: source,
          id: path.substring(colon + 1),
          title: book.name,
          author: book.author,
          summary: book.intro,
          ext: ext,
        ),
      );
    } else {
      final name = path.split(RegExp(r'[/\\]')).last;
      page = LitDetailPage(
        file: LitFile(
          path: path,
          filename: name,
          bytes: 0,
          title: book.name,
          author: book.author,
          source: book.sourceName,
          ext: ext,
        ),
      );
    }
    await Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => page));
  }

  /// 漫画：由历史里的书 + 目录反推原图源和本子 id，打开 [MangaDetailPage]。
  /// 详情页的 `_open` 会重新请求图源目录，再从「开始阅读」进入阅读页。
  Future<void> _openComicDetail(HistoryEntry entry) async {
    final book = entry.book;
    if (book == null) {
      _toast('这条记录缺少书籍信息');
      return;
    }
    // 目录里的 `manga:<sourceId>:<comicId>:<cid>` 是最可靠的来源；
    // 老条目没有 `manga:` 前缀时，按图源根地址 / bookUrl 路径反查。
    final shelfItem = app.shelfItemForId(book.id);
    var item =
        shelfItem ??
        ShelfItem(
          book: book,
          chapterCount: entry.chapterCount,
          chapterIndex: entry.chapterIndex,
          pageIndex: entry.pageIndex,
          scrollOffset: entry.scrollOffset,
          updatedAt: entry.updatedAt,
        );
    if (shelfItem != null && entry.chapterCount > shelfItem.totalChapters) {
      item = shelfItem.copyWith(chapterCount: entry.chapterCount);
    }
    item = await app.ensureToc(item);
    final chapters = item.chapters;
    final ref = MangaRepository.parseChapterUrl(
      chapters.isEmpty ? '' : chapters.first.url,
    );

    var sourceId = ref?.sourceId ?? '';
    if (sourceId.isEmpty) {
      for (final s in manga.all) {
        if (s.baseUrl == book.sourceUrl) {
          sourceId = s.id;
          break;
        }
      }
    }
    if (sourceId.isEmpty) {
      _toast('这本书没有关联漫画图源，去漫画书城重新搜索加入');
      return;
    }

    var comicId = ref?.comicId ?? '';
    if (comicId.isEmpty) {
      final segs = Uri.tryParse(book.bookUrl)?.pathSegments ?? const [];
      for (final s in segs.reversed) {
        if (s.isNotEmpty) {
          comicId = s;
          break;
        }
      }
    }
    if (comicId.isEmpty) {
      _toast('这本漫画缺少图源地址，无法打开详情');
      return;
    }
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MangaDetailPage(
          brief: MangaBrief(
            id: comicId,
            title: book.name,
            cover: book.coverUrl,
            sourceId: sourceId,
            url: book.bookUrl,
            latest: book.lastChapter,
          ),
        ),
      ),
    );
  }

  Future<void> _confirmClear() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => GlassAlertDialog(
        title: const Text('清空历史记录？'),
        content: const Text(
          '会移除本机全部阅读、漫画、文献、PDF 和听书历史。\n'
          '书架、书签、下载和原文件不会受到影响。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: AppColors.danger),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    ScaffoldMessenger.of(context).clearSnackBars();
    final removed = await AppHistory.instance.clear();
    if (!mounted) return;
    setState(() => _filter = null);
    if (removed.isEmpty) {
      _toast('历史记录已清空');
      return;
    }
    // 不是只弹「已清空」：把清空前的整份历史攥在手里，给一条真正能用的撤销。
    final m =
        rootMessengerKey.currentState ?? ScaffoldMessenger.maybeOf(context);
    if (m == null) {
      _toast('历史记录已清空');
      return;
    }
    m
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          duration: _historySnackDuration,
          persist: false,
          content: Text('已清空 ${removed.length} 条历史记录'),
          action: SnackBarAction(
            label: '撤销',
            onPressed: () => AppHistory.instance.restoreAll(removed),
          ),
        ),
      );
  }

  void _delete(HistoryEntry entry) {
    AppHistory.instance.remove(entry.id);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          duration: _historySnackDuration,
          persist: false,
          content: Text('已删除「${entry.title}」'),
          action: SnackBarAction(
            label: '撤销',
            onPressed: () => AppHistory.instance.restore(entry),
          ),
        ),
      );
  }

  void _toast(String msg) {
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(duration: _historySnackDuration, content: Text(msg)),
      );
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final history = AppHistory.instance;
    return AnimatedBuilder(
      animation: history,
      builder: (context, _) {
        final all = history.entries;
        final filtered = _filter == null
            ? all
            : all.where((e) => e.kind == _filter).toList(growable: false);
        const headH = 52.0;
        final topInset = PageChrome.topInsetOf(context, headH);
        return PageChrome(
          headerHeight: headH,
          background: AppColors.bg,
          header: _navBar(context, all.length),
          content: all.isEmpty
              ? SingleChildScrollView(
                  padding: EdgeInsets.only(top: topInset),
                  child: const EmptyHint(
                    icon: IosIcons.history_rounded,
                    title: '还没有历史记录',
                    hint: '读过或听过的内容会保存在这里，点开就能接着读。',
                  ),
                )
              : _content(context, all, filtered, topInset),
        );
      },
    );
  }

  Widget _navBar(BuildContext context, int count) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 4, 12, 4),
      child: Row(
        children: [
          const NavBack(),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              '历史记录',
              style: T.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (count > 0)
            Pressable(
              onTap: _confirmClear,
              child: Container(
                constraints: const BoxConstraints(
                  minHeight: Ios27Sizes.touchTarget,
                ),
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(
                  horizontal: Ios27Spacing.tight,
                ),
                child: Text(
                  '清空',
                  style: T.label.copyWith(color: AppColors.danger),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _content(
    BuildContext context,
    List<HistoryEntry> all,
    List<HistoryEntry> filtered,
    double topInset,
  ) {
    final bottom = MediaQuery.paddingOf(context).bottom + 28;
    final rows = <Object>[];
    String? dayKey;
    for (final e in filtered) {
      final at = DateTime.fromMillisecondsSinceEpoch(e.updatedAt);
      final key = '${at.year}-${at.month}-${at.day}';
      if (key != dayKey) {
        dayKey = key;
        rows.add(_HistoryDay(at));
      }
      rows.add(e);
    }
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: Layout.listMaxWidth),
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(16, topInset + 4, 16, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _summary(all),
                    const SizedBox(height: 12),
                    _filters(all),
                    const SizedBox(height: 4),
                  ],
                ),
              ),
            ),
            if (filtered.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(16, 24, 16, bottom),
                  child: EmptyHint(
                    icon: _iconOf(_filter ?? HistoryKind.novel),
                    title: '还没有${_filter?.label ?? ''}记录',
                    hint: '看过之后会出现在这里。',
                  ),
                ),
              )
            else
              SliverPadding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, bottom),
                sliver: SliverList.builder(
                  itemCount: rows.length,
                  itemBuilder: (context, index) {
                    final row = rows[index];
                    if (row is _HistoryDay) return _dayHeader(row.at);
                    final e = row as HistoryEntry;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: _HistoryTile(
                        entry: e,
                        removedFromShelf: _removedFromShelf(e),
                        onTap: () => _openEntry(e),
                        onDelete: () => _delete(e),
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _summary(List<HistoryEntry> all) {
    final now = DateTime.now();
    final today = all.where((e) {
      final d = DateTime.fromMillisecondsSinceEpoch(e.updatedAt);
      return d.year == now.year && d.month == now.month && d.day == now.day;
    }).length;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: ShapeDecoration(
        color: AppColors.accentSoft,
        shape: Ios27Radii.shape(Ios27Radii.lg),
      ),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AppColors.surface.withValues(alpha: 0.72),
              shape: BoxShape.circle,
            ),
            child: Icon(
              IosIcons.history_rounded,
              size: 18,
              color: AppColors.accent,
            ),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '今天 $today 条 · 共 ${all.length} 条',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: AppColors.ink,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '小说、漫画、文献、PDF 与听书统一记录，只保存在本机',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: T.caption,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _filters(List<HistoryEntry> all) {
    final counts = <HistoryKind, int>{};
    for (final entry in all) {
      counts[entry.kind] = (counts[entry.kind] ?? 0) + 1;
    }
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          IosPill(
            label: '全部',
            count: all.length,
            active: _filter == null,
            onTap: () => setState(() => _filter = null),
          ),
          for (final kind in HistoryKind.values) ...[
            const SizedBox(width: 8),
            IosPill(
              label: kind.label,
              count: counts[kind] ?? 0,
              active: _filter == kind,
              onTap: () => setState(() => _filter = kind),
            ),
          ],
        ],
      ),
    );
  }

  bool _removedFromShelf(HistoryEntry entry) {
    if (entry.kind == HistoryKind.audio || entry.kind == HistoryKind.pdf) {
      return false;
    }
    final book = entry.book;
    if (book == null) return false;
    return app.shelfItemForId(book.id) == null;
  }

  Widget _dayHeader(DateTime at) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 8, 2, 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              _dayLabel(at),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: T.section,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            '${at.month.toString().padLeft(2, '0')}-'
            '${at.day.toString().padLeft(2, '0')}',
            style: T.caption,
          ),
        ],
      ),
    );
  }
}

class _HistoryDay {
  const _HistoryDay(this.at);

  final DateTime at;
}

const _historySnackDuration = Duration(seconds: 3);

class _HistoryTile extends StatelessWidget {
  const _HistoryTile({
    required this.entry,
    required this.removedFromShelf,
    required this.onTap,
    required this.onDelete,
  });

  final HistoryEntry entry;
  final bool removedFromShelf;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final at = DateTime.fromMillisecondsSinceEpoch(entry.updatedAt);
    final hm =
        '${at.hour.toString().padLeft(2, '0')}:'
        '${at.minute.toString().padLeft(2, '0')}';
    final meta = <String>[
      if (entry.author.trim().isNotEmpty) entry.author.trim(),
      if (entry.sourceName.trim().isNotEmpty) entry.sourceName.trim(),
      if (removedFromShelf) '已移出书架',
    ].join(' · ');
    final pct = entry.progress > 0 ? '${(entry.progress * 100).round()}%' : '';
    return Pressable(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 10, 6, 10),
        decoration: ShapeDecoration(
          color: AppColors.surface,
          shape: Ios27Radii.shape(Ios27Radii.md),
        ),
        child: Row(
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                ClipRRect(
                  borderRadius: Ios27Radii.radius(Ios27Radii.sm),
                  child: Cover(
                    url: entry.coverUrl,
                    title: entry.title,
                    width: 44,
                    height: 60,
                  ),
                ),
                Positioned(
                  right: -3,
                  bottom: -3,
                  child: Container(
                    width: 19,
                    height: 19,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: AppColors.surface,
                      shape: BoxShape.circle,
                      border: Border.all(color: AppColors.bg, width: 1.5),
                    ),
                    child: Icon(
                      _iconOf(entry.kind),
                      size: 11,
                      color: AppColors.accent,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          entry.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: AppColors.ink,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(hm, style: T.caption),
                    ],
                  ),
                  if (meta.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(
                      meta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: T.caption,
                    ),
                  ],
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          entry.progressLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: AppColors.inkSoft,
                          ),
                        ),
                      ),
                      if (pct.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        Text(
                          pct,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: AppColors.accent,
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: Ios27Radii.radius(Ios27Radii.xs),
                    child: LinearProgressIndicator(
                      value: entry.progress,
                      minHeight: 3,
                      backgroundColor: AppColors.line,
                      color: AppColors.accent,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 4),
            Semantics(
              button: true,
              label: '删除历史「${entry.title}」',
              child: Pressable(
                onTap: onDelete,
                child: SizedBox(
                  width: Ios27Sizes.touchTarget,
                  height: Ios27Sizes.touchTarget,
                  child: Center(
                    child: Icon(
                      IosIcons.delete_outline_rounded,
                      size: 18,
                      color: AppColors.inkFaint,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

IconData _iconOf(HistoryKind kind) => switch (kind) {
  HistoryKind.novel => IosIcons.menu_book_rounded,
  HistoryKind.comic => IosIcons.photo_library_outlined,
  HistoryKind.literature => IosIcons.library_books_outlined,
  HistoryKind.pdf => IosIcons.article_outlined,
  HistoryKind.audio => IosIcons.headphones_rounded,
};

String _dayLabel(DateTime at) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(at.year, at.month, at.day);
  final delta = today.difference(day).inDays;
  if (delta == 0) return '今天';
  if (delta == 1) return '昨天';
  if (at.year == now.year) return '${at.month} 月 ${at.day} 日';
  return '${at.year} 年 ${at.month} 月 ${at.day} 日';
}
