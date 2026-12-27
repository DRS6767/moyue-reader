/// 把番茄 / 七猫的分页接口结果转成 UnifiedReviewFeed。
library;

import 'fanqie_review_list.dart';
import 'qimao_review.dart';
import 'review_models.dart';

/// 番茄书评列表一页 → 统一书评流。
///
/// [score]/[scoreCount] 来自独立的 SSDK 评分概览接口（10 分制均分、评分
/// 人数）。评分接口失败或没传时：
/// - 均分保持 0，由 UI 用详情页已有评分兜底；
/// - 人数退回本页 `score_cnt`（旧 fqnovel 接口的打分数）。
///
/// [total] 可显式指定评论总数（如 SSDK 的 `total_mark_num`）；不传时用
/// `comment_cnt`，再退回已累积的评论条数。
///
/// 翻页时调用方应把上一页 feed 的均分/人数继续传进来，避免第二页因为
/// 评分概览只在首屏拉取而被清零。
UnifiedReviewFeed unifiedFromFanqie(
  FqReviewListPage res, {
  String bookTitle = '',
  List<UnifiedReview> old = const <UnifiedReview>[],
  double? score,
  int? scoreCount,
  int? total,
}) {
  final list = <UnifiedReview>[
    for (final c in res.items)
      if (c.text.trim().isNotEmpty)
        UnifiedReview(
          id: c.commentId,
          platform: ReviewPlatform.fanqie,
          user: c.user.nickName,
          avatar: c.user.avatar,
          content: c.text.trim(),
          time: formatReviewTime(c.createTimestamp),
          likes: c.diggCount,
          rating: c.score > 0 ? c.score : null,
          // SSDK 的 user_description 是个性签名（可能是整句话），
          // 不能当昵称旁的短等级徽章；旧接口的 description 才是头衔。
          level: c.user.isAuthor
              ? '作者'
              : (!c.user.descriptionIsBio &&
                      c.user.description.isNotEmpty
                  ? c.user.description
                  : ''),
          vip: c.user.isVip,
          hint: c.readDuration >= 3600
              ? '阅读 ${c.readDuration ~/ 3600} 小时后点评'
              : '',
          images: c.images,
          replies: <UnifiedReply>[
            for (final r in c.replies)
              if (r.text.trim().isNotEmpty)
                UnifiedReply(
                  id: r.replyId,
                  user: r.user.nickName,
                  avatar: r.user.avatar,
                  content: r.text.trim(),
                  time: formatReviewTime(r.createTimestamp),
                  likes: r.diggCount,
                ),
          ],
        ),
  ];
  final all = <UnifiedReview>[...old, ...list];
  final effectiveScore = (score != null && score > 0) ? score : 0.0;
  final effectiveScoreCount =
      (scoreCount != null && scoreCount > 0) ? scoreCount : res.scoreCount;
  final effectiveTotal = total ??
      (res.commentCount > 0 ? res.commentCount : all.length);
  return UnifiedReviewFeed(
    platform: ReviewPlatform.fanqie,
    bookTitle: bookTitle,
    reviews: all,
    total: effectiveTotal,
    score: effectiveScore,
    scoreCount: effectiveScoreCount,
    hasMore: res.hasMore,
    platforms: const <ReviewPlatform>[ReviewPlatform.fanqie],
  );
}

/// 七猫讨论池/全量池一页 → 统一书评流。
///
/// 翻页接口（v2 `more` / v1 后续页）不再携带书名、作者、均分与总数，
/// 传入 [previous] 后这些头部信息沿用上一页，避免「加载更多」后评分清零、
/// 评论总数被已加载条数覆盖。
UnifiedReviewFeed unifiedFromQimao(
  QmReviewPage res, {
  String bookTitle = '',
  List<UnifiedReview> old = const <UnifiedReview>[],
  UnifiedReviewFeed? previous,
}) {
  final list = <UnifiedReview>[
    for (final r in res.list)
      if (r.content.trim().isNotEmpty)
        UnifiedReview(
          id: r.id,
          platform: ReviewPlatform.qimao,
          user: r.nickname,
          avatar: r.avatar,
          content: r.content.trim(),
          time: r.time,
          likes: r.likes,
          rating: r.rating > 0 ? r.rating : null,
          level: r.isAuthor ? '作者' : 'Lv.${r.level}',
          vip: r.isVip,
          hint: r.isTop ? '置顶' : '',
          images: r.images,
          replies: <UnifiedReply>[
            for (final x in r.replies)
              if (x.content.trim().isNotEmpty)
                UnifiedReply(
                  user: x.nickname,
                  content: x.content.trim(),
                  toUser: x.repliedTo,
                ),
          ],
        ),
  ];
  final all = <UnifiedReview>[...old, ...list];
  final total = res.total > 0
      ? res.total
      : (previous?.total ?? (previous?.scoreCount ?? all.length));
  final title = res.bookTitle.isNotEmpty
      ? res.bookTitle
      : (bookTitle.isNotEmpty
            ? bookTitle
            : (previous?.bookTitle ?? ''));
  return UnifiedReviewFeed(
    platform: ReviewPlatform.qimao,
    bookTitle: title,
    author: res.author.isNotEmpty ? res.author : (previous?.author ?? ''),
    score: res.score > 0 ? res.score : (previous?.score ?? 0),
    scoreCount: res.total > 0
        ? total
        : (previous != null && previous.scoreCount > 0
              ? previous.scoreCount
              : total),
    reviews: all,
    total: total,
    hasMore: res.hasMore,
    platforms: const <ReviewPlatform>[ReviewPlatform.qimao],
  );
}
