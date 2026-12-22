/// 读者书评（原生展示）：把「这本书在各平台读者嘴里的样子」做成一屏。
///
/// 现状：免登录、可稳定读到的只有人人书库一家（`/v1/rating` + `/v1/comments`，
/// 见 `lib/data/renren_api.dart`）。番茄 / 七猫的评论接口都要 App 签名，
/// 起点要登录，微信读书要 Cookie —— 那些接进来是另一个工程，所以这里把
/// **平台**做成一层可扩展的壳：以后加一家只需要多一个 `_loadXxx`。
///
/// 关键设计：详情页手里只有 `Book`（可能来自番茄、七猫、任何规则源），
/// 没有人人书库的 bookId。所以服务自己按「书名 + 作者」反查 id，命中才
/// 显示书评；查不到就返回 null，详情页那块直接不出现（不留空壳）。
library;

import 'book_query.dart';
import 'models.dart';
import 'renren_api.dart';

/// 一条回复（人人书库是两层：主楼 + 楼中楼）。
class BookReply {
  const BookReply({
    required this.name,
    required this.text,
    this.toName = '',
    this.time = '',
  });

  final String name;
  final String text;
  final String toName;
  final String time;

  String get displayName => name.isEmpty ? '读者' : name;

  static BookReply? fromMap(Map<String, dynamic> m) {
    final text = '${m['say'] ?? ''}'.trim();
    if (text.isEmpty) return null;
    return BookReply(
      name: _nameOf(m),
      text: text,
      toName: '${m['reply_to_name'] ?? ''}'.trim(),
      time: _timeOf(m),
    );
  }
}

/// 一条书评。
class BookReview {
  const BookReview({
    required this.id,
    required this.name,
    required this.text,
    required this.time,
    this.avatar = '',
    this.level = '',
    this.levelColor = 0,
    this.likes = 0,
    this.star = 0,
    this.vip = false,
    this.replies = const <BookReply>[],
  });

  final String id;
  final String name;
  final String text;
  final String time;
  final String avatar;

  /// 站内等级名（炼气 / 筑基 / 金丹 / 元婴…），人人书库用户的「牌子」。
  final String level;
  final int levelColor;
  final int likes;

  /// 打分（0 = 只评论没打分）。
  final int star;
  final bool vip;
  final List<BookReply> replies;

  String get displayName => name.isEmpty ? '读者' : name;

  bool get hasLevel => level.isNotEmpty;

  static BookReview? fromMap(Map<String, dynamic> m) {
    final text = '${m['say'] ?? ''}'.trim();
    if (text.isEmpty) return null;
    final rawReplies = m['replies'];
    return BookReview(
      id: '${m['id'] ?? ''}',
      name: _nameOf(m),
      text: text,
      time: _timeOf(m),
      avatar: '${m['avatar'] ?? ''}',
      level: '${m['title_name'] ?? ''}'.trim(),
      levelColor: _colorOf('${m['title_color'] ?? ''}'),
      likes: (m['like_count'] as num?)?.toInt() ?? 0,
      star: (m['star'] as num?)?.toInt() ?? 0,
      vip: m['is_vip'] == true,
      replies: [
        for (final e in (rawReplies is List ? rawReplies : const <Object?>[]))
          if (e is Map<String, dynamic>)
            if (BookReply.fromMap(e) case final r?) r,
      ],
    );
  }
}

/// 一本书在某平台的评论包（第一页 + 翻页游标）。
class ReviewBundle {
  const ReviewBundle({
    required this.platform,
    required this.bookId,
    required this.matchedTitle,
    required this.list,
    this.score = 0,
    this.scoreCount = 0,
    this.total = 0,
    this.page = 1,
    this.hasMore = false,
    this.sameAuthor = true,
  });

  final String platform;
  final int bookId;

  /// 反查命中的书名（详情页上那句「已匹配到人人书库《xxx》」用它）。
  final String matchedTitle;

  /// 满分 10 的均分；0 表示还没有人打分。
  final double score;
  final int scoreCount;
  final List<BookReview> list;
  final int total;
  final int page;
  final bool hasMore;

  /// 作者也对得上（false 说明只是同名书，界面会提示一句）。
  final bool sameAuthor;

  bool get isEmpty => list.isEmpty;

  ReviewBundle copyWith({required List<BookReview> list, int? page, bool? hasMore}) {
    return ReviewBundle(
      platform: platform,
      bookId: bookId,
      matchedTitle: matchedTitle,
      list: list,
      score: score,
      scoreCount: scoreCount,
      total: total,
      page: page ?? this.page,
      hasMore: hasMore ?? this.hasMore,
      sameAuthor: sameAuthor,
    );
  }
}

/// 书评服务：按书名反查平台 id → 拉评分 + 第一页评论 → 内存缓存。
///
/// 缓存两层：`_idOf` 记住「书名|作者 → 平台 bookId」；`_bundles` 记住整包。
/// 都是内存级（重启即失效），因为评论是活的，没必要落盘占空间。
class BookReviewService {
  BookReviewService._();

  static final BookReviewService instance = BookReviewService._();

  static const Duration _ttl = Duration(minutes: 10);

  final Map<String, int> _idOf = <String, int>{};
  final Map<String, String> _titleOf = <String, String>{};
  final Map<String, _Cache> _bundles = <String, _Cache>{};
  final Map<String, Future<ReviewBundle?>> _inflight =
      <String, Future<ReviewBundle?>>{};

  /// 详情页用：命中就返回整包（含评分），没这本就 null（那块不渲染）。
  Future<ReviewBundle?> load(Book book, {bool force = false}) {
    final key = _keyOf(book);
    if (key.isEmpty) return Future<ReviewBundle?>.value(null);
    final hit = _bundles[key];
    if (!force && hit != null && !hit.stale) {
      return Future<ReviewBundle?>.value(hit.bundle);
    }
    final running = _inflight[key];
    if (running != null) return running;
    final task = _load(book, key).whenComplete(() => _inflight.remove(key));
    _inflight[key] = task;
    return task;
  }

  /// 翻页：只追加评论，评分与 total 沿用第一包。
  Future<ReviewBundle> more(ReviewBundle bundle) async {
    final page = await RenrenApi.instance.comments(bundle.bookId, page: bundle.page + 1);
    final list = <BookReview>[
      ...bundle.list,
      for (final m in page.list)
        if (BookReview.fromMap(m) case final r?) r,
    ];
    final merged = bundle.copyWith(
      list: list,
      page: page.page,
      hasMore: page.hasMore,
    );
    // 详情页 load() 的缓存键是「归一化书名|作者」，而这里手里只有
    // bookId + matchedTitle，拼出来的 key 对不上；以前写进去后重新打开
    // 详情页仍命中第一页缓存，翻页结果丢失。改为按 bookId 更新所有别名。
    var updated = false;
    for (final e in _bundles.entries.toList()) {
      if (e.value.bundle.bookId == bundle.bookId) {
        _bundles[e.key] = _Cache(merged);
        updated = true;
      }
    }
    if (!updated) {
      _bundles[_keyOfId(bundle.bookId, bundle.matchedTitle)] = _Cache(merged);
    }
    return merged;
  }

  Future<ReviewBundle?> _load(Book book, String key) async {
    try {
      final id = _idOf[key] ?? await _resolveId(book, key);
      if (id == null || id <= 0) return null;
      // 评分与评论并行；评分挂了不影响评论（很多书没人打分）。
      final ratingTask = RenrenApi.instance
          .rating(id)
          .catchError((Object _) => <String, dynamic>{});
      final page = await RenrenApi.instance.comments(id);
      final rating = await ratingTask;
      final list = <BookReview>[
        for (final m in page.list)
          if (BookReview.fromMap(m) case final r?) r,
      ];
      final bundle = ReviewBundle(
        platform: '人人书库',
        bookId: id,
        matchedTitle: _titleOf[key] ?? book.name,
        list: list,
        score: _scoreOf(rating['avg_score']),
        scoreCount: (rating['count'] as num?)?.toInt() ?? 0,
        total: page.total > 0 ? page.total : list.length,
        page: page.page,
        hasMore: page.hasMore,
        sameAuthor: _sameAuthor[key] ?? true,
      );
      _bundles[key] = _Cache(bundle);
      return bundle;
    } catch (_) {
      // 网络 / 签名 / 平台侧任何异常都当成「这家暂时没有」，不给详情页添错。
      return null;
    }
  }

  /// 按书名反查人人书库的 bookId。q 至少 2 字（单字服务端直接空）。
  Future<int?> _resolveId(Book book, String key) async {
    final want = normalizeBookText(book.name).trim();
    if (want.length < 2) return null;
    final wantAuthor = normalizeBookText(book.author).trim();
    final hits = await RenrenApi.instance.search(want, type: 'title');
    int? loose;
    for (final m in hits) {
      final id = (m['id'] as num?)?.toInt() ?? 0;
      if (id <= 0) continue;
      final title = normalizeBookText('${m['title'] ?? ''}').trim();
      if (title != want) continue;
      final author = normalizeBookText('${m['author'] ?? ''}').trim();
      final same = wantAuthor.isEmpty || author.isEmpty || author == wantAuthor;
      if (same) {
        _idOf[key] = id;
        _titleOf[key] = title;
        _sameAuthor[key] = true;
        return id;
      }
      loose ??= id;
    }
    if (loose != null) {
      // 书名一模一样但作者对不上：仍然给评论，界面会标注「同名书」。
      _idOf[key] = loose;
      _titleOf[key] = want;
      _sameAuthor[key] = false;
      return loose;
    }
    return null;
  }

  final Map<String, bool> _sameAuthor = <String, bool>{};

  static String _keyOf(Book b) {
    final name = normalizeBookText(b.name).trim();
    if (name.isEmpty) return '';
    final author = normalizeBookText(b.author).trim();
    return '$name|$author';
  }

  static String _keyOfId(int id, String title) => '$title|';
}

class _Cache {
  _Cache(this.bundle) : at = DateTime.now();
  final ReviewBundle bundle;
  final DateTime at;
  bool get stale =>
      DateTime.now().difference(at) > BookReviewService._ttl;
}

String _nameOf(Map<String, dynamic> m) {
  final nick = '${m['name'] ?? ''}'.trim();
  if (nick.isNotEmpty) return nick;
  final uname = '${m['uname'] ?? ''}'.trim();
  if (uname.isNotEmpty) return uname;
  return '读者';
}

/// `2026-12-14 19:21:44` → `12-14`（卡片上只放月日，省宽度）。
String _timeOf(Map<String, dynamic> m) {
  final raw = '${m['addtime'] ?? ''}'.trim();
  if (raw.length >= 10) return raw.substring(5, 10);
  return raw;
}

int _colorOf(String hex) {
  final s = hex.replaceFirst('#', '');
  if (s.length != 6) return 0;
  return int.tryParse('ff$s', radix: 16) ?? 0;
}

double _scoreOf(Object? raw) {
  if (raw is num) return raw.toDouble();
  return double.tryParse('${raw ?? ''}') ?? 0;
}
