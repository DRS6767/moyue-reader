/// 番茄书评：纯模型 + 纯解析（**不联网**，见 `fanqie_review_api.dart`）。
///
/// 【接口形状来自实测】
/// `GET fanqienovel.com/api/comment/get_book_comment?bookId=…&commentId=…&userId=0`
/// 可以匿名调用，返回
/// `{"code":0,"data":{"comments":[{"info":{…},"user":{…}}],"replies":[…],"novel":{…}}}`。
/// 真实响应留在 `test/fixtures/fq_comment_sample.json`（就是本文件里所有字段
/// 的唯一事实来源），解析器照它写，不许凭想象加字段。
///
/// 【为什么用 int 接 id】
/// `comment_id` / `book_id` 是 18 位雪花 id（`7467582440170013464`）。Dart 的
/// `int` 是 64 位有符号整数（最大 9.2e18），能精确表示 —— 所以这里一律用
/// `int`，并用 `(v as num).toInt()` 收口，防止个别字段被后端写成字符串或浮点。
///
/// 【但**服务端**已经丢过精度了】实测：请求 `commentId=7467582440170013464`，
/// 回来的 JSON 里 `"comment_id":7467582440170014000` —— 它自己把雪花 id 当
/// float64 编码（同一份 body 的 `book_detail_page_url` 字符串里 id 又是精确的
/// `…248`）。这不是解析能救回来的，也不该假装救回来：解析层只保证「收到几位
/// 就存几位，不额外截断」，UI 也不用这个 id 做任何比对（请求用的是用户给的
/// 原值，见 `fanqie_review_api.dart`）。
///
/// 【容错是硬要求】
/// 一条脏数据不能让整页书评崩掉：字段缺失 / 类型不对 → 空串、0、空列表。
/// 解析入口是纯函数（入参就是 JSON 文本），所以能单测。
library;

import 'dart:convert';

/// 把任意 JSON 值读成 `int`（数字/C 数字字符串/浮点都收）。
int _i(Object? v, [int fallback = 0]) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) {
    final s = v.trim();
    if (s.isEmpty) return fallback;
    return int.tryParse(s) ?? double.tryParse(s)?.toInt() ?? fallback;
  }
  if (v is bool) return v ? 1 : 0;
  return fallback;
}

/// 把任意 JSON 值读成 `double`（10 分制评分、8.5 这类小数要靠它）。
double _d(Object? v) {
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v.trim()) ?? 0;
  return 0;
}

/// 把任意 JSON 值读成 `String`（`null` → 空串；数字 → 十进制文本）。
String _s(Object? v) {
  if (v is String) return v;
  if (v == null) return '';
  if (v is num || v is bool) return v.toString();
  return '';
}

/// 字符串列表（`image_urls`、`dim_list`）；非字符串项直接丢掉。
List<String> _ss(Object? v) {
  if (v is! List) return const <String>[];
  final out = <String>[];
  for (final e in v) {
    if (e is String && e.trim().isNotEmpty) {
      out.add(e.trim());
    } else if (e is Map) {
      final u = e['url'] ?? e['src'] ?? e['uri'] ?? e['image_url'] ?? e['imageUrl'];
      if (u is String && u.trim().isNotEmpty) out.add(u.trim());
    }
  }
  return out;
}

/// 安全地按 Map 读：不是 Map 就给空 Map（`const {}` 不分配）。
Map<Object?, Object?> _m(Object? v) =>
    v is Map ? v : const <Object?, Object?>{};

/// 书评作者 / 评论作者。`label` 是「楼主」「首评」这类徽章，可能为空串。
class FqReviewUser {
  final String nickName;
  final String avatar;
  final String label;
  final int userId;

  const FqReviewUser({
    this.nickName = '',
    this.avatar = '',
    this.label = '',
    this.userId = 0,
  });

  factory FqReviewUser.fromJson(Object? json) {
    final j = _m(json);
    return FqReviewUser(
      nickName: _s(j['nick_name']),
      avatar: _s(j['avatar']),
      label: _s(j['label']),
      userId: _i(j['user_id']),
    );
  }

  /// 昵称为空时头像占位块 / 列表要有个字可显示。
  String get initial => nickName.isEmpty ? '读' : nickName.substring(0, 1);
}

/// 一条书评（也用于解析 `replies` 里结构宽松的楼中楼，见 [FqReviewReply]）。
class FqReviewComment {
  final int commentId;
  final int createTime; // 秒级时间戳
  final int diggCount; // 点赞
  final int replyCount; // 楼中楼条数
  final int readDuration; // 秒；番茄显示「阅读 N 小时后点评」
  final List<String> imageUrls;
  final double score; // 10 分制
  final String text;
  final FqReviewUser user;

  const FqReviewComment({
    this.commentId = 0,
    this.createTime = 0,
    this.diggCount = 0,
    this.replyCount = 0,
    this.readDuration = 0,
    this.imageUrls = const <String>[],
    this.score = 0,
    this.text = '',
    this.user = const FqReviewUser(),
  });

  /// 真实形状是 `{"info":{…},"user":{…}}`；`info` 缺失时退回顶层字段
  /// （楼中楼与部分老客户端是平铺的），这样同一个解析器两处都能用。
  factory FqReviewComment.fromJson(Object? json) {
    final j = _m(json);
    final info = j['info'] is Map ? _m(j['info']) : j;
    final userJson = j['user'] is Map
        ? j['user']
        : (j['nick_name'] != null ? j : null);
    return FqReviewComment(
      commentId: _i(info['comment_id']),
      createTime: _i(info['create_time']),
      diggCount: _i(info['digg_count']),
      replyCount: _i(info['reply_count']),
      readDuration: _i(info['read_duration']),
      imageUrls: _ss(info['image_urls']),
      score: _d(info['score']),
      text: _s(info['text']),
      user: FqReviewUser.fromJson(userJson),
    );
  }

  bool get hasText => text.trim().isNotEmpty;

  /// 点评时已经读了几个小时（向下取整）；不足 1 小时返回 0。
  int get readHours => readDuration <= 0 ? 0 : readDuration ~/ 3600;

  DateTime? get date => createTime <= 0
      ? null
      : DateTime.fromMillisecondsSinceEpoch(createTime * 1000);
}

/// 楼中楼。与 [FqReviewComment] 同构，但页面只需要「谁说了什么」，
/// 所以单独一个轻量类型 —— 少一层 `info`/`user` 嵌套，渲染时不用再剥。
class FqReviewReply {
  final int commentId;
  final int createTime;
  final int diggCount;
  final String text;
  final String nickName;
  final String label;

  const FqReviewReply({
    this.commentId = 0,
    this.createTime = 0,
    this.diggCount = 0,
    this.text = '',
    this.nickName = '',
    this.label = '',
  });

  factory FqReviewReply.fromJson(Object? json) {
    final c = FqReviewComment.fromJson(json);
    return FqReviewReply(
      commentId: c.commentId,
      createTime: c.createTime,
      diggCount: c.diggCount,
      text: c.text,
      nickName: c.user.nickName,
      label: c.user.label,
    );
  }

  bool get hasText => text.trim().isNotEmpty;
}

/// 书评挂靠的那本书（`data.novel`）。评分是 10 分制（样本 8.5）。
class FqReviewBook {
  final int bookId;
  final int readCount; // 在读人数
  final int wordCount; // 字数
  final double score; // 10 分制
  final String title;
  final String authorName;
  final String abstract;
  final String coverUrl;
  final String finishStatus; // 「已完结」/「连载中」
  final String lastChapterTitle;
  final List<String> dimList; // 标签

  const FqReviewBook({
    this.bookId = 0,
    this.readCount = 0,
    this.wordCount = 0,
    this.score = 0,
    this.title = '',
    this.authorName = '',
    this.abstract = '',
    this.coverUrl = '',
    this.finishStatus = '',
    this.lastChapterTitle = '',
    this.dimList = const <String>[],
  });

  factory FqReviewBook.fromJson(Object? json) {
    final j = _m(json);
    return FqReviewBook(
      bookId: _i(j['book_id']),
      readCount: _i(j['read_count']),
      wordCount: _i(j['word_count']),
      score: _d(j['score']),
      title: _s(j['title']),
      authorName: _s(j['author_name']),
      abstract: _s(j['abstract']),
      coverUrl: _s(j['cover_url']),
      finishStatus: _s(j['finish_status']),
      lastChapterTitle: _s(j['last_chapter_title']),
      dimList: _ss(j['dim_list']),
    );
  }

  bool get isEmpty =>
      title.isEmpty && authorName.isEmpty && coverUrl.isEmpty && bookId == 0;
}

/// 一次书评请求的全部内容。
class FqReviewBundle {
  /// 主书评（通常 1 条；接口把它排在最前）。
  final List<FqReviewComment> comments;

  /// 主书评的楼中楼（样本为空数组）。
  final List<FqReviewReply> replies;

  final FqReviewBook? novel;

  const FqReviewBundle({
    this.comments = const <FqReviewComment>[],
    this.replies = const <FqReviewReply>[],
    this.novel,
  });

  /// 除主书评之外的其他评论（页面「全部评论 N」里的 N）。
  int get otherCommentCount => comments.length > 1 ? comments.length - 1 : 0;

  List<FqReviewComment> get others =>
      comments.length > 1 ? comments.sublist(1) : const <FqReviewComment>[];

  /// **纯函数**解析：入参就是 HTTP body。
  ///
  /// 返回 `null` 的判据（不是「抛异常」，页面不该 try/catch 它）：
  ///   · 空串 / 非 JSON / 顶层不是对象；
  ///   · `code != 0`（番茄自己的业务错误码）；
  ///   · `code == 0` 但 `data` 不是对象（缺了或为 null）。
  ///
  /// `code == 0` 且 `data` 是个空对象时**返回空 bundle**：那是「这本书还没人
  /// 评」的合法状态，页面要显示书籍卡 + 空态文案，而不是报错页。
  static FqReviewBundle? tryParse(String body) {
    if (body.trim().isEmpty) return null;
    Object? raw;
    try {
      raw = jsonDecode(body);
    } catch (_) {
      return null;
    }
    if (raw is! Map) return null;
    if (_i(raw['code']) != 0) return null;
    final data = raw['data'];
    if (data is! Map) return null;

    final comments = <FqReviewComment>[];
    final rawComments = data['comments'];
    if (rawComments is List) {
      for (final c in rawComments) {
        if (c is Map) comments.add(FqReviewComment.fromJson(c));
      }
    }

    final replies = <FqReviewReply>[];
    final rawReplies = data['replies'];
    if (rawReplies is List) {
      for (final r in rawReplies) {
        if (r is Map) replies.add(FqReviewReply.fromJson(r));
      }
    }

    final rawNovel = data['novel'];
    final novel = rawNovel is Map ? FqReviewBook.fromJson(rawNovel) : null;

    return FqReviewBundle(
      comments: comments,
      replies: replies,
      novel: (novel == null || novel.isEmpty) ? null : novel,
    );
  }
}

/// 从番茄书评链接（或用户分享的整段文字）里抠出 `(bookId, commentId)`。
///
/// 认得的形状：`https://fanqienovel.com/comment/{bookId}-{commentId}`，
/// 允许 `http`/`https`、`www.` / `m.` 之类子域、`?share_token=…` 查询串、
/// 前后夹着一堆中文的分享文案。
///
/// 不认得（返回 `null`）：空串、书籍详情页 `/page/123`、id 不是数字
/// （`/comment/abc-1`）、超出 64 位有符号范围的数字。
///
/// 用 `BigInt` 解析再卡范围：18 位雪花 id 也放得进 `int`，但分享文案里出现
/// 更长的数字串时 `int.parse` 会抛，`BigInt` 不会 —— 这里绝不能抛。
final RegExp _kReviewLinkRe = RegExp(
  r'fanqienovel\.com/comment/(\d{1,20})-(\d{1,20})',
  caseSensitive: false,
);

({int bookId, int commentId})? parseReviewLink(String text) {
  final m = _kReviewLinkRe.firstMatch(text);
  if (m == null) return null;
  final bookId = _bigId(m.group(1));
  final commentId = _bigId(m.group(2));
  if (bookId == null || commentId == null) return null;
  return (bookId: bookId, commentId: commentId);
}

/// 十进制数字串 → 正整数（非法 / 0 / 溢出 int64 一律 `null`）。
int? _bigId(String? digits) {
  if (digits == null || digits.isEmpty) return null;
  final v = BigInt.tryParse(digits);
  if (v == null || v <= BigInt.zero) return null;
  if (v > BigInt.from(9223372036854775807)) return null;
  return v.toInt();
}
