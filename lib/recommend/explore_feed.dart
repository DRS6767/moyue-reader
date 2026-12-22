/// 探索页的**分类分区聚合**：同一个分类下把多家书源的书混排在一起。
///
/// 旧版探索页只有「小说 / 漫画」两块，各 24 本，来源随机打散；用户要的是
/// 「跟其他书源在探索页面进行分类」「集体的书源一起分类，分类 什么什么 什么」
/// —— 像书城那样按玄幻 / 都市 / 言情 … 分区，每个分区里都是**多家书源聚合**
/// 出来的书，封面直接铺成网格。漫画同样按分类分区。
///
/// 数据流：
///   · 小说分区：每个分区挑 [kNovelSourcesPerSection] 个正规平台源，各搜
///     一次分类词，每源最多取 [kPerSourceNovel] 本，再按「各家第 1 本、
///     各家第 2 本…」交错排列 —— 这样一屏 6 本里必然来自好几家源，
///     聚合感是排出来的，不是碰出来的；
///   · 漫画分区：洗牌图源取 [kMangaSourcesPerSection] 个，同样交错；
///   · 每条都过 [recommendAllowed] / [looksAdultContent]：正规站 + 非成人 +
///     有封面，老规矩不变。
///
/// 源的选择带轮转：书籍源里**有排序权重的（人人书库 / 番茄 / 七猫）固定在
/// 前面**（这正是「搜索顺序提前」的落点），其余源每轮洗牌 —— 所以同一分类
/// 换个批次就是另一批平台。
///
/// 缓存：files/explore_feed.json，[kExploreTtl] 一轮；冷启动先出旧数据，
/// 后台换新，不挡首屏。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../core/atomic_io.dart';
import '../data/adult_gate.dart';
import '../data/book_query.dart';
import '../data/models.dart';
import '../data/source_repo.dart';
import '../manga/manga_models.dart';
import '../manga/manga_repository.dart';
import '../manga/manga_source.dart';
import '../manga/manga_rating.dart';
import 'content_gate.dart';
import 'recommend_repo.dart';

/// 一个分区凑多少本（横向画廊一屏 6 本，两屏 12 本）。
const int kSectionTarget = 12;

/// 一个小说分区摸几个源。4 源 x 每源 3 本 = 12 本，正好凑满一屏两页。
const int kNovelSourcesPerSection = 6;

/// 每个小说源在分区里最多占几本（防止一家刷屏）。
const int kPerSourceNovel = 2;

/// 一个漫画分区摸几个图源。
const int kMangaSourcesPerSection = 4;

/// 每个图源在分区里最多占几本。
const int kPerSourceManga = 3;

/// 同时加载几个分区。太高 → 首屏几十个并发请求，慢且容易撞限流；
/// 太低 → 分区一块一块慢慢冒。
const int kSectionConcurrency = 3;

/// 一轮缓存多久。12 小时：早上出门和晚上回家看到的是两批，但不会每开一次
/// App 就把 50 多个源重跑一遍。
const Duration kExploreTtl = Duration(hours: 12);

/// 单个源一次搜索的超时。慢源不能拖住整个分区。
const Duration kSectionSearchTimeout = Duration(seconds: 12);

/// 一个分区的静态规格：标题 + 搜索词 + 是小说还是漫画。
class ExploreSpec {
  const ExploreSpec(this.title, this.keyword, {this.manga = false});

  final String title;
  final String keyword;
  final bool manga;

  /// 稳定标识，同时用于缓存 key 与 Hero tag 前缀。
  /// 小说与漫画会用同一个关键词（玄幻 / 悬疑），所以必须带类别前缀。
  String get key => '${manga ? 'comic' : 'novel'}:$keyword';

  String get kindLabel => manga ? '漫画' : '小说';
}

/// 分区顺序就是页面顺序：小说 / 漫画**交错**排。
///
/// 不把 8 个小说分类排完再排漫画 —— 那样首页往下滑半屏全是小说，用户
/// 要的「漫画也一起分类」就变成第二屏的一个附录。
const List<ExploreSpec> kExploreSpecs = <ExploreSpec>[
  ExploreSpec('玄幻', '玄幻'),
  ExploreSpec('热血', '热血', manga: true),
  ExploreSpec('都市', '都市'),
  ExploreSpec('言情', '言情'),
  ExploreSpec('恋爱', '恋爱', manga: true),
  ExploreSpec('悬疑', '悬疑'),
  ExploreSpec('科幻', '科幻'),
  ExploreSpec('奇幻', '奇幻', manga: true),
  ExploreSpec('历史', '历史'),
  ExploreSpec('仙侠', '仙侠'),
  ExploreSpec('校园', '校园', manga: true),
  ExploreSpec('游戏', '网游'),
  ExploreSpec('治愈', '治愈', manga: true),
];

/// 一个分区的运行态：内容 + 加载状态。
class ExploreSection {
  ExploreSection(this.spec);

  final ExploreSpec spec;

  List<RecommendCard> items = const [];
  bool loading = false;
  String? error;

  String get key => spec.key;
  String get title => spec.title;
  bool get isManga => spec.manga;
  int get count => items.length;
  bool get isEmpty => items.isEmpty;

  /// 这个分区里有几家源（卡片上标了来源，这里给一句话摘要）。
  int get sourceCount {
    final names = <String>{};
    for (final c in items) {
      final n = c.isManga ? c.sourceId : c.book!.sourceName;
      if (n.trim().isNotEmpty) names.add(n.trim());
    }
    return names.length;
  }
}

/// 分区聚合与缓存。
class ExploreFeed extends ChangeNotifier {
  ExploreFeed({
    required SourceRepo repo,
    required MangaRepository mangaRepo,
    Random? random,
  }) : _repo = repo,
       _mangaRepo = mangaRepo,
       _random = random ?? Random();

  final SourceRepo _repo;
  final MangaRepository _mangaRepo;
  final Random _random;

  final List<ExploreSection> sections = <ExploreSection>[
    for (final s in kExploreSpecs) ExploreSection(s),
  ];

  File? _file;
  int _updatedAt = 0;
  bool _loading = false;
  bool _refreshing = false;
  bool _disposed = false;

  DateTime? get updatedAt => _updatedAt == 0
      ? null
      : DateTime.fromMillisecondsSinceEpoch(_updatedAt);

  bool get loading => _loading;

  /// 有 worker 正在跑（与单区块的 [ExploreSection.loading] 区分）：
  /// 顶部「换一批」按这个灰掉，避免连点排队。
  bool get refreshing => _refreshing;

  /// 所有分区加起来的本数。
  int get total => sections.fold(0, (sum, s) => sum + s.count);

  bool get isEmpty => total == 0;

  bool get isStale =>
      _updatedAt == 0 ||
      DateTime.now().millisecondsSinceEpoch - _updatedAt >
          kExploreTtl.inMilliseconds;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  Future<void> init(Directory dir) async {
    _file = File('${dir.path}/explore_feed.json');
    await _restore();
  }

  /// 过期 / 空才真拉；否则什么都不做。
  Future<void> ensureFresh({bool force = false}) async {
    if (!force && !isStale && !isEmpty) return;
    await refreshAll();
  }

  /// 全部重拉：分区按 [kSectionConcurrency] 并发，每块好了就通知一次。
  Future<void> refreshAll() async {
    if (_refreshing) return;
    _refreshing = true;
    _loading = isEmpty;
    for (final s in sections) {
      s.loading = true;
      s.error = null;
    }
    _notify();
    final queue = List<ExploreSection>.of(sections);
    Future<void> worker() async {
      while (queue.isNotEmpty) {
        final s = queue.removeAt(0);
        await _loadOne(s);
      }
    }

    try {
      await Future.wait(<Future<void>>[
        for (var i = 0; i < kSectionConcurrency; i++) worker(),
      ]);
      _updatedAt = DateTime.now().millisecondsSinceEpoch;
      await _persist();
    } finally {
      _refreshing = false;
      _loading = false;
      for (final s in sections) {
        s.loading = false;
      }
      _notify();
    }
  }

  /// 只重拉一个分区（分区标题旁那个刷新胶囊）。
  Future<void> refreshSection(String key) async {
    final s = sections.firstWhere(
      (x) => x.key == key,
      orElse: () => sections.first,
    );
    if (s.loading) return;
    await _loadOne(s);
    await _persist();
  }

  Future<void> _loadOne(ExploreSection s) async {
    s.loading = true;
    s.error = null;
    _notify();
    try {
      final cards = s.isManga
          ? await _loadManga(s.spec.keyword)
          : await _loadNovel(s.spec.keyword);
      if (cards.isNotEmpty) {
        s.items = cards;
        s.error = null;
      } else {
        s.error = '这一块暂时没拿到';
      }
    } catch (e) {
      s.error = '加载失败：$e';
    } finally {
      s.loading = false;
      _notify();
    }
  }

  // ---------------- 小说分区 ----------------

  /// 挑这一轮要摸的书源。
  ///
  /// **有排序权重的源固定在最前**（人人书库 1200 > 番茄 1000 > 七猫 900，
  /// 见 [SourceRepo.sourceWeights]）—— 这就是「人人书库的搜索顺序提前」在
  /// 探索页的落点：每个分区里第一本永远优先来自这几家，其余位置再轮转。
  /// 剩下的源每轮洗牌，所以「玄幻」和「都市」两家分区里的中小平台不是同一批。
  int _novelPickSeq = 0;

  List<BookSource> _pickNovelSources() {
    final legit = _repo.enabled
        .where(
          (s) =>
              !s.isAdult && isLegitPlatform(s.url, sourceName: s.name),
        )
        .toList();
    if (legit.isEmpty) return const <BookSource>[];
    final ranked = <BookSource>[];
    final rest = <BookSource>[];
    for (final s in legit) {
      if (SourceRepo.weightOfSource(s.url) > 0) {
        ranked.add(s);
      } else {
        rest.add(s);
      }
    }
    ranked.sort(
      (a, b) => SourceRepo.weightOfSource(
        b.url,
      ).compareTo(SourceRepo.weightOfSource(a.url)),
    );
    // 除番茄/七猫/人人书库之外的中小平台也必须有位置：固定权重源占满前排，
    // 其余平台按名称稳定排序后**轮转取用** —— 每个分区换一批平台，
    // 而不是每次 shuffle 随机到同一两家。
    rest.sort((a, b) => a.name.compareTo(b.name));
    final need = kNovelSourcesPerSection - ranked.length;
    final pickedRest = <BookSource>[];
    if (rest.isNotEmpty && need > 0) {
      final start = (_novelPickSeq * need) % rest.length;
      for (var i = 0; i < need && i < rest.length; i++) {
        pickedRest.add(rest[(start + i) % rest.length]);
      }
      _novelPickSeq++;
    }
    return <BookSource>[...ranked, ...pickedRest].take(kNovelSourcesPerSection).toList();
  }

  Future<List<RecommendCard>> _loadNovel(String keyword) async {
    final srcs = _pickNovelSources();
    if (srcs.isEmpty) return const <RecommendCard>[];
    final buckets = await Future.wait(<Future<List<Book>>>[
      for (final s in srcs) _searchOne(s, keyword),
    ]);
    return _weave(
      buckets,
      rows: kPerSourceNovel,
      toCard: (b) => RecommendCard.book(b),
      idOf: (c) => '${c.book!.sourceUrl}|${c.book!.bookUrl}',
      titleOf: (c) =>
          '${normalizeBookText(c.title)}|${normalizeBookText(c.author)}',
    );
  }

  Future<List<Book>> _searchOne(BookSource src, String keyword) async {
    try {
      final list = await _repo
          .searchOne(src, keyword)
          .timeout(kSectionSearchTimeout);
      final out = <Book>[];
      for (final b in list) {
        if (out.length >= kPerSourceNovel) break;
        if (!recommendAllowed(b, sourceUrl: src.url, sourceName: src.name)) {
          continue;
        }
        out.add(b);
      }
      return out;
    } catch (_) {
      return const <Book>[];
    }
  }

  // ---------------- 漫画分区 ----------------

  List<MangaSource> _pickMangaSources() {
    final all =
        _mangaRepo.sources.values
            .where(
              (s) =>
                  s.canSearch &&
                  s.id != 'mangadex' &&
                  s.id != 'jmdw' &&
                  s.ageRating == MangaAgeRating.general &&
                  !s.name.contains('禁漫'),
            )
            .toList()
          ..shuffle(_random);
    return all.take(kMangaSourcesPerSection).toList();
  }

  Future<List<RecommendCard>> _loadManga(String keyword) async {
    final srcs = _pickMangaSources();
    if (srcs.isEmpty) return const <RecommendCard>[];
    final buckets = await Future.wait(<Future<List<MangaBrief>>>[
      for (final s in srcs) _searchManga(s, keyword),
    ]);
    return _weave(
      buckets,
      rows: kPerSourceManga,
      toCard: (b) => RecommendCard.manga(b),
      idOf: (c) => '${c.brief!.sourceId}:${c.brief!.id}',
      titleOf: (c) => normalizeBookText(c.title),
    );
  }

  Future<List<MangaBrief>> _searchManga(
    MangaSource src,
    String keyword,
  ) async {
    try {
      final list = await src.search(keyword).timeout(kSectionSearchTimeout);
      final out = <MangaBrief>[];
      for (final b in list) {
        if (out.length >= kPerSourceManga) break;
        if (b.title.trim().isEmpty || b.cover.trim().isEmpty) continue;
        if (looksAdultContent(name: b.title, checkNonBook: false)) continue;
        out.add(b);
      }
      return out;
    } catch (_) {
      return const <MangaBrief>[];
    }
  }

  // ---------------- 交错合并 ----------------

  /// 把各源的桶按「各家第 1 本 → 各家第 2 本 → …」交错。
  ///
  /// 这样一屏 6 本里必然来自多家源（聚合感），而不是先到的那家把前排占满。
  /// 同一本书（同名同作者 / 同图源同 id）只留先到的那个 —— 先到的桶来自
  /// 权重更高的源，等于「同一本书优先用排序靠前的源」。
  List<RecommendCard> _weave<T>(
    List<List<T>> buckets, {
    required int rows,
    required RecommendCard Function(T) toCard,
    required String Function(RecommendCard) idOf,
    required String Function(RecommendCard) titleOf,
  }) {
    final out = <RecommendCard>[];
    final seenId = <String>{};
    final seenTitle = <String>{};
    for (var row = 0; row < rows; row++) {
      for (final bucket in buckets) {
        if (row >= bucket.length) continue;
        if (out.length >= kSectionTarget) return out;
        final card = toCard(bucket[row]);
        if (!seenId.add(idOf(card))) continue;
        final t = titleOf(card);
        if (t.trim().isNotEmpty && !seenTitle.add(t)) continue;
        out.add(card);
      }
    }
    return out;
  }

  // ---------------- 缓存 ----------------

  Future<void> _persist() async {
    final f = _file;
    if (f == null) return;
    try {
      await atomicWriteString(
        f,
        jsonEncode(<String, Object?>{
          'updatedAt': _updatedAt,
          'sections': <Object?>[
            for (final s in sections)
              <String, Object?>{
                'key': s.key,
                'items': <Object?>[for (final c in s.items) c.toJson()],
              },
          ],
        }),
      );
    } catch (_) {}
  }

  Future<void> _restore() async {
    final f = _file;
    if (f == null) return;
    try {
      if (!await f.exists()) return;
      final raw = jsonDecode(await f.readAsString());
      if (raw is! Map) return;
      final at = raw['updatedAt'];
      if (at is int) _updatedAt = at;
      final list = raw['sections'];
      if (list is! List) return;
      final byKey = <String, List<RecommendCard>>{};
      for (final e in list) {
        if (e is! Map) continue;
        final key = '${e['key'] ?? ''}';
        final items = e['items'];
        if (items is! List) continue;
        final cards = <RecommendCard>[];
        for (final j in items) {
          if (j is! Map) continue;
          final card = RecommendCard.fromJson(j.cast<String, dynamic>());
          if (card == null) continue;
          // 旧缓存可能留着盗版 / 成人内容，读回来同样过闸。
          if (!card.isManga && !recommendAllowed(card.book!)) continue;
          if (card.title.trim().isEmpty || card.cover.trim().isEmpty) continue;
          cards.add(card);
        }
        byKey[key] = cards;
      }
      for (final s in sections) {
        final cards = byKey[s.key];
        if (cards != null && cards.isNotEmpty) s.items = cards;
      }
      _notify();
    } catch (_) {}
  }
}
