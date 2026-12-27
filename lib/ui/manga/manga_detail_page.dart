/// 漫画详情页：封面 Hero 过渡 + 元信息 + 章节列表。
///
/// 与小说 detail_page 的结构对齐；「加入书架」后走的是**现有书架**，
/// 阅读也直接跳到**现有 ComicPage**（条漫 / 单页 / 双页、缩放、
/// 邻居预取、离线下载、进度记忆全部原样保留）。
library;

import 'package:moyue_reader/core/ios27.dart';
import 'package:moyue_reader/ui/ios27/icons.dart';

import 'package:flutter/material.dart';

import '../../core/layout.dart';
import '../../core/theme.dart';
import '../../data/app_history.dart';
import '../../data/jm_api.dart';
import '../../data/models.dart' show Book, ShelfItem;
import '../../main.dart';
import '../../manga/manga_binder.dart';
import '../../manga/manga_models.dart';
import '../../manga/manga_rating.dart';
import '../accounts_page.dart';
import '../comic_page.dart';
import '../shelf_reading.dart';
import '../ios27/page_chrome.dart';
import '../ios27/tablet.dart';
import '../widgets.dart';
import '../motion/stagger.dart';
import 'jm_account_page.dart' show ensureJmLogin;
import 'jm_comments_panel.dart';
import 'manga_search_page.dart';

class MangaDetailPage extends StatefulWidget {
  final MangaBrief brief;

  /// 封面 Hero 的标签。null 时用默认的 `manga-cover:<id>`。
  ///
  /// 与小说 `DetailPage.coverHeroTag` 同理：探索推荐页与搜索页在首页常驻，
  /// 同一部漫画两边都在时若都用裸 tag，home 子树会出现两个同 tag Hero。
  /// 推荐页传带 `recommend:` 前缀的 tag，本页照单接收。
  final Object? coverHeroTag;

  const MangaDetailPage({super.key, required this.brief, this.coverHeroTag});

  @override
  State<MangaDetailPage> createState() => _MangaDetailPageState();
}

class _MangaDetailPageState extends State<MangaDetailPage> {
  MangaDetail? _detail;
  bool _expanded = false;
  bool _desc = false; // 目录倒序
  String? _error;

  // 禁漫账号互动状态
  bool _jmLiked = false;
  bool _jmFav = false;
  bool _jmTracked = false;
  int _jmLikes = 0;
  int _jmComments = 0;
  bool _jmBusy = false;
  bool _shelfBusy = false;
  int _loadGen = 0;
  final GlobalKey _commentsKey = GlobalKey();

  bool get _isJm => widget.brief.sourceId == 'jm';

  @override
  void initState() {
    super.initState();
    // 打开详情页即记入统一历史：先用 brief 记录，详情返回后再用完整信息刷新一次。
    if (_isJm) {
      _jmLikes = 0;
      _jmComments = 0;
    }
    final src = manga.sources[widget.brief.sourceId];
    final lockedAdult = src != null &&
        src.ageRating == MangaAgeRating.adult &&
        !manga.adultUnlocked;
    if (src != null && !lockedAdult) {
      final b = MangaBinder.toBook(MangaDetail(brief: widget.brief), src);
      AppHistory.instance.touchBook(b, kind: HistoryKind.comic);
    }
    _load();
  }

  Future<void> _load() async {
    // 重试可能连点；只认最后一次请求，旧列表/旧错误晚回来直接丢弃。
    final gen = ++_loadGen;
    setState(() {
      _detail = null;
      _error = null;
    });
    try {
      final d = await manga.detail(widget.brief);
      if (!mounted || gen != _loadGen) return;
      setState(() {
        _detail = d;
        _jmLiked = d.liked;
        _jmFav = d.isFavorite;
        _jmTracked = false;
        _jmLikes = d.likeCount;
        _jmComments = d.commentCount;
      });
      final book = MangaBinder.toBook(d, manga.sourceOf(d));
      AppHistory.instance.touchBook(book, kind: HistoryKind.comic);
      if (_isJm && JmApi.instance.loggedIn) {
        _refreshTracked(d.id);
      }
    } on MangaException catch (e) {
      if (!mounted || gen != _loadGen) return;
      setState(() {
        _error = e.message;
      });
    } catch (e) {
      if (!mounted || gen != _loadGen) return;
      setState(() {
        _error = '获取详情失败：$e';
      });
    }
  }

  Future<void> _refreshTracked(String id) async {
    try {
      final v = await JmApi.instance.isAlbumTracked(id);
      if (!mounted || _detail?.id != id) return;
      setState(() => _jmTracked = v);
    } catch (_) {
      // 查询追更状态失败不影响详情展示；用户操作时再明确提示。
    }
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), duration: const Duration(seconds: 2)),
    );
  }

  String _jmErr(Object e) => e
      .toString()
      .replaceFirst('JmException: ', '')
      .replaceFirst('Exception: ', '');

  Future<void> _jmLike() async {
    final d = _detail;
    if (d == null || _jmBusy) return;
    setState(() => _jmBusy = true);
    try {
      if (!await ensureJmLogin(context, hint: '登录禁漫账号后才能点赞')) return;
      if (!mounted || _detail?.id != d.id) return;
      await JmApi.instance.likeAlbum(d.id);
      if (!mounted || _detail?.id != d.id) return;
      setState(() {
        _jmLiked = !_jmLiked;
        _jmLikes = (_jmLikes + (_jmLiked ? 1 : -1)).clamp(0, 1 << 30).toInt();
      });
      _toast(_jmLiked ? '已点赞' : '已取消点赞');
    } catch (e) {
      if (mounted) _toast('点赞失败：${_jmErr(e)}');
    } finally {
      if (mounted) setState(() => _jmBusy = false);
    }
  }

  Future<void> _jmFavorite() async {
    final d = _detail;
    if (d == null || _jmBusy) return;
    setState(() => _jmBusy = true);
    try {
      if (!await ensureJmLogin(context, hint: '登录禁漫账号后才能收藏')) return;
      if (!mounted || _detail?.id != d.id) return;
      final expected = _jmFav ? 'remove' : 'add';
      await JmApi.instance.toggleFavoriteAlbum(d.id, expectedType: expected);
      if (!mounted || _detail?.id != d.id) return;
      setState(() => _jmFav = expected == 'add');
      _toast(_jmFav ? '已收藏' : '已取消收藏');
    } catch (e) {
      if (mounted) _toast('收藏失败：${_jmErr(e)}');
    } finally {
      if (mounted) setState(() => _jmBusy = false);
    }
  }

  Future<void> _jmTrack() async {
    final d = _detail;
    if (d == null || _jmBusy) return;
    setState(() => _jmBusy = true);
    try {
      if (!await ensureJmLogin(context, hint: '登录禁漫账号后才能追更')) return;
      if (!mounted || _detail?.id != d.id) return;
      await JmApi.instance.toggleAlbumTracking(d.id);
      if (!mounted || _detail?.id != d.id) return;
      setState(() => _jmTracked = !_jmTracked);
      _toast(_jmTracked ? '已追更' : '已取消追更');
    } catch (e) {
      if (mounted) _toast('追更失败：${_jmErr(e)}');
    } finally {
      if (mounted) setState(() => _jmBusy = false);
    }
  }

  Future<void> _openAccount() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const AccountsPage(focus: 'jm'),
      ),
    );
    if (!mounted) return;
    setState(() {});
    final d = _detail;
    if (d != null && _isJm && JmApi.instance.loggedIn) {
      await _refreshTracked(d.id);
    }
  }

  Book get _book => MangaBinder.toBook(_detail!, manga.sourceOf(_detail!));

  bool get _inShelf => _detail == null ? false : app.contains(_book);

  Future<void> _open(int index) async {
    if (_detail == null || _shelfBusy) return;
    _shelfBusy = true;
    ShelfItem item;
    try {
      // 默认只记录历史，不自动入架；点详情页「加入书架」才真正加入书架。
      item = await buildReadingShelfItem(
        _book,
        MangaBinder.toChapters(_detail!),
        startChapter: index,
      );
    } catch (e) {
      if (mounted) _toast('打开失败：$e');
      return;
    } finally {
      _shelfBusy = false;
    }
    if (!mounted) return;
    final start = index.clamp(
      0,
      item.totalChapters == 0 ? 0 : item.totalChapters - 1,
    );
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ComicPage(item: item, startIndex: start),
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _toggleShelf() async {
    if (_detail == null || _shelfBusy) return;
    _shelfBusy = true;
    try {
      if (_inShelf) {
        await app.removeFromShelf(_book);
      } else {
        await addToShelfWithHistory(_book, MangaBinder.toChapters(_detail!));
      }
      if (mounted) setState(() {});
    } catch (e) {
      if (mounted) _toast('书架操作失败：$e');
    } finally {
      _shelfBusy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    const headH = 52.0;
    return PageChrome(
      headerHeight: headH,
      background: AppColors.bg,
      header: _header(),
      content: Builder(
        builder: (context) {
          final topInset = PageChrome.topInsetOf(context, headH);
          // 加载中**不再整页只画一个转圈**：那样首帧里没有 Hero，封面就飞不
          // 进来（HeroController 是在 push 后第一帧收集两边 tag 的，转圈帧里
          // 详情侧找不到 `manga-cover:xxx`，配对直接失败）。改成先按 brief 把
          // 骨架摆出来（封面 Hero 就在最终位置），数据回来只把文字换成真值。
          return _error != null
              ? Padding(
                  padding: EdgeInsets.only(top: topInset),
                  child: _errorView(),
                )
              : _content(topInset);
        },
      ),
    );
  }

  Widget _errorView() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              IosIcons.error_outline_rounded,
              size: 30,
              color: AppColors.inkSoft,
            ),
            const SizedBox(height: 12),
            Text(_error!, textAlign: TextAlign.center, style: T.caption),
            const SizedBox(height: 16),
            GhostButton(label: '重试', onTap: _load),
          ],
        ),
      ),
    );
  }

  Widget _content(double topInset) {
    // 加载中也要把整页骨架摆出来（尤其是封面 Hero）：Hero 配对发生在 push
    // 后的第一帧，那时数据还没回来。骨架与真内容用**同一套布局与同一个
    // Hero tag**，数据回来只是「原地换字」，Hero 不会被重新挂载，进场动画
    // 自然就是「搜索页封面划到详情页空位」这一步的倒放。
    final d = _detail;
    final loading = d == null;
    final chapters = d == null
        ? const <MangaChapter>[]
        : (_desc ? d.chapters.reversed.toList() : d.chapters);
    // 平板定宽：本页是「封面 + 简介 + 两个大按钮 + 目录」，拉到 12 寸整宽后
    // 两个按钮各占半屏、简介一行 80 字。手机上这条永远是 0 边距。
    final side = _contentSide(context);
    // 目录可能是几百话。原来写成 `ListView(children: [...])`，等于每帧都把
    // 全部章节 tile 建出来（EnterIn + Pressable + Container + 3 个 Text），
    // 打开详情页那一下就是几百个 widget 同步构建，长目录直接卡住首帧。
    // 改成 CustomScrollView：头部照旧，目录段交给 SliverList.builder 懒建。
    return Column(
      children: [
        Expanded(
          child: CustomScrollView(
            slivers: [
              SliverToBoxAdapter(child: SizedBox(height: topInset)),
              SliverPadding(
                padding: EdgeInsets.fromLTRB(16 + side, 6, 16 + side, 0),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _metaRow(d),
                      const SizedBox(height: 18),
                      // 【v1.26.38】平板上不拉长：两颗各 240 居中。原来两颗
                      // 各占半个内容列（720/2 = 355），是用户说的「特别长的
                      // 按钮」；手机上仍然平分整宽。
                      TabletActionRow(
                        children: [
                          PrimaryButton(
                            label: loading
                                ? '加入书架'
                                : (_inShelf ? '已在书架' : '加入书架'),
                            onTap: loading ? null : _toggleShelf,
                          ),
                          PrimaryButton(
                            label: '开始阅读',
                            onTap: loading ? null : () => _open(_resumeIndex()),
                          ),
                        ],
                      ),
                      if (!loading && _isJm) ...[
                        const SizedBox(height: 12),
                        _jmActionBar(d),
                      ],
                      // 【v1.26.38】平板补信息：手机上这一屏只有封面、简介与
                      // 两个按钮，平板上左右各空出两百多 dp。把「共几话 /
                      // 图源 / 读到第几话 / 连载状态」摊出来 —— 这些在手机上
                      // 分别藏在书架卡片和详情页尾部，得翻两屏才凑得齐。
                      if (!loading) _tabletFacts(d),
                      const SizedBox(height: 18),
                      if (loading)
                        _skeletonIntro()
                      else if (d.intro.isNotEmpty)
                        _intro(d),
                      if (!loading && d.tags.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        _tagsCard(d),
                      ],
                      if (!loading && _isJm) ...[
                        const SizedBox(height: 12),
                        Container(
                          key: _commentsKey,
                          child: JmCommentsPanel(
                            key: ValueKey<String>('jm-comments-${d.id}'),
                            albumId: d.id,
                            initialCount: _jmComments,
                            onCountChanged: (v) {
                              if (mounted) setState(() => _jmComments = v);
                            },
                          ),
                        ),
                      ],
                      const SizedBox(height: 20),
                      Row(
                        children: [
                          Text(
                            loading ? '目录' : '目录 · ${d.chapters.length} 话',
                            style: T.section,
                          ),
                          const Spacer(),
                          if (!loading)
                            Pressable(
                              onTap: () => setState(() => _desc = !_desc),
                              child: Row(
                                children: [
                                  Icon(
                                    IosIcons.swap_vert_rounded,
                                    size: 15,
                                    color: AppColors.inkSoft,
                                  ),
                                  const SizedBox(width: 3),
                                  Text(_desc ? '倒序' : '正序', style: T.caption),
                                ],
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 8),
                    ],
                  ),
                ),
              ),
              if (loading)
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(16 + side, 0, 16 + side, 30),
                  sliver: SliverToBoxAdapter(child: _skeletonChapters()),
                )
              else
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(16 + side, 0, 16 + side, 30),
                  sliver: SliverList.builder(
                    itemCount: chapters.length,
                    // 【v1.32.0 错峰入场】头两屏逐行落位。
                    itemBuilder: (context, i) => StaggerItem.maybe(
                      index: i,
                      group: 'manga-toc',
                      track: false,
                      child: _chapterTile(chapters[i]),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  int _resumeIndex() {
    var index = app.find(_book)?.chapterIndex;
    if (index == null) {
      final entry = AppHistory.instance.entryForId(
        AppHistory.bookEntryId(_book, AppHistory.kindOfBook(_book)),
      );
      index = entry?.chapterIndex ?? 0;
    }
    return index.clamp(
      0,
      (_detail!.chapters.isEmpty ? 1 : _detail!.chapters.length) - 1,
    );
  }

  /// 平板上的额外左右边距：把内容列压到 [Layout.listMaxWidth] 以内。
  ///
  /// 用 `MediaQuery` 而不是 `LayoutBuilder`：本页 `_content()` 是在
  /// `Expanded` 里取的宽度，但 `_header` 也要跟着一起让边距，
  /// 两边拿同一个数才不会歪。
  double _contentSide(BuildContext context) {
    final w = MediaQuery.sizeOf(context).width;
    final spare = w - 32 - Layout.listMaxWidth;
    return spare > 0 ? spare / 2 : 0;
  }

  /// 图源名：详情还没回来时按 brief.sourceId 查一次，避免整页骨架期间显示
  /// 错误的「当前图源」。
  String _sourceLabel() {
    final d = _detail;
    if (d == null) {
      return manga.sources[widget.brief.sourceId]?.name ?? manga.sourceName;
    }
    return manga.sourceOf(d).name;
  }

  /// 平板专属信息条（手机端整块不渲染，见 [Layout.isTablet]）。
  Widget _tabletFacts(MangaDetail d) {
    if (!Layout.isTablet(context)) return const SizedBox.shrink();
    final b = _book;
    final item = app.find(b);
    final facts = <(String, String)>[
      ('共', '${d.chapters.length} 话'),
      ('图源', _sourceLabel()),
      (
        '阅读进度',
        item == null || item.chapterCount <= 0
            ? '未开始'
            : '${item.chapterIndex + 1} / ${item.chapterCount} 话',
      ),
      if (d.status.trim().isNotEmpty) ('状态', d.status),
      if (d.lastChapter.trim().isNotEmpty) ('最新', d.lastChapter),
    ];
    return Container(
      margin: const EdgeInsets.only(top: 16),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: ShapeDecoration(
        color: AppColors.accentSoft,
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      child: Wrap(
        spacing: 22,
        runSpacing: 10,
        children: [
          for (final f in facts)
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  f.$1,
                  style: TextStyle(fontSize: 11, color: AppColors.inkFaint),
                ),
                const SizedBox(height: 3),
                Text(
                  f.$2,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.ink,
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _header() {
    // 【v1.26.38】导航栏**不收窄**：之前这里跟着内容列一起让 side 边距，
    // 平板上（1200 宽、side≈224）返回箭头被推到 x≈236 —— 屏幕中间偏左，
    // 这正是用户报的「有些返回键跑到中间」。现在就贴屏幕左边 12dp。
    final b = widget.brief;
    return Padding(
      // 左边距直接用 [NavBack.leading]，返回键图标中心才会落在 28dp
      // —— 和书详情 / 文献库 / 设置页同一个位置。
      padding: const EdgeInsets.fromLTRB(NavBack.leading, 6, 12, 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const NavBack(),
          const SizedBox(width: 4),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _detail?.title ?? b.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: T.section,
                ),
                const SizedBox(height: 3),
                Text('图源 · ${_sourceLabel()}', style: T.caption),
              ],
            ),
          ),
          if (_isJm)
            Pressable(
              onTap: _openAccount,
              scale: 0.88,
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Icon(
                  JmApi.instance.loggedIn
                      ? IosIcons.account_circle
                      : IosIcons.account_circle_outlined,
                  size: 21,
                  color: JmApi.instance.loggedIn
                      ? AppColors.accent
                      : AppColors.inkSoft,
                ),
              ),
            ),
          Pressable(
            onTap: _detail == null ? null : _toggleShelf,
            scale: 0.88,
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Icon(
                _inShelf
                    ? IosIcons.favorite_rounded
                    : IosIcons.favorite_border_rounded,
                size: 21,
                color: _inShelf ? AppColors.accent : AppColors.inkSoft,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _metaRow(MangaDetail? d) {
    // 未加载时用 brief 兜底：封面 / 标题 / 图源都有，Hero tag 与搜索页完全
    // 一致（`manga-cover:<id>`），这样 push 第一帧就能配对飞行。
    final b = widget.brief;
    final referer =
        manga.sources[_detail?.brief.sourceId ?? b.sourceId]?.baseUrl ??
        manga.active.baseUrl;
    final id = d?.id ?? b.id;
    final cover = d?.cover ?? b.cover;
    final title = d?.title ?? b.title;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Hero(
          tag: widget.coverHeroTag ?? 'manga-cover:$id',
          flightShuttleBuilder: heroFlightCover,
          createRectTween: heroCoverRectTween(
            widget.coverHeroTag ?? 'manga-cover:$id',
          ),
          child: ClipRRect(
            borderRadius: Ios27Radii.radius(Ios27Radii.md),
            child: Cover(
              url: cover,
              title: title,
              width: kMangaDetailCoverWidth,
              height: 146,
              referer: referer,
              // 独占大图，Hero 落地直接上屏，不排队（见 widgets.dart 的立即档）。
              immediate: true,
            ),
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  height: 1.3,
                ),
              ),
              const SizedBox(height: 8),
              if (d == null) ...[
                _skeletonLine(120),
                _skeletonLine(96),
                _skeletonLine(72),
                _skeletonLine(58),
              ] else ...[
                _line(
                  IosIcons.person_outline_rounded,
                  d.author.isEmpty ? '未知作者' : d.author,
                ),
                _line(
                  IosIcons.label_outline_rounded,
                  d.categories.isEmpty ? '未分类' : d.categories,
                ),
                _line(
                  IosIcons.schedule_rounded,
                  d.status.isEmpty ? '连载状态未知' : d.status,
                ),
                _line(IosIcons.list_alt_rounded, '${d.chapters.length} 话'),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _skeletonLine(double w) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: Container(
        width: w,
        height: 11,
        decoration: ShapeDecoration(
          color: AppColors.surfaceAlt,
          shape: Ios27Radii.shape(Ios27Radii.sm),
        ),
      ),
    );
  }

  Widget _skeletonIntro() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: ShapeDecoration(
        color: AppColors.surface,
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('简介', style: T.section),
          const SizedBox(height: 8),
          _skeletonLine(double.infinity),
          _skeletonLine(double.infinity),
          _skeletonLine(160),
        ],
      ),
    );
  }

  Widget _skeletonChapters() {
    return Column(
      children: [
        for (var i = 0; i < 8; i++)
          Container(
            margin: const EdgeInsets.only(bottom: 7),
            height: 42,
            decoration: ShapeDecoration(
              color: AppColors.surface,
              shape: Ios27Radii.shape(Ios27Radii.sm),
            ),
          ),
      ],
    );
  }

  Widget _line(IconData icon, String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: Row(
        children: [
          Icon(icon, size: 13, color: AppColors.inkSoft),
          const SizedBox(width: 5),
          Expanded(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: T.caption,
            ),
          ),
        ],
      ),
    );
  }

  Widget _intro(MangaDetail d) {
    return Pressable(
      onTap: () => setState(() => _expanded = !_expanded),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: ShapeDecoration(
          color: AppColors.surface,
          shape: Ios27Radii.shape(Ios27Radii.md),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('简介', style: T.section),
            const SizedBox(height: 6),
            Text(
              d.intro,
              maxLines: _expanded ? 20 : 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                height: 1.6,
                color: AppColors.inkSoft,
              ),
            ),
            if (d.intro.length > 60)
              Padding(
                padding: const EdgeInsets.only(top: 5),
                child: Text(
                  _expanded ? '收起' : '展开全文',
                  style: TextStyle(fontSize: 12, color: AppColors.accent),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _jmActionBar(MangaDetail d) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      decoration: ShapeDecoration(
        color: AppColors.surface,
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      child: Row(
        children: [
          Expanded(
            child: _jmAction(
              icon: _jmLiked ? IosIcons.thumb_up_rounded : IosIcons.thumb_up_outlined,
              label: _jmLikes > 0 ? '点赞 $_jmLikes' : '点赞',
              active: _jmLiked,
              onTap: _jmBusy ? null : _jmLike,
            ),
          ),
          Expanded(
            child: _jmAction(
              icon: _jmFav ? IosIcons.favorite_rounded : IosIcons.favorite_border_rounded,
              label: _jmFav ? '已收藏' : '收藏',
              active: _jmFav,
              onTap: _jmBusy ? null : _jmFavorite,
            ),
          ),
          Expanded(
            child: _jmAction(
              icon: _jmTracked ? IosIcons.bookmark_rounded : IosIcons.bookmark_border_rounded,
              label: _jmTracked ? '已追更' : '追更',
              active: _jmTracked,
              onTap: _jmBusy ? null : _jmTrack,
            ),
          ),
          Expanded(
            child: _jmAction(
              icon: IosIcons.chat_bubble_outlined,
              label: _jmComments > 0 ? '评论 $_jmComments' : '评论',
              active: false,
              onTap: () {
                final ctx = _commentsKey.currentContext;
                if (ctx != null) {
                  Scrollable.ensureVisible(
                    ctx,
                    duration: const Duration(milliseconds: 260),
                    curve: Curves.easeOutCubic,
                  );
                }
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _jmAction({
    required IconData icon,
    required String label,
    required bool active,
    VoidCallback? onTap,
  }) {
    final color = active ? AppColors.accent : AppColors.inkSoft;
    return Pressable(
      onTap: onTap,
      scale: 0.96,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 2),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 20, color: color),
            const SizedBox(height: 4),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _tagsCard(MangaDetail d) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 11, 12, 8),
      decoration: ShapeDecoration(
        color: AppColors.surface,
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('标签', style: T.section),
              const SizedBox(width: 6),
              Text('点击搜索同标签作品', style: T.caption),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 7,
            runSpacing: 7,
            children: [
              for (final tag in d.tags)
                Pressable(
                  scale: 0.95,
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => MangaSearchPage(
                          initialKeyword: tag,
                          sourceId: widget.brief.sourceId,
                        ),
                      ),
                    );
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.accentSoft,
                      borderRadius: Ios27Radii.radius(Ios27Radii.pill),
                    ),
                    child: Text(
                      tag,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: AppColors.accent,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _chapterTile(MangaChapter c) {
    return EnterIn(
      index: c.index,
      child: Pressable(
        onTap: () => _open(c.index),
        child: Container(
          margin: const EdgeInsets.only(bottom: 7),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          decoration: ShapeDecoration(
            color: AppColors.surface,
            shape: Ios27Radii.shape(Ios27Radii.sm),
          ),
          child: Row(
            children: [
              Text(
                '${c.index + 1}'.padLeft(3, '0'),
                style: TextStyle(
                  fontSize: 11.5,
                  color: AppColors.inkFaint,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  c.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13.5, color: AppColors.ink),
                ),
              ),
              Icon(
                IosIcons.chevron_right_rounded,
                size: 16,
                color: AppColors.inkFaint,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
