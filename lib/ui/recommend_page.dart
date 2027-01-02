/// 探索页：**按分类分区 + 多书源聚合**。
///
/// 一个分类 = 一个区块（玄幻 / 都市 / 热血 / 恋爱 …），每个区块由
/// `ExploreFeed` 从 4 家书源各取 3 本交错混排，所以同一屏里既有番茄、
/// 七猫、起点，也有人人书库的封面。小说与漫画共用同一套格子，不再分成
/// 上下两块。
///
/// 横向画廊按「一列 2 本」排：手机一屏 3 列 × 2 行，平板 6 列 × 2 行；
/// 手指滑一次只前进 1 列。页间距与卡间距同为 12。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../core/ios27.dart';
import '../data/book_query.dart';
import '../core/layout.dart';
import '../core/theme.dart';
import '../main.dart';
import '../recommend/explore_feed.dart';
import '../recommend/recommend_repo.dart';
import 'detail_page.dart';
import 'browse_books_page.dart';
import 'bookstore_page.dart';
import 'request_square_page.dart';
import 'ios27/icons.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'manga/jm_adult_page.dart';
import 'manga/manga_detail_page.dart';
import 'motion/stagger.dart';
import 'widgets.dart';

class RecommendPage extends StatefulWidget {
  const RecommendPage({super.key});

  @override
  State<RecommendPage> createState() => _RecommendPageState();
}

class _RecommendPageState extends State<RecommendPage> {
  @override
  void initState() {
    super.initState();
    exploreFeed.addListener(_onRepo);
    adultGateRevision.addListener(_onRepo);
    // 有缓存就直接显示；过期的那批先露出来，后台换新，不挡首屏。
    // （main 在 runApp 之后已经起过一次，这里再叫一次是幂等的：正在刷新
    // 或已被那次刷新带新的区块会直接跳过。）
    unawaited(exploreFeed.ensureFresh());
  }

  @override
  void dispose() {
    exploreFeed.removeListener(_onRepo);
    adultGateRevision.removeListener(_onRepo);
    super.dispose();
  }

  void _onRepo() {
    if (!mounted) return;
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    const headH = 126.0;
    final topInset = PageChrome.topInsetOf(context, headH);
    // 【v1.26.39】平板定宽：探索页是「两段封面画廊」，原来整页拉满。
    // 大平板上 6 列会被拉到每个封面 ~200 宽，标题行两端隔半个屏。
    // 与找书 / 漫画书城同一套：内容上限用 dense 口径（格子等分，能宽一点），
    // 标题行也收进同一列宽，左缘对齐。
    final cap = Layout.contentMaxWidthForSize(
      MediaQuery.sizeOf(context),
      dense: true,
    );
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: PageChrome(
        headerHeight: headH,
        contentMaxWidth: cap,
        header: TabletFrame(
          maxWidth: cap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text('探索', style: T.display),
                    if (sources.adultUnlocked) ...[
                      const SizedBox(width: 10),
                      Pressable(
                        scale: 0.95,
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => const JmAdultPage(),
                          ),
                        ),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 5,
                          ),
                          decoration: ShapeDecoration(
                            color: AppColors.danger.withValues(alpha: 0.12),
                            shape: Ios27Radii.shape(Ios27Radii.pill),
                          ),
                          child: Text(
                            '🔞 18+',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: AppColors.danger,
                            ),
                          ),
                        ),
                      ),
                    ],
                    const Spacer(),
                    Text(
                      exploreFeed.updatedAt == null
                          ? ''
                          : _date(exploreFeed.updatedAt!),
                      style: T.caption,
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    const Spacer(),
                    // 「换一批」= 十三个分类一起重挑；单个分类的刷新在各自
                    // 标题行右侧，不用翻到顶。
                    Pressable(
                      scale: 0.96,
                      onTap: exploreFeed.loading || exploreFeed.refreshing
                          ? null
                          : () => unawaited(exploreFeed.refreshAll()),
                      child: Row(
                        children: [
                          Icon(
                            IosIcons.refresh_rounded,
                            size: 14,
                            color: AppColors.accent,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '换一批',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: AppColors.accent,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        content: _content(topInset),
      ),
    );
  }

  static String _date(DateTime d) =>
      '${d.month.toString().padLeft(2, '0')}.${d.day.toString().padLeft(2, '0')}';

  Widget _content(double topInset) {
    final sections = exploreFeed.sections;
    if (exploreFeed.isEmpty) {
      if (exploreFeed.loading || exploreFeed.refreshing) {
        return _loadingBody(topInset);
      }
      final err = sections
          .map((s) => s.error)
          .firstWhere((e) => e != null && e.isNotEmpty, orElse: () => null);
      return Padding(
        padding: EdgeInsets.only(top: topInset),
        child: EmptyHint(
          icon: IosIcons.wifi_off_rounded,
          title: '这一批没拿到',
          hint: err ?? '各家书源都没吐数据，检查网络或书源健康后再试。',
          action: GhostButton(
            label: '重试',
            dense: true,
            onTap: () => unawaited(exploreFeed.refreshAll()),
          ),
        ),
      );
    }
    final bottom = PageChrome.bottomInsetOf(context);
    return ListView(
      padding: EdgeInsets.fromLTRB(16, topInset + 2, 16, bottom + 8),
      children: [
        const _ThemeShelf(),
        // 十三个分类各占一段：小说与漫画交错排，靠标题就能分辨。
        for (var i = 0; i < sections.length; i++) ...[
          if (i > 0) const SizedBox(height: 22),
          _section(sections[i]),
        ],
      ],
    );
  }

  /// 一个分类区块：标题行（分类名 + 「小说 · 4 家源 · 12 本」+ 刷新胶囊）+ 画廊。
  ///
  /// 画廊的 Hero tag 带分类前缀（`explore:novel:玄幻:...`）：同一本书很可能
  /// 同时出现在「玄幻」和「仙侠」的搜索结果里，同一个 tag 挂两个 Hero 会让
  /// HeroController 在 home 子树里直接 assert。
  Widget _section(ExploreSection s) {
    final items = s.items;
    final hint = s.sourceCount > 0
        ? '${s.spec.kindLabel} · ${s.sourceCount} 家源 · ${items.length} 本'
        : s.spec.kindLabel;
    final busy = s.loading || exploreFeed.refreshing;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
          child: Row(
            children: [
              Text(s.title, style: T.section),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  hint,
                  style: T.caption,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              _refreshPill(
                busy: busy,
                onTap: () => unawaited(exploreFeed.refreshSection(s.key)),
              ),
            ],
          ),
        ),
        if (items.isEmpty)
          Padding(
            padding: const EdgeInsets.all(20),
            child: Text(s.error ?? '这一块暂时没有内容', style: T.caption),
          )
        else
          _WindowGrid(
            key: ValueKey('${s.key}-${items.length}-${items.first.title}'),
            items: items,
            heroPrefix: 'explore:${s.key}:',
          ),
      ],
    );
  }

  /// 统一的小刷新胶囊（26 高，跟标题行同一基线）。
  Widget _refreshPill({required bool busy, required VoidCallback onTap}) {
    return Pressable(
      onTap: busy ? null : onTap,
      scale: 0.94,
      child: Container(
        height: 26,
        padding: const EdgeInsets.symmetric(horizontal: 9),
        decoration: ShapeDecoration(
          color: AppColors.surfaceAlt,
          shape: Ios27Radii.shape(Ios27Radii.pill),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (busy)
              const SizedBox(
                width: 12,
                height: 12,
                child: CircularProgressIndicator(strokeWidth: 1.8),
              )
            else
              Icon(
                IosIcons.refresh_rounded,
                size: 13,
                color: AppColors.inkSoft,
              ),
            const SizedBox(width: 4),
            Text(
              '换',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: AppColors.inkSoft,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _loadingBody(double topInset) {
    return ListView(
      padding: EdgeInsets.fromLTRB(16, topInset + 2, 16, 40),
      children: [
        const SizedBox(height: 6),
        Row(
          children: [
            Text('正在按分类从各家书源挑…', style: T.caption),
            const Spacer(),
            const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ],
        ),
        const SizedBox(height: 14),
        for (var i = 0; i < 2; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Row(
              children: [
                for (var j = 0; j < 2; j++)
                  Expanded(
                    child: Container(
                      height: 210,
                      margin: EdgeInsets.only(
                        right: j == 0 ? 6 : 0,
                        left: j == 1 ? 6 : 0,
                      ),
                      decoration: ShapeDecoration(
                        color: AppColors.surfaceAlt,
                        shape: Ios27Radii.shape(Ios27Radii.md),
                      ),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

/// 横向画廊：一列 = 2 张卡，滑动一次只前进 1 列。
///
/// 手机 3 列 × 2 行（一屏 6 本），平板 6 列 × 2 行（一屏 12 本）。
/// 每列是一页，PageView 的 viewportFraction = 1/columns，所以一屏正好
/// 露出 columns 列，手指一滑只挪一列，上一屏的右列会保留到下一屏左列。
class _WindowGrid extends StatelessWidget {
  const _WindowGrid({
    super.key,
    required this.items,
    required this.heroPrefix,
  });

  final List<RecommendCard> items;

  /// 本区块独占的 Hero tag 前缀（`explore:<分类 key>:`）。
  /// 同一本书会同时出现在多个分类的搜索结果里，tag 不带分类就会重复。
  final String heroPrefix;

  @override
  Widget build(BuildContext context) {
    final tablet = Layout.isTablet(context);
    final columns = tablet ? 6 : 3;
    const rows = 2;
    return LayoutBuilder(
      builder: (context, box) {
        const gutter = 12.0;
        final columnW = box.maxWidth / columns;
        final cellW = columnW - gutter;
        final coverH = cellW * 1.32;
        final cardH = coverH + 60;
        final pageH = cardH * rows + gutter * (rows - 1);
        return _ColumnPager(
          key: ValueKey('$columns-${items.length}'),
          items: items,
          columns: columns,
          rows: rows,
          cellW: cellW,
          coverH: coverH,
          pageH: pageH,
          heroPrefix: heroPrefix,
        );
      },
    );
  }
}

class _ColumnPager extends StatefulWidget {
  const _ColumnPager({
    super.key,
    required this.items,
    required this.columns,
    required this.rows,
    required this.cellW,
    required this.coverH,
    required this.pageH,
    required this.heroPrefix,
  });

  final List<RecommendCard> items;
  final int columns;
  final int rows;
  final double cellW;
  final double coverH;
  final double pageH;
  final String heroPrefix;

  @override
  State<_ColumnPager> createState() => _ColumnPagerState();
}

class _ColumnPagerState extends State<_ColumnPager> {
  late final PageController _pc = PageController(
    viewportFraction: 1 / widget.columns,
  );
  int _column = 0;

  int get _columns =>
      recommendColumnCount(widget.items.length, rows: widget.rows);

  @override
  void dispose() {
    _pc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Column(
      children: [
        SizedBox(
          height: widget.pageH,
          child: PageView.builder(
            itemCount: _columns,
            controller: _pc,
            padEnds: false,
            onPageChanged: (i) => setState(() => _column = i),
            itemBuilder: (_, p) {
              final ids = recommendColumnIndices(
                p,
                widget.items.length,
                rows: widget.rows,
              );
              final cards = <Widget>[
                for (var k = 0; k < ids.length; k++)
                  // 【v1.32.0 错峰入场】同一列里的卡片按行依次落位；
                  // 翻到另一列是另一张表，重新入场。
                  StaggerItem.maybe(
                    index: k,
                    group: 'rec-col:${widget.heroPrefix}$p',
                    track: false,
                    child: _card(
                      context,
                      widget.items[ids[k]],
                      widget.cellW,
                      widget.coverH,
                      widget.heroPrefix,
                    ),
                  ),
              ];
              while (cards.length < widget.rows) {
                cards.add(SizedBox(width: widget.cellW, height: widget.coverH));
              }
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Column(
                  children: [
                    for (var r = 0; r < widget.rows; r++) ...[
                      if (r > 0) const SizedBox(height: 12),
                      SizedBox(width: widget.cellW, child: cards[r]),
                    ],
                  ],
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            const Spacer(),
            Text('${_column + 1} / $_columns', style: T.caption),
          ],
        ),
      ],
    );
  }

  /// 推荐页（小说）封面的 Hero 标签。
  ///
  /// 为什么要带 `recommend:` 前缀而不是直接用 `book-cover:<id>`：首页是
  /// 一个 `PageView`（保持四页常驻），探索页与搜索页在**同一棵 home 子树**
  /// 里同时挂着。两边若都用裸 tag，同一本书同时出现在推荐和搜索结果里就会
  /// 让 HeroController 在 home 子树里发现两个同 tag Hero → 直接 assert 崩。
  /// 加前缀后 home 子树内唯一；详情页侧接收这个 tag 即可正常配对。
  String _bookHeroTag(RecommendCard c, String heroPrefix) =>
      '${heroPrefix}book-cover:${c.book!.id}';

  String _mangaHeroTag(RecommendCard c, String heroPrefix) =>
      '${heroPrefix}manga-cover:${c.brief!.id}';

  /// 卡片标题：去掉书源塞在书名里的「最新章节：xxx」「无弹窗」这类脏尾巴，
  /// 再压掉多余空白 —— 大厂平台的标题行不会挂着采集站的广告词。
  String _titleOf(RecommendCard c) {
    final raw = normalizeBookText(c.title).trim();
    if (raw.isEmpty) return c.title;
    return raw.length > 40 ? raw.substring(0, 40) : raw;
  }

  /// 卡片第二行：小说 =「作者 · 来源」，漫画 =「最新话 · 图源」。
  ///
  /// 只在字段非空时出现，所以一篇没有作者的书写出来就是干净的「番茄」，
  /// 不会留下 ` · 番茄` 这种空洞的前导分隔符。
  String _subLineOf(RecommendCard c) {
    if (c.isManga) {
      final src = manga.sources[c.sourceId]?.name ?? '';
      return [c.meta, src].where((e) => e.isNotEmpty).join(' · ');
    }
    final b = c.book!;
    return [b.author.trim(), b.sourceName.trim()]
        .where((e) => e.isNotEmpty)
        .toSet()
        .join(' · ');
  }

  /// 连载状态标签：书源写的五花八门（「完结」「已完结」「连载中」「连载」），
  /// 统一成两档，太长的原值直接不显示 —— 卡片左下角只放得下 3 个字。
  String _stateOf(RecommendCard c) {
    if (c.isManga) return '';
    final s = c.book!.status.trim();
    if (s.isEmpty) return '';
    if (s.contains('完')) return '完结';
    if (s.contains('载')) return '连载中';
    return s.length <= 6 ? s : '';
  }

  Widget _card(
    BuildContext context,
    RecommendCard c,
    double w,
    double h,
    String heroPrefix,
  ) {
    String referer = '';
    if (!c.isManga) {
      final u = Uri.tryParse(c.book!.sourceUrl);
      referer = u == null ? '' : '${u.scheme}://${u.host}/';
    } else {
      final src = manga.sources[c.sourceId];
      referer = src?.baseUrl ?? '';
    }
    return Pressable(
      scale: 0.96,
      onTap: () {
        // 点按帧先把详情页那个档位解好，Hero 飞行帧里就不必再解码。
        unawaited(
          prefetchHeroCover(
            context,
            c.cover,
            c.isManga ? kMangaDetailCoverWidth : kBookDetailCoverWidth,
          ),
        );
        if (c.isManga) {
          Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => MangaDetailPage(
                brief: c.brief!,
                coverHeroTag: _mangaHeroTag(c, heroPrefix),
              ),
            ),
          );
        } else {
          Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => DetailPage(
                book: c.book!,
                alternatives: [c.book!],
                coverHeroTag: _bookHeroTag(c, heroPrefix),
              ),
            ),
          );
        }
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: w,
            height: h,
            // 只把**封面图**包进 Hero，评分角标留在外层 Stack。
            // 若连角标一起包，飞行途中那颗小黑药丸会跟着放大飘过去，
            // 落到详情页后又突然消失（详情页没有它）—— 观感上是「多飞了
            // 一个东西」。封面本身才是两个页面共有的元素。
            child: Stack(
              fit: StackFit.expand,
              children: [
                Hero(
                  // 封面 Hero：小说走 `recommend:book-cover:<id>`、
                  // 漫画走 `recommend:manga-cover:<id>`。带 `recommend:`
                  // 前缀是因为首页 PageView 四页常驻，探索页与搜索页在
                  // 同一棵 home 子树里，裸 tag 遇同一本书会重复 → assert。
                  tag: c.isManga
                      ? _mangaHeroTag(c, heroPrefix)
                      : _bookHeroTag(c, heroPrefix),
                  // 飞行期间两侧共用同一张已解好的图（见 [heroFlightCover]），
                  // 避免落地那帧按详情页档位重解 → 「停在那里又闪一下」。
                  flightShuttleBuilder: heroFlightCover,
                  createRectTween: heroCoverRectTween(
                    c.isManga
                        ? _mangaHeroTag(c, heroPrefix)
                        : _bookHeroTag(c, heroPrefix),
                  ),
                  child: ClipPath(
                    clipper: Ios27Radii.clipper(Ios27Radii.md),
                    child: Cover(
                      radius: Ios27Radii.md,
                      url: c.cover,
                      title: c.title,
                      width: w,
                      height: h,
                      referer: referer,
                    ),
                  ),
                ),
                // 连载状态压在封面左下角：评分在右上，两种角标不打架。
                if (_stateOf(c).isNotEmpty)
                  Positioned(
                    left: 8,
                    bottom: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: ShapeDecoration(
                        color: Colors.black.withValues(alpha: 0.58),
                        shape: Ios27Radii.shape(Ios27Radii.pill),
                      ),
                      child: Text(
                        _stateOf(c),
                        style: const TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                if (c.rating.isNotEmpty)
                  Positioned(
                    right: 8,
                    top: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 3,
                      ),
                      decoration: ShapeDecoration(
                        color: Colors.black.withValues(alpha: 0.55),
                        shape: Ios27Radii.shape(Ios27Radii.pill),
                      ),
                      child: Text(
                        c.rating,
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 7),
          // 标题固定两行高：书源给的名字有长有短，不固定就会「这列某一本
          // 抬高一截」，整屏卡片的封面基线全歪。
          SizedBox(
            height: 34,
            child: Text(
              _titleOf(c),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 13.4,
                fontWeight: FontWeight.w600,
                height: 1.25,
              ),
            ),
          ),
          const SizedBox(height: 3),
          // 第二行：作者 · 来源（漫画是「最新话 · 图源」）。多源聚合必须写清
          // 这本来自哪家，否则同一本书在不同源的版本看起来一模一样。
          Text(
            _subLineOf(c),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: T.caption,
          ),
        ],
      ),
    );
  }
}

/// 一列 [rows] 本，总共多少列。
int recommendColumnCount(int count, {int rows = 2}) {
  if (count <= 0) return 1;
  if (rows <= 0) return 1;
  return (count + rows - 1) ~/ rows;
}

/// 第 [column] 列的下标：严格按行优先，一列只有 [rows] 本。
List<int> recommendColumnIndices(int column, int count, {int rows = 2}) {
  if (column < 0 || rows <= 0) return const [];
  final base = column * rows;
  return [for (var i = base; i < base + rows && i < count; i++) i];
}

/// 主题书单：几个编辑口味的标签入口，点进去是按标签拉的人人书库书单。
class _ThemeShelf extends StatelessWidget {
  const _ThemeShelf();

  static const List<(String, String, String)> _themes = [
    ('一口气读完', '悬疑', '反转拉满，停不下来'),
    ('热血升级', '玄幻', '一路打到天上去'),
    ('都市烟火', '都市', '家长里短也有人情'),
    ('脑洞科幻', '科幻', '把世界重新想一遍'),
  ];

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(
              children: [
                Text('主题书单', style: T.section),
              ],
            ),
          ),
          SizedBox(
            height: 84,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _themes.length + 2,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (context, i) {
                if (i == _themes.length) {
                  return Pressable(
                    scale: 0.97,
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const RequestSquarePage(),
                      ),
                    ),
                    child: Container(
                      width: 156,
                      padding: const EdgeInsets.fromLTRB(14, 12, 12, 10),
                      decoration: ShapeDecoration(
                        color: AppColors.surfaceAlt,
                        shape: Ios27Radii.shape(Ios27Radii.md),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '书荒互助',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: AppColors.ink,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text('读者求书，书友回帖', maxLines: 1, overflow: TextOverflow.ellipsis, style: T.caption),
                          const Spacer(),
                          Text('#互助', style: T.caption.copyWith(color: AppColors.accent)),
                        ],
                      ),
                    ),
                  );
                }
                if (i == _themes.length + 1) {
                  return _bookstoreCard(context);
                }
                final th = _themes[i];
                return Pressable(
                  scale: 0.97,
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => BrowseBooksPage(
                        title: th.$1,
                        tag: th.$2,
                        subtitle: '主题书单',
                      ),
                    ),
                  ),
                  child: Container(
                    width: 156,
                    padding: const EdgeInsets.fromLTRB(14, 12, 12, 10),
                    decoration: ShapeDecoration(
                      color: AppColors.surfaceAlt,
                      shape: Ios27Radii.shape(Ios27Radii.md),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          th.$1,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: AppColors.ink,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          th.$3,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: T.caption,
                        ),
                        const Spacer(),
                        Text(
                          '#${th.$2}',
                          style: T.caption.copyWith(color: AppColors.accent),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _bookstoreCard(BuildContext context) {
    return Pressable(
      key: const ValueKey<String>('recommend:bookstore'),
      scale: 0.97,
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => const BookstorePage(),
        ),
      ),
      child: Container(
        width: 156,
        padding: const EdgeInsets.fromLTRB(14, 12, 12, 10),
        decoration: ShapeDecoration(
          color: AppColors.surfaceAlt,
          shape: Ios27Radii.shape(Ios27Radii.md),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '书城',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: AppColors.ink,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '番茄 · 七猫 · 人人，单源换源搜索',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: T.caption,
            ),
            const Spacer(),
            Text('#书城', style: T.caption.copyWith(color: AppColors.accent)),
          ],
        ),
      ),
    );
  }
}
