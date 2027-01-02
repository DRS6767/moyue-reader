///
/// 以前这里叫「章节缓存」，只能删——用户下完一本书想发出去还得绕回书架。
/// 现在每本书、每一章旁边都能直接分享，还能勾选多章一起分享 / 一起删，
/// 和书架、详情页、阅读页共用同一个 [shareBook] 出口。
library;

import '../core/recent_deletes.dart';
import 'dart:async';

import 'package:moyue_reader/core/ios27.dart';
import 'package:moyue_reader/ui/ios27/icons.dart';

import 'package:flutter/material.dart';

import '../core/native.dart';
import '../core/layout.dart';
import '../core/theme.dart';
import '../data/models.dart';
import '../data/task_board.dart';
import '../lit/lit_models.dart';
import '../lit/lit_repo.dart';
import '../main.dart';
import 'detail_page.dart';
import 'download_sections.dart';
import 'download_sheet.dart';
import 'download_tasks_page.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'lit_detail_page.dart';
import 'motion/rolling_number.dart';
import 'motion/stagger.dart';
import 'widgets.dart';

import 'package:moyue_reader/ui/glass/glass_kit.dart';

class DownloadPage extends StatefulWidget {
  const DownloadPage({super.key});

  @override
  State<DownloadPage> createState() => _DownloadPageState();
}

class _DownloadPageState extends State<DownloadPage> {
  /// 四组数据各自就绪（性能卡 A3 第二次交付的后续小改：不再 `Future.wait`
  /// 等最慢的一组；已完成的正文 / 漫画 / 文献立即可操作，未就绪的不能误删）。
  late final DownloadSectionsController _sections;

  /// 朗读音频缓存（离线能听的那部分）占用
  int get _audioBytes => _sections.audioReady ? _sections.audioBytes : 0;

  List<CachedBookGroup> get _groups => _sections.novels;
  List<CachedComicGroup> get _comicGroups => _sections.comics;
  List<LitFile> get _litFiles => _sections.lits;
  Set<String> get _selected => _sections.selected;
  Set<String> get _expanded => _sections.expanded;

  /// 展开分组时，章数超过这个值就改用懒建 + 内部滚动。
  ///
  /// 下载页里一本书动辄几千章全下过；原来 `for (var i...)` 在展开的一瞬间
  /// 把每一行都建出来，卡顿肉眼可见（同 v1.23.85 修过的长目录问题）。
  /// 小分组仍按原来的方式平铺，高度才是精确的、不出现多余空白。
  static const int _kLazyExpandLimit = 12;

  /// 懒建展开区的固定高度（约 9 行），超出的在框内滚。
  static const double _kLazyExpandHeight = 380;

  @override
  void initState() {
    super.initState();
    _sections = DownloadSectionsController(
      loadNovels: () => app.listCache(),
      loadComics: () => app.listComicCache(),
      loadLits: () async {
        // 先记版本再枚举：枚举期间若别的入口改了文献目录，这个快照就过期了。
        final rev = LitRepo.revision;
        final files = await LitRepo.instance.listFiles();
        return (files: files, revision: rev);
      },
      loadAudio: () => tts.audioCacheBytes(),
      onLitsLoaded: (files, rev) async {
        // 下载目录里的文献同时补进书架：复用同轮枚举到的快照，不再二次
        // 枚举 `files/lit/`；期间文件变过则 AppState 会退回重新枚举。
        if (files.isEmpty) return;
        await app.syncLitShelf(snapshot: files, snapshotRevision: rev);
      },
    );
    RecentDeletes.instance.restored.addListener(_load);
    _sections.addListener(_onSectionsChanged);
    _sections.load();
  }

  @override
  void dispose() {
    RecentDeletes.instance.restored.removeListener(_load);
    _sections.removeListener(_onSectionsChanged);
    _sections.dispose();
    super.dispose();
  }

  void _onSectionsChanged() {
    if (mounted) setState(() {});
  }

  /// 重新加载四组（旧轮次的结果由代次挡掉）。
  Future<void> _load({bool retry = false}) async {
    _sections.load(onlyFailed: retry);
  }

  Future<void> _clearAudio() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => GlassAlertDialog(
        backgroundColor: AppColors.surface,
        title: Text('清理朗读音频', style: T.section),
        content: const Text(
          '会删掉已合成的朗读音频，正文保留。\n'
          '之后重新听要再合成一次（会重新联网）。\n\n'
          '自动清理策略：\n'
          '· 听完一章自动删除该章音频\n'
          '· 超过 2 天的音频自动过期\n'
          '· 总量上限 500MB，超出按最久未用裁剪',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('清理', style: TextStyle(color: AppColors.danger)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await tts.clearAudioCache();
    if (!mounted) return;
    await _load();
  }

  int get _totalChapters => _groups.fold(0, (s, g) => s + g.chapters.length);

  int get _totalComicPages =>
      _comicGroups.fold(0, (s, g) => s + g.chapters.length);

  int get _totalBytes =>
      _groups.fold<int>(0, (s, g) => s + g.bytes) +
      _comicGroups.fold<int>(0, (s, g) => s + g.bytes) +
      _litFiles.fold<int>(0, (s, f) => s + f.bytes);

  /// 全选 / 取消全选用的路径总数。只数不建列表。
  int get _allPathCount => _sections.allPathCount;

  void _toggle(String path) => _sections.toggleSelected(path);

  void _toggleGroup(CachedBookGroup g) => _sections.toggleGroup(g);

  /// 分组信息 → 书架上的那本书（已移出书架时为 null）
  ShelfItem? _itemOf(CachedBookGroup g) => app.shelfItemForKey(g.bookKey);

  /// 分享整本：书还在书架上就走统一下载/分享接口，
  /// 已下载的直接把本机那份发出去，缺的会先补齐。
  Future<void> _shareGroup(CachedBookGroup g) async {
    final item = _itemOf(g);
    if (item != null) {
      await shareBook(context, item);
      return;
    }
    // 已移出书架：只能分享还留在本机的那部分
    await _shareParts(g.bookName, g.chapters);
  }

  Future<void> _shareChapter(CachedBookGroup g, int index) async {
    final item = _itemOf(g);
    if (item != null && index < item.chapters.length) {
      await shareBook(context, item, indexes: [index]);
      return;
    }
    await _shareParts(g.bookName, [g.chapters[index]]);
  }

  Future<void> _shareParts(
    String bookName,
    List<CachedChapter> chapters,
  ) async {
    final one = chapters.length == 1;
    // 已移出书架的残余缓存也允许挑格式：用户点的是「分享」，
    // 不该因为这本书不在架上就只能拿到 TXT。
    final format = await showExportFormatSheet(context);
    if (format == null || !mounted) return;
    final file = await app.exportCached(
      bookName: bookName,
      parts: [for (final c in chapters) TxtPart.file(c.chapterName, c.path)],
      fileName: one ? '$bookName - ${chapters.first.chapterName}' : bookName,
      format: format,
    );
    final ok = await Native.shareFile(file.path, subject: bookName);
    if (!ok && mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('没有找到可以接收文件的应用')));
    }
  }

  /// 只清「阅读时自动下载」的章，保留用户主动下载的。
  ///
  /// 这是「自动下载 ≠ 手动下载」真正有用的一处：一本书 800 章看过 400 章，
  /// 只刻意下了最新 20 章，想腾空间时不必二选一。
  Future<void> _clearReadingCache(CachedBookGroup g) async {
    final loose = g.chapters.where((c) => !c.downloaded).toList();
    if (loose.isEmpty) return;
    final keep = g.chapters.length - loose.length;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => GlassAlertDialog(
        backgroundColor: AppColors.surface,
        title: Text('清理自动下载', style: T.section),
        content: Text(
          '将从《${g.bookName}》删除 ${loose.length} 章「阅读时自动下载」的正文，'
          '保留你主动下载的 $keep 章。\n'
          '本次运行内可在设置的「最近删除」恢复，阅读进度和划线不受影响。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('清理', style: TextStyle(color: AppColors.danger)),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await app.deleteCacheFiles(loose.map((c) => c.path));
    if (!mounted) return;
    _sections.forgetSelected(loose.map((c) => c.path));
    await _load();
  }

  Future<void> _deleteGroup(CachedBookGroup g) async {
    final ok = await _confirmDelete(g.chapters.length, g.bookName);
    if (!ok) return;
    await app.deleteCacheFiles(g.chapters.map((c) => c.path));
    if (!mounted) return;
    _sections.forgetSelected(g.chapters.map((c) => c.path));
    _sections.clearExpanded(g.bookKey);
    await _load();
  }

  Future<bool> _confirmDelete(int count, String what) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => GlassAlertDialog(
        backgroundColor: AppColors.surface,
        title: Text('删除下载', style: T.section),
        content: Text(
          '将从本机删除$what的 $count 章。\n'
          '书架、阅读进度和划线都不受影响，本次运行内可在设置的「最近删除」恢复。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('删除', style: TextStyle(color: AppColors.danger)),
          ),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _deleteSelected() async {
    final paths = _selected.toList();
    if (paths.isEmpty) return;
    final ok = await _confirmDelete(paths.length, '选中内容');
    if (!ok) return;
    await app.deleteCacheFiles(paths);
    if (!mounted) return;
    _sections.forgetSelected(paths);
    await _load();
  }

  /// 分享勾选的章节。跨书多选没法合成一个文件，所以要求同一本书。
  Future<void> _shareSelected() async {
    if (_selected.isEmpty) return;
    CachedBookGroup? group;
    for (final g in _groups) {
      if (g.chapters.any((c) => _selected.contains(c.path))) {
        if (group != null && group.bookKey != g.bookKey) {
          group = null;
          break;
        }
        group = g;
      }
    }
    if (group == null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('一次只能分享一本书，请只勾同一本的章节')));
      return;
    }
    final indexes = <int>[
      for (final c in group.chapters)
        if (_selected.contains(c.path)) c.index,
    ];
    final item = _itemOf(group);
    if (item != null) {
      await shareBook(context, item, indexes: indexes);
      return;
    }
    await _shareParts(
      group.bookName,
      group.chapters.where((c) => _selected.contains(c.path)).toList(),
    );
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    // 全选判定只看计数：原来 `_allPaths.length` 每帧都展开成一张新列表。
    final totalPaths = _allPathCount;
    final allSelected = totalPaths > 0 && _selected.length == totalPaths;

    const headH = 52.0;
    final topInset = PageChrome.topInsetOf(context, headH);
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: PageChrome(
        headerHeight: headH,
        background: AppColors.bg,
        header: Padding(
          padding: const EdgeInsets.fromLTRB(6, 4, 12, 4),
          child: Row(
            children: [
              const NavBack(),
              const SizedBox(width: 4),
              Expanded(child: Text('下载', style: T.title)),
              // 【v1.26.30】「下载任务」入口：后台在跑什么，一点就能看到。
              // 有任务在跑时图标换成实心沙漏并带一个数字点，用户不用猜。
              _tasksButton(),
              if (_sections.canDelete(DownloadSection.novels) &&
                  _groups.isNotEmpty)
                TextButton(
                  onPressed: () => _sections.toggleAll(),
                  child: Text(allSelected ? '取消全选' : '全选'),
                ),
              const SizedBox(width: 8),
            ],
          ),
        ),
        // 【v1.26.38】平板上整块内容收到 720 居中（含顶部的统计条与底部的
        // 批量操作条）：这两条在 1200 宽的屏上会横贯整屏，按钮变成两条长条。
        content: TabletFrame(
          maxWidth: Layout.listMaxWidth,
          child: CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.only(top: topInset),
                  child: _statsBar(),
                ),
              ),
              if (_sections.isEmpty)
                const SliverFillRemaining(
                  hasScrollBody: false,
                  child: EmptyHint(
                    icon: IosIcons.download_outlined,
                    title: '还没有下载内容',
                    hint: '小说在阅读页目录、漫画在阅读页右上角、文献在文献库下载。',
                  ),
                )
              else
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(14, 0, 14, 24),
                  sliver: SliverList(
                    delegate: SliverChildListDelegate([
                      ..._sectionChildren(
                        '小说',
                        DownloadSection.novels,
                        emptyText: '还没有下载的小说',
                        cards: [
                          for (var i = 0; i < _groups.length; i++)
                            EnterIn(index: i, child: _groupCard(_groups[i])),
                        ],
                      ),
                      ..._sectionChildren(
                        '漫画',
                        DownloadSection.comics,
                        emptyText: '还没有下载的漫画',
                        cards: [
                          for (var i = 0; i < _comicGroups.length; i++)
                            EnterIn(
                              index: i,
                              child: _comicCard(_comicGroups[i]),
                            ),
                        ],
                      ),
                      ..._sectionChildren(
                        '文献',
                        DownloadSection.lits,
                        emptyText: '还没有下载的文献',
                        cards: [
                          for (var i = 0; i < _litFiles.length; i++)
                            EnterIn(index: i, child: _litCard(_litFiles[i])),
                        ],
                      ),
                    ]),
                  ),
                ),
            ],
          ),
        ),
      ),
      bottomNavigationBar:
          _sections.canDelete(DownloadSection.novels) && _selected.isNotEmpty
          ? _actionBar()
          : null,
    );
  }

  /// 一个分组自己的标题 / 加载中 / 失败重试 / 卡片列表。
  ///
  /// 四组互不等待：已就绪的组直接显示内容；没就绪的组只在自己的位置转圈，
  /// 失败也只影响这一组，可单独重试，不会把已经加载好的其它组一起打回加载态。
  List<Widget> _sectionChildren(
    String title,
    DownloadSection section, {
    required List<Widget> cards,
    required String emptyText,
  }) {
    final ready = _sections.isReady(section);
    final error = _sections.errorOf(section);
    if (error != null) {
      return [
        _section(title),
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 4, 6, 10),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '加载失败：$error',
                  style: T.caption,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Pressable(
                onTap: () => _load(retry: true),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 6,
                  ),
                  child: Text(
                    '重试',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppColors.accent,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ];
    }
    if (!ready) {
      return [
        _section(title),
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 6, 6, 12),
          child: Row(
            children: [
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 1.6),
              ),
              const SizedBox(width: 8),
              Text('加载中…', style: T.caption),
            ],
          ),
        ),
      ];
    }
    if (cards.isEmpty) {
      return [
        _section(title),
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 2, 6, 10),
          child: Text(emptyText, style: T.caption),
        ),
      ];
    }
    return [_section(title), ...cards];
  }

  /// 「下载任务」按钮：进 [DownloadTasksPage] 看后台正在跑什么。
  ///
  /// 有任务在跑时右上角带一个小圆点，且图标换成实心沙漏 —— 用户扫一眼
  /// 就知道「后台还有东西在转」，不用先进页面再确认。
  Widget _tasksButton() {
    return ListenableBuilder(
      listenable: TaskBoard.instance,
      builder: (_, _) {
        final running = TaskBoard.instance.runningCount;
        return Padding(
          padding: const EdgeInsets.only(right: 2),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              IconButton(
                tooltip: running > 0 ? '后台还有 $running 个任务' : '下载任务',
                icon: Icon(
                  running > 0
                      ? IosIcons.hourglass_bottom_rounded
                      : IosIcons.timer_outlined,
                  size: 21,
                ),
                onPressed: () async {
                  await Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const DownloadTasksPage(),
                    ),
                  );
                  // 停过任务 / 看过结果，回到下载页顺手刷一次清单
                  if (mounted) await _load();
                },
              ),
              if (running > 0)
                Positioned(
                  right: 8,
                  top: 8,
                  child: IgnorePointer(
                    child: Container(
                      width: 7,
                      height: 7,
                      decoration: ShapeDecoration(
                        color: AppColors.danger,
                        shape: const CircleBorder(),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _statsBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
      child: Row(
        children: [
          Flexible(
            child: Text(
              [
                if (_totalChapters > 0) '$_totalChapters 章',
                if (_totalComicPages > 0) '$_totalComicPages 话',
                if (_litFiles.isNotEmpty) '${_litFiles.length} 篇',
                _fmt(_totalBytes),
              ].join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: T.caption,
            ),
          ),
          if (_audioBytes > 0)
            Text(' · 音频 ${_fmt(_audioBytes)}', style: T.caption)
          else if (!_sections.audioReady)
            Text(' · 音频统计中…', style: T.caption),
          const Spacer(),
          if (_sections.canDelete(DownloadSection.audio) && _audioBytes > 0)
            Pressable(
              onTap: _clearAudio,
              child: Text(
                '清理音频',
                style: TextStyle(fontSize: 12.5, color: AppColors.accent),
              ),
            ),
          if (_selected.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 12),
              child: RollingText('已选 ${_selected.length}', style: T.caption),
            ),
        ],
      ),
    );
  }

  /// 分区标题（小说 / 漫画 / 文献）
  Widget _section(String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 14, 6, 8),
      child: Row(
        children: [
          Text(title, style: T.section),
          const SizedBox(width: 8),
          Expanded(child: Divider(height: 1, color: AppColors.line)),
        ],
      ),
    );
  }

  /// 漫画：一本一卡，点名字进详情页，点箭头展开已下载的「话」。
  ///
  /// 以前整卡直接进阅读器、也没有展开：想看一眼「这本漫画到底下到第几话」
  /// 或者只想删掉其中一话，都得先进阅读器再退出来。现在和小说一卡对齐：
  /// 名字进详情页（那里能看目录），箭头展开逐话清单。
  Widget _comicCard(CachedComicGroup g) {
    final item = app.shelfItemForKey(g.bookKey);
    final expanded = _expanded.contains(g.bookKey);
    // 这一组没就绪 / 加载失败时不允许分享和删除，避免误删。
    final canAct = _sections.canDelete(DownloadSection.comics);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: ShapeDecoration(
        color: AppColors.surface,
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      child: Column(
        children: [
          Pressable(
            scale: 0.99,
            onTap: !canAct
                ? null
                : item == null
                ? () => _toggleExpanded(g.bookKey)
                : () => _openDetail(item),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 4, 12),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          g.bookName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w500,
                            height: 1.3,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '已下载 ${g.chapters.length} 话 · ${_fmt(g.bytes)}'
                          '${item == null ? ' · 已移出书架' : ''}',
                          style: T.caption,
                        ),
                      ],
                    ),
                  ),
                  _iconAction(
                    IosIcons.ios_share_rounded,
                    '分享 CBZ',
                    canAct ? () => _shareComic(g, item) : null,
                  ),
                  _iconAction(
                    IosIcons.delete_outline_rounded,
                    '删除',
                    canAct ? () => _deleteComic(g, item) : null,
                    danger: true,
                  ),
                  _expandButton(g.bookKey, expanded, enabled: canAct),
                ],
              ),
            ),
          ),
          AnimatedSize(
            duration: Motion.base,
            curve: Motion.easeOut,
            alignment: Alignment.topCenter,
            child: expanded
                ? Column(
                    children: [
                      const Divider(height: 1),
                      if (g.chapters.length > _kLazyExpandLimit)
                        SizedBox(
                          height: _kLazyExpandHeight,
                          child: ListView.builder(
                            padding: EdgeInsets.zero,
                            itemCount: g.chapters.length,
                            // 【v1.32.0 错峰入场】展开分组时头两屏逐行落位。
                            itemBuilder: (_, i) => StaggerItem.maybe(
                              index: i,
                              group: 'dl-comic:${g.bookKey}',
                              track: false,
                              child: _comicChapterRow(g, item, i),
                            ),
                          ),
                        )
                      else
                        for (var i = 0; i < g.chapters.length; i++)
                          StaggerItem.maybe(
                            index: i,
                            group: 'dl-comic:${g.bookKey}',
                            track: false,
                            child: _comicChapterRow(g, item, i),
                          ),
                    ],
                  )
                : const SizedBox(width: double.infinity),
          ),
        ],
      ),
    );
  }

  /// 漫画的一话：只有名字 + 单话删除。
  ///
  /// 不显示体积：每话几十张图，逐个目录算一遍等于把 `listComicCache` 再跑一次，
  /// 而这里的信息量（「哪几话下过」）用名字就够。
  Widget _comicChapterRow(CachedComicGroup g, ShelfItem? item, int i) {
    final idx = g.chapters[i];
    final name = (item != null && idx >= 0 && idx < item.chapters.length)
        ? item.chapters[idx].name
        : '第 ${idx + 1} 话';
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 6, 0),
      child: Row(
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 11),
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  height: 1.35,
                  color: AppColors.inkSoft,
                ),
              ),
            ),
          ),
          Pressable(
            onTap: () => _deleteComicChapter(g, item, idx),
            child: SizedBox(
              width: 40,
              height: 40,
              child: Center(
                child: Icon(
                  IosIcons.delete_outline_rounded,
                  size: 16,
                  color: AppColors.inkFaint,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _deleteComicChapter(
    CachedComicGroup g,
    ShelfItem? item,
    int index,
  ) async {
    // 按书键删单话：已移出书架的漫画也能删，不再要求先加回书架。
    await app.clearComicCacheAt(g.bookKey, index, recoverable: true);
    if (mounted) await _load();
  }

  Future<void> _shareComic(CachedComicGroup g, ShelfItem? item) async {
    if (item == null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('这本漫画已移出书架，先加回书架再分享')));
      return;
    }
    final file = await app.exportComicCbz(item, g.chapters);
    if (!mounted) return;
    if (file == null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('打包失败：本机没有可导出的图片')));
      return;
    }
    final ok = await Native.shareFile(
      file.path,
      mime: 'application/vnd.comicbook+zip',
      subject: item.book.name,
    );
    if (!ok && mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('没有找到可以接收文件的应用')));
    }
  }

  Future<void> _deleteComic(CachedComicGroup g, ShelfItem? item) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => GlassAlertDialog(
        backgroundColor: AppColors.surface,
        title: Text('删除下载', style: T.section),
        content: Text('将删除《${g.bookName}》已下载的 ${g.chapters.length} 话图片。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('删除', style: TextStyle(color: AppColors.danger)),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    // 按书键整组删除，在不在书架都能删干净。
    await app.clearComicGroup(g.bookKey, recoverable: true);
    await _load();
  }

  /// 文献：一份文件一卡，可分享 / 删除 / 进详情。
  Widget _litCard(LitFile f) {
    // 文献这一组没就绪 / 加载失败时不允许删除，避免误删。
    final canAct = _sections.canDelete(DownloadSection.lits);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: ShapeDecoration(
        color: AppColors.surface,
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      child: Pressable(
        scale: 0.99,
        onTap: !canAct
            ? null
            : () async {
                await Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => LitDetailPage(file: f)),
                );
                if (mounted) await _load();
              },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 46,
                alignment: Alignment.center,
                decoration: ShapeDecoration(
                  color: AppColors.accent.withValues(alpha: 0.10),
                  shape: Ios27Radii.shape(Ios27Radii.inner(Ios27Radii.md, 12)),
                ),
                child: Text(
                  f.ext.isEmpty ? '?' : f.ext.toUpperCase(),
                  style: TextStyle(
                    fontSize: f.ext.length > 4 ? 9 : 10.5,
                    height: 1.1,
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
                      f.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                        height: 1.3,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      [
                        if (f.author.isNotEmpty) f.author,
                        _fmt(f.bytes),
                        if (f.readableInApp) '可在应用内阅读' else '系统应用打开',
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: T.caption,
                    ),
                  ],
                ),
              ),
              _iconAction(
                IosIcons.ios_share_rounded,
                '分享',
                canAct ? () => _shareLit(f) : null,
              ),
              _iconAction(
                IosIcons.delete_outline_rounded,
                '删除',
                canAct ? () => _deleteLit(f) : null,
                danger: true,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _shareLit(LitFile f) async {
    final ok = await Native.shareFile(f.path, mime: f.mime, subject: f.title);
    if (!ok && mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('没有找到可以接收文件的应用')));
    }
  }

  Future<void> _deleteLit(LitFile f) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => GlassAlertDialog(
        backgroundColor: AppColors.surface,
        title: Text('删除下载', style: T.section),
        content: Text('将从本机删除《${f.title}》的 ${f.ext.toUpperCase()} 文件。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('删除', style: TextStyle(color: AppColors.danger)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await LitRepo.instance.deleteFile(f.path);
    await _load();
  }

  Widget _groupCard(CachedBookGroup g) {
    // 只数不建列表：原来每帧 `map(...).toList()` 再造一遍路径数组。
    var on = 0;
    for (final c in g.chapters) {
      if (_selected.contains(c.path)) on++;
    }
    final expanded = _expanded.contains(g.bookKey);
    final item = _itemOf(g);
    final total = item?.chapters.length ?? g.chapters.length;
    // 手动下载 vs 阅读时自动下载。两个数分开说，用户才知道「删掉这些会不会
    // 把刻意下的也删了」—— 以前只有一个「已下载 N 章」，全靠猜。
    var manual = 0;
    for (final c in g.chapters) {
      if (c.downloaded) manual++;
    }
    final loose = g.chapters.length - manual;
    // 小说这一组没就绪 / 加载失败时不允许勾选、分享、删除，避免误删。
    final canAct = _sections.canDelete(DownloadSection.novels);

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: ShapeDecoration(
        color: AppColors.surface,
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      child: Column(
        children: [
          Pressable(
            scale: 0.99,
            // 点名字这一片进详情页；展开/收起交给最右边那颗箭头。
            //
            // 以前整行都是「展开」，用户想看书的信息只能先展开再退出来 ——
            // 而展开几百章的内容只是为了点个书名，代价完全不对等。
            onTap: !canAct
                ? null
                : () {
                    if (item == null) {
                      // 已移出书架：没有详情页可进，这一下仍然当「展开」用，
                      // 不然点了没反应像是坏了。
                      _toggleExpanded(g.bookKey);
                      return;
                    }
                    _openDetail(item);
                  },
            onLongPress: canAct ? () => _toggleGroup(g) : null,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 10, 4, 10),
              child: Row(
                children: [
                  _checkbox(
                    state: on == 0
                        ? _BoxState.off
                        : (on == g.chapters.length
                              ? _BoxState.on
                              : _BoxState.mixed),
                    onTap: () => _toggleGroup(g),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          g.bookName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w500,
                            height: 1.3,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '已下载 ${g.chapters.length}/$total 章 · '
                          '${_fmt(g.bytes)}'
                          '${manual > 0 && loose > 0 ? ' · 手动 $manual' : ''}'
                          '${manual > 0 && loose > 0 ? ' · 自动下载 $loose' : ''}'
                          '${g.orphan ? ' · 已移出书架' : ''}',
                          style: T.caption,
                        ),
                      ],
                    ),
                  ),
                  _iconAction(
                    IosIcons.ios_share_rounded,
                    '分享',
                    canAct ? () => _shareGroup(g) : null,
                  ),
                  if (manual > 0 && loose > 0)
                    _iconAction(
                      IosIcons.cleaning_services_outlined,
                      '清自动下载',
                      canAct ? () => _clearReadingCache(g) : null,
                    ),
                  _iconAction(
                    IosIcons.delete_outline_rounded,
                    '删除',
                    canAct ? () => _deleteGroup(g) : null,
                    danger: true,
                  ),
                  _expandButton(g.bookKey, expanded, enabled: canAct),
                ],
              ),
            ),
          ),
          AnimatedSize(
            duration: Motion.base,
            curve: Motion.easeOut,
            alignment: Alignment.topCenter,
            child: expanded
                ? Column(
                    children: [
                      const Divider(height: 1),
                      // 章太多的分组懒建：只构建视口附近的几行，
                      // 几千章展开不再一次性铺满（见 [_kLazyExpandLimit]）。
                      if (g.chapters.length > _kLazyExpandLimit)
                        SizedBox(
                          height: _kLazyExpandHeight,
                          child: ListView.builder(
                            padding: EdgeInsets.zero,
                            itemCount: g.chapters.length,
                            // 【v1.32.0 错峰入场】展开分组时头两屏逐行落位。
                            itemBuilder: (_, i) => StaggerItem.maybe(
                              index: i,
                              group: 'dl-book:${g.bookKey}',
                              track: false,
                              child: _chapterRow(g, i),
                            ),
                          ),
                        )
                      else
                        for (var i = 0; i < g.chapters.length; i++)
                          StaggerItem.maybe(
                            index: i,
                            group: 'dl-book:${g.bookKey}',
                            track: false,
                            child: _chapterRow(g, i),
                          ),
                    ],
                  )
                : const SizedBox(width: double.infinity),
          ),
        ],
      ),
    );
  }

  /// 展开 / 收起某本书的章节列表。
  ///
  /// 只有一个入口：行尾那颗箭头。整行改成「进详情页」之后，这里必须独占，
  /// 否则「想点书名」和「想看章节」会互相抢那一次点击。
  void _toggleExpanded(String key) => _sections.toggleExpanded(key);

  /// 行尾的展开按钮：点它才展开章节。
  Widget _expandButton(String key, bool expanded, {bool enabled = true}) {
    return Pressable(
      onTap: enabled ? () => _toggleExpanded(key) : null,
      child: SizedBox(
        width: 40,
        height: 40,
        child: Center(
          child: AnimatedRotation(
            turns: expanded ? 0.5 : 0,
            duration: Motion.fast,
            curve: Motion.easeOut,
            child: Icon(
              IosIcons.expand_more_rounded,
              size: 20,
              color: AppColors.inkFaint,
            ),
          ),
        ),
      ),
    );
  }

  /// 进这本书的详情页（小说 / 漫画 / 文献三种条目同一套语义）。
  ///
  /// 详情页里能看目录、看简介、继续读、换源 —— 下载页只回答「本机有什么」，
  /// 想再多问一层就该去详情页，而不是在这里堆按钮。
  Future<void> _openDetail(ShelfItem item) async {
    await Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => DetailPage(book: item.book)));
    // 详情页里可能把某些章删了 / 加进了书架，回来对一遍清单
    if (mounted) await _load();
  }

  Widget _iconAction(
    IconData icon,
    String tip,
    VoidCallback? onTap, {
    bool danger = false,
  }) {
    return Tooltip(
      message: tip,
      child: Pressable(
        onTap: onTap,
        child: SizedBox(
          width: 40,
          height: 40,
          child: Center(
            child: IosIcon(
              icon,
              size: 19,
              color: danger ? AppColors.inkFaint : AppColors.accent,
            ),
          ),
        ),
      ),
    );
  }

  Widget _chapterRow(CachedBookGroup g, int i) {
    final c = g.chapters[i];
    final on = _selected.contains(c.path);
    final canAct = _sections.canDelete(DownloadSection.novels);
    return InkWell(
      onTap: canAct ? () => _toggle(c.path) : null,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 0),
        child: Row(
          children: [
            _checkbox(state: on ? _BoxState.on : _BoxState.off),
            const SizedBox(width: 6),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 11),
                child: Text(
                  c.chapterName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.35,
                    color: on ? AppColors.ink : AppColors.inkSoft,
                  ),
                ),
              ),
            ),
            Text(_fmt(c.bytes), style: T.caption),
            const SizedBox(width: 6),
            Pressable(
              onTap: canAct ? () => _shareChapter(g, i) : null,
              child: SizedBox(
                width: 40,
                height: 40,
                child: Center(
                  child: Icon(
                    IosIcons.ios_share_rounded,
                    size: 17,
                    color: AppColors.inkFaint,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _checkbox({required _BoxState state, VoidCallback? onTap}) {
    final box = AnimatedContainer(
      duration: Motion.fast,
      curve: Motion.easeOut,
      width: 21,
      height: 21,
      decoration: ShapeDecoration(
        color: state == _BoxState.off ? Colors.transparent : AppColors.accent,
        shape: Ios27Radii.shape(Ios27Radii.xs),
      ),
      child: state == _BoxState.off
          ? null
          : Icon(
              state == _BoxState.on
                  ? IosIcons.check_rounded
                  : IosIcons.remove_rounded,
              size: 15,
              color: Colors.white,
            ),
    );
    if (onTap == null) {
      return SizedBox(width: 34, height: 34, child: Center(child: box));
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: SizedBox(width: 34, height: 34, child: Center(child: box)),
    );
  }

  /// 底部：分享 + 删除，两件事都能对选中的章节做
  Widget _actionBar() {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.bg,
        border: Border(top: BorderSide(color: AppColors.line)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          // 平板上两颗按钮各 240 居中，不拉成两条横贯整屏的长条。
          child: TabletActionRow(
            children: [
              OutlinedButton.icon(
                onPressed: _shareSelected,
                icon: const Icon(IosIcons.ios_share_rounded, size: 18),
                label: Text('分享 ${_selected.length} 章'),
              ),
              TextButton.icon(
                onPressed: _deleteSelected,
                icon: const Icon(IosIcons.delete_outline_rounded, size: 18),
                style: TextButton.styleFrom(foregroundColor: AppColors.danger),
                label: Text('删除 ${_selected.length} 项'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

enum _BoxState { off, on, mixed }

String _fmt(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
}
