/// 番茄免费小说 · 书籍评论/书评列表原生接口（纯模型 + 容错解析 + HTTP 客户端）。
///
/// 【实测 2026-12-15，匿名可调】
///   GET https://api5-normal-sinfonlinea.fqnovel.com/reading/ugc/novel_comment/book/v1/
///       ?book_id=7186323174714248248&aid=1967&offset=0&count=20[&sort=1]
/// 备用域名：https://api5-normal-sinfonlinec.fqnovel.com（同路径同样可用）。
/// 必须带 aid=1967，否则返回 {"code":101003,"message":"操作失败，请稍后重试","data":null}。
/// 不要求签名、不需要 Cookie；实测请求头带 UA 与 x-ss-dp: 1967 即可（x-ss-dp 省略也可）。
///
/// 【分页】
///   offset 是偏移条数（从 0 起），count 是每页条数（实测 20 稳定，服务端单页约 50 上限）。
///   翻页 offset = (page - 1) * count，并用响应里的 data.has_more 判断是否还有下一页。
///   data.next_offset 实测等于 offset + count。
///
/// 【排序】（实测 sort 取值）
///   - 不传 sort / sort 为空：综合排序（默认；第 1 页混有早年高赞书评，后续页夹新评，
///     不是严格的时间或点赞顺序）。对应 FqReviewSort.recommend。
///   - sort=time：按时间倒序（最新在前，create_timestamp 递减）。对应 FqReviewSort.latest。
///   - sort=hot：按点赞倒序（热评在前，digg_count 递减）。对应 FqReviewSort.hot；
///     实测 sort=1 / sort=0 / sort=digg 等非 time 的非空值也都走热评顺序。
///
/// 【响应结构】
/// {
///   "code": 0, "message": "SUCCESS",
///   "data": {
///     "comment": [ { ... }, ... ],
///     "comment_cnt": 73348,        // 评论总数
///     "score_cnt": 241604,         // 打分数
///     "has_more": true,            // 是否还有更多
///     "next_offset": 20,           // 下一页 offset
///     "session_id": "...",         // 会话 id（可忽略）
///     "user_comment": null, "novel_topics": [], ...
///   }
/// }
///
/// 【样本字段映射（comment[i]）】
///   comment_id       (String 雪花id) -> FqReviewListItem.commentId
///   book_id / group_id (String)      -> FqReviewListItem.bookId
///   text             (String)        -> FqReviewListItem.text（原样保留 [表情] 文本与换行）
///   create_timestamp (int, 秒)       -> createTimestamp / date
///   digg_count       (int)           -> diggCount（点赞数）
///   reply_count      (int)           -> replyCount（楼中楼总数）
///   reply_list       (List, 最多约 5 条预览) -> replies
///   score            (String 数字, 如 "10" / "2") -> score（double，10 分制；缺失为 0）
///   read_duration    (int, 秒)       -> readDuration / readHours
///   comment_type     (int)           -> commentType
///   has_author_digg  (bool)          -> hasAuthorDigg
///   user_digg        (bool)          -> userDigg
///   content_type     (int?, 可缺省)  -> contentType
///   user_info        (Map)           -> user
///       user_id (String) -> userId；user_name -> nickName；user_avatar -> avatar
///       is_author (bool) -> isAuthor；is_vip (bool) -> isVip；gender (int) -> gender
///       description (String?) -> description
///   reply_list[j]：
///       reply_id (String) -> replyId；text -> text；create_timestamp -> createTimestamp
///       digg_count -> diggCount；reply_cnt -> replyCount；user_info -> user
///
/// 【容错】任何字段缺失/类型漂移（String/num/bool/null 混写）都不抛异常：
/// 字符串转空串、数字转 0、布尔转 false、列表转空列表；只有顶层 code != 0 或
/// data/comment 完全不是对象时才抛 [FqReviewListException]。
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

// ---------------------------------------------------------------------------
// 容错取值工具
// ---------------------------------------------------------------------------

Map<Object?, Object?> _m(Object? v) =>
    v is Map ? v : const <Object?, Object?>{};

String _s(Object? v) {
  if (v is String) return v;
  if (v == null) return '';
  if (v is num || v is bool) return v.toString();
  return '';
}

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

double _d(Object? v) {
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v.trim()) ?? 0;
  return 0;
}

bool _b(Object? v) {
  if (v is bool) return v;
  if (v is num) return v != 0;
  if (v is String) {
    final s = v.trim().toLowerCase();
    return s == 'true' || s == '1' || s == 'yes';
  }
  return false;
}

List<Object?> _l(Object? v) => v is List ? v.cast<Object?>() : const <Object?>[];

/// 按候选 key 顺序取第一个非空字符串（新老接口字段名漂移时用）。
String _firstStr(Map<Object?, Object?> j, List<String> keys) {
  for (final k in keys) {
    final v = _s(j[k]);
    if (v.isNotEmpty) return v;
  }
  return '';
}

/// 按候选 key 顺序取第一个非 0 整数（点赞/时间戳等）。
int _firstInt(Map<Object?, Object?> j, List<String> keys) {
  for (final k in keys) {
    final v = _i(j[k]);
    if (v != 0) return v;
  }
  return 0;
}

/// 合并老接口的嵌套 `user_info` 与 SSDK 列表的扁平用户字段；
/// 顶层 SSDK 字段优先（同名时以新接口为准）。
Map<Object?, Object?> _mergedUser(Map<Object?, Object?> j) {
  final out = Map<Object?, Object?>.from(_m(j['user_info']));
  const topKeys = <String>[
    'user_id', 'user_name', 'user_screen_name', 'user_avatar',
    'description', 'user_description', 'is_author', 'is_vip',
    'is_vip_user', 'gender',
  ];
  for (final k in topKeys) {
    if (j[k] != null) out[k] = j[k];
  }
  return out;
}

/// 抓取评论里的配图字段（服务端字段名不稳定，多个候选名都试）。
List<String> _images(Map<Object?, Object?> j) {
  final out = <String>[];
  const keys = <String>[
    'image_urls', 'image_list', 'images', 'img_list',
    'pic_list', 'pictures', 'pics', 'content_images', 'image_url',
  ];
  for (final k in keys) {
    final v = j[k];
    if (v is String && v.trim().isNotEmpty) {
      if (!out.contains(v.trim())) out.add(v.trim());
    } else if (v is List) {
      for (final e in v) {
        if (e is String && e.trim().isNotEmpty) {
          if (!out.contains(e.trim())) out.add(e.trim());
        } else if (e is Map) {
          final u = e['url'] ?? e['src'] ?? e['uri'] ?? e['image_url'] ?? e['imageUrl'];
          if (u is String && u.trim().isNotEmpty && !out.contains(u.trim())) {
            out.add(u.trim());
          }
        }
      }
    }
  }
  return out;
}

// ---------------------------------------------------------------------------
// 模型
// ---------------------------------------------------------------------------

/// 评论作者。
class FqReviewListUser {
  final String userId;
  final String nickName;
  final String avatar;
  final bool isAuthor;
  final bool isVip;
  final int gender;
  final String description;

  /// SSDK 的 `user_description` 是用户**个性签名**（可能是一整句话），
  /// 与旧接口 `description` 的短头衔不是一回事。为 true 时 UI 不把它当
  /// 昵称旁的等级徽章，避免长句撑破头像行。
  final bool descriptionIsBio;

  const FqReviewListUser({
    this.userId = '',
    this.nickName = '',
    this.avatar = '',
    this.isAuthor = false,
    this.isVip = false,
    this.gender = 0,
    this.description = '',
    this.descriptionIsBio = false,
  });

  factory FqReviewListUser.fromJson(Object? json,
      {bool descriptionIsBio = false}) {
    final j = _m(json);
    return FqReviewListUser(
      userId: _firstStr(j, const ['user_id']),
      nickName: _firstStr(j, const ['user_name', 'user_screen_name']),
      avatar: _s(j['user_avatar']),
      isAuthor: _b(j['is_author']),
      isVip: _b(j['is_vip']) || _b(j['is_vip_user']),
      gender: _i(j['gender']),
      description:
          _firstStr(j, const ['description', 'user_description']),
      descriptionIsBio: descriptionIsBio,
    );
  }

  /// 昵称为空时给 UI 一个占位字。
  String get initial => nickName.isEmpty ? '读' : nickName.substring(0, 1);
}

/// 楼中楼回复（reply_list 里的预览项）。
class FqReviewListReply {
  final String replyId;
  final String text;
  final int createTimestamp; // 秒
  final int diggCount;
  final int replyCount; // 原文 reply_cnt
  final FqReviewListUser user;

  const FqReviewListReply({
    this.replyId = '',
    this.text = '',
    this.createTimestamp = 0,
    this.diggCount = 0,
    this.replyCount = 0,
    this.user = const FqReviewListUser(),
  });

  factory FqReviewListReply.fromJson(Object? json) {
    final j = _m(json);
    return FqReviewListReply(
      replyId: _s(j['reply_id']),
      text: _s(j['text']),
      createTimestamp: _i(j['create_timestamp']),
      diggCount: _i(j['digg_count']),
      replyCount: _i(j['reply_cnt']),
      user: FqReviewListUser.fromJson(j['user_info']),
    );
  }

  bool get hasText => text.trim().isNotEmpty;

  DateTime? get date => createTimestamp <= 0
      ? null
      : DateTime.fromMillisecondsSinceEpoch(createTimestamp * 1000);
}

/// 一条书籍评论 / 书评。
class FqReviewListItem {
  final String commentId; // 雪花 id 字符串，原样保留
  final String bookId;
  final String text;
  final int createTimestamp; // 秒
  final int diggCount; // 点赞
  final int replyCount; // 楼中楼总数（reply_list 只是预览）
  final double score; // 10 分制评分；无评分为 0
  final int readDuration; // 阅读时长（秒）
  final int commentType;
  final bool hasAuthorDigg;
  final bool userDigg;
  final int contentType;
  final List<String> images;
  final FqReviewListUser user;
  final List<FqReviewListReply> replies;

  const FqReviewListItem({
    this.commentId = '',
    this.bookId = '',
    this.text = '',
    this.createTimestamp = 0,
    this.diggCount = 0,
    this.replyCount = 0,
    this.score = 0,
    this.readDuration = 0,
    this.commentType = 0,
    this.hasAuthorDigg = false,
    this.userDigg = false,
    this.contentType = 0,
    this.images = const <String>[],
    this.user = const FqReviewListUser(),
    this.replies = const <FqReviewListReply>[],
  });

  factory FqReviewListItem.fromJson(
    Object? json, {
    String? fallbackBookId,
    bool normalizeScore = false,
  }) {
    final j = _m(json);
    final replyList = <FqReviewListReply>[];
    for (final e in _l(j['reply_list'])) {
      if (e is Map) replyList.add(FqReviewListReply.fromJson(e));
    }
    var score = _d(j['score']);
    if (normalizeScore && score < 1) {
      // 2026-12-27 实测 SSDK 书评列表的 `score` 是 0.3~0.5 的连续小数，
      // 而旧 fqnovel 列表/评分概览都是 0~10 分制（整数或一位小数）。
      // 该小数值更像内容质量/相关度分，不能当用户星级：否则一条好评会
      // 被画成“几乎空的星”。小于 1 一律视为未携带可用评分。
      score = 0;
    }
    final bookId = _firstStr(j, const ['book_id', 'group_id']);
    return FqReviewListItem(
      // SSDK 里 mark_id 是点评标记 id、comment_id 才是评论 id；
      // 正常情况下 comment_id 非空，缺失时再退回 mark_id。
      commentId: _firstStr(j, const ['comment_id', 'mark_id']),
      bookId: bookId.isNotEmpty ? bookId : (fallbackBookId ?? ''),
      // 旧接口正文在 text，SSDK 在 content。
      text: _firstStr(j, const ['text', 'content']),
      createTimestamp: _firstInt(
        j,
        const ['create_timestamp', 'create_time'],
      ),
      diggCount: _firstInt(j, const ['digg_count', 'thumbsup_count']),
      replyCount: _i(j['reply_count']),
      score: score,
      readDuration: _i(j['read_duration']),
      commentType: _i(j['comment_type']),
      hasAuthorDigg: _b(j['has_author_digg']),
      userDigg: _b(j['user_digg']),
      contentType: _i(j['content_type']),
      images: _images(j),
      user: FqReviewListUser.fromJson(
        _mergedUser(j),
        descriptionIsBio: normalizeScore,
      ),
      replies: replyList,
    );
  }

  bool get hasText => text.trim().isNotEmpty;

  /// 点评时已读小时数（向下取整）。
  int get readHours => readDuration <= 0 ? 0 : readDuration ~/ 3600;

  DateTime? get date => createTimestamp <= 0
      ? null
      : DateTime.fromMillisecondsSinceEpoch(createTimestamp * 1000);

  /// reply_list 只是预览，回复总数更多时为 true。
  bool get hasMoreReplies => replyCount > replies.length;

  /// 雪花 id 数值（解析失败为 0）。
  int get commentIdInt => int.tryParse(commentId) ?? 0;
}

/// 一页评论列表。
class FqReviewListPage {
  final List<FqReviewListItem> items;
  final bool hasMore;
  final int nextOffset;
  final int commentCount; // data.comment_cnt
  final int scoreCount; // data.score_cnt
  final String sessionId;

  const FqReviewListPage({
    this.items = const <FqReviewListItem>[],
    this.hasMore = false,
    this.nextOffset = 0,
    this.commentCount = 0,
    this.scoreCount = 0,
    this.sessionId = '',
  });

  bool get isEmpty => items.isEmpty;
  bool get isNotEmpty => items.isNotEmpty;

  /// 解析整个响应体 {"code":0,"data":{...}}；也兼容直接传 data 对象。
  ///
  /// [fallbackBookId] 用于评论项自身不带 `book_id/group_id` 时（SSDK 常见）
  /// 补上当前请求的书 id。
  factory FqReviewListPage.fromJson(
    Object? json, {
    String? fallbackBookId,
  }) {
    final root = _m(json);
    if (root.containsKey('code')) {
      final code = _i(root['code'], -1);
      if (code != 0) {
        throw FqReviewListException(
          _s(root['message']).isEmpty ? '接口返回失败' : _s(root['message']),
          code: code,
        );
      }
    }
    final data = root.containsKey('data') ? _m(root['data']) : root;
    final items = <FqReviewListItem>[];
    for (final e in _l(data['comment'])) {
      if (e is Map) {
        items.add(
          FqReviewListItem.fromJson(e, fallbackBookId: fallbackBookId),
        );
      }
    }
    return FqReviewListPage(
      items: items,
      hasMore: _b(data['has_more']),
      nextOffset: _i(data['next_offset']),
      commentCount: _i(data['comment_cnt']),
      scoreCount: _i(data['score_cnt']),
      sessionId: _s(data['session_id']),
    );
  }

  /// 解析 SSDK 网关 `.../comments/all/info/v1/` 的响应。
  ///
  /// 与旧接口的差异：
  /// - 列表字段是 `comment_list`（旧为 `comment`）；
  /// - 评论总数是 `total_mark_num`（旧为 `comment_cnt`）；
  /// - 没有 `next_offset`，下一页靠调用方按 `page_number` 计算；
  /// - 没有 `score_cnt`，评分人数走 [FqScoreSummary] 单独取；
  /// - 列表项无 `reply_list`，楼中楼只能由旧 fqnovel 接口提供。
  ///
  /// `comment_list` 类型错误 / `data` 为 null / 业务 code 非 0 都抛
  /// [FqReviewListException]，由上层决定是否回退旧域名。
  factory FqReviewListPage.fromSsdKJson(
    Object? json, {
    String? bookId,
    int? nextOffset,
  }) {
    final root = _m(json);
    if (root.containsKey('code')) {
      final code = _i(root['code'], -1);
      if (code != 0) {
        throw FqReviewListException(
          _s(root['message']).isEmpty
              ? 'SSDK 书评接口返回失败'
              : _s(root['message']),
          code: code,
        );
      }
    }
    if (!root.containsKey('data') || root['data'] == null) {
      throw const FqReviewListException('SSDK 书评返回为空');
    }
    final data = _m(root['data']);
    final rawList = data['comment_list'];
    if (rawList != null && rawList is! List) {
      throw const FqReviewListException('SSDK 书评列表字段格式错误');
    }
    final items = <FqReviewListItem>[];
    for (final e in _l(rawList)) {
      if (e is Map) {
        items.add(
          FqReviewListItem.fromJson(
            e,
            fallbackBookId: bookId,
            normalizeScore: true,
          ),
        );
      }
    }
    return FqReviewListPage(
      items: items,
      hasMore: _b(data['has_more']),
      nextOffset: nextOffset ?? _i(data['next_offset']),
      commentCount: _i(data['total_mark_num']),
      scoreCount: 0,
      sessionId: _s(data['session_id']),
    );
  }

  /// 从 JSON 文本解析；格式坏时抛 [FormatException]。
  static FqReviewListPage fromBody(String body) {
    final decoded = jsonDecode(body);
    return FqReviewListPage.fromJson(decoded);
  }
}

/// 番茄书籍评分概览（SSDK `score/summary` 接口）。
///
/// 实测（2026-12-27）：
/// `{"score_count":439,"average_score":"8.5","score_rank":[0],
///  "my_score":-1,"my_mark_id":"0"}`
///
/// 注意：
/// - [averageScore] 是 **10 分制字符串**（如 `"8.5"`），缺失/脏值为 0；
/// - [scoreCount] 是评分人数；
/// - [scoreRank] 是各分段的分布权重/计数，但实测常见只有 `[0]`，
///   语义未完全确认、且长度可能不是 5，**不要在 UI 里硬画分布条**；
///   只有调用方确认长度与含义后再使用。
class FqScoreSummary {
  final double averageScore;
  final int scoreCount;
  final List<int> scoreRank;

  const FqScoreSummary({
    this.averageScore = 0,
    this.scoreCount = 0,
    this.scoreRank = const <int>[],
  });

  /// 没有有效均分（0 分）时视为“暂无评分”，UI 走兜底。
  bool get hasScore => averageScore > 0;

  factory FqScoreSummary.fromJson(Object? json) {
    final root = _m(json);
    if (root.containsKey('code')) {
      final code = _i(root['code'], -1);
      if (code != 0) {
        throw FqReviewListException(
          _s(root['message']).isEmpty
              ? 'SSDK 评分接口返回失败'
              : _s(root['message']),
          code: code,
        );
      }
    }
    if (!root.containsKey('data') || root['data'] == null) {
      throw const FqReviewListException('SSDK 评分数据为空');
    }
    final data = _m(root['data']);
    return FqScoreSummary(
      averageScore: _d(data['average_score']),
      scoreCount: _i(data['score_count']),
      scoreRank: <int>[
        for (final e in _l(data['score_rank'])) _i(e),
      ],
    );
  }
}

/// 排序方式。
/// recommend = 综合排序（默认，不传 sort）；latest = 最新（sort=time）；hot = 热评（sort=hot）。
enum FqReviewSort { recommend, latest, hot }

/// 接口失败（HTTP 非 200、code != 0、网络异常包装后抛出）。
class FqReviewListException implements Exception {
  final String message;
  final int? code;
  final int? status;

  const FqReviewListException(this.message, {this.code, this.status});

  @override
  String toString() =>
      'FqReviewListException(${code ?? status ?? '-'}): $message';
}

// ---------------------------------------------------------------------------
// HTTP 客户端
// ---------------------------------------------------------------------------

/// 番茄书籍评论列表客户端。
class FanqieReviewListApi {
  FanqieReviewListApi({http.Client? client, String? host})
      : _client = client ?? http.Client(),
        _ownsClient = client == null,
        _hosts = host == null ? kHosts : <String>[host];

  static const List<String> kHosts = <String>[
    'https://api5-normal-sinfonlinea.fqnovel.com',
    'https://api5-normal-sinfonlinec.fqnovel.com',
  ];

  static const String kPath = '/reading/ugc/novel_comment/book/v1/';
  static const String kAid = '1967';
  static const int kDefaultPageSize = 20;
  static const Duration kTimeout = Duration(seconds: 15);

  /// SSDK 网关（2026-12-27 实测匿名可调）。
  static const String kSsdKHost = 'https://novel.snssdk.com';
  static const String kSsdKScorePath =
      '/api/novel/book/page/comments/score/summary/v1/';
  static const String kSsdKListPath =
      '/api/novel/book/page/comments/all/info/v1/';
  static const String kSsdKReferer = 'https://api.fanqiesdk.com/';

  /// SSDK 公共参数；缺 `aid` 等会返回 invalid client。
  static const Map<String, String> kSsdKCommonParams = <String, String>{
    'aid': kAid,
    'app_name': 'novelapp',
    'device_platform': 'android',
    'version_code': '57700',
    'update_version_code': '57700',
    'channel': '0',
    'version_name': '5.7.7',
  };

  static const String _ua =
      'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36';

  final http.Client _client;
  final bool _ownsClient;
  final List<String> _hosts;

  /// 拉第 [page] 页（从 1 开始）。
  ///
  /// 主链路是 SSDK 的 `comments/all/info`（`page_number/page_count`，
  /// 2026-12-27 实测默认按热度返回）；SSDK 超时、非 200、业务 code 非 0、
  /// data 为空或结构无法解析时，**自动回退**到旧 fqnovel offset 接口
  /// （该接口带楼中楼预览与更全的 user_info）。
  ///
  /// [sort] 仅对旧 fqnovel 接口生效（recommend/time/hot）；SSDK 不支持
  /// 排序参数，传了也会被忽略。[pageSize] 默认 20，会被限制在 1..50。
  Future<FqReviewListPage> list(
    int bookId,
    int page, {
    int pageSize = kDefaultPageSize,
    FqReviewSort sort = FqReviewSort.recommend,
  }) {
    if (bookId <= 0) {
      return Future<FqReviewListPage>.error(
        const FqReviewListException('bookId 必须大于 0'),
      );
    }
    final p = page < 1 ? 1 : page;
    final size = pageSize.clamp(1, 50);
    return _listSsdK(bookId, p, size).catchError((Object e) {
      // SSDK 任一环节失败（网络/超时/HTTP/业务码/解析）都回退旧接口；
      // 旧接口也失败时，由 listByOffset 抛出统一的 FqReviewListException。
      return listByOffset(
        bookId,
        offset: (p - 1) * size,
        count: size,
        sort: sort,
      );
    });
  }

  /// 评分概览（10 分制均分 + 评分人数 + 分布）。
  ///
  /// 只有 SSDK 提供该接口；失败时抛 [FqReviewListException]，由调用方
  /// 静默降级到详情页已有评分（[FqReviewListPage.scoreCount] 或
  /// `Book.rating`），不影响评论列表本身。
  Future<FqScoreSummary> getScoreSummary(int bookId) async {
    if (bookId <= 0) {
      throw const FqReviewListException('bookId 必须大于 0');
    }
    final query = <String, String>{
      ...kSsdKCommonParams,
      'book_id': '$bookId',
    };
    final uri = Uri.parse(kSsdKHost)
        .replace(path: kSsdKScorePath, queryParameters: query);
    final decoded = await _getSsdKJson(uri);
    return FqScoreSummary.fromJson(decoded);
  }

  Future<FqReviewListPage> _listSsdK(
    int bookId,
    int page,
    int pageSize,
  ) async {
    final query = <String, String>{
      ...kSsdKCommonParams,
      'book_id': '$bookId',
      'page_number': '$page',
      'page_count': '$pageSize',
    };
    final uri = Uri.parse(kSsdKHost)
        .replace(path: kSsdKListPath, queryParameters: query);
    final decoded = await _getSsdKJson(uri);
    return FqReviewListPage.fromSsdKJson(
      decoded,
      bookId: '$bookId',
      // SSDK 不回 next_offset；按页大小推算，仅用于模型自洽/调试。
      nextOffset: page * pageSize,
    );
  }

  /// 统一的 SSDK GET：超时/网络/HTTP 状态/JSON 解析都包成
  /// [FqReviewListException]，便于上层决定是否回退。
  Future<Object?> _getSsdKJson(Uri uri) async {
    http.Response resp;
    try {
      resp = await _client.get(
        uri,
        headers: const <String, String>{
          'User-Agent': _ua,
          'Referer': kSsdKReferer,
          'x-ss-dp': kAid,
          'Accept': 'application/json',
        },
      ).timeout(kTimeout);
    } on TimeoutException catch (e) {
      throw FqReviewListException('SSDK 请求超时: $e');
    } on http.ClientException catch (e) {
      throw FqReviewListException('SSDK 网络错误: $e');
    } catch (e) {
      throw FqReviewListException('SSDK 请求失败: $e');
    }
    if (resp.statusCode != 200) {
      throw FqReviewListException(
        'SSDK HTTP ${resp.statusCode}',
        status: resp.statusCode,
      );
    }
    try {
      return jsonDecode(utf8.decode(resp.bodyBytes));
    } catch (e) {
      throw FqReviewListException('SSDK 响应解析失败: $e');
    }
  }

  /// 按 offset/count 直接拉取（offset 从 0 开始）。
  Future<FqReviewListPage> listByOffset(
    int bookId, {
    int offset = 0,
    int count = kDefaultPageSize,
    FqReviewSort sort = FqReviewSort.recommend,
  }) async {
    if (bookId <= 0) {
      throw const FqReviewListException('bookId 必须大于 0');
    }
    final off = offset < 0 ? 0 : offset;
    final cnt = count.clamp(1, 50);
    final query = <String, String>{
      'book_id': '$bookId',
      'aid': kAid,
      'offset': '$off',
      'count': '$cnt',
      if (sort == FqReviewSort.latest) 'sort': 'time',
      if (sort == FqReviewSort.hot) 'sort': 'hot',
    };

    Object? lastError;
    for (final host in _hosts) {
      final base = host.endsWith('/') ? host.substring(0, host.length - 1) : host;
      final uri = Uri.parse(base).replace(path: kPath, queryParameters: query);
      http.Response resp;
      try {
        resp = await _client.get(
          uri,
          headers: const <String, String>{
            'User-Agent': _ua,
            'x-ss-dp': kAid,
            'Accept': 'application/json',
          },
        ).timeout(kTimeout);
      } on TimeoutException catch (e) {
        lastError = '超时: $e';
        continue;
      } on http.ClientException catch (e) {
        lastError = '网络错误: $e';
        continue;
      } catch (e) {
        lastError = '请求失败: $e';
        continue;
      }
      if (resp.statusCode != 200) {
        lastError = FqReviewListException(
          'HTTP ${resp.statusCode}',
          status: resp.statusCode,
        );
        continue;
      }
      String body;
      try {
        body = utf8.decode(resp.bodyBytes);
      } catch (_) {
        body = resp.body;
      }
      return FqReviewListPage.fromBody(body);
    }
    if (lastError is FqReviewListException) throw lastError;
    throw FqReviewListException('${lastError ?? '无可用域名'}');
  }

  /// 释放内部创建的 http.Client（注入的 client 由调用方管理）。
  void close() {
    if (_ownsClient) _client.close();
  }
}
