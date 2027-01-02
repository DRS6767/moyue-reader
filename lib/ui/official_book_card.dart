import 'dart:async';

import 'package:flutter/material.dart';

import '../core/ios27.dart';
import '../core/theme.dart';
import '../data/models.dart';
import '../data/official_book.dart';
import '../data/review_models.dart';
import 'detail_page.dart';
import 'detail_reviews_strip.dart';
import 'ios27/icons.dart';
import 'widgets.dart';

/// 第三方书源详情页里的「正版信息」卡片。
///
/// 通过书名 + 作者匹配番茄 / 七猫 / 人人书库，展示正版评分、状态、字数、热度、
/// 标签、简介与正版书评；匹配不到时整块不渲染，不打扰原书源信息。
class OfficialBookCard extends StatefulWidget {
  const OfficialBookCard({super.key, required this.book});

  final Book book;

  @override
  State<OfficialBookCard> createState() => _OfficialBookCardState();
}

final RegExp _kCardTagSepRe = RegExp(r'[,，]');

class _OfficialBookCardState extends State<OfficialBookCard> {
  OfficialBookMatch? _match;
  bool _done = false;
  String _sig = '';

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(covariant OfficialBookCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = '${widget.book.name}|${widget.book.author}|${widget.book.sourceUrl}';
    if (next != _sig) _resolve();
  }

  String get _currentSig =>
      '${widget.book.name}|${widget.book.author}|${widget.book.sourceUrl}';

  void _resolve() {
    _sig = _currentSig;
    final book = widget.book;
    setState(() {
      _match = null;
      _done = false;
    });
    if (book.isLocal || book.isComic || isOfficialPlatformBook(book)) {
      if (mounted) setState(() => _done = true);
      return;
    }
    unawaited(
      OfficialBookService.instance.lookup(book).then((m) {
        if (!mounted || _sig != _currentSig) return;
        setState(() {
          _match = m;
          _done = true;
        });
      }),
    );
  }

  void _openOfficial(OfficialBookMatch m) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => DetailPage(book: m.book)),
    );
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final m = _match;
    if (!_done || m == null) return const SizedBox.shrink();
    final b = m.book;
    final tags = b.tags
        .split(_kCardTagSepRe)
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .take(5)
        .toList();
    final facts = <String>[
      if (b.status.trim().isNotEmpty) b.status.trim(),
      if (b.kind.trim().isNotEmpty) b.kind.trim(),
      if (b.wordCount.trim().isNotEmpty) b.wordCount.trim(),
      if (b.heat.trim().isNotEmpty) b.heat.trim(),
    ];
    final rating = double.tryParse(b.rating.trim()) ?? 0;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(IosIcons.check_circle_rounded, size: 17, color: AppColors.accent),
              const SizedBox(width: 6),
              Text('正版信息', style: T.section),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: ShapeDecoration(
                  color: AppColors.accentSoft,
                  shape: Ios27Radii.shape(Ios27Radii.pill),
                ),
                child: Text(
                  m.platform.label,
                  style: T.caption.copyWith(
                    color: AppColors.accent,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const Spacer(),
              Pressable(
                onTap: () => _openOfficial(m),
                child: Row(
                  children: [
                    Text(
                      '查看正版',
                      style: T.caption.copyWith(color: AppColors.accent),
                    ),
                    Icon(
                      IosIcons.chevron_right_rounded,
                      size: 16,
                      color: AppColors.accent,
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (!m.sameAuthor) ...[
            const SizedBox(height: 6),
            Text('同名书，作者对不上，仅供参考', style: T.caption),
          ],
          const SizedBox(height: 10),
          Pressable(
            onTap: () => _openOfficial(m),
            scale: 0.995,
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: ShapeDecoration(
                color: AppColors.surfaceAlt,
                shape: Ios27Radii.shape(Ios27Radii.md),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Cover(
                        radius: Ios27Radii.inner(Ios27Radii.md, 14),
                        url: b.coverUrl,
                        title: b.name,
                        width: 56,
                        height: 76,
                        referer: b.bookUrl,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              b.name,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: T.title.copyWith(fontSize: 17),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              b.author.trim().isEmpty ? '作者未知' : b.author.trim(),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: T.caption,
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IosIcon(
                                      IosIcons.star_rounded,
                                      size: 16,
                                      color: rating > 0
                                          ? AppColors.accent
                                          : AppColors.inkFaint,
                                    ),
                                    const SizedBox(width: 2),
                                    Text(
                                      rating > 0
                                          ? '${rating.toStringAsFixed(1)} 分'
                                          : '暂无评分',
                                      style: T.caption.copyWith(
                                        color: rating > 0
                                            ? AppColors.ink
                                            : AppColors.inkSoft,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ),
                                for (final f in facts)
                                  Text(
                                    f,
                                    style: T.caption.copyWith(
                                      color: AppColors.inkSoft,
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  if (tags.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final t in tags)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: ShapeDecoration(
                              color: AppColors.surface,
                              shape: Ios27Radii.shape(Ios27Radii.pill),
                            ),
                            child: Text(t, style: T.caption),
                          ),
                      ],
                    ),
                  ],
                  if (b.intro.trim().isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Text(
                      b.intro.trim(),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: T.body.copyWith(color: AppColors.inkSoft, height: 1.55),
                    ),
                  ],
                  if (b.lastChapter.trim().isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      '最新：${b.lastChapter.trim()}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: T.caption,
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (m.platform == OfficialPlatform.dejian && m.reviews.isNotEmpty)
            _DejianReviews(match: m)
          else
            DetailReviewsStrip(book: b, fallbackRating: b.rating),
        ],
      ),
    );
  }
}
/// 得间详情内嵌书评（平台没有独立分页接口，只展示返回的几条）。
class _DejianReviews extends StatelessWidget {
  const _DejianReviews({required this.match});

  final OfficialBookMatch match;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final list = match.reviews.take(3).toList();
    final score = match.reviewScore > 0
        ? match.reviewScore
        : double.tryParse(match.book.rating.trim()) ?? 0;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('书评', style: T.section),
              const SizedBox(width: 8),
              Text('得间', style: T.caption),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: ShapeDecoration(
              color: AppColors.surfaceAlt,
              shape: Ios27Radii.shape(Ios27Radii.md),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (score > 0)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        score.toStringAsFixed(1),
                        style: T.title.copyWith(
                          fontSize: 30,
                          fontWeight: FontWeight.w700,
                          color: AppColors.ink,
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(left: 2, bottom: 4),
                        child: Text('/10', style: T.caption),
                      ),
                      if (match.reviewCount > 0)
                        Padding(
                          padding: const EdgeInsets.only(left: 10, bottom: 4),
                          child: Text('${match.reviewCount} 人评价', style: T.caption),
                        ),
                    ],
                  ),
                for (var i = 0; i < list.length; i++) ...[
                  if (i > 0 || score > 0) const SizedBox(height: 10),
                  _DjReviewLine(review: list[i]),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _DjReviewLine extends StatelessWidget {
  const _DjReviewLine({required this.review});

  final UnifiedReview review;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 26,
          height: 26,
          decoration: ShapeDecoration(
            color: AppColors.accentSoft,
            shape: Ios27Radii.shape(Ios27Radii.pill),
          ),
          alignment: Alignment.center,
          child: Text(
            review.displayUser.characters.first,
            style: T.caption.copyWith(color: AppColors.accent),
          ),
        ),
        const SizedBox(width: 9),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      review.displayUser,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: T.caption.copyWith(color: AppColors.inkSoft),
                    ),
                  ),
                  if (review.time.isNotEmpty)
                    Text(review.time, style: T.caption),
                ],
              ),
              const SizedBox(height: 3),
              Text(
                review.content,
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: T.body.copyWith(color: AppColors.ink, height: 1.5),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
