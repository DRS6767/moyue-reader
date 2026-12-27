/// 七猫免费小说 —— 书评 / 评论列表（匿名可读，App 签名）
///
/// ## 接口怎么挖出来的
/// 源 APK 七猫免费小说.apk.1 → classes*.dex → jadx 1.5.1 反编译 →
/// defpackage/w76.java（Retrofit 接口定义）、defpackage/fm0.java 与
/// com.qimao.qmbook.comment.bookcomment.viewmodel.BookCommentTabViewModel.java
/// （真正的调用点、参数取值）。2026-12-15 本机逐条实测。
///
/// ## 三条可匿名调用的端点（host = https://api-cmnt.wtzw.com）
///
/// 1) 长评 / 讨论池（本文件 fetch 用的就是它）
///    GET /api/v1/comment/book-discussion
///    query: book_id（必填）、next_id（翻页游标）、tag_id（1 全部 / 6 精华 / 11 作者说）
///    返回 comment_list(30 条) + next_id + tag_list + 好评率 + book
///    实测 book_id=219542：discussion_comment_count=4680、tag_list=[1:全部:4680,
///    6:精华:469, 11:作者说:34]。
///    **坑：page 参数服务端根本不看** —— page=2 与 page=1 返回同一批 30 条；
///    翻页只能靠 next_id（next_id=10_1765018632_2277249_1765018632 → 下一批
///    2268808…）。本文件的 fetch(page:) 在客户端把 page 换算成游标链。
///
/// 2) 全量书评池（短评 + 打分，量最大；list / first 用的就是它）
///    GET /api/v2/book-comment/first   query: book_id、tag_id（必填，1 全部）
///    GET /api/v2/book-comment/more    query: book_id、tag_id、sort、next_id
///    first 一次给三块：hot_zone{comment_list 5 条}、time_zone{comment_list 30 条,
///    next_id}、tag_list + 评分分布。more 的 sort=1 时间倒序、sort=2 热度。
///    实测 book_id=219542 tag_id=1：time_zone.comment_count=160232、
///    next_id=10_1794397729_2385342；tag_list=1 全部 160232 / 3 好看 83938 /
///    4 一般 29986 / 5 不好看 3731 / 10 打赏留言。
///
/// 3) 评分分布（单独取）
///    GET /api/v1/comment/book-evaluates  query: book_id、page（page 传 1）
///    返回 eval_people_count(11.8万人评价) + positive_percent 0.71 +
///    normal_percent 0.25 + negative_percent 0.04 + book。
///
/// ## 参数校验的硬规则（踩过的坑）
/// - tag_id 不能省、不能传 0/空串：会得到
///   {"errors":{"code":"44010102","title":"请求参数错误"}}（HTTP 仍是 200）。
/// - sort 不能传 "0"（只认 1/2，或不传）。
/// - comment_id 不能传 "0"（要么不传，要么给真实 id）。
/// - v1 book-comment/first 还需要 hot、source 两个参数（v2 不需要）。
///
/// ## 签名
/// query 与请求头各算一次：sign = md5(按键名升序拼成 k=v（无分隔符） + 盐
/// d3dGiJc651gSQ8w1)。请求头参与签名的固定 8 个字段：AUTHORIZATION（空）、
/// app-version（73720）、application-id、channel、net-env、platform、qm-params、
/// reg；算完再塞 sign，另加 User-Agent: okhttp/3.12.0。与 lib/data/qimao_client.dart
/// 同一套算法，只是 host 换成 api-cmnt。
///
/// ## 真实样本（book_id=219542《全球灾变之末日游戏》，2026-12-15 抓到）
///
/// 讨论池置顶（作者本人）：
///   comment_id 458567 / nickname 我爱吃猫片 / level 12 / is_author 1 / is_top 1 /
///   like_count 7332 / reply_count 1134 / eval_rating null /
///   comment_time 更新于 2024-04 安徽 / content 新书《末日剑神…》已在七猫上线。
///
/// 全量池短评（带打分）：
///   comment_id 2402596 / nickname 天音 / level 9 / is_author 0 / is_top 0 /
///   content 猫片你对得起我们吗 新书开始卖腐了 / comment_time 12-11 河南 /
///   like_count 2 / reply_count 1 / eval_rating 3 / tag_ids [5] / words_num 17 /
///   reply_list [{nickname 甘蔗的黄金棍, uid 883571492, comment_id 167114,
///   content 哈哈哈…, is_author 0, author_level 0}]。
///
/// ## 字段映射
/// - 昵称 nickname、头像 avatar、等级 level + level_icon、VIP is_vip == 1、
///   作者本人 is_author == 1、置顶 is_top == 1、正文 content、字数 words_num。
/// - 时间：comment_time 是展示文案（12-11 河南 / 更新于 2024-04 安徽），
///   精确时间戳在 comment_edit_time 与 last_reply_time（秒，常为空）。
/// - 点赞 like_count、回复数 reply_count（无回复时 null）、楼中楼 reply_list[]，
///   楼中楼里 replied.nickname 是「回复了谁」（讨论池条目通常没有）。
/// - 打分 eval_rating：1 好看 / 2 一般 / 3 不好看（全量池有值，讨论池全 null）；
///   与 tag_ids 的 3/4/5 一一对应。
library;

import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;
import 'package:http/http.dart' as http;

/// 七猫评论服务（与书城 api-bc / 正文 api-ks 分开的一台 host）。
const String kQmCommentHost = 'https://api-cmnt.wtzw.com';

/// 签名盐：与 QimaoClient 里那颗一致。
const String kQmSignSalt = 'd3dGiJc651gSQ8w1';

const String _kAppVersion = '73720';

String _s(Object? v) => v == null ? '' : '$v'.trim();

int _i(Object? v) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  return int.tryParse(_s(v)) ?? 0;
}

double _d(Object? v) {
  if (v is num) return v.toDouble();
  return double.tryParse(_s(v)) ?? 0;
}

bool _b(Object? v) {
  final s = _s(v).toLowerCase();
  return s == '1' || s == 'true';
}

Map<String, dynamic> _m(Object? v) =>
    v is Map ? v.map((k, x) => MapEntry('$k', x)) : <String, dynamic>{};

List<dynamic> _l(Object? v) => v is List ? v : const <dynamic>[];

/// 秒级时间戳 → 本地时间；空串 / 0 / 非数字一律 null。
DateTime? _dt(Object? v) {
  final s = _s(v);
  if (s.isEmpty) return null;
  final sec = int.tryParse(s);
  if (sec == null || sec <= 0) return null;
  return DateTime.fromMillisecondsSinceEpoch(sec * 1000);
}

/// 七猫评论接口错误（HTTP 200 也可能带 errors 字段）。
class QimaoReviewException implements Exception {
  const QimaoReviewException(this.message, {this.code = '', this.url = ''});

  final String message;
  final String code;
  final String url;

  @override
  String toString() {
    final c = code.isEmpty ? '' : '(' + code + ')';
    return (url.isEmpty ? '' : url + ' → ') + '七猫书评失败' + c + ': ' + message;
  }
}

/// 楼中楼的一条回复。
class QmReviewReply {
  const QmReviewReply({
    this.uid = '',
    this.nickname = '',
    this.content = '',
    this.repliedTo = '',
    this.isAuthor = false,
  });

  final String uid;
  final String nickname;
  final String content;

  /// 回复了谁（reply_list[i].replied.nickname；多数条目没有）。
  final String repliedTo;
  final bool isAuthor;

  String get displayName => nickname.isEmpty ? '读者' : nickname;

  factory QmReviewReply.fromMap(Map<String, dynamic> j) => QmReviewReply(
    uid: _s(j['uid']),
    nickname: _s(j['nickname']),
    content: _s(j['content']),
    repliedTo: _s(_m(j['replied'])['nickname']),
    isAuthor: _b(j['is_author']),
  );
}

/// 一条书评（讨论池与全量池共用一套字段）。
class QmReview {
  const QmReview({
    this.id = '',
    this.uid = '',
    this.nickname = '',
    this.avatar = '',
    this.level = '',
    this.levelIcon = '',
    this.isVip = false,
    this.isAuthor = false,
    this.isTop = false,
    this.content = '',
    this.time = '',
    this.likes = 0,
    this.replyCount = 0,
    this.rating = 0,
    this.tagIds = const <String>[],
    this.images = const <String>[],
    this.replies = const <QmReviewReply>[],
    this.commentEditTime,
    this.lastReplyTime,
    this.ip = '',
    this.wordsNum = 0,
    this.isLike = false,
  });

  /// comment_id，翻页去重用。
  final String id;
  final String uid;
  final String nickname;
  final String avatar;

  /// 用户等级（服务端给的是字符串，UI 里直接拼 Lv.）
  final String level;
  final String levelIcon;
  final bool isVip;
  final bool isAuthor;
  final bool isTop;
  final String content;

  /// 展示文案：12-11 河南 / 更新于 2024-04 安徽 / 昨天 浙江。
  final String time;
  final int likes;

  /// 回复总数（服务端无回复时给 null，这里归 0）。
  final int replyCount;

  /// eval_rating 原值：1 好看 / 2 一般 / 3 不好看 / 0 未打分。
  /// 讨论池（book-discussion）里恒为 0。
  final double rating;

  /// 命中的标签 id（3 好看 / 4 一般 / 5 不好看 / 8 打赏…）。
  final List<String> tagIds;

  /// 评论配图 URL（接口字段名不稳定，多个候选名都解析）。
  final List<String> images;

  /// 楼中楼：接口首屏给前 3 条。
  final List<QmReviewReply> replies;

  /// comment_edit_time / last_reply_time（秒级时间戳，可能为空）。
  final DateTime? commentEditTime;
  final DateTime? lastReplyTime;

  /// 评论者出口 IP（App 显示的省份来自 time 尾巴）。
  final String ip;
  final int wordsNum;
  final bool isLike;

  bool get hasReplies => replies.isNotEmpty || replyCount > 0;

  /// 打分文字：好看 / 一般 / 不好看；未打分时为空串。
  String get ratingLabel {
    if (rating == 1) return '好看';
    if (rating == 2) return '一般';
    if (rating == 3) return '不好看';
    return '';
  }

  bool get isHot => isTop || likes >= 1000;

  factory QmReview.fromMap(Map<String, dynamic> j) {
    final replies = <QmReviewReply>[];
    for (final e in _l(j['reply_list'])) {
      if (e is Map) replies.add(QmReviewReply.fromMap(_m(e)));
    }
    final rawTags = j['tag_ids'];
    final tagIds = <String>[
      if (rawTags is List)
        for (final e in rawTags)
          if (_s(e).isNotEmpty) _s(e),
    ];
    final images = <String>[];
    for (final k in const <String>[
      'image_urls', 'image_list', 'images', 'img_list',
      'pic_list', 'pictures', 'pics', 'content_images', 'image_url',
    ]) {
      final v = j[k];
      if (v is String && v.trim().isNotEmpty) {
        if (!images.contains(v.trim())) images.add(v.trim());
      } else if (v is List) {
        for (final e in v) {
          if (e is String && e.trim().isNotEmpty) {
            if (!images.contains(e.trim())) images.add(e.trim());
          } else if (e is Map) {
            final u = e['url'] ?? e['src'] ?? e['uri'] ?? e['image_url'] ?? e['imageUrl'];
            if (u is String && u.trim().isNotEmpty && !images.contains(u.trim())) {
              images.add(u.trim());
            }
          }
        }
      }
    }
    return QmReview(
      id: _s(j['comment_id']),
      uid: _s(j['uid']),
      nickname: _s(j['nickname']),
      avatar: _s(j['avatar']),
      level: _s(j['level']),
      levelIcon: _s(j['level_icon']),
      isVip: _b(j['is_vip']),
      isAuthor: _b(j['is_author']),
      isTop: _b(j['is_top']),
      content: _s(j['content']),
      time: _s(j['comment_time']),
      likes: _i(j['like_count']),
      replyCount: _i(j['reply_count']),
      rating: _d(j['eval_rating']),
      tagIds: tagIds,
      images: images,
      replies: replies,
      commentEditTime: _dt(j['comment_edit_time']),
      lastReplyTime: _dt(j['last_reply_time']),
      ip: _s(j['ip']),
      wordsNum: _i(j['words_num']),
      isLike: _b(j['is_like']),
    );
  }
}

/// 评分分布。
class QimaoBookEval {
  const QimaoBookEval({
    this.peopleText = '',
    this.positivePercent = 0,
    this.normalPercent = 0,
    this.negativePercent = 0,
    this.evalType = '',
    this.evaluable = false,
  });

  /// 11.8万人评价（服务端已格式化）。
  final String peopleText;

  /// 0~1 的小数（接口原文 0.71）。
  final double positivePercent;
  final double normalPercent;
  final double negativePercent;
  final String evalType;
  final bool evaluable;

  /// 好评率百分比（四舍五入）。
  int get positiveScore => (positivePercent * 100).round();

  factory QimaoBookEval.fromMap(Map<String, dynamic> j) => QimaoBookEval(
    peopleText: _s(j['eval_people_count']),
    positivePercent: _d(j['positive_percent']),
    normalPercent: _d(j['normal_percent']),
    negativePercent: _d(j['negative_percent']),
    evalType: _s(j['eval_type']),
    evaluable: _b(j['evaluable']),
  );
}

/// 一页书评 + 评分概况。
class QmReviewPage {
  const QmReviewPage({
    this.bookTitle = '',
    this.author = '',
    this.score = 0,
    this.positivePercent = 0,
    this.normalPercent = 0,
    this.negativePercent = 0,
    this.total = 0,
    this.list = const <QmReview>[],
    this.nextId = '',
    this.tags = const <Map<String, String>>[],
    this.hot = const <QmReview>[],
    this.eval = const QimaoBookEval(),
  });

  static const QmReviewPage empty = QmReviewPage();

  final String bookTitle;
  final String author;

  /// 书籍评分（9.0）。
  final double score;
  final double positivePercent;
  final double normalPercent;
  final double negativePercent;

  /// 当前池子的评论总数（讨论池 4680，全量池 16 万）。
  final int total;
  final List<QmReview> list;

  /// 下一页游标；空串表示到底。
  final String nextId;

  /// 筛选标签：{id,name,count}。
  final List<Map<String, String>> tags;

  /// 热门评论（只有全量池首屏有，5 条）。
  final List<QmReview> hot;

  /// 评分分布。
  final QimaoBookEval eval;

  bool get hasMore => nextId.isNotEmpty;
  bool get isEmpty => list.isEmpty;
}

/// 七猫书评接口。
///
/// 用法：
///   final api = QimaoReviewApi.instance;
///   final p1 = await api.list('219542', 1);      // 全量池最新一页（含热门/标签/评分）
///   final p2 = await api.list('219542', 2);      // 第 2 页（游标由第 1 页带出）
///   final dis = await api.fetch('219542');       // 讨论池长评（精华 / 作者说）
///   final ev = await api.evaluates('219542');    // 评分分布
class QimaoReviewApi {
  QimaoReviewApi([http.Client? client]) : _http = client ?? http.Client();

  static final QimaoReviewApi instance = QimaoReviewApi();

  final http.Client _http;

  /// 最近一次请求的 URL / 状态码，探针排查用。
  String lastUrl = '';
  int lastStatus = 0;

  /// 两个池子各自的游标链：key -> {page: 该页之后的 next_id}。
  final Map<String, Map<int, String>> _cursor = <String, Map<int, String>>{};

  /// 跳页时最多补请求 40 页（防手滑打穿接口）。
  static const int maxChainPages = 40;

  // ----------------------------------------------------------------
  // 全量书评池（v2 book-comment）
  // ----------------------------------------------------------------

  /// 首屏：热门 + 最新一页 + 标签 + 评分。
  Future<QmReviewPage> first(String bookId, {String tagId = '1'}) async {
    final data = await _get('/api/v2/book-comment/first', <String, String>{
      'book_id': bookId,
      'tag_id': tagId,
    });
    final timeZone = _m(data['time_zone']);
    final hotZone = _m(data['hot_zone']);
    final book = _m(data['book']);
    final page = QmReviewPage(
      bookTitle: _s(book['title']),
      author: _s(book['author']),
      score: _d(book['score']),
      positivePercent: _d(data['positive_percent']),
      normalPercent: _d(data['normal_percent']),
      negativePercent: _d(data['negative_percent']),
      total: _i(timeZone['comment_count']),
      list: _reviews(timeZone['comment_list']),
      nextId: _s(timeZone['next_id']),
      tags: _tags(data['tag_list']),
      hot: _reviews(hotZone['comment_list']),
      eval: QimaoBookEval.fromMap(data),
    );
    _remember('v2|' + bookId + '|' + tagId + '|1', 1, page.nextId);
    return page;
  }

  /// 用游标翻一页全量池（sort：1 时间倒序 / 2 热度）。
  Future<QmReviewPage> more(
    String bookId, {
    required String cursor,
    String tagId = '1',
    String sort = '1',
  }) async {
    if (cursor.isEmpty) return QmReviewPage.empty;
    final data = await _get('/api/v2/book-comment/more', <String, String>{
      'book_id': bookId,
      'tag_id': tagId,
      'sort': sort,
      'next_id': cursor,
    });
    return QmReviewPage(
      list: _reviews(data['comment_list']),
      nextId: _s(data['next_id']),
      total: _i(data['comment_count']),
      eval: QimaoBookEval.fromMap(data),
    );
  }

  /// 按页码取全量池（page 从 1 开始）。
  ///
  /// 接口是游标制：第 2 页 = 用第 1 页的 next_id。跳页会依次补请求前面的页（有缓存）。
  Future<QmReviewPage> list(
    String bookId,
    int page, {
    String tagId = '1',
    String sort = '1',
  }) async {
    final target = page < 1 ? 1 : page;
    final key = 'v2|' + bookId + '|' + tagId + '|' + sort;
    if (target == 1) return first(bookId, tagId: tagId);
    var cursor = _cursorAt(key, target - 1);
    if (cursor.isEmpty) {
      await _walkV2(bookId, tagId: tagId, sort: sort, upto: target - 1);
      cursor = _cursorAt(key, target - 1);
    }
    if (cursor.isEmpty) return QmReviewPage.empty;
    final res = await more(bookId, cursor: cursor, tagId: tagId, sort: sort);
    _remember(key, target, res.nextId);
    return res;
  }

  /// 评分分布（好评 / 中评 / 差评）。
  Future<QimaoBookEval> evaluates(String bookId, {int page = 1}) async {
    final pn = page < 1 ? 1 : page;
    final data = await _get('/api/v1/comment/book-evaluates', <String, String>{
      'book_id': bookId,
      'page': '$pn',
    });
    return QimaoBookEval.fromMap(data);
  }

  // ----------------------------------------------------------------
  // 长评 / 讨论池（v1 book-discussion）
  // ----------------------------------------------------------------

  /// 讨论池一页（page 由客户端换算成游标；服务端不看 page）。
  ///
  /// tagId：1 全部 / 6 精华 / 11 作者说（各家书的 tag 集合可能不同，
  /// 第一次请求的 tags 字段里有真实 id）。
  Future<QmReviewPage> fetch(
    String bookId, {
    int page = 1,
    String? tagId,
  }) async {
    final id = bookId.trim();
    if (id.isEmpty) throw const QimaoReviewException('缺少七猫书籍 id');
    final tag = tagId == null ? '' : tagId.trim();
    final target = page < 1 ? 1 : page;
    final key = 'disc|' + id + '|' + tag;
    var cursor = target <= 1 ? '' : _cursorAt(key, target - 1);
    if (target > 1 && cursor.isEmpty) {
      await _walkDiscussion(id, tagId: tag, upto: target - 1);
      cursor = _cursorAt(key, target - 1);
    }
    final res = await _fetchDiscussion(id, tagId: tag, cursor: cursor);
    _remember(key, target, res.nextId);
    return res;
  }

  Future<QmReviewPage> _fetchDiscussion(
    String bookId, {
    required String tagId,
    required String cursor,
  }) async {
    final params = <String, String>{'book_id': bookId};
    if (cursor.isNotEmpty) params['next_id'] = cursor;
    if (tagId.isNotEmpty) params['tag_id'] = tagId;
    final data = await _get('/api/v1/comment/book-discussion', params);
    final book = _m(data['book']);
    return QmReviewPage(
      bookTitle: _s(book['title']),
      author: _s(book['author']),
      score: _d(book['score']),
      positivePercent: _d(data['positive_percent']),
      normalPercent: _d(data['normal_percent']),
      negativePercent: _d(data['negative_percent']),
      total: _i(data['discussion_comment_count']),
      list: _reviews(data['comment_list']),
      nextId: _s(data['next_id']),
      tags: _tags(data['tag_list']),
      eval: QimaoBookEval.fromMap(data),
    );
  }

  // ----------------------------------------------------------------
  // 游标链
  // ----------------------------------------------------------------

  String _cursorAt(String key, int page) {
    if (page < 1) return '';
    return _cursor[key]?[page] ?? '';
  }

  void _remember(String key, int page, String cursor) {
    if (cursor.isEmpty && page <= 1) return;
    final chain = _cursor.putIfAbsent(key, () => <int, String>{});
    chain[page] = cursor;
  }

  Future<void> _walkV2(
    String bookId, {
    required String tagId,
    required String sort,
    required int upto,
  }) async {
    final key = 'v2|' + bookId + '|' + tagId + '|' + sort;
    final limit = upto > maxChainPages ? maxChainPages : upto;
    var page = await first(bookId, tagId: tagId);
    // first() 的缓存 key 固定按 sort=1 记；这里补记当前 sort 的第 1 页游标，
    // 否则 sort=2 时 list(page:2) 找不到第 1 页游标会返回空页。
    _remember(key, 1, page.nextId);
    var no = 1;
    while (no < limit && page.nextId.isNotEmpty) {
      page = await more(bookId, cursor: page.nextId, tagId: tagId, sort: sort);
      no += 1;
      _remember(key, no, page.nextId);
    }
  }

  Future<void> _walkDiscussion(
    String bookId, {
    required String tagId,
    required int upto,
  }) async {
    final key = 'disc|' + bookId + '|' + tagId;
    final limit = upto > maxChainPages ? maxChainPages : upto;
    var page = await _fetchDiscussion(bookId, tagId: tagId, cursor: '');
    _remember(key, 1, page.nextId);
    var no = 1;
    while (no < limit && page.nextId.isNotEmpty) {
      page = await _fetchDiscussion(bookId, tagId: tagId, cursor: page.nextId);
      no += 1;
      _remember(key, no, page.nextId);
    }
  }

  // ----------------------------------------------------------------
  // HTTP + 签名
  // ----------------------------------------------------------------

  Future<Map<String, dynamic>> _get(
    String path,
    Map<String, String> params,
  ) async {
    final uri = Uri.parse(kQmCommentHost + path).replace(
      queryParameters: signParams(params),
    );
    lastUrl = uri.toString();
    final res = await _http
        .get(uri, headers: buildHeaders())
        .timeout(const Duration(seconds: 16));
    lastStatus = res.statusCode;
    if (res.statusCode >= 400) {
      throw QimaoReviewException(
        'HTTP ' + res.statusCode.toString(),
        code: res.statusCode.toString(),
        url: uri.toString(),
      );
    }
    final decoded = jsonDecode(utf8.decode(res.bodyBytes));
    if (decoded is! Map) {
      throw QimaoReviewException('返回不是 JSON 对象', url: uri.toString());
    }
    final root = _m(decoded);
    final errors = _m(root['errors']);
    if (errors.isNotEmpty) {
      final title = _s(errors['title']);
      throw QimaoReviewException(
        title.isEmpty ? _s(errors['details']) : title,
        code: _s(errors['code']),
        url: uri.toString(),
      );
    }
    final code = root['code'];
    if (code != null && code != 0 && code != '0') {
      throw QimaoReviewException(
        _s(root['message']),
        code: _s(code),
        url: uri.toString(),
      );
    }
    return _m(root['data']);
  }

  /// query 签名：按键名升序拼 k=v（无分隔符）+ 盐。
  static Map<String, String> signParams(Map<String, String> params) {
    final keys = params.keys.toList()..sort();
    final parts = <String>[for (final k in keys) k + '=' + params[k]!];
    final raw = parts.join() + kQmSignSalt;
    return <String, String>{
      ...params,
      'sign': crypto.md5.convert(utf8.encode(raw)).toString(),
    };
  }

  /// 请求头：固定 8 个字段参与签名，再补 sign 与 UA。
  static Map<String, String> buildHeaders() {
    final headers = <String, String>{
      'AUTHORIZATION': '',
      'app-version': _kAppVersion,
      'application-id': 'com.****.reader',
      'channel': 'unknown',
      'net-env': '1',
      'platform': 'android',
      'qm-params': '',
      'reg': '0',
    };
    final keys = headers.keys.toList()..sort();
    final parts = <String>[for (final k in keys) k + '=' + headers[k]!];
    final raw = parts.join() + kQmSignSalt;
    headers['sign'] = crypto.md5.convert(utf8.encode(raw)).toString();
    headers['User-Agent'] = 'okhttp/3.12.0';
    return headers;
  }
}

List<QmReview> _reviews(Object? raw) => <QmReview>[
  for (final e in _l(raw))
    if (_s(_m(e)['comment_id']).isNotEmpty) QmReview.fromMap(_m(e)),
];

List<Map<String, String>> _tags(Object? raw) => <Map<String, String>>[
  for (final e in _l(raw))
    if (e is Map)
      <String, String>{
        'id': _s(_m(e)['id']),
        'name': _s(_m(e)['name']),
        'count': _s(_m(e)['count']),
      },
];
