/// 读者书评：详情页内嵌条 + 全屏列表页。
///
/// 全部原生渲染：不打开 WebView、不跳浏览器，头像走应用自己的图片缓存
/// （[Cover]），楼中楼直接展开，翻页是「再拉一页追加」而不是重新加载。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../core/ios27.dart';
import '../core/theme.dart';
import '../data/book_reviews.dart';
import '../data/renren_api.dart';
import '../data/models.dart';
import 'ios27/icons.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'renren_account_page.dart';
import 'review_composer.dart';
import 'widgets.dart';

/// 详情页里的「读者书评」条：评分 + 两条热评 + 全部入口。
///
/// 自己管加载，失败就整块不渲染 —— 详情页的主体信息不受评论接口影响。
class BookReviewsStrip extends StatefulWidget {
  const BookReviewsStrip({super.key, required this.book});

  final Book book;

  @override
  State<BookReviewsStrip> createState() => _BookReviewsStripState();
}

class _BookReviewsStripState extends State<BookReviewsStrip> {
  ReviewBundle? _bundle;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final b = await BookReviewService.instance.load(widget.book);
    if (!mounted) return;
    setState(() {
      _bundle = b;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    if (_loading) return const SizedBox.shrink();
    final b = _bundle;
    if (b == null || b.isEmpty) return const SizedBox.shrink();
    final top = b.list.take(2).toList();
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 22, 20, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('读者书评', style: T.section),
              const SizedBox(width: 8),
              _PlatformChip(name: b.platform),
              const Spacer(),
              Pressable(
                scale: 0.96,
                onTap: () => _openAll(context, b),
                child: Row(
                  children: [
                    Text(
                      '全部 ${b.total} 条',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: AppColors.accent,
                      ),
                    ),
                    Icon(
                      IosIcons.chevron_right_rounded,
                      size: 14,
                      color: AppColors.accent,
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          _ScoreCard(bundle: b),
          const SizedBox(height: 10),
          for (final r in top) ...[
            ReviewTile(review: r, dense: true, bookId: b.bookId, bookTitle: widget.book.name),
            const SizedBox(height: 8),
          ],
        ],
      ),
    );
  }

  void _openAll(BuildContext context, ReviewBundle b) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => BookReviewsPage(book: widget.book, bundle: b),
      ),
    );
  }
}

/// 全屏书评页：评分头 + 全部评论 + 楼中楼 + 触底加载更多。
class BookReviewsPage extends StatefulWidget {
  const BookReviewsPage({super.key, required this.book, this.bundle});

  final Book book;
  final ReviewBundle? bundle;

  @override
  State<BookReviewsPage> createState() => _BookReviewsPageState();
}

class _BookReviewsPageState extends State<BookReviewsPage> {
  final ScrollController _sc = ScrollController();
  ReviewBundle? _bundle;
  bool _loading = false;
  bool _more = false;
  bool _moreFailed = false;
  bool _done = false;
  int _gen = 0;

  @override
  void initState() {
    super.initState();
    _bundle = widget.bundle;
    _sc.addListener(_onScroll);
    if (_bundle == null) unawaited(_first());
  }

  @override
  void dispose() {
    _sc.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_sc.hasClients) return;
    final b = _bundle;
    if (b == null || !b.hasMore || _more || _moreFailed) return;
    if (_sc.position.pixels >= _sc.position.maxScrollExtent - 320) {
      unawaited(_loadMore());
    }
  }

  Future<void> _first() async {
    // 刷新（如发完书评回来）时让仍在途的旧翻页请求失效，否则旧页结果
    // 晚到会把刚刷新的列表覆盖回旧数据。
    final gen = ++_gen;
    setState(() {
      _loading = true;
      _more = false;
      _moreFailed = false;
      _done = false;
    });
    final b = await BookReviewService.instance.load(widget.book, force: true);
    if (!mounted || gen != _gen) return;
    setState(() {
      _bundle = b;
      _loading = false;
    });
  }

  Future<void> _loadMore() async {
    final b = _bundle;
    if (b == null || !b.hasMore || _more) return;
    final gen = _gen;
    setState(() {
      _more = true;
      _moreFailed = false;
    });
    try {
      final next = await BookReviewService.instance.more(b);
      if (!mounted || gen != _gen) return;
      setState(() {
        _bundle = next;
        _more = false;
        _moreFailed = false;
        _done = !next.hasMore;
      });
    } catch (_) {
      if (!mounted || gen != _gen) return;
      setState(() {
        _more = false;
        _moreFailed = true;
        _done = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final b = _bundle;
    const headH = 52.0;
    final topInset = PageChrome.topInsetOf(context, headH);
    return PageChrome(
      headerHeight: headH,
      background: AppColors.bg,
      header: _navBar(),
      content: _loading
          ? Padding(
              padding: EdgeInsets.only(top: topInset),
              child: const Center(
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            )
          : b == null || b.isEmpty
          ? Padding(padding: EdgeInsets.only(top: topInset), child: _empty())
          : ListView(
              controller: _sc,
              padding: EdgeInsets.fromLTRB(20, topInset + 8, 20, 40),
                      children: [
                        _ScoreCard(bundle: b, large: true),
                        const SizedBox(height: 10),
                        _composerEntry(b),
                        const SizedBox(height: 6),
                        Padding(
                          padding: const EdgeInsets.only(top: 12, bottom: 6),
                          child: Row(
                            children: [
                              Text('全部评论', style: T.section),
                              const SizedBox(width: 8),
                              Text('${b.total} 条', style: T.caption),
                              const Spacer(),
                              _PlatformChip(name: b.platform),
                            ],
                          ),
                        ),
                        for (final r in b.list) ...[
                          ReviewTile(review: r, bookId: b.bookId, bookTitle: widget.book.name),
                          const SizedBox(height: 6),
                        ],
                        if (_more)
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 16),
                            child: Center(
                              child: SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              ),
                            ),
                          )
                        else if (_moreFailed)
                          Padding(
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
                          )
                        else if (_done)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 18),
                            child: Center(
                              child: Text('没有更多了', style: T.caption),
                            ),
                          ),
                      ],
                    ),
    );
  }

  Widget _composerEntry(ReviewBundle b) {
    return Pressable(
      onTap: () => unawaited(_compose(b)),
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
                RenrenApi.instance.loggedIn ? '写书评，顺便给这本书打分' : '登录后写书评、回复和点赞',
                style: T.caption,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '写书评',
              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: AppColors.accent),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _compose(ReviewBundle b) async {
    final ok = await openReviewComposer(
      context,
      bookId: b.bookId,
      bookTitle: widget.book.name,
    );
    if (!ok || !mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(content: Text('书评已发布'), behavior: SnackBarBehavior.floating),
      );
    await _first();
  }

  Future<void> _writeFromEmpty() async {
    var b = _bundle;
    b ??= await BookReviewService.instance.load(widget.book);
    if (!mounted || b == null) return;
    await _compose(b);
  }


  Widget _navBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 4, 20, 4),
      child: Row(
        children: [
          const NavBack(),
          Expanded(
            child: Text(
              '读者书评',
              style: T.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  Widget _empty() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            IosIcon(
              IosIcons.star_outline_rounded,
              size: 28,
              color: AppColors.inkSoft,
            ),
            const SizedBox(height: 10),
            Text('这家平台还没收到这本书的评论', style: T.caption, textAlign: TextAlign.center),
            const SizedBox(height: 14),
            GhostButton(label: '重新加载', dense: true, onTap: () => unawaited(_first())),
            const SizedBox(height: 8),
            GhostButton(label: '写第一条书评', dense: true, onTap: () => unawaited(_writeFromEmpty())),
          ],
        ),
      ),
    );
  }
}

/// 评分卡：大号均分 + 星星 + 人数 + 平台。
class _ScoreCard extends StatelessWidget {
  const _ScoreCard({required this.bundle, this.large = false});

  final ReviewBundle bundle;
  final bool large;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final hasScore = bundle.score > 0;
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 14, vertical: large ? 14 : 10),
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
                    hasScore ? bundle.score.toStringAsFixed(1) : '—',
                    style: TextStyle(
                      fontSize: large ? 30 : 22,
                      fontWeight: FontWeight.w700,
                      height: 1,
                      color: AppColors.ink,
                    ),
                  ),
                  const SizedBox(width: 2),
                  Text(
                    '/10',
                    style: TextStyle(fontSize: large ? 13 : 11, color: AppColors.inkSoft),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                bundle.scoreCount > 0 ? '${bundle.scoreCount} 人打分' : '还没有人打分',
                style: T.caption,
              ),
            ],
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                _Stars(score: bundle.score),
                const SizedBox(height: 5),
                Text(
                  bundle.sameAuthor
                      ? '已匹配《${bundle.matchedTitle}》，同书读者评论'
                      : '同名书《${bundle.matchedTitle}》，作者对不上，仅供参考',
                  style: T.caption,
                  maxLines: 2,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Stars extends StatelessWidget {
  const _Stars({required this.score});

  /// 满分 10 → 5 颗星。
  final double score;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final half = (score / 2).clamp(0, 5).toDouble();
    return Row(
      children: [
        for (var i = 0; i < 5; i++)
          IosIcon(
            half >= i + 0.5 ? IosIcons.star_rounded : IosIcons.star_outline_rounded,
            size: 13,
            color: AppColors.accent,
          ),
      ],
    );
  }
}

class _PlatformChip extends StatelessWidget {
  const _PlatformChip({required this.name});

  final String name;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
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

/// 一条评论（含楼中楼）。[dense] 是详情页内嵌版本：正文最多 3 行、回复最多 1 条。
class ReviewTile extends StatefulWidget {
  const ReviewTile({super.key, required this.review, this.dense = false, this.bookId = 0, this.bookTitle = ''});

  /// 这条书评归属的人人书库书籍 id（点赞/回复写操作要用）。
  final int bookId;
  final String bookTitle;

  final BookReview review;
  final bool dense;

  @override
  State<ReviewTile> createState() => _ReviewTileState();
}

class _ReviewTileState extends State<ReviewTile> {
  bool _liked = false;
  bool _liking = false;
  int _likesDelta = 0;
  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final r = widget.review;
    final replies = r.replies;
    final show = replies.take(widget.dense ? 1 : 2).toList();
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      decoration: ShapeDecoration(
        color: AppColors.surface,
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _Avatar(url: r.avatar, name: r.displayName),
              const SizedBox(width: 8),
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        r.displayName,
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
                    if (r.hasLevel) ...[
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
              Text(r.time, style: T.caption),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            r.text,
            maxLines: widget.dense ? 3 : null,
            overflow: widget.dense ? TextOverflow.ellipsis : null,
            style: const TextStyle(fontSize: 13.4, height: 1.42),
          ),
          if (r.star > 0) ...[
            const SizedBox(height: 4),
            Row(
              children: [
                for (var i = 0; i < r.star.clamp(0, 5); i++)
                  IosIcon(IosIcons.star_rounded, size: 11, color: AppColors.accent),
              ],
            ),
          ],
          if (show.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.fromLTRB(9, 7, 9, 7),
              decoration: ShapeDecoration(
                color: AppColors.surfaceAlt,
                shape: Ios27Radii.shape(Ios27Radii.inner(Ios27Radii.md, 12)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < show.length; i++) ...[
                    if (i > 0) const SizedBox(height: 5),
                    _replyLine(show[i]),
                  ],
                ],
              ),
            ),
          ],
          Row(
            children: [
              if (replies.isNotEmpty)
                Pressable(
                  scale: 0.96,
                  onTap: () => _openThread(context),
                  child: Text(
                    '查看全部 ${replies.length} 条回复 ›',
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
        ],
      ),
    );
  }

  Future<void> _toggleLike() async {
    if (_liking) return;
    final id = int.tryParse(widget.review.id) ?? 0;
    if (id <= 0) return;
    final want = !_liked;
    setState(() => _liking = true);
    try {
      final ok = await ensureRenrenLogin(context);
      if (!ok || !mounted) {
        if (mounted && !ok) setState(() => _liking = false);
        return;
      }
      await RenrenApi.instance.likeComment(id, want);
      if (!mounted) return;
      setState(() {
        _liked = want;
        _likesDelta += want ? 1 : -1;
        _liking = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _liking = false);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(e.toString().replaceFirst('RenrenException: ', '')),
            behavior: SnackBarBehavior.floating,
          ),
        );
    }
  }


  void _openThread(BuildContext context) {
    Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute<void>(
        builder: (_) => CommentThreadPage(
          review: widget.review,
          bookId: widget.bookId,
          bookTitle: widget.bookTitle,
        ),
      ),
    );
  }

  Widget _replyLine(BookReply r) {
    return RichText(
      maxLines: 3,
      overflow: TextOverflow.ellipsis,
      text: TextSpan(
        style: TextStyle(
          fontSize: 12,
          height: 1.4,
          color: AppColors.inkSoft,
        ),
        children: [
          TextSpan(
            text: r.toName.isEmpty ? '${r.displayName}：' : '${r.displayName} 回复 ${r.toName}：',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          TextSpan(text: r.text),
        ],
      ),
    );
  }
}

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
    return Container(
      color: AppColors.surfaceAlt,
      alignment: Alignment.center,
      child: Text(
        name.isEmpty ? '读' : name.characters.first,
        style: TextStyle(
          fontSize: size * 0.42,
          fontWeight: FontWeight.w600,
          color: AppColors.inkSoft,
        ),
      ),
    );
  }
}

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

/// 番茄式的「评论区」：从书评列表点一条进来，看主楼和全部回复。
/// 番茄式的「评论区」：从书评列表点一条进来，看主楼和全部回复。
class CommentThreadPage extends StatefulWidget {
  const CommentThreadPage({
    super.key,
    required this.review,
    this.bookId = 0,
    this.bookTitle = '',
  });

  final BookReview review;
  final int bookId;
  final String bookTitle;

  @override
  State<CommentThreadPage> createState() => _CommentThreadPageState();
}

class _CommentThreadPageState extends State<CommentThreadPage> {
  final TextEditingController _ctrl = TextEditingController();
  late final List<BookReply> _replies = List<BookReply>.of(widget.review.replies);
  bool _sending = false;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _toast(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(text), behavior: SnackBarBehavior.floating),
      );
  }

  Future<void> _send() async {
    final text = _ctrl.text.trim();
    if (text.isEmpty || _sending) return;
    if (widget.bookId <= 0) {
      _toast('这条书评还没匹配到书号，暂时回复不了');
      return;
    }
    // 登录弹层等待期间先占住发送态，连续点击不会发出两条重复回复。
    setState(() => _sending = true);
    try {
      final ok = await ensureRenrenLogin(context, hint: '登录后才能回复');
      if (!ok || !mounted) {
        if (mounted && !ok) setState(() => _sending = false);
        return;
      }
      final replyId = int.tryParse(widget.review.id) ?? 0;
      await RenrenApi.instance.postComment(widget.bookId, text, replyId: replyId);
      if (!mounted) return;
      final api = RenrenApi.instance;
      setState(() {
        _sending = false;
        _replies.add(
          BookReply(
            name: api.nickname.isEmpty ? '我' : api.nickname,
            text: text,
            time: '刚刚',
          ),
        );
        _ctrl.clear();
      });
      FocusScope.of(context).unfocus();
    } catch (e) {
      if (!mounted) return;
      setState(() => _sending = false);
      _toast(e.toString().replaceFirst('RenrenException: ', ''));
    }
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final replies = _replies;
    const headH = 52.0;
    final topInset = PageChrome.topInsetOf(context, headH);
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: PageChrome(
        headerHeight: headH,
        background: AppColors.bg,
        header: _navBar(context),
        content: ListView(
          padding: EdgeInsets.fromLTRB(16, topInset + 2, 16, 20),
          children: [
            _mainPost(),
            const SizedBox(height: 14),
            Row(
              children: [
                Text('全部回复', style: T.section),
                if (replies.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  Text('${replies.length}', style: T.caption),
                ],
              ],
            ),
            const SizedBox(height: 8),
            if (replies.isEmpty)
              _noReply()
            else
              for (var i = 0; i < replies.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _ReplyRow(index: i + 1, reply: replies[i]),
                ),
          ],
        ),
      ),
      bottomNavigationBar: _replyBar(),
    );
  }

  Widget _replyBar() {
    return Padding(
      padding: EdgeInsets.fromLTRB(12, 8, 12, 8 + MediaQuery.viewInsetsOf(context).bottom),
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
              onSubmitted: (_) => unawaited(_send()),
              decoration: InputDecoration(
                hintText: '回复 ${widget.review.displayName}…',
                counterText: '',
                isDense: true,
                filled: true,
                fillColor: AppColors.surface,
                contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                border: ShapedInputBorder(
                  shape: Ios27Radii.shape(Ios27Radii.pill),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Pressable(
            onTap: _sending ? null : () => unawaited(_send()),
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
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white),
              ),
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
          Expanded(
            child: Text(
              '评论区',
              style: T.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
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
              _Avatar(url: r.avatar, name: r.displayName, size: 38),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            r.displayName,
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
                        if (r.hasLevel) ...[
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
                    const SizedBox(height: 2),
                    Text(r.time, style: T.caption),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (r.star > 0) ...[
            Row(
              children: [
                for (var i = 0; i < r.star.clamp(0, 5); i++)
                  IosIcon(
                    IosIcons.star_rounded,
                    size: 12,
                    color: AppColors.accent,
                  ),
              ],
            ),
            const SizedBox(height: 6),
          ],
          Text(r.text, style: const TextStyle(fontSize: 14.4, height: 1.5)),
          const SizedBox(height: 10),
          Row(
            children: [
              Icon(
                IosIcons.favorite_border_rounded,
                size: 13,
                color: AppColors.inkSoft,
              ),
              const SizedBox(width: 3),
              Text('${r.likes}', style: T.caption),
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
}

/// 楼中楼的一条回复：头像、昵称、「回复 XX」、正文、时间、楼层号。
class _ReplyRow extends StatelessWidget {
  const _ReplyRow({required this.index, required this.reply});

  final int index;
  final BookReply reply;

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
          _Avatar(url: '', name: r.displayName, size: 26),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        r.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (r.toName.isNotEmpty) ...[
                      const SizedBox(width: 4),
                      Text('回复', style: T.caption),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          r.toName,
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
                  r.text,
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
