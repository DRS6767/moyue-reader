/// 平台无关的书评展示模型：番茄 / 七猫 / 人人书库共用同一套展示壳。
///
/// 【为什么要有这一层】
/// 三家的接口形状完全不同 —— 人人书库是 `BookReview`（star 0~5、楼中楼两层），
/// 番茄是 `FqReviewComment`（score 0~10、秒级时间戳、`info`/`user` 两层嵌套），
/// 七猫还在写。界面若直接吃各家模型，每接一家就得重写一屏卡片；这里把
/// 「一条书评长什么样」定成一套字段，界面只认这一套，接新平台 = 写一个
/// `fromXxx` 映射（见 [UnifiedReview.fromFanqie]、[UnifiedReviewFeed.fromRenren]）。
///
/// 【三条约定】
///   · [UnifiedReview.rating] 统一 **0~10**；界面按 `/ 2` 画 5 颗星。
///     人人书库给的是 0~5 颗星，映射时已经乘 2，别再乘回去。
///   · [UnifiedReview.time] 统一是**已经格式化好**的展示串（「3 天前」/「12-01」）。
///     各家原始时间戳精度差别很大（秒级 / 毫秒级 / 「刚刚」这种现成文案），
///     模型层不再二次计算，界面拿到什么就印什么。
///   · [UnifiedReview.replies] 是**扁平**楼中楼：谁回复谁写在 [UnifiedReply.toUser]，
///     不做嵌套树 —— 三家接口里都没有真正的多级嵌套，做树只是给自己找麻烦。
library;

import 'book_reviews.dart';
import 'fanqie_review.dart';

/// 书评来源平台。
enum ReviewPlatform {
  fanqie('番茄'),
  qimao('七猫'),
  renren('人人书库'),
  other('书评');

  const ReviewPlatform(this.label);

  /// 界面上的平台标签文案（导航栏标签、评分头的小胶囊都用它）。
  final String label;

  /// 宽松解析：接口里写什么的都有（「番茄小说」「fanqie」「七猫免费小说」）。
  ///
  /// 认不出时返回 [ReviewPlatform.other] 而不是抛错 —— 平台名只是标签，
  /// 认错最多是标签写「书评」，不该让整页书评拉不出来。
  static ReviewPlatform parse(String raw) {
    final s = raw.trim().toLowerCase();
    if (s.isEmpty) return ReviewPlatform.other;
    if (s.contains('番茄') || s.contains('fanqie') || s.contains('tomato')) {
      return ReviewPlatform.fanqie;
    }
    if (s.contains('七猫') || s.contains('qimao')) return ReviewPlatform.qimao;
    if (s.contains('人人') || s.contains('renren')) return ReviewPlatform.renren;
    return ReviewPlatform.other;
  }
}

/// 一条扁平化的楼中楼回复。
class UnifiedReply {
  const UnifiedReply({
    this.id = '',
    required this.user,
    this.avatar = '',
    required this.content,
    this.time = '',
    this.toUser = '',
    this.likes = 0,
  });

  final String id;

  /// 发言者昵称（空串时界面显示「读者」）。
  final String user;
  final String avatar;
  final String content;

  /// 已格式化的展示串；空串 = 不显示时间。
  final String time;

  /// 被回复的人；空串 = 直接回复主楼。
  final String toUser;
  final int likes;

  bool get isNested => toUser.isNotEmpty;

  String get displayUser => user.isEmpty ? '读者' : user;

  /// 人人书库的楼中楼（两层：主楼 + 回复）。
  factory UnifiedReply.fromRenren(BookReply r) => UnifiedReply(
    user: r.displayName,
    content: r.text,
    time: r.time,
    toUser: r.toName,
  );

  /// 番茄的楼中楼。没有正文的（纯表情 / 空串）返回 null，界面直接跳过。
  static UnifiedReply? fromFanqie(FqReviewReply r, {DateTime? now}) {
    if (!r.hasText) return null;
    return UnifiedReply(
      id: r.commentId > 0 ? '${r.commentId}' : '',
      user: r.nickName,
      content: r.text.trim(),
      time: formatReviewTime(r.createTime, now: now),
      likes: r.diggCount,
    );
  }
}

/// 一条统一口径的书评（一条主楼，带上它的楼中楼）。
class UnifiedReview {
  const UnifiedReview({
    required this.id,
    required this.platform,
    required this.user,
    this.avatar = '',
    required this.content,
    this.time = '',
    this.likes = 0,
    this.replies = const <UnifiedReply>[],
    this.rating,
    this.level = '',
    this.levelColor = 0,
    this.vip = false,
    this.hint = '',
    this.images = const <String>[],
  });

  /// 平台内的 id（点赞 / 回复要回传）。空串 = 这条没有可用 id。
  final String id;
  final ReviewPlatform platform;

  /// 昵称（空串时界面显示「读者」）。
  final String user;
  final String avatar;
  final String content;

  /// 已格式化的展示串；空串 = 不显示时间。
  final String time;
  final int likes;

  /// 楼中楼（扁平，见 [UnifiedReply]）。
  final List<UnifiedReply> replies;

  /// 打分，**10 分制**；null 或 0 = 这条只评论、没打分。
  final double? rating;

  /// 平台给的牌子（人人书库「炼气」、番茄「楼主」），空串 = 没有。
  final String level;

  /// [level] 的品牌色（0xRRGGBB）；0 = 用默认灰。
  final int levelColor;

  final bool vip;

  /// 一行附属说明（番茄的「阅读 3 小时后点评」），空串 = 不显示。
  final String hint;

  /// 书评配图 URL 列表；空 = 这条没图。
  final List<String> images;

  bool get hasRating => (rating ?? 0) > 0;

  int get replyCount => replies.length;

  String get displayUser => user.isEmpty ? '读者' : user;

  /// 人人书库的 `BookReview`。
  factory UnifiedReview.fromRenren(
    BookReview r, {
    ReviewPlatform platform = ReviewPlatform.renren,
  }) => UnifiedReview(
    id: r.id,
    platform: platform,
    user: r.displayName,
    avatar: r.avatar,
    content: r.text,
    time: r.time,
    likes: r.likes,
    replies: <UnifiedReply>[
      for (final x in r.replies) UnifiedReply.fromRenren(x),
    ],
    // star 是 0~5 颗星，统一到 10 分制；0 = 没打分。
    rating: r.star > 0 ? r.star * 2.0 : null,
    level: r.level,
    levelColor: r.levelColor,
    vip: r.vip,
  );

  /// 番茄的 `FqReviewComment`。
  ///
  /// [replies] 由调用方挂上来：番茄的楼中楼挂在**整包**上（`FqReviewBundle.replies`），
  /// 不在这条评论里，只有主书评能拿到。
  factory UnifiedReview.fromFanqie(
    FqReviewComment c, {
    List<UnifiedReply> replies = const <UnifiedReply>[],
    DateTime? now,
  }) {
    final hours = c.readHours;
    return UnifiedReview(
      id: c.commentId > 0 ? '${c.commentId}' : '',
      platform: ReviewPlatform.fanqie,
      user: c.user.nickName,
      avatar: c.user.avatar,
      content: c.text.trim(),
      time: formatReviewTime(c.createTime, now: now),
      likes: c.diggCount,
      replies: replies,
      rating: c.score > 0 ? c.score : null,
      level: c.user.label,
      hint: hours >= 1 ? '阅读 $hours 小时后点评' : '',
      images: c.imageUrls,
    );
  }
}

/// 一个书评页需要的全部展示数据：书信息 + 均分 + 评论列表 + 翻页状态。
class UnifiedReviewFeed {
  const UnifiedReviewFeed({
    required this.platform,
    this.bookTitle = '',
    this.author = '',
    this.score = 0,
    this.scoreCount = 0,
    this.reviews = const <UnifiedReview>[],
    this.total,
    this.hasMore = false,
    this.platforms = const <ReviewPlatform>[],
    this.note = '',
  });

  /// 当前展示的是哪一家。
  final ReviewPlatform platform;

  /// 书名（评分头顶部与导航栏兜底都用它）。
  final String bookTitle;
  final String author;

  /// 均分，**10 分制**；0 = 还没有人打分。
  final double score;
  final int scoreCount;

  final List<UnifiedReview> reviews;

  /// 总条数（含还没拉下来的）；null = 就是 [reviews] 的长度。
  final int? total;

  final bool hasMore;

  /// 这本书一共有哪些平台可选（含 [platform]）；空 = 只有当前平台。
  final List<ReviewPlatform> platforms;

  /// 一句说明（「同名书，作者对不上，仅供参考」这类）；空串 = 不显示。
  final String note;

  bool get isEmpty => reviews.isEmpty;

  bool get hasScore => score > 0;

  int get totalCount => total ?? reviews.length;

  /// 导航栏要画的平台标签：至少含当前平台，且当前平台一定在场。
  List<ReviewPlatform> get platformTabs {
    if (platforms.isEmpty) return <ReviewPlatform>[platform];
    if (platforms.contains(platform)) return platforms;
    return <ReviewPlatform>[platform, ...platforms];
  }

  UnifiedReviewFeed copyWith({
    ReviewPlatform? platform,
    String? bookTitle,
    String? author,
    double? score,
    int? scoreCount,
    List<UnifiedReview>? reviews,
    int? total,
    bool? hasMore,
    List<ReviewPlatform>? platforms,
    String? note,
  }) => UnifiedReviewFeed(
    platform: platform ?? this.platform,
    bookTitle: bookTitle ?? this.bookTitle,
    author: author ?? this.author,
    score: score ?? this.score,
    scoreCount: scoreCount ?? this.scoreCount,
    reviews: reviews ?? this.reviews,
    total: total ?? this.total,
    hasMore: hasMore ?? this.hasMore,
    platforms: platforms ?? this.platforms,
    note: note ?? this.note,
  );

  /// 只留某个平台的评论（多个平台的包混在一起时，本地切换标签用）。
  ///
  /// 均分 / 人数 / 总数不跟着筛 —— 它们是「这本书」的，不是某一条评论的。
  UnifiedReviewFeed onlyPlatform(ReviewPlatform target) => copyWith(
    platform: target,
    reviews: <UnifiedReview>[
      for (final r in reviews)
        if (r.platform == target) r,
    ],
  );

  /// 人人书库的 `ReviewBundle`（目前唯一能稳定读到的一家）。
  factory UnifiedReviewFeed.fromRenren(
    ReviewBundle b, {
    String? bookTitle,
    String? note,
  }) => UnifiedReviewFeed(
    platform: ReviewPlatform.parse(b.platform),
    bookTitle: bookTitle ?? b.matchedTitle,
    score: b.score,
    scoreCount: b.scoreCount,
    reviews: <UnifiedReview>[
      for (final r in b.list) UnifiedReview.fromRenren(r),
    ],
    total: b.total > 0 ? b.total : b.list.length,
    hasMore: b.hasMore,
    note:
        note ??
        (b.sameAuthor ? '' : '同名书《${b.matchedTitle}》，作者对不上，仅供参考'),
  );

  /// 番茄的 `FqReviewBundle`。
  ///
  /// 番茄一次给全（没有分页），所以 `hasMore = false`；`scoreCount` 接口没给，
  /// 保持 0，界面会退化成「平台评分」而不是「N 人评分」。
  factory UnifiedReviewFeed.fromFanqie(
    FqReviewBundle b, {
    String bookTitle = '',
    DateTime? now,
  }) {
    final replies = <UnifiedReply>[
      for (final r in b.replies) ?UnifiedReply.fromFanqie(r, now: now),
    ];
    final novel = b.novel;
    final list = <UnifiedReview>[
      for (var i = 0; i < b.comments.length; i++)
        if (b.comments[i].hasText)
          UnifiedReview.fromFanqie(
            b.comments[i],
            // 番茄的楼中楼是整包给的，只挂在第一条（主书评）上。
            replies: i == 0 ? replies : const <UnifiedReply>[],
            now: now,
          ),
    ];
    return UnifiedReviewFeed(
      platform: ReviewPlatform.fanqie,
      bookTitle: novel != null && novel.title.isNotEmpty
          ? novel.title
          : bookTitle,
      author: novel?.authorName ?? '',
      score: novel?.score ?? 0,
      reviews: list,
      total: list.length,
    );
  }
}

/// 秒级时间戳 → 给人看的相对时间（「刚刚」/「3 小时前」/「12-01」）。
///
/// 纯函数：[now] 只在测试里传，运行期走 `DateTime.now()`。
/// 跨年时才带年份 —— 书评九成是最近几个月写的，写满 `2026-12-01` 只是噪音。
String formatReviewTime(int epochSeconds, {DateTime? now}) {
  if (epochSeconds <= 0) return '';
  final t = DateTime.fromMillisecondsSinceEpoch(epochSeconds * 1000);
  final ref = now ?? DateTime.now();
  final diff = ref.difference(t);
  if (diff.isNegative) return '刚刚';
  if (diff.inMinutes < 1) return '刚刚';
  if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
  if (diff.inHours < 24) return '${diff.inHours} 小时前';
  if (diff.inDays < 7) return '${diff.inDays} 天前';
  final m = t.month.toString().padLeft(2, '0');
  final d = t.day.toString().padLeft(2, '0');
  if (ref.year == t.year) return '$m-$d';
  return '${t.year}-$m-$d';
}
