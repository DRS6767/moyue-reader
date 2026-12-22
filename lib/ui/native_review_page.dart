/// 原生书评页（平台无关的展示壳）：导航栏「书评」+ 平台标签 + 评分头 +
/// 评论卡片 + 楼中楼。
///
/// 【这一版只做「壳」】
/// 番茄 / 七猫的接口还在写（`lib/data/fanqie_review_list.dart`、
/// `lib/data/qimao_review.dart`），所以本页**不碰网络**：数据由外面用
/// [UnifiedReviewFeed] 灌进来，加载更多 / 切换平台 / 写书评 / 点赞 / 回复
/// 全部走可选回调。API 落地后接线只需要两步：
///   1. 拉数据 → `UnifiedReviewFeed.fromFanqie(...)` / `fromRenren(...)`；
///   2. push 本页，把回调接上。
/// 页面自己只负责「把一套统一口径的数据画得像样」，不认识任何一家的模型。
///
/// 【为什么单独一页，不直接改 book_reviews_page】
/// 那边绑着人人书库的私有组件（`ReviewTile` / `_ScoreCard` / `_Stars`）与
/// 写操作（`RenrenApi`），混进第二个平台会变成「一半能点、一半点了报错」。
/// 这里从零画一套同样的观感（同样的字号、同样的 surface / surfaceAlt 分层、
/// 同样的 squircle 圆角），但只依赖 `ios27.dart` + `widgets.dart` 的公共组件。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../core/ios27.dart';
import '../core/layout.dart';
import '../core/theme.dart';
import '../data/review_models.dart';
import 'ios27/icons.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'review_images.dart';
import 'widgets.dart';

/// 正文折叠行数（与番茄单条书评页同一口径）。
const int _kBodyLines = 6;

/// 卡片里内联展示几条楼中楼（超过的收进「查看全部」）。
const int _kInlineReplies = 2;

/// 触底加载的提前量（还剩这么多像素就拉下一页）。
const double _kLoadAhead = 320;

/// 通用原生书评页。
class NativeReviewPage extends StatefulWidget {
  const NativeReviewPage({
    super.key,
    required this.bookTitle,
    this.feed,
    this.loading = false,
    this.error,
    this.onRetry,
    this.onLoadMore,
    this.onPlatformSelected,
    this.onCompose,
    this.onLike,
    this.onReply,
  });

  /// 书名兜底：`feed` 还没回来（或为空）时导航栏 / 空态也有个名字可显示。
  final String bookTitle;

  /// 一页书评。为 null 时按 [loading] / [error] 画骨架或空态。
  final UnifiedReviewFeed? feed;

  final bool loading;

  /// 拉取失败的说明；null 且没有 feed = 「这本书还没有书评」。
  final String? error;

  /// 重试（同时作为评分头右侧的刷新键）。
  final VoidCallback? onRetry;

  /// 拉下一页。返回的 Future 完成后页面才允许再次触发。
  final Future<void> Function()? onLoadMore;

  /// 切换平台标签；为 null 时标签只作展示，不可点。
  final ValueChanged<ReviewPlatform>? onPlatformSelected;

  /// 写书评入口；为 null 时整块不渲染。
  final VoidCallback? onCompose;

  /// 点赞（真实实现落地前，页面自己也有一份本地点赞态）。
  final void Function(UnifiedReview review, bool liked)? onLike;

  /// 回复主楼；为 null 时楼中楼页不显示输入条。
  final void Function(UnifiedReview review, String text)? onReply;

  @override
  State<NativeReviewPage> createState() => _NativeReviewPageState();
}

class _NativeReviewPageState extends State<NativeReviewPage> {
  final ScrollController _sc = ScrollController();

  bool _loadingMore = false;
  bool _moreFailed = false;

  @override
  void initState() {
    super.initState();
    _sc.addListener(_onScroll);
  }

  @override
  void dispose() {
    _sc.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_sc.hasClients) return;
    final feed = widget.feed;
    if (feed == null || !feed.hasMore) return;
    if (_sc.position.pixels >= _sc.position.maxScrollExtent - _kLoadAhead) {
      unawaited(_loadMore());
    }
  }

  Future<void> _loadMore() async {
    final cb = widget.onLoadMore;
    if (cb == null || _loadingMore) return;
    setState(() {
      _loadingMore = true;
      _moreFailed = false;
    });
    var ok = true;
    try {
      await cb();
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    setState(() {
      _loadingMore = false;
      _moreFailed = !ok;
    });
  }

  void _openThread(UnifiedReview review) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => NativeCommentThreadPage(
          review: review,
          onLike: widget.onLike,
          onReply: widget.onReply,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final tabs = widget.feed?.platformTabs ?? const <ReviewPlatform>[];
    // 多一行平台标签时把标题栏一起垫高，内容让位才不会压到标签。
    final headH = tabs.length > 1 ? 88.0 : 56.0;
    final topInset = PageChrome.topInsetOf(context, headH);
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: PageChrome(
        headerHeight: headH,
        // 二级页必须自带底：Cupertino 转场时下层内容会从缝隙透上来。
        background: AppColors.bg,
        contentMaxWidth: Layout.listMaxWidth,
        header: _header(tabs),
        content: _content(topInset),
      ),
    );
  }

  // ───────────────────────────── 标题栏 ─────────────────────────────

  Widget _header(List<ReviewPlatform> tabs) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(NavBack.leading, 4, 16, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const NavBack(),
              const SizedBox(width: 2),
              Expanded(
                child: Text(
                  '书评',
                  style: T.display,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (widget.onRetry != null)
                Pressable(
                  scale: 0.94,
                  onTap: widget.onRetry,
                  child: Padding(
                    padding: const EdgeInsets.all(6),
                    child: Icon(
                      IosIcons.refresh_rounded,
                      size: 17,
                      color: AppColors.inkSoft,
                    ),
                  ),
                ),
            ],
          ),
          if (tabs.length > 1) _tabsRow(tabs),
        ],
      ),
    );
  }

  /// 平台标签行：横向可滚（一家平台一个胶囊，选中的用 accentSoft 底）。
  Widget _tabsRow(List<ReviewPlatform> tabs) {
    final current = widget.feed?.platform;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.only(top: 4, bottom: 2),
      child: Row(
        children: [
          for (final p in tabs)
            _PlatformTab(
              platform: p,
              selected: p == current,
              onTap: widget.onPlatformSelected == null
                  ? null
                  : () => widget.onPlatformSelected!(p),
            ),
        ],
      ),
    );
  }

  // ───────────────────────────── 内容 ─────────────────────────────

  Widget _content(double topInset) {
    final pad = EdgeInsets.fromLTRB(
      16,
      topInset + 4,
      16,
      PageChrome.bottomInsetOf(context) + 24,
    );
    final feed = widget.feed;
    if (feed == null) {
      return ListView(
        padding: pad,
        children: [widget.loading ? _loadingBlock() : _emptyBlock()],
      );
    }
    return ListView(
      controller: _sc,
      padding: pad,
      children: [
        _ScoreHeader(feed: feed, onRefresh: widget.onRetry),
        if (widget.onCompose != null) ...[
          const SizedBox(height: 10),
          _composerEntry(),
        ],
        _sectionRow(feed),
        if (feed.isEmpty)
          EmptyHint(
            icon: IosIcons.format_list_bulleted_rounded,
            title: '这家平台还没收到这本书的评论',
            hint: '换个平台看看，或者写下第一条。',
            action: widget.onRetry == null
                ? null
                : PrimaryButton(
                    label: '重新加载',
                    icon: IosIcons.refresh_rounded,
                    dense: true,
                    onTap: widget.onRetry,
                  ),
          )
        else
          for (final r in feed.reviews)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _ReviewCard(
                review: r,
                onOpenThread: () => _openThread(r),
                onLike: widget.onLike,
              ),
            ),
        _footer(feed),
      ],
    );
  }

  Widget _sectionRow(UnifiedReviewFeed feed) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
      child: Row(
        children: [
          Text('全部评论', style: T.section),
          const SizedBox(width: 8),
          Text('${feed.totalCount} 条', style: T.caption),
          const Spacer(),
          _PlatformChip(name: feed.platform.label),
        ],
      ),
    );
  }

  Widget _composerEntry() {
    return Pressable(
      onTap: widget.onCompose,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: ShapeDecoration(
          color: AppColors.surface,
          shape: Ios27Radii.shape(Ios27Radii.md),
        ),
        child: Row(
          children: [
            Icon(IosIcons.edit_note_rounded, size: 18, color: AppColors.accent),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '写书评，顺便给这本书打分',
                style: T.caption,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '写书评',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: AppColors.accent,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _footer(UnifiedReviewFeed feed) {
    if (_loadingMore) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 16),
        child: Center(
          child: SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (_moreFailed) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Center(
          child: Pressable(
            scale: 0.96,
            onTap: () => unawaited(_loadMore()),
            child: Text(
              '没拉到下一页，点这里重试',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: AppColors.accent,
              ),
            ),
          ),
        ),
      );
    }
    if (feed.hasMore) {
      // 有下一页却没给回调：别画「正在加载」骗人，直接说清楚。
      if (widget.onLoadMore == null) {
        return const Padding(
          padding: EdgeInsets.symmetric(vertical: 12),
          child: Center(
            child: Text('还有更多评论', style: TextStyle(fontSize: 12)),
          ),
        );
      }
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Center(
          child: GhostButton(
            label: '加载更多评论',
            dense: true,
            onTap: () => unawaited(_loadMore()),
          ),
        ),
      );
    }
    if (feed.isEmpty) return const SizedBox.shrink();
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: 18),
      child: Center(
        child: Text('没有更多了', style: TextStyle(fontSize: 13)),
      ),
    );
  }

  Widget _loadingBlock() {
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: 48),
      child: Column(
        children: [
          SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          SizedBox(height: 12),
          Text('正在取书评…', style: TextStyle(fontSize: 13)),
        ],
      ),
    );
  }

  Widget _emptyBlock() {
    final err = widget.error;
    return EmptyHint(
      icon: err == null
          ? IosIcons.format_list_bulleted_rounded
          : IosIcons.error_outline_rounded,
      title: err == null
          ? (widget.bookTitle.isEmpty ? '这本书还没有书评' : '《${widget.bookTitle}》还没有书评')
          : '书评没拉下来',
      hint: err,
      action: widget.onRetry == null
          ? null
          : PrimaryButton(
              label: '重试',
              icon: IosIcons.refresh_rounded,
              dense: true,
              onTap: widget.onRetry,
            ),
    );
  }
}

// ───────────────────────────── 评分头 ─────────────────────────────

/// 均分 + 星条 + 人数 + 平台说明。视觉对齐 `book_reviews_page` 的评分卡
/// （surfaceAlt 底 + md 圆角），但只认 [UnifiedReviewFeed]。
class _ScoreHeader extends StatelessWidget {
  const _ScoreHeader({required this.feed, this.onRefresh});

  final UnifiedReviewFeed feed;
  final VoidCallback? onRefresh;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final hasScore = feed.hasScore;
    final count = feed.scoreCount;
    final String countText;
    if (!hasScore) {
      countText = '还没有人评分';
    } else if (count > 0) {
      countText = '$count 人评分';
    } else {
      // 番茄只给均分不给人数，别写成「0 人评分」。
      countText = '平台评分';
    }
    final desc = feed.note.isNotEmpty
        ? feed.note
        : '${feed.platform.label} · ${feed.totalCount} 条评论';
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
      decoration: ShapeDecoration(
        color: AppColors.surfaceAlt,
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text(
                    hasScore ? feed.score.toStringAsFixed(1) : '—',
                    style: TextStyle(
                      fontSize: 30,
                      fontWeight: FontWeight.w700,
                      height: 1,
                      color: AppColors.ink,
                    ),
                  ),
                  const SizedBox(width: 2),
                  Text(
                    '/10',
                    style: TextStyle(fontSize: 13, color: AppColors.inkSoft),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(countText, style: T.caption),
            ],
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                _StarRow(score: feed.score, size: 13),
                const SizedBox(height: 5),
                Text(
                  desc,
                  style: T.caption,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          if (onRefresh != null) ...[
            const SizedBox(width: 6),
            Pressable(
              scale: 0.94,
              onTap: onRefresh,
              child: Padding(
                padding: const EdgeInsets.all(6),
                child: Icon(
                  IosIcons.refresh_rounded,
                  size: 16,
                  color: AppColors.inkSoft,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 5 颗星（[score] 是 10 分制，按 /2 换算）。
class _StarRow extends StatelessWidget {
  const _StarRow({required this.score, this.size = 13});

  final double score;
  final double size;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final half = (score / 2).clamp(0, 5).toDouble();
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < 5; i++)
          Icon(
            half >= i + 0.5
                ? IosIcons.star_rounded
                : IosIcons.star_outline_rounded,
            size: size,
            color: AppColors.accent,
          ),
      ],
    );
  }
}

// ───────────────────────────── 评论卡片 ─────────────────────────────

/// 一条评论：头像 / 昵称 / 牌子 / 时间 / 正文（超长折叠）/ 星级 /
/// 楼中楼（前两条内联）/ 点赞。
class _ReviewCard extends StatefulWidget {
  const _ReviewCard({
    required this.review,
    required this.onOpenThread,
    this.onLike,
  });

  final UnifiedReview review;
  final VoidCallback onOpenThread;
  final void Function(UnifiedReview review, bool liked)? onLike;

  @override
  State<_ReviewCard> createState() => _ReviewCardState();
}

class _ReviewCardState extends State<_ReviewCard> {
  static const TextStyle _bodyStyle = TextStyle(fontSize: 13.6, height: 1.45);

  bool _expanded = false;
  bool _liked = false;
  int _likesDelta = 0;

  void _toggleLike() {
    final want = !_liked;
    setState(() {
      _liked = want;
      _likesDelta += want ? 1 : -1;
    });
    widget.onLike?.call(widget.review, want);
  }

  /// 正文是否超过 [_kBodyLines] 行（只有超了才给「展开全文」）。
  ///
  /// 用 `TextPainter` 量而不是按字数猜：中英混排、长段落、标点密度都会让
  /// 「140 字」从 3 行变成 7 行，按字数猜出来的按钮九成不准。
  bool _overflows(double maxWidth, String text) {
    if (!maxWidth.isFinite || maxWidth <= 0) return false;
    final tp = TextPainter(
      text: TextSpan(text: text, style: _bodyStyle),
      maxLines: _kBodyLines,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout(maxWidth: maxWidth);
    final over = tp.didExceedMaxLines;
    tp.dispose();
    return over;
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final r = widget.review;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      decoration: ShapeDecoration(
        color: AppColors.surface,
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _head(r),
          const SizedBox(height: 6),
          LayoutBuilder(
            builder: (context, box) {
              final over = _overflows(box.maxWidth, r.content);
              final fold = over && !_expanded;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    r.content,
                    maxLines: fold ? _kBodyLines : null,
                    overflow: fold ? TextOverflow.ellipsis : null,
                    style: _bodyStyle,
                  ),
                  if (fold)
                    Pressable(
                      scale: 0.96,
                      onTap: () => setState(() => _expanded = true),
                      child: Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          '展开全文',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: AppColors.accent,
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
          if (r.hasRating) ...[
            const SizedBox(height: 4),
            _StarRow(score: r.rating ?? 0, size: 11),
          ],
          if (r.hint.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(r.hint, style: T.caption),
          ],
          if (r.images.isNotEmpty) ...[
            const SizedBox(height: 8),
            ReviewImageGrid(
              urls: r.images,
              referer: reviewRefererFor(r.platform),
            ),
          ],
          if (r.replies.isNotEmpty) _inlineReplies(r),
          _foot(r),
        ],
      ),
    );
  }

  Widget _head(UnifiedReview r) {
    return Row(
      children: [
        _Avatar(url: r.avatar, name: r.displayUser),
        const SizedBox(width: 8),
        Expanded(
          child: Row(
            children: [
              Flexible(
                child: Text(
                  r.displayUser,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (r.vip) ...[
                const SizedBox(width: 4),
                _Badge(text: 'VIP', color: AppColors.accent),
              ],
              if (r.level.isNotEmpty) ...[
                const SizedBox(width: 4),
                _Badge(
                  text: r.level,
                  color: r.levelColor == 0
                      ? AppColors.inkSoft
                      : Color(r.levelColor),
                ),
              ],
            ],
          ),
        ),
        if (r.time.isNotEmpty) Text(r.time, style: T.caption),
      ],
    );
  }

  Widget _inlineReplies(UnifiedReview r) {
    final show = r.replies.take(_kInlineReplies).toList();
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.fromLTRB(9, 7, 9, 7),
      decoration: ShapeDecoration(
        color: AppColors.surfaceAlt,
        shape: Ios27Radii.shape(Ios27Radii.sm),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < show.length; i++) ...[
            if (i > 0) const SizedBox(height: 5),
            _ReplyLine(reply: show[i]),
          ],
          if (r.replies.length > show.length) ...[
            const SizedBox(height: 5),
            Text(
              '还有 ${r.replies.length - show.length} 条回复',
              style: T.caption,
            ),
          ],
        ],
      ),
    );
  }

  Widget _foot(UnifiedReview r) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        children: [
          if (r.replies.isNotEmpty)
            Pressable(
              scale: 0.96,
              onTap: widget.onOpenThread,
              child: Text(
                '查看全部 ${r.replyCount} 条回复 ›',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.accent,
                ),
              ),
            ),
          const Spacer(),
          Pressable(
            scale: 0.94,
            onTap: _toggleLike,
            child: Row(
              children: [
                Icon(
                  _liked
                      ? IosIcons.favorite_rounded
                      : IosIcons.favorite_border_rounded,
                  size: 12,
                  color: _liked ? AppColors.accent : AppColors.inkSoft,
                ),
                const SizedBox(width: 3),
                Text('${r.likes + _likesDelta}', style: T.caption),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 内联楼中楼的一行：「昵称：正文」/「昵称 回复 某人：正文」。
class _ReplyLine extends StatelessWidget {
  const _ReplyLine({required this.reply});

  final UnifiedReply reply;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final head = reply.isNested
        ? '${reply.displayUser} 回复 ${reply.toUser}：'
        : '${reply.displayUser}：';
    return RichText(
      maxLines: 3,
      overflow: TextOverflow.ellipsis,
      text: TextSpan(
        style: TextStyle(fontSize: 12, height: 1.4, color: AppColors.inkSoft),
        children: [
          TextSpan(
            text: head,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          TextSpan(text: reply.content),
        ],
      ),
    );
  }
}

// ───────────────────────────── 楼中楼页 ─────────────────────────────

/// 一条书评的完整楼中楼：主楼大卡 + 全部回复（带楼层号）。
///
/// 没有 [onReply] 时只读（底部不出现输入条）—— 界面不该摆一个「点了必然
/// 失败」的按钮。API 落地后把回调接上，输入条自然出现。
class NativeCommentThreadPage extends StatefulWidget {
  const NativeCommentThreadPage({
    super.key,
    required this.review,
    this.onLike,
    this.onReply,
  });

  final UnifiedReview review;
  final void Function(UnifiedReview review, bool liked)? onLike;
  final void Function(UnifiedReview review, String text)? onReply;

  @override
  State<NativeCommentThreadPage> createState() =>
      _NativeCommentThreadPageState();
}

class _NativeCommentThreadPageState extends State<NativeCommentThreadPage> {
  final TextEditingController _ctrl = TextEditingController();
  late final List<UnifiedReply> _replies = List<UnifiedReply>.of(
    widget.review.replies,
  );

  bool _sending = false;
  bool _liked = false;
  int _likesDelta = 0;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  /// 乐观上屏：先把自己这条挂到本地列表，回调抛错再撤回来。
  ///
  /// 为什么不等接口：真实接口落地后至少是一个网络往返，几百毫秒里输入框
  /// 还留着原文、列表还没变，用户会以为没发出去而连点。
  void _send() {
    final text = _ctrl.text.trim();
    if (text.isEmpty || _sending) return;
    final cb = widget.onReply;
    if (cb == null) return;
    final mine = UnifiedReply(user: '我', content: text, time: '刚刚');
    setState(() {
      _sending = true;
      _replies.add(mine);
    });
    _ctrl.clear();
    FocusScope.of(context).unfocus();
    try {
      cb(widget.review, text);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _replies.remove(mine);
        _sending = false;
      });
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text('回复没发出去：$e'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      return;
    }
    if (!mounted) return;
    setState(() => _sending = false);
  }

  void _toggleLike() {
    final want = !_liked;
    setState(() {
      _liked = want;
      _likesDelta += want ? 1 : -1;
    });
    widget.onLike?.call(widget.review, want);
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    const headH = 56.0;
    final topInset = PageChrome.topInsetOf(context, headH);
    final r = widget.review;
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: PageChrome(
        headerHeight: headH,
        background: AppColors.bg,
        contentMaxWidth: Layout.listMaxWidth,
        header: Padding(
          padding: const EdgeInsets.fromLTRB(NavBack.leading, 4, 20, 8),
          child: Row(
            children: [
              const NavBack(),
              const SizedBox(width: 2),
              Expanded(
                child: Text(
                  '评论区',
                  style: T.display,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
        content: Column(
          children: [
            Expanded(
              child: ListView(
                padding: EdgeInsets.fromLTRB(16, topInset + 4, 16, 20),
                children: [
                  _mainPost(),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
                    child: Row(
                      children: [
                        Text('全部回复', style: T.section),
                        if (_replies.isNotEmpty) ...[
                          const SizedBox(width: 8),
                          Text('${_replies.length}', style: T.caption),
                        ],
                      ],
                    ),
                  ),
                  if (_replies.isEmpty)
                    _noReply()
                  else
                    for (var i = 0; i < _replies.length; i++)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: _ReplyRow(index: i + 1, reply: _replies[i]),
                      ),
                ],
              ),
            ),
            if (widget.onReply != null) _replyBar(r),
          ],
        ),
      ),
    );
  }

  Widget _mainPost() {
    final r = widget.review;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
      decoration: ShapeDecoration(
        color: AppColors.surface,
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _Avatar(url: r.avatar, name: r.displayUser, size: 38),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            r.displayUser,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (r.vip) ...[
                          const SizedBox(width: 4),
                          _Badge(text: 'VIP', color: AppColors.accent),
                        ],
                        if (r.level.isNotEmpty) ...[
                          const SizedBox(width: 4),
                          _Badge(
                            text: r.level,
                            color: r.levelColor == 0
                                ? AppColors.inkSoft
                                : Color(r.levelColor),
                          ),
                        ],
                      ],
                    ),
                    if (r.time.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(r.time, style: T.caption),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (r.hasRating) ...[
            _StarRow(score: r.rating ?? 0, size: 12),
            const SizedBox(height: 6),
          ],
          Text(
            r.content,
            style: const TextStyle(fontSize: 14.4, height: 1.5),
          ),
          if (r.hint.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(r.hint, style: T.caption),
          ],
          if (r.images.isNotEmpty) ...[
            const SizedBox(height: 8),
            ReviewImageGrid(
              urls: r.images,
              max: 6,
              size: 84,
              referer: reviewRefererFor(r.platform),
            ),
          ],
          const SizedBox(height: 10),
          Row(
            children: [
              Pressable(
                scale: 0.94,
                onTap: _toggleLike,
                child: Row(
                  children: [
                    Icon(
                      _liked
                          ? IosIcons.favorite_rounded
                          : IosIcons.favorite_border_rounded,
                      size: 13,
                      color: _liked ? AppColors.accent : AppColors.inkSoft,
                    ),
                    const SizedBox(width: 3),
                    Text('${r.likes + _likesDelta}', style: T.caption),
                  ],
                ),
              ),
              const SizedBox(width: 14),
              Text('${_replies.length} 条回复', style: T.caption),
            ],
          ),
        ],
      ),
    );
  }

  Widget _noReply() {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 26, horizontal: 16),
      decoration: ShapeDecoration(
        color: AppColors.surface,
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      alignment: Alignment.center,
      child: Text('还没有人回复，来坐第一个沙发', style: T.caption),
    );
  }

  Widget _replyBar(UnifiedReview r) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        12,
        8,
        12,
        8 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _ctrl,
              minLines: 1,
              maxLines: 3,
              maxLength: 300,
              style: T.body,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => _send(),
              decoration: InputDecoration(
                hintText: '回复 ${r.displayUser}…',
                counterText: '',
                isDense: true,
                filled: true,
                fillColor: AppColors.surface,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                border: OutlineInputBorder(
                  borderRadius: Ios27Radii.radius(Ios27Radii.pill),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Pressable(
            onTap: _sending ? null : _send,
            child: Container(
              height: 40,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              alignment: Alignment.center,
              decoration: ShapeDecoration(
                color: _sending ? AppColors.surfaceAlt : AppColors.accent,
                shape: Ios27Radii.shape(Ios27Radii.pill),
              ),
              child: Text(
                _sending ? '发送中' : '发送',
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: Colors.white,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 楼中楼页的一条回复：头像、昵称、「回复 XX」、正文、时间、楼层号。
class _ReplyRow extends StatelessWidget {
  const _ReplyRow({required this.index, required this.reply});

  final int index;
  final UnifiedReply reply;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final r = reply;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 11),
      decoration: ShapeDecoration(
        color: AppColors.surface,
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Avatar(url: r.avatar, name: r.displayUser),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        r.displayUser,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (r.isNested) ...[
                      const SizedBox(width: 4),
                      Text('回复', style: T.caption),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          r.toUser,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: AppColors.accent,
                          ),
                        ),
                      ),
                    ],
                    const Spacer(),
                    Text('#$index', style: T.caption),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  r.content,
                  style: const TextStyle(fontSize: 13, height: 1.45),
                ),
                if (r.time.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(r.time, style: T.caption),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ───────────────────────────── 小积木 ─────────────────────────────

/// 头像：有地址走应用自己的图片缓存（[Cover]），没有就用昵称首字。
class _Avatar extends StatelessWidget {
  const _Avatar({required this.url, required this.name, this.size = 26});

  final String url;
  final String name;
  final double size;

  @override
  Widget build(BuildContext context) {
    // 【批 81】_letter() 读 AppColors（动态色板），这里必须订阅主题信号。
    ThemeScope.watch(context);
    return ClipOval(
      child: SizedBox(
        width: size,
        height: size,
        child: url.isEmpty
            ? _letter()
            : Cover(url: url, title: name, width: size, height: size),
      ),
    );
  }

  Widget _letter() {
    final text = name.isEmpty ? '读' : name.characters.first;
    return Container(
      color: AppColors.surfaceAlt,
      alignment: Alignment.center,
      child: Text(
        text,
        style: TextStyle(
          fontSize: size * 0.42,
          fontWeight: FontWeight.w600,
          color: AppColors.inkSoft,
        ),
      ),
    );
  }
}

/// 昵称后面的小牌子（VIP / 站内等级）。
class _Badge extends StatelessWidget {
  const _Badge({required this.text, required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
      decoration: ShapeDecoration(
        color: color.withValues(alpha: 0.12),
        shape: Ios27Radii.shape(Ios27Radii.xs),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 9.5,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}

/// 平台小胶囊（评分头 / 「全部评论」行右侧）。
class _PlatformChip extends StatelessWidget {
  const _PlatformChip({required this.name});

  final String name;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: ShapeDecoration(
        color: AppColors.surfaceAlt,
        shape: Ios27Radii.shape(Ios27Radii.pill),
      ),
      child: Text(
        name,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          color: AppColors.inkSoft,
        ),
      ),
    );
  }
}

/// 导航栏里的平台标签（可切换）。
class _PlatformTab extends StatelessWidget {
  const _PlatformTab({
    required this.platform,
    required this.selected,
    this.onTap,
  });

  final ReviewPlatform platform;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Pressable(
        scale: 0.96,
        onTap: selected ? null : onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
          decoration: ShapeDecoration(
            color: selected ? AppColors.accentSoft : AppColors.surface,
            shape: Ios27Radii.shape(Ios27Radii.pill),
          ),
          child: Text(
            platform.label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: selected ? AppColors.accent : AppColors.inkSoft,
            ),
          ),
        ),
      ),
    );
  }
}
