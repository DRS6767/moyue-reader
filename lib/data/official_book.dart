/// 正版书信息匹配：给第三方/盗版书源的详情页补一份「正版资料卡」。
///
/// 只按书名 + 作者做严格匹配，不猜、不模糊替换；匹配不到就安静地不显示。
/// 复用番茄 / 七猫 / 人人书库的公开搜索接口，不改变当前书的阅读来源。
library;

import 'dart:async';

import 'dejian_client.dart';
import 'fanqie_client.dart';
import 'models.dart';
import 'qimao_client.dart';
import 'renren_api.dart';
import 'review_models.dart';

enum OfficialPlatform {
  fanqie('番茄小说', kFanqieSourceUrl),
  qimao('七猫免费小说', kQimaoSourceUrl),
  renren('人人书库', kRenrenBookSourceUrl),
  dejian('得间免费小说', officialDejianSourceUrl);

  const OfficialPlatform(this.label, this.sourceUrl);

  final String label;
  final String sourceUrl;
}

class OfficialBookMatch {
  const OfficialBookMatch({
    required this.platform,
    required this.book,
    required this.sameAuthor,
    this.reviews = const <UnifiedReview>[],
    this.reviewScore = 0,
    this.reviewCount = 0,
  });

  final OfficialPlatform platform;
  final Book book;

  /// 平台返回的现成书评（目前只有得间详情内嵌评论）。
  final List<UnifiedReview> reviews;
  final double reviewScore;
  final int reviewCount;

  /// 作者是否也对得上；书名命中但作者缺失时仍为 true（界面不额外提示）。
  final bool sameAuthor;
}

/// 当前书是否已经来自受支持的正版平台。
bool isOfficialPlatformBook(Book book) {
  final src = book.sourceUrl.trim();
  if (src == kFanqieSourceUrl ||
      src == kQimaoSourceUrl ||
      src == kRenrenBookSourceUrl) {
    return true;
  }
  final url = book.bookUrl;
  return url.contains('fanqienovel.com') ||
      url.contains('qimao.com') ||
      url.contains('renrenapi.com');
}

class OfficialBookService {
  OfficialBookService._();

  static final OfficialBookService instance = OfficialBookService._();

  final Map<String, Future<OfficialBookMatch?>> _cache = {};
  FanqieRepository? _fanqie;
  QimaoRepository? _qimao;
  DejianClient? _dejian;

  static final RegExp _kTitlePunctRe = RegExp(
    '[\\s\\u3000·•:：\\-—–_()（）\\[\\]【】《》「」『』!！?？,，.。~～"“”‘’]',
  );
  static final RegExp _kWsRe = RegExp(r'\s+');
  static final RegExp _kAuthorSuffixRe = RegExp(r'(作者|著|编)$');

  /// 归一化书名：去空白、标点与常见书名号/括号，统一小写。
  static String normalizeTitle(String raw) {
    return raw.trim().toLowerCase().replaceAll(_kTitlePunctRe, '');
  }

  /// 归一化作者：去空白、末尾「著/作者」，统一小写。
  static String normalizeAuthor(String raw) {
    var s = raw.trim().toLowerCase().replaceAll(_kWsRe, '');
    s = s.replaceAll(_kAuthorSuffixRe, '');
    return s;
  }

  static bool _authorMatches(String a, String b) {
    final x = normalizeAuthor(a);
    final y = normalizeAuthor(b);
    if (x.isEmpty || y.isEmpty) return true;
    if (x == y) return true;
    // 盗版站作者栏偶尔带「[完结]」「（精校版）」之类后缀，允许包含关系。
    return x.contains(y) || y.contains(x);
  }

  /// 为任意书查正版资料。已经来自正版平台、或本地/漫画书直接返回 null。
  Future<OfficialBookMatch?> lookup(Book book) {
    if (book.isLocal || book.isComic) return Future.value(null);
    if (isOfficialPlatformBook(book)) return Future.value(null);
    final titleKey = normalizeTitle(book.name);
    if (titleKey.isEmpty) return Future.value(null);
    final key = '$titleKey|${normalizeAuthor(book.author)}';
    return _cache.putIfAbsent(key, () => _lookup(book));
  }

  Future<OfficialBookMatch?> _lookup(Book book) async {
    final title = book.name.trim();
    final keyword = title.length < 2 && book.author.trim().isEmpty
        ? title
        : title;
    final results = await Future.wait<List<Book>>([
      _safe(
        () => (_fanqie ??= FanqieRepository(FanqieClient())).search(keyword),
      ),
      _safe(
        () => (_qimao ??= QimaoRepository(QimaoClient())).search(keyword),
      ),
      _safe(() => _searchRenren(keyword)),
      _safe(
        () => (_dejian ??= DejianClient()).search(keyword),
      ),
    ]);
    final targetTitle = normalizeTitle(book.name);
    if (targetTitle.isEmpty) return null;
    final targetAuthor = book.author.trim();
    OfficialBookMatch? fallback;
    for (var i = 0; i < results.length; i++) {
      final platform = OfficialPlatform.values[i];
      for (final candidate in results[i]) {
        if (normalizeTitle(candidate.name) != targetTitle) continue;
        final sameAuthor = _authorMatches(targetAuthor, candidate.author);
        if (!sameAuthor) {
          fallback ??= OfficialBookMatch(
            platform: platform,
            book: candidate,
            sameAuthor: false,
          );
          continue;
        }
        return _finalize(
          OfficialBookMatch(
            platform: platform,
            book: candidate,
            sameAuthor: true,
          ),
        );
      }
    }
    return fallback == null ? null : await _finalize(fallback);
  }

  /// 得间匹配成功后补拉详情：十心评分 + 人气 + 详情内嵌书评。
  Future<OfficialBookMatch> _finalize(OfficialBookMatch m) async {
    if (m.platform != OfficialPlatform.dejian) return m;
    final id = m.book.bookUrl.split('/').last;
    if (id.isEmpty) return m;
    try {
      final d = await (_dejian ??= DejianClient()).detail(id);
      final reviews = <UnifiedReview>[
        for (var i = 0; i < d.comments.length; i++)
          UnifiedReview(
            id: 'dj:${m.book.bookUrl}:$i',
            platform: ReviewPlatform.other,
            user: d.comments[i].nick,
            content: d.comments[i].content,
            time: d.comments[i].time,
            likes: d.comments[i].likeNum,
            rating: d.comments[i].vote * 2,
          ),
      ];
      final b = Book(
        name: d.name.isEmpty ? m.book.name : d.name,
        author: d.author.isEmpty ? m.book.author : d.author,
        coverUrl: d.cover.isEmpty ? m.book.coverUrl : d.cover,
        intro: d.intro.isEmpty ? m.book.intro : d.intro,
        kind: d.tags.take(2).join(' '),
        status: d.complete,
        rating: d.rating > 0 ? d.rating.toStringAsFixed(1) : m.book.rating,
        heat: d.scoreMark,
        tags: d.tags.join(','),
        wordCount: d.wordCount,
        lastChapter: d.latestChapter.isEmpty ? m.book.lastChapter : d.latestChapter,
        bookUrl: m.book.bookUrl,
        sourceUrl: officialDejianSourceUrl,
        sourceName: '得间免费小说',
      );
      return OfficialBookMatch(
        platform: m.platform,
        book: b,
        sameAuthor: m.sameAuthor,
        reviews: reviews,
        reviewScore: d.rating,
        reviewCount: d.voteNum,
      );
    } catch (_) {
      return m;
    }
  }

  Future<List<Book>> _searchRenren(String keyword) async {
    if (keyword.trim().length < 2) return const [];
    final list = await RenrenApi.instance.search(keyword);
    final out = <Book>[];
    for (final j in list) {
      final id = (j['book_id'] as num?)?.toInt() ?? 0;
      final name = '${j['title'] ?? ''}'.trim();
      if (id <= 0 || name.isEmpty) continue;
      out.add(
        Book(
          name: name,
          author: '${j['author'] ?? ''}'.trim(),
          coverUrl: '${j['cover'] ?? ''}'.trim(),
          intro: '${j['intro'] ?? ''}'.trim(),
          lastChapter: '${j['last_chapter'] ?? ''}'.trim(),
          status: j['is_finished'] == true ? '完结' : '连载中',
          wordCount: '${j['word_count_text'] ?? ''}'.trim(),
          bookUrl: RenrenApi.bookUrl(id),
          sourceUrl: kRenrenBookSourceUrl,
          sourceName: '人人书库',
        ),
      );
    }
    return out;
  }

  Future<List<Book>> _safe(Future<List<Book>> Function() run) async {
    try {
      return await run().timeout(const Duration(seconds: 9));
    } catch (_) {
      return const [];
    }
  }
}
