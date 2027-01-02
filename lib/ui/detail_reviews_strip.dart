/// 详情页内嵌书评：每本书按自己的来源展示对应平台的书评。
///
/// - 人人书库：复用 BookReviewsStrip（评分 + 2 条热评 + 全部）
/// - 番茄 / 七猫：拉各自原生评论列表，展示评分 + 2 条评论，点进原生书评页
/// - 其它来源：不显示（避免把同名书评硬塞进来）
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../core/ios27.dart';
import '../core/theme.dart';
import '../data/fanqie_client.dart';
import '../data/fanqie_review_list.dart';
import '../data/models.dart';
import '../data/qimao_client.dart';
import '../data/qimao_review.dart';
import '../data/review_mappers.dart';
import '../data/review_models.dart';
import '../data/renren_api.dart';
import '../data/source_repo.dart';
import 'book_reviews_page.dart';
import 'ios27/icons.dart';
import 'platform_review_page.dart';
import 'widgets.dart';

final RegExp _kFanqiePageIdRe = RegExp(r'/page/(\d+)');

class DetailReviewsStrip extends StatelessWidget {
  const DetailReviewsStrip({super.key, required this.book, this.fallbackRating = ''});

  final Book book;

  /// 书源/正版搜索已有的评分（10 分制字符串），接口没给均分时兜底显示。
  final String fallbackRating;

  ReviewPlatform? get _platform {
    final src = book.sourceUrl;
    final url = book.bookUrl;
    if (src == kRenrenBookSourceUrl ||
        url.contains('renrenapi.com')) {
      return ReviewPlatform.renren;
    }
    if (src == kFanqieSourceUrl || url.contains('fanqienovel.com')) {
      return ReviewPlatform.fanqie;
    }
    if (src == SourceRepo.qimaoSourceUrl || url.contains('qimao.com')) {
      return ReviewPlatform.qimao;
    }
    return null;
  }

  String get _fanqieId {
    final m = _kFanqiePageIdRe.firstMatch(book.bookUrl);
    return m?.group(1) ?? '';
  }

  @override
  Widget build(BuildContext context) {
    final p = _platform;
    if (p == null) return const SizedBox.shrink();
    if (p == ReviewPlatform.renren) {
      return BookReviewsStrip(book: book);
    }
    final id = p == ReviewPlatform.fanqie
        ? _fanqieId
        : QimaoRepository.bookIdOf(book);
    if (id.isEmpty) return const SizedBox.shrink();
    return _NativeReviewStrip(
      book: book,
      platform: p,
      bookId: id,
      fallbackRating: fallbackRating,
    );
  }
}

class _NativeReviewStrip extends StatefulWidget {
  const _NativeReviewStrip({
    required this.book,
    required this.platform,
    required this.bookId,
    this.fallbackRating = '',
  });

  final Book book;
  final ReviewPlatform platform;
  final String bookId;
  final String fallbackRating;

  @override
  State<_NativeReviewStrip> createState() => _NativeReviewStripState();
}

class _NativeReviewStripState extends State<_NativeReviewStrip> {
  UnifiedReviewFeed? _feed;
  bool _loading = true;

  /// 番茄接口客户端复用；本组件随详情页销毁时关闭连接池。
  final FanqieReviewListApi _fqApi = FanqieReviewListApi();

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _fqApi.close();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      UnifiedReviewFeed feed;
      if (widget.platform == ReviewPlatform.fanqie) {
        final id = int.tryParse(widget.bookId) ?? 0;
        // 评论第 1 页与评分概览并发；评分失败不拖垮评论列表。
        final listFuture = _fqApi.list(
          id,
          1,
          sort: FqReviewSort.hot,
        );
        final scoreFuture = _fqApi
            .getScoreSummary(id)
            .catchError((_) => const FqScoreSummary());
        final res = await listFuture;
        final summary = await scoreFuture;
        feed = unifiedFromFanqie(
          res,
          bookTitle: widget.book.name,
          score: summary.hasScore ? summary.averageScore : null,
          scoreCount: summary.scoreCount > 0 ? summary.scoreCount : null,
        );
      } else {
        // 七猫首选全量书评池（v2 first：评分/好评率/热门 5 条/最新 30 条），
        // 失败再退回讨论池（v1 book-discussion）。
        QmReviewPage res;
        try {
          res = await QimaoReviewApi.instance.first(widget.bookId);
        } catch (_) {
          res = await QimaoReviewApi.instance.fetch(widget.bookId, page: 1);
        }
        feed = unifiedFromQimao(res, bookTitle: widget.book.name);
      }
      if (!feed.hasScore) {
        final fallback = double.tryParse(widget.fallbackRating.trim()) ?? 0;
        if (fallback > 0) feed = feed.copyWith(score: fallback);
      }
      if (!mounted) return;
      setState(() {
        _feed = feed;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  void _openAll() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PlatformReviewPage(
          bookTitle: widget.book.name,
          platform: widget.platform,
          bookId: widget.bookId,
          fallbackScore: double.tryParse(widget.fallbackRating.trim()) ?? 0,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    if (_loading) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
        child: Row(
          children: [
            SizedBox(
              width: 12,
              height: 12,
              child: CircularProgressIndicator(strokeWidth: 1.6),
            ),
            const SizedBox(width: 8),
            Text('正在取书评…', style: T.caption),
          ],
        ),
      );
    }
    final feed = _feed;
    if (feed == null || feed.reviews.isEmpty) return const SizedBox.shrink();
    final previews = feed.reviews.take(2).toList();
    // 有评分人数时显示“N 人评分”；评分人数缺失时不要把评论总数说成
    // 评价人数，退而显示评论条数。
    final scoreMeta = feed.scoreCount > 0
        ? '${feed.scoreCount} 人评分'
        : (feed.totalCount > 0 ? '${feed.totalCount} 条评论' : '');
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('书评', style: T.section),
              const SizedBox(width: 8),
              Text(widget.platform.label, style: T.caption),
              const Spacer(),
              Pressable(
                onTap: _openAll,
                child: Row(
                  children: [
                    Text(
                      '全部 ${feed.totalCount} 条',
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
          const SizedBox(height: 10),
          Pressable(
            onTap: _openAll,
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: ShapeDecoration(
                color: AppColors.surfaceAlt,
                shape: Ios27Radii.shape(Ios27Radii.md),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (feed.hasScore)
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          feed.score.toStringAsFixed(1),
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
                        const SizedBox(width: 10),
                        Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: _Stars(score: feed.score),
                        ),
                        const Spacer(),
                        if (scoreMeta.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: Text(
                              scoreMeta,
                              style: T.caption,
                            ),
                          ),
                      ],
                    ),
                  if (feed.hasScore) const SizedBox(height: 10),
                  for (var i = 0; i < previews.length; i++) ...[
                    if (i > 0) const SizedBox(height: 10),
                    _ReviewLine(review: previews[i]),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ReviewLine extends StatelessWidget {
  const _ReviewLine({required this.review});

  final UnifiedReview review;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipOval(
          child: review.avatar.isEmpty
              ? Container(
                  width: 26,
                  height: 26,
                  color: AppColors.accentSoft,
                  alignment: Alignment.center,
                  child: Text(
                    review.displayUser.characters.first,
                    style: T.caption.copyWith(color: AppColors.accent),
                  ),
                )
              : Cover(
                  url: review.avatar,
                  title: review.displayUser,
                  width: 26,
                  height: 26,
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
                maxLines: 3,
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

class _Stars extends StatelessWidget {
  const _Stars({required this.score});

  final double score;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final v = (score / 2).clamp(0.0, 5.0);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < 5; i++)
          IosIcon(
            i < v.round() ? IosIcons.star_rounded : IosIcons.star_outline_rounded,
            size: 14,
            color: AppColors.accent,
          ),
      ],
    );
  }
}
