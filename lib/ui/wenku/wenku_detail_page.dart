/// 文库书籍详情 + 目录。
///
/// 加入书架时把书转成现有的 [Book]（sourceUrl = wenku），
/// 之后阅读、书签、听书、缓存全部复用原有逻辑，不另造阅读器。
library;

import 'package:moyue_reader/core/ios27.dart';
import 'package:moyue_reader/ui/ios27/icons.dart';

import 'package:flutter/material.dart';

import '../../core/layout.dart';
import '../../core/theme.dart';
import '../../data/app_history.dart';
import '../../data/models.dart';
import '../../main.dart';
import '../../wenku/wenku_binder.dart';
import '../../wenku/wenku_exception.dart';
import '../../wenku/wenku_models.dart';
import '../../wenku/wenku_rules.dart';
import '../download_sheet.dart';
import '../reader_page.dart';
import '../shelf_reading.dart';
import '../ios27/page_chrome.dart';
import '../ios27/tablet.dart';
import '../motion/stagger.dart';
import '../widgets.dart';

class WenkuDetailPage extends StatefulWidget {
  const WenkuDetailPage({super.key, required this.bookId, required this.title});

  final int bookId;
  final String title;

  @override
  State<WenkuDetailPage> createState() => _WenkuDetailPageState();
}

class _WenkuDetailPageState extends State<WenkuDetailPage> {
  WenkuBook? _book;
  late ({Book book, List<Chapter> chapters}) _bound;
  List<_TocRow> _rows = const [];
  bool _loading = true;
  String? _error;
  int _loadGen = 0;
  bool _onShelf = false;
  bool _adding = false;
  bool _opening = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    // 重试可能连点：只认最后一次加载，旧详情/旧错误不能覆盖新结果。
    final gen = ++_loadGen;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final book = await wenku.detail(widget.bookId);
      final chapters = await wenku.toc(book);
      if (!mounted || gen != _loadGen) return;
      setState(() {
        _book = book;
        _bound = WenkuBinder.toShelf(book, chapters);
        _rows = _tocRows(_bound.chapters);
        _onShelf = app.contains(_bound.book);
        _loading = false;
      });
      // 打开文库详情页即记入统一历史（与阅读页共用记录，不覆盖旧进度）。
      AppHistory.instance.touchBook(
        _bound.book,
        kind: AppHistory.kindOfBook(_bound.book),
      );
    } on WenkuException catch (e) {
      if (!mounted || gen != _loadGen) return;
      setState(() {
        _loading = false;
        _error = e.message;
      });
    } catch (e) {
      if (!mounted || gen != _loadGen) return;
      setState(() {
        _loading = false;
        _error = '加载失败：$e';
      });
    }
  }

  // 页面只保留目录快照，进度每次从书架拿，避免返回详情后仍停在旧章节。
  Future<ShelfItem?> _ensureShelf() async {
    if (_book == null || _bound.chapters.isEmpty) return null;
    await addToShelfWithHistory(_bound.book, _bound.chapters);
    final item = app.find(_bound.book);
    if (mounted && item != null && !_onShelf) setState(() => _onShelf = true);
    return item;
  }

  Future<void> _addToShelf() async {
    if (_book == null || _bound.chapters.isEmpty || _adding) return;
    setState(() => _adding = true);
    try {
      final item = await _ensureShelf();
      if (!mounted || item == null) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('已加入书架，共 ${_bound.chapters.length} 章'),
          duration: const Duration(seconds: 2),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('加入失败：$e')));
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }

  Future<void> _read([int? index]) async {
    if (_opening || _bound.chapters.isEmpty) return;
    _opening = true;
    try {
      // 默认只记录历史，不自动入架；点详情页「加入书架」才真正加入。
      final it = await buildReadingShelfItem(
        _bound.book,
        _bound.chapters,
        startChapter: index,
      );
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => ReaderPage(
            item: it,
            startIndex: index ?? it.chapterIndex,
            startPage: it.pageIndex > 0 ? it.pageIndex : null,
          ),
        ),
      );
      if (mounted) setState(() => _onShelf = app.contains(_bound.book));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('打开失败：$e')));
      }
    } finally {
      _opening = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return PageChrome(
      headerHeight: 54,
      background: AppColors.bg,
      header: _topBar(),
      content: Builder(
        builder: (context) {
          final topInset = PageChrome.topInsetOf(context, 54);
          return TabletFrame(
            maxWidth: Layout.listMaxWidth,
            child: _body(topInset),
          );
        },
      ),
    );
  }

  Widget _topBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(NavBack.leading, 6, 16, 4),
      child: Row(
        children: [
          const NavBack(),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              widget.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: T.section,
            ),
          ),
        ],
      ),
    );
  }

  Widget _body(double topInset) {
    if (_loading) {
      return Padding(
        padding: EdgeInsets.only(top: topInset),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(height: 14),
              Text('正在取书页与目录…', style: T.caption),
            ],
          ),
        ),
      );
    }

    if (_error != null) {
      return SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(28, topInset + 50, 28, 24),
        child: Column(
          children: [
            Icon(
              IosIcons.cloud_off_rounded,
              size: 36,
              color: AppColors.inkSoft.withValues(alpha: 0.5),
            ),
            const SizedBox(height: 16),
            Text(
              _error!,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13.5,
                height: 1.65,
                color: AppColors.inkSoft,
              ),
            ),
            const SizedBox(height: 22),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [PrimaryButton(label: '重试', onTap: _load)],
            ),
          ],
        ),
      );
    }

    final b = _book!;
    // 目录按卷分组后会展开成几百个 Pressable + Row。原来 `ListView(children:
    // [..._chapterList()])` 是**一次性把全部章节 widget 建出来**，长书（几十卷、
    // 上千章）打开详情页那一下就是上千个 widget 同步构建，首帧明显卡。
    // 改成 CustomScrollView：头部照旧，目录段用 SliverList.builder 懒建，
    // 卷标题和章节行都降级成「廉价的行描述」，只建可见那几十行。
    final rows = _rows;
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(16, topInset + 6, 16, 0),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _infoCard(b),
                const SizedBox(height: 16),
                _actions(),
                if (b.intro.isNotEmpty) ...[
                  const SizedBox(height: 20),
                  Text('内容简介', style: T.section),
                  const SizedBox(height: 8),
                  Text(
                    b.intro,
                    style: TextStyle(
                      fontSize: 13.5,
                      height: 1.75,
                      color: AppColors.inkSoft,
                    ),
                  ),
                ],
                const SizedBox(height: 22),
                Row(
                  children: [
                    Text('目录', style: T.section),
                    const SizedBox(width: 8),
                    Text('${_bound.chapters.length} 章', style: T.caption),
                  ],
                ),
                const SizedBox(height: 10),
              ],
            ),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 30),
          sliver: SliverList.builder(
            itemCount: rows.length,
            // 【v1.32.0 错峰入场】头两屏逐行落位。
            itemBuilder: (context, i) => StaggerItem.maybe(
              index: i,
              group: 'wenku-toc',
              track: false,
              child: _tocRowWidget(rows[i]),
            ),
          ),
        ),
      ],
    );
  }

  Widget _infoCard(WenkuBook b) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Cover(
          url: b.cover ?? '',
          title: b.name,
          width: 92,
          height: 126,
          referer: WenkuRules.defaultBase + '/',
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                b.name,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                  height: 1.35,
                ),
              ),
              const SizedBox(height: 8),
              Text(b.author.isEmpty ? '作者未知' : b.author, style: T.caption),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  if (b.status.isNotEmpty) _chip(b.status),
                  if (b.wordCount.isNotEmpty) _chip(b.wordCount),
                  if (b.category.isNotEmpty) _chip(b.category),
                ],
              ),
              if (b.lastUpdate.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text('更新 ${b.lastUpdate}', style: T.caption),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _chip(String text) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: ShapeDecoration(
      color: AppColors.accentSoft,
      shape: Ios27Radii.shape(Ios27Radii.xs),
    ),
    child: Text(
      text,
      style: TextStyle(
        fontSize: 11,
        color: AppColors.accent,
        fontWeight: FontWeight.w500,
      ),
    ),
  );

  Widget _actions() {
    return Row(
      children: [
        Expanded(
          child: _onShelf
              ? GhostButton(label: '已在书架', onTap: _read)
              : PrimaryButton(
                  label: _adding ? '加入中…' : '加入书架',
                  onTap: _adding ? null : _addToShelf,
                ),
        ),
        const SizedBox(width: 10),
        if (_onShelf)
          Expanded(
            child: PrimaryButton(label: '开始阅读', onTap: _read),
          ),
        const SizedBox(width: 10),
        Pressable(
          onTap: _downloadAll,
          child: Container(
            height: 46,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            alignment: Alignment.center,
            decoration: ShapeDecoration(shape: Ios27Radii.shape(Ios27Radii.md)),
            child: Row(
              children: [
                IosIcon(IosIcons.download_rounded, size: 18, color: AppColors.ink),
                const SizedBox(width: 5),
                Text(
                  '下载',
                  style: TextStyle(fontSize: 13.5, color: AppColors.ink),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// 下载整本书（正文，可选音频）到本地
  Future<void> _downloadAll() async {
    final item = await _ensureShelf();
    if (!mounted || item == null) return;
    // 和普通书源、书架、下载页同一个面板：既能下，也能直接分享整本/本章
    await showBookIo(context, item);
  }

  /// 只下载某一卷
  Future<void> _downloadVolume(String volume, int from, int to) async {
    final item = await _ensureShelf();
    if (!mounted || item == null) return;
    await showDownloadSheet(
      context,
      item: item,
      allowShare: false,
      range: DownloadRange(
        from: from,
        to: to,
        label: '$volume · ${to - from + 1} 章',
      ),
      defaultAudio: false,
    );
  }

  /// 只在重新加载目录时分卷。SliverList 仍然按需创建可见行。
  List<_TocRow> _tocRows(List<Chapter> chapters) {
    final rows = <_TocRow>[];
    var start = 0;
    final groups = <String, List<Chapter>>{};
    for (final c in chapters) {
      groups.putIfAbsent(c.volume, () => []).add(c);
    }
    groups.forEach((volume, list) {
      if (volume.isNotEmpty) {
        rows.add(_TocRow.volume(volume, start, start + list.length - 1));
      }
      for (final c in list) {
        rows.add(_TocRow.chapter(start, c.name));
        start++;
      }
    });
    return rows;
  }

  Widget _tocRowWidget(_TocRow row) {
    if (row.isVolume) {
      return Padding(
        padding: const EdgeInsets.only(top: 10, bottom: 6),
        child: Row(
          children: [
            Expanded(
              child: Text(
                row.volume!,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.accent,
                ),
              ),
            ),
            Pressable(
              onTap: () => _downloadVolume(row.volume!, row.from, row.to),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                child: IosIcon(
                  IosIcons.download_rounded,
                  size: 15,
                  color: AppColors.accent,
                ),
              ),
            ),
          ],
        ),
      );
    }
    return Pressable(
      onTap: () => _read(row.index),
      scale: 0.99,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 9),
        child: Row(
          children: [
            Expanded(
              child: Text(
                row.name!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13.5),
              ),
            ),
            Icon(
              IosIcons.chevron_right_rounded,
              size: 16,
              color: AppColors.inkSoft.withValues(alpha: 0.5),
            ),
          ],
        ),
      ),
    );
  }
}

/// 目录行描述：卷标题行 or 章节行。只存值，不持有 Widget，配合
/// [SliverList.builder] 懒建 —— 目录很长时打开详情页不再一次性构造几百上千行。
class _TocRow {
  final bool isVolume;
  final String? volume;
  final int from;
  final int to;
  final int index;
  final String? name;

  const _TocRow.volume(this.volume, this.from, this.to)
    : isVolume = true,
      index = -1,
      name = null;

  const _TocRow.chapter(this.index, this.name)
    : isVolume = false,
      volume = null,
      from = -1,
      to = -1;
}
