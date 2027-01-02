/// 番茄书评页：**原生渲染**一条书评（头像、昵称、正文、日期、点赞、回复、
/// 评分、楼中楼），不是 WebView。
///
/// 【为什么要这个页面】
/// 详情页原来那个「看读者书评」按钮只是把 `fanqienovel.com/page/<id>` 塞进
/// 内置 WebView —— 那是**书籍详情页**，评论区在首屏之外、还得登录，用户点
/// 进去看不到任何评论。现在改成打开本页：直接调公开的书评接口，用原生控件
/// 把一条书评排版出来（正文可长按复制、可展开收起的都是同一段文本）。
///
/// 【入口的两条路】
/// 详情页手里只有书 id，没有 `commentId`（书评 id 只能从书评链接里来），所以
/// [commentId] 允许为空：
///   · 有 `commentId` → 进页即拉数据；
///   · 没有 → 页内给你一个输入框，粘贴 `fanqienovel.com/comment/{书}-{评}`
///     链接（[parseReviewLink] 会从整段分享文案里抠出来），再点「打开书评」；
///   · 兜底还有「在番茄看书页」—— 保留原来的 WebView，标清楚它不是书评。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard;

import '../assistant/ui/web_view_page.dart';
import '../core/ios27.dart';
import '../core/layout.dart';
import '../core/theme.dart';
import '../data/fanqie_review.dart';
import '../data/fanqie_review_api.dart';
import 'ios27/icons.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'motion/rolling_number.dart';
import 'motion/stagger.dart';
import 'review_images.dart';
import 'widgets.dart';

class ReviewPage extends StatefulWidget {
  /// 已有数据就直接渲染（详情页/别处拿到 bundle 的场景）。为空时靠
  /// [commentId] 自己去拉。
  final FqReviewBundle? bundle;

  /// 番茄书 id（雪花 id）。
  final int bookId;

  /// 书评 id。为空 = 页面自己走「粘贴链接」那条路。
  final int? commentId;

  /// 标题兜底：接口没回来时也有个书名可显示。
  final String bookName;

  const ReviewPage({
    super.key,
    this.bundle,
    required this.bookId,
    this.commentId,
    this.bookName = '',
  });

  @override
  State<ReviewPage> createState() => _ReviewPageState();
}

/// 正文折叠行数。
const int _kBodyLines = 8;

/// 楼中楼默认展开条数（超过就折叠）。
const int _kReplyOpenRows = 3;

class _ReviewPageState extends State<ReviewPage> {
  FqReviewBundle? _bundle;
  int? _commentId;
  int _bookId = 0;
  bool _loading = false;
  String? _error;
  int _loadGen = 0;

  /// 正文是否已展开（默认 8 行）。
  bool _expanded = false;

  /// 本地点赞态：没有登录态，点赞**不发请求**，只给自己一个反馈。
  bool _liked = false;

  /// 楼中楼是否全展开。
  bool _repliesOpen = false;

  final TextEditingController _link = TextEditingController();

  @override
  void initState() {
    super.initState();
    _bundle = widget.bundle;
    _commentId = widget.commentId;
    _bookId = widget.bookId;
    if (_bundle == null && _commentId != null) _load();
  }

  @override
  void dispose() {
    _link.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final cid = _commentId;
    if (cid == null) return;
    // 粘贴/解析下一条链接或连点重试时，只认最后一次请求，
    // 旧书评晚回来不能覆盖刚打开的新书评。
    final gen = ++_loadGen;
    final bookId = _bookId;
    setState(() {
      _loading = true;
      _error = null;
    });
    final r = await fetchBookReview(bookId, cid);
    if (!mounted || gen != _loadGen) return;
    setState(() {
      _loading = false;
      _bundle = r;
      _expanded = false;
      _repliesOpen = false;
      _error = r == null ? '这条书评没拉到（可能已删除，或链接里的 id 不属于这本书）' : null;
    });
  }

  /// 从输入框里的（或分享文案里的）链接解析并拉取。
  void _openFromLink() {
    final hit = parseReviewLink(_link.text);
    if (hit == null) {
      _toast('这里没有番茄书评链接。形如 fanqienovel.com/comment/<数字>-<数字>');
      return;
    }
    setState(() {
      _bookId = hit.bookId;
      _commentId = hit.commentId;
      _bundle = null;
    });
    _load();
  }

  Future<void> _pasteFromClipboard() async {
    String text = '';
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      text = data?.text ?? '';
    } catch (_) {
      text = '';
    }
    if (!mounted) return;
    if (text.isEmpty) {
      _toast('剪贴板里没有文字');
      return;
    }
    _link.text = text;
    final hit = parseReviewLink(text);
    if (hit == null) {
      _toast('剪贴板里没有番茄书评链接');
      return;
    }
    _openFromLink();
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  /// WebView 兜底：打开番茄的书页。
  ///
  /// 注意它只是**书页**，不是书评列表 —— 番茄网页端根本没有书评列表（App
  /// 里的列表接口要设备签名）。留着是为了「这本书在番茄上原样长什么样」
  /// 这个需求，文案不能写成「看评论」，否则又是一次白点。
  Future<void> _openInFanqie() async {
    final id = _bookId > 0 ? _bookId : widget.bookId;
    if (id <= 0) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => InAppWebPage(
          url: 'https://fanqienovel.com/page/$id',
          title: widget.bookName.isEmpty ? '番茄' : '${widget.bookName} · 番茄',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    const headH = 60.0;
    final topInset = PageChrome.topInsetOf(context, headH);
    // 【为什么外面还要包一层 Scaffold】
    // 本页会弹 SnackBar（「剪贴板里没有番茄书评链接」之类）。`PageChrome`
    // 自带 Material 但**没有 Scaffold**，而 `ScaffoldMessenger.showSnackBar`
    // 要求当前路由里有 Scaffold 注册，否则直接断言失败。顺带它还接管了
    // 「键盘弹起时把内容顶上去」—— 粘贴链接的输入框正好需要。
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: PageChrome(
        headerHeight: headH,
        // 二级页必须自带底：Cupertino 转场时下层内容会从缝隙透上来。
        background: AppColors.bg,
        contentMaxWidth: Layout.listMaxWidth,
        header: Padding(
          padding: const EdgeInsets.fromLTRB(NavBack.leading, 4, 20, 8),
          child: Row(
            children: [
              const NavBack(),
              Text('书评详情', style: T.display),
            ],
          ),
        ),
        content: ListView(
          padding: EdgeInsets.fromLTRB(
            16,
            topInset + 4,
            16,
            PageChrome.bottomInsetOf(context) + 24,
          ),
          children: _slivers(),
        ),
      ),
    );
  }

  List<Widget> _slivers() {
    final b = _bundle;
    if (b == null) {
      if (_loading) return [_skeleton()];
      return [
        if (_error != null) ...[
          EmptyHint(
            icon: IosIcons.error_outline_rounded,
            title: '这个书评没打开',
            hint: _error,
            action: PrimaryButton(
              label: '重试',
              icon: IosIcons.refresh_rounded,
              onTap: _load,
              dense: true,
            ),
          ),
          const SizedBox(height: 4),
        ] else ...[
          _intro(),
          const SizedBox(height: 12),
        ],
        _linkCard(),
      ];
    }

    final novel = b.novel;
    final main = b.comments.isEmpty ? null : b.comments.first;
    return [
      // 【v1.32.0 错峰入场】书卡 → 主书评 → 其余评论，一段一段落位。
      if (novel != null) ...[
        StaggerItem(index: 0, group: 'review', child: _bookCard(novel)),
        const SizedBox(height: 12),
      ],
      if (main == null)
        EmptyHint(
          icon: IosIcons.chat_bubble_outlined,
          title: '这个源没有可展示的书评',
          hint: '接口通了，但这本书下面还没有读者点评。',
        )
      else ...[
        StaggerItem(index: 1, group: 'review', child: _reviewCard(main)),
        if (b.replies.isNotEmpty) ...[const SizedBox(height: 8), _replies(b)],
      ],
      if (b.otherCommentCount > 0) ...[
        const SizedBox(height: 20),
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 6),
          child: RollingText(
            '全部评论 ${b.otherCommentCount}',
            style: Ios27Type.section.copyWith(fontSize: 15),
          ),
        ),
        for (var i = 0; i < b.others.length; i++) ...[
          StaggerItem.maybe(
            index: i + 2,
            group: 'review',
            child: _commentTile(b.others[i]),
          ),
          const SizedBox(height: 8),
        ],
      ],
      const SizedBox(height: 18),
      _linkCard(),
    ];
  }

  // ───────────────────────── 骨架 / 引导 / 链接卡 ─────────────────────────

  Widget _skeleton() {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 40),
      child: Column(
        children: [
          const SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(height: 12),
          Text('正在取这条书评…', style: T.caption),
        ],
      ),
    );
  }

  Widget _intro() {
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                IosIcons.chat_bubble_outlined,
                size: 18,
                color: AppColors.accent,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  widget.bookName.isEmpty ? '看读者书评' : widget.bookName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Ios27Type.title.copyWith(fontSize: 17),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '番茄的书评详情是一条「书评 id」，只能从书评链接里来。'
            '去 App 里点某条书评的「分享」→ 复制链接，粘贴到下面即可原生打开。',
            style: Ios27Type.body.copyWith(
              fontSize: 14,
              height: 1.5,
              color: AppColors.inkSoft,
            ),
          ),
        ],
      ),
    );
  }

  Widget _linkCard() {
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '粘贴番茄书评链接',
            style: Ios27Type.label.copyWith(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: AppColors.inkSoft,
            ),
          ),
          const SizedBox(height: 10),
          Container(
            decoration: ShapeDecoration(
              color: AppColors.surfaceAlt,
              shape: Ios27Radii.shape(Ios27Radii.sm),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: TextField(
              controller: _link,
              maxLines: 2,
              minLines: 1,
              style: TextStyle(fontSize: 13, color: AppColors.ink, height: 1.4),
              decoration: InputDecoration(
                isDense: true,
                filled: false,
                border: InputBorder.none,
                focusedBorder: InputBorder.none,
                enabledBorder: InputBorder.none,
                hintText: 'fanqienovel.com/comment/7186…-7467…',
                hintStyle: TextStyle(fontSize: 13, color: AppColors.inkFaint),
                contentPadding: const EdgeInsets.symmetric(vertical: 12),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              PrimaryButton(
                label: '打开书评',
                icon: IosIcons.article_outlined,
                onTap: _openFromLink,
                dense: true,
              ),
              const SizedBox(width: 8),
              GhostButton(
                label: '粘贴',
                icon: IosIcons.content_paste_rounded,
                onTap: _pasteFromClipboard,
                dense: true,
              ),
            ],
          ),
          // 兜底入口单独一行：原来和上面两个按钮挤在一个 Row 里，375dp 宽的
          // 手机上会溢出 11px（Text 不吃弹性）。它是次要入口，右对齐一行正好。
          Align(
            alignment: Alignment.centerRight,
            child: Pressable(
              onTap: _openInFanqie,
              scale: 0.97,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '在番茄看书页',
                      style: TextStyle(fontSize: 12, color: AppColors.inkSoft),
                    ),
                    Icon(
                      IosIcons.chevron_right_rounded,
                      size: 13,
                      color: AppColors.inkFaint,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ───────────────────────────── 主书评卡 ─────────────────────────────

  Widget _reviewCard(FqReviewComment c) {
    final like = c.diggCount + (_liked ? 1 : 0);
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              _Avatar(url: c.user.avatar, size: 44, text: c.user.initial),
              const SizedBox(width: 10),
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        c.user.nickName.isEmpty ? '读者' : c.user.nickName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.ink,
                        ),
                      ),
                    ),
                    if (c.user.label.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      _labelBadge(c.user.label),
                    ],
                  ],
                ),
              ),
              _scoreBadge(c.score),
            ],
          ),
          const SizedBox(height: 8),
          _metaRow(c),
          const SizedBox(height: 12),
          _body(c),
          if (c.imageUrls.isNotEmpty) ...[
            const SizedBox(height: 10),
            ReviewImageGrid(
              urls: c.imageUrls,
              max: 6,
              size: 84,
              referer: 'https://fanqienovel.com/',
            ),
          ],
          const SizedBox(height: 14),
          Row(
            children: [
              Pressable(
                onTap: () => setState(() => _liked = !_liked),
                scale: 0.94,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 2,
                    vertical: 4,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _liked
                            ? IosIcons.favorite_rounded
                            : IosIcons.favorite_border_rounded,
                        size: 16,
                        color: _liked ? AppColors.danger : AppColors.inkSoft,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        like <= 0 ? '点赞' : '$like',
                        style: TextStyle(
                          fontSize: 12,
                          color: _liked ? AppColors.danger : AppColors.inkSoft,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 18),
              Icon(
                IosIcons.chat_bubble_outlined,
                size: 15,
                color: AppColors.inkSoft,
              ),
              const SizedBox(width: 5),
              Text(
                c.replyCount <= 0 ? '回复' : '${c.replyCount}',
                style: TextStyle(fontSize: 12, color: AppColors.inkSoft),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 日期 · N 人赞同 · 阅读 N 小时后点评（不足 1 小时不显示）。
  Widget _metaRow(FqReviewComment c) {
    final parts = <String>[
      if (c.date != null) _ymd(c.date!),
      if (c.diggCount > 0) '${c.diggCount}人赞同',
      if (c.readHours >= 1) '阅读${c.readHours}小时后点评',
    ];
    if (parts.isEmpty) return const SizedBox.shrink();
    return Text(
      parts.join(' · '),
      style: TextStyle(fontSize: 12, color: AppColors.inkFaint),
    );
  }

  Widget _labelBadge(String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
      decoration: ShapeDecoration(
        color: AppColors.accent.withValues(alpha: 0.12),
        shape: Ios27Radii.shape(Ios27Radii.xs),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 8.5,
          fontWeight: FontWeight.w600,
          color: AppColors.accent,
          height: 1.3,
        ),
      ),
    );
  }

  /// 10 分制评分：`9.5` / `10`，右边一句人话。
  Widget _scoreBadge(double score) {
    if (score <= 0) return const SizedBox.shrink();
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IosIcon(IosIcons.star_rounded, size: 14, color: AppColors.accent),
        const SizedBox(width: 3),
        Text(
          _scoreText(score),
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            color: AppColors.accent,
          ),
        ),
        const SizedBox(width: 4),
        Text(
          _scoreWord(score),
          style: TextStyle(fontSize: 11, color: AppColors.inkFaint),
        ),
      ],
    );
  }

  /// 正文：默认 8 行、行高 1.6、长按可复制（SelectableText 自带复制菜单，
  /// 不再叠一个 GestureDetector+Clipboard 的第二套）。
  Widget _body(FqReviewComment c) {
    final style = TextStyle(fontSize: 15, height: 1.6, color: AppColors.ink);
    if (!c.hasText) {
      return Text(
        '（这条书评没有文字）',
        style: style.copyWith(color: AppColors.inkFaint),
      );
    }
    return LayoutBuilder(
      builder: (context, cons) {
        final painter = TextPainter(
          text: TextSpan(text: c.text, style: style),
          maxLines: _kBodyLines,
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout(maxWidth: cons.maxWidth);
        final overflow = painter.didExceedMaxLines;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectableText(
              c.text,
              maxLines: _expanded ? null : _kBodyLines,
              style: style,
            ),
            if (overflow || _expanded)
              Pressable(
                onTap: () => setState(() => _expanded = !_expanded),
                scale: 0.97,
                child: Padding(
                  padding: const EdgeInsets.only(top: 8, bottom: 2),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _expanded ? '收起' : '展开',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: AppColors.accent,
                        ),
                      ),
                      Icon(
                        _expanded
                            ? IosIcons.keyboard_arrow_up_rounded
                            : IosIcons.expand_more_rounded,
                        size: 15,
                        color: AppColors.accent,
                      ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  // ───────────────────────────── 书籍卡 ─────────────────────────────

  Widget _bookCard(FqReviewBook n) {
    final tags = n.dimList.take(4).toList();
    return _card(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipPath(
            clipper: Ios27Radii.clipper(Ios27Radii.xs),
            child: SizedBox(
              width: 56,
              height: 76,
              child: n.coverUrl.isEmpty
                  ? _coverFallback()
                  : Image.network(
                      n.coverUrl,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => _coverFallback(),
                    ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  n.title.isEmpty ? widget.bookName : n.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    height: 1.3,
                    color: AppColors.ink,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  n.authorName.isEmpty ? '佚名' : n.authorName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: AppColors.inkSoft),
                ),
                const SizedBox(height: 6),
                Text(
                  [
                    if (n.score > 0) '评分 ${_scoreText(n.score)}',
                    if (n.finishStatus.isNotEmpty) n.finishStatus,
                    if (n.readCount > 0) '${_fmtCount(n.readCount)}人在读',
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: AppColors.inkFaint),
                ),
                if (tags.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 5,
                    runSpacing: 5,
                    children: [
                      for (final t in tags)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2.5,
                          ),
                          decoration: ShapeDecoration(
                            color: AppColors.accentSoft,
                            shape: Ios27Radii.shape(Ios27Radii.xs),
                          ),
                          child: Text(
                            t,
                            style: TextStyle(
                              fontSize: 10.5,
                              color: AppColors.accent,
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _coverFallback() => Container(
    color: AppColors.surfaceAlt,
    alignment: Alignment.center,
    child: Icon(
      IosIcons.auto_stories_outlined,
      size: 20,
      color: AppColors.inkFaint,
    ),
  );

  // ───────────────────────────── 楼中楼 ─────────────────────────────

  Widget _replies(FqReviewBundle b) {
    final all = b.replies.where((r) => r.hasText).toList();
    if (all.isEmpty) return const SizedBox.shrink();
    final hidden = all.length - _kReplyOpenRows;
    final shown = _repliesOpen ? all : all.take(_kReplyOpenRows).toList();
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: ShapeDecoration(
        color: AppColors.surfaceAlt,
        shape: Ios27Radii.shape(Ios27Radii.sm),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final r in shown)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: r.nickName.isEmpty ? '读者' : r.nickName,
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.accent,
                      ),
                    ),
                    TextSpan(
                      text: r.label.isEmpty ? '：' : ' ${r.label}：',
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.inkSoft,
                      ),
                    ),
                    TextSpan(
                      text: r.text.trim(),
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.5,
                        color: AppColors.ink,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (hidden > 0 && !_repliesOpen)
            Pressable(
              onTap: () => setState(() => _repliesOpen = true),
              scale: 0.97,
              child: Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '全部 ${all.length} 条回复',
                      style: TextStyle(
                        fontSize: 12.5,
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
            ),
        ],
      ),
    );
  }

  // ───────────────────────────── 其他评论 ─────────────────────────────

  Widget _commentTile(FqReviewComment c) {
    return _card(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _Avatar(url: c.user.avatar, size: 36, text: c.user.initial),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  c.user.nickName.isEmpty ? '读者' : c.user.nickName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.ink,
                  ),
                ),
              ),
              if (c.score > 0)
                Text(
                  _scoreText(c.score),
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AppColors.accent,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            c.text.isEmpty ? '（这条书评没有文字）' : c.text,
            maxLines: 6,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 14, height: 1.55, color: AppColors.ink),
          ),
          const SizedBox(height: 8),
          Text(
            [
              if (c.date != null) _ymd(c.date!),
              if (c.diggCount > 0) '${c.diggCount}赞',
              '${c.replyCount}条回复',
            ].join(' · '),
            style: TextStyle(fontSize: 11.5, color: AppColors.inkFaint),
          ),
        ],
      ),
    );
  }

  // ───────────────────────────── 通用小件 ─────────────────────────────

  Widget _card({required Widget child, EdgeInsets? padding}) {
    return Container(
      width: double.infinity,
      padding: padding ?? const EdgeInsets.fromLTRB(14, 14, 14, 12),
      decoration: ShapeDecoration(
        color: AppColors.surface,
        shape: Ios27Radii.shape(Ios27Radii.lg),
        shadows: Ios27Shadow.forSurface(AppColors.isDark),
      ),
      child: child,
    );
  }
}

/// 圆形头像：加载失败给「圆形色块 + 昵称首字」，绝不空着。
class _Avatar extends StatelessWidget {
  final String url;
  final double size;
  final String text;

  const _Avatar({required this.url, required this.size, this.text = '读'});

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final fallback = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: AppColors.accentSoft,
        shape: BoxShape.circle,
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: size * 0.4,
          fontWeight: FontWeight.w600,
          color: AppColors.accent,
        ),
      ),
    );
    if (url.isEmpty) return fallback;
    return ClipOval(
      child: SizedBox(
        width: size,
        height: size,
        child: Image.network(
          url,
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) => fallback,
        ),
      ),
    );
  }
}

/// `create_time` 是**秒级**时间戳 → `yyyy-MM-dd`。
String _ymd(DateTime d) {
  final m = d.month < 10 ? '0${d.month}' : '${d.month}';
  final day = d.day < 10 ? '0${d.day}' : '${d.day}';
  return '${d.year}-$m-$day';
}

/// 10 分制分数文案：整数不带 `.0`（`10` 而不是 `10.0`），否则保留一位。
String _scoreText(double v) {
  if (v <= 0) return '';
  final r = (v * 10).round() / 10;
  return r == r.roundToDouble() ? r.toStringAsFixed(0) : r.toStringAsFixed(1);
}

/// 10 分制 → 一句人话。
String _scoreWord(double v) {
  if (v >= 9) return '力荐';
  if (v >= 7) return '推荐';
  if (v >= 5) return '还行';
  return '一般';
}

/// 107038 → `10.7万`。
String _fmtCount(int n) {
  if (n < 10000) return '$n';
  final w = n / 10000;
  return '${w.toStringAsFixed(w >= 100 ? 0 : 1)}万';
}
