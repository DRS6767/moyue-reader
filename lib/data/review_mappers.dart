/// 把番茄 / 七猫的分页接口结果转成 UnifiedReviewFeed。
library;

import 'fanqie_review_list.dart';
import 'qimao_review.dart';
import 'review_models.dart';

/// 番茄书评列表一页 → 统一书评流。
UnifiedReviewFeed unifiedFromFanqie(
  FqReviewListPage res, {
  String bookTitle = '',
  List<UnifiedReview> old = const <UnifiedReview>[],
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
          level: c.user.isAuthor
              ? '作者'
              : (c.user.description.isNotEmpty ? c.user.description : ''),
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
  return UnifiedReviewFeed(
    platform: ReviewPlatform.fanqie,
    bookTitle: bookTitle,
    reviews: all,
    total: res.commentCount > 0 ? res.commentCount : all.length,
    hasMore: res.hasMore,
    platforms: const <ReviewPlatform>[ReviewPlatform.fanqie],
  );
}

/// 七猫讨论池一页 → 统一书评流。
UnifiedReviewFeed unifiedFromQimao(
  QmReviewPage res, {
  String bookTitle = '',
  List<UnifiedReview> old = const <UnifiedReview>[],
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
  final total = res.total > 0 ? res.total : all.length;
  return UnifiedReviewFeed(
    platform: ReviewPlatform.qimao,
    bookTitle: res.bookTitle.isEmpty ? bookTitle : res.bookTitle,
    author: res.author,
    score: res.score,
    scoreCount: total,
    reviews: all,
    total: total,
    hasMore: res.hasMore,
    platforms: const <ReviewPlatform>[ReviewPlatform.qimao],
  );
}
