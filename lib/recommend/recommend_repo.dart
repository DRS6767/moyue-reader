/// 探索（原「推荐」）：每 3 天从各家书源随机拉一批带封面的书，落一份缓存。
///
/// 小说走 [exploreLoader.exploreNovels]（正规平台源 + 成人内容闸，只要带封面的）；
/// 漫画走 [_loadManga]（全部图源洗牌各搜一个词 + 腾讯榜单兜底）。缓存过期不阻塞
/// 打开：先把旧的一批显示出来，后台换新，换完再通知页面刷新。
///
/// 【v1.28.0】这一层是**最后一道闸**：加载器已经只放正规平台的书，但旧版本
/// 留下的 `recommend.json` 里可能还躺着盗版采集站的书 —— 读缓存时同样要过
/// [recommendAllowed]，滤完不够半屏就整批当过期的换掉，别让用户看到残留。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../core/atomic_io.dart';
import '../data/models.dart';
import '../manga/manga_models.dart';
import '../manga/manga_rating.dart';
import '../manga/manga_repository.dart';
import '../manga/sources/qq_comic_source.dart';
import 'content_gate.dart';

/// 一批推荐里的一张卡片：要么是小说，要么是漫画。
class RecommendCard {
  final Book? book;
  final MangaBrief? brief;

  const RecommendCard.book(this.book) : brief = null;
  const RecommendCard.manga(this.brief) : book = null;

  bool get isManga => brief != null;
  String get title => brief?.title ?? book?.name ?? '';
  String get cover => brief?.cover ?? book?.coverUrl ?? '';
  String get author => brief == null ? (book?.author ?? '') : '';
  String get rating => book?.rating ?? '';

  /// 换批去重用的稳定标识，不随书名被补全而变。
  String get identity => brief != null
      ? 'manga:${brief!.sourceId}:${brief!.id}'
      : 'book:${book!.bookUrl}';

  String get meta {
    if (brief != null) return brief!.latest;
    final b = book!;
    final bits = <String>[
      if (b.author.isNotEmpty) b.author,
      if (b.rating.isNotEmpty) '评分 ${b.rating}',
      if (b.heat.isNotEmpty) b.heat,
      if (b.kind.isNotEmpty) b.kind,
    ];
    return bits.join(' · ');
  }

  String get sourceId => brief?.sourceId ?? '';

  Map<String, dynamic> toJson() => {
    if (book != null) 'book': book!.toJson(),
    if (brief != null)
      'brief': {
        'id': brief!.id,
        'title': brief!.title,
        'cover': brief!.cover,
        'latest': brief!.latest,
        'sourceId': brief!.sourceId,
        'url': brief!.url,
      },
  };

  static RecommendCard? fromJson(Map<String, dynamic> j) {
    final b = j['book'];
    if (b is Map) {
      return RecommendCard.book(Book.fromJson(b.cast<String, dynamic>()));
    }
    final m = j['brief'];
    if (m is Map) {
      final x = m.cast<String, dynamic>();
      final title = '${x['title'] ?? ''}';
      if (title.isEmpty) return null;
      return RecommendCard.manga(
        MangaBrief(
          id: '${x['id'] ?? ''}',
          title: title,
          cover: '${x['cover'] ?? ''}',
          latest: '${x['latest'] ?? ''}',
          sourceId: '${x['sourceId'] ?? ''}',
          url: '${x['url'] ?? ''}',
        ),
      );
    }
    return null;
  }
}

/// 推荐仓库。3 天（72h）为一轮，缓存过期后换一批。
class RecommendRepository extends ChangeNotifier {
  RecommendRepository({required this.mangaRepo, required this.loadNovels});

  final MangaRepository mangaRepo;

  /// 由 main 注入：默认是探索加载器（正规平台源 + 成人内容闸），工具/测试
  /// 可换成假数据。
  final Future<List<Book>> Function() loadNovels;

  static const Duration ttl = Duration(hours: 72);

  /// 小说、漫画各放 24 本，和推荐页的 24 格一一对应。
  static const int sectionSize = 24;

  /// 「半屏」的判据：旧缓存被滤掉一批后剩下的不到这个数，就整批换新。
  static const int _kHalfSection = sectionSize ~/ 2;

  /// 换批次时要清掉的旧封面 URL（内存缓存由 UI 调 Cover.evict 清）。
  List<String> lastRetired = const [];

  final List<RecommendCard> _novels = [];
  final List<RecommendCard> _manga = [];
  List<RecommendCard> get novels => _novels;
  List<RecommendCard> get manga => _manga;

  /// 每次换批往后挪一格，刷新出来才是另一组，不会原样重排。
  int _novelTurn = 0;
  int _mangaTurn = 0;

  int _generatedAt = 0;
  DateTime? get generatedAt => _generatedAt == 0
      ? null
      : DateTime.fromMillisecondsSinceEpoch(_generatedAt);
  bool get isStale =>
      _generatedAt == 0 ||
      DateTime.now().millisecondsSinceEpoch - _generatedAt > ttl.inMilliseconds;
  bool get isEmpty => _novels.isEmpty && _manga.isEmpty;

  bool _loading = false;
  bool get loading => _loading;

  /// 单独刷新小说 / 漫画时各自的转圈状态。
  bool _loadingNovels = false;
  bool get loadingNovels => _loadingNovels;
  bool _loadingManga = false;
  bool get loadingManga => _loadingManga;

  String? _error;
  String? get error => _error;

  File? _file;
  bool _refreshing = false;

  Future<void> init(Directory dir) async {
    _file = File('${dir.path}/recommend.json');
    try {
      if (await _file!.exists()) {
        final j = jsonDecode(await _file!.readAsString()) as Map;
        _generatedAt = (j['generatedAt'] as num?)?.toInt() ?? 0;
        var droppedNovels = 0;
        for (final e in (j['novels'] as List? ?? const [])) {
          if (e is Map) {
            final c = RecommendCard.fromJson(e.cast<String, dynamic>());
            if (c == null) continue;
            // 【v1.28.0】旧缓存里可能是盗版采集站的书 / 成人内容。读回来也要
            // 过一遍闸，别让它在页面上撑到下一轮刷新才消失。
            final b = c.book;
            if (b == null) continue;
            if (!recommendAllowed(b)) {
              droppedNovels++;
              continue;
            }
            _novels.add(c);
          }
        }
        for (final e in (j['manga'] as List? ?? const [])) {
          if (e is Map) {
            final c = RecommendCard.fromJson(e.cast<String, dynamic>());
            // 【v1.26.30】旧缓存里可能还躺着 mangadex 的作品（它没有封面，
            // 现在不进探索页）。恢复时直接跳过，别让它撑到下一轮刷新才消失。
            if (c != null && c.isManga && c.sourceId != 'mangadex') {
              // 【v1.28.0】漫画标题命中成人信号的同样不留。
              if (looksAdultContent(name: c.title, checkNonBook: false)) {
                continue;
              }
              _manga.add(c);
            }
          }
        }
        _trim(_novels);
        _trim(_manga);
        // 滤掉的可疑条目不少、剩下的连半屏都撑不满 → 这批当作过期，直接换新。
        // 用户不该看到「24 格里 6 格是盗版采集站残页」的过渡状态。
        if (droppedNovels > 0 && _novels.length < _kHalfSection) {
          _generatedAt = 0;
          _novels.clear();
        }
      }
    } catch (_) {}
  }

  /// 页面打开时调用：有缓存先显示；过期就后台换，没缓存就前台等一次。
  Future<void> ensureFresh({bool force = false}) async {
    if (_refreshing) return;
    // 旧缓存只有 12 本时也要补到 24 本，不能因为没过期就一直显示 12 本。
    if (!force &&
        !isStale &&
        _novels.length >= sectionSize &&
        _manga.length >= sectionSize) {
      return;
    }
    if (isEmpty) {
      _loading = true;
      notifyListeners();
      await _refresh();
      return;
    }
    // 有旧批次：先让用户看到内容，后台悄悄换。
    await _refresh(background: true);
  }

  Future<void> _refresh({bool background = false}) async {
    if (_refreshing) return;
    _refreshing = true;
    _loadingNovels = true;
    _loadingManga = true;
    if (!background) {
      _loading = true;
      _error = null;
      notifyListeners();
    }
    try {
      // 小说榜和漫画榜互不依赖，并行拉；漫画内部再串行补种子。
      final got = await Future.wait<Object>([_loadNovels(), _loadManga()]);
      final novelPool = got[0] as List<Book>;
      final mangaPool = got[1] as List<MangaBrief>;
      final novels = _pickNext(
        novelPool,
        _novels.map((c) => c.identity),
        _novelTurn,
        _bookId,
      );
      final mangas = _pickNext(
        mangaPool,
        _manga.map((c) => c.identity),
        _mangaTurn,
        _mangaId,
      );
      final mangaCards = await _enrichSelected(mangas);
      if (novels.isEmpty && mangaCards.isEmpty) {
        _error = '这一轮没拿到内容，检查网络后重试';
      } else {
        final retired = _coversOf([..._novels, ..._manga]);
        if (novels.isNotEmpty) {
          _novels
            ..clear()
            ..addAll(novels.map(RecommendCard.book));
          _novelTurn++;
        }
        if (mangaCards.isNotEmpty) {
          _manga
            ..clear()
            ..addAll(mangaCards.map(RecommendCard.manga));
          _mangaTurn++;
        }
        _generatedAt = DateTime.now().millisecondsSinceEpoch;
        lastRetired = retired;
        _error = null;
        await _persist();
      }
    } catch (e) {
      if (isEmpty) _error = '推荐获取失败：$e';
    } finally {
      _refreshing = false;
      _loading = false;
      _loadingNovels = false;
      _loadingManga = false;
      notifyListeners();
    }
  }

  Future<void> refreshNow() => _refresh();

  /// 只重拉小说，不动漫画那 24 本。
  Future<void> refreshNovels() async {
    if (_refreshing) return;
    _refreshing = true;
    _loadingNovels = true;
    _error = null;
    notifyListeners();
    try {
      final pool = await _loadNovels();
      final picked = _pickNext(
        pool,
        _novels.map((c) => c.identity),
        _novelTurn,
        _bookId,
      );
      if (picked.isEmpty) {
        _error = '小说没拿到内容，稍后再试';
      } else {
        final retired = _coversOf(_novels);
        _novels
          ..clear()
          ..addAll(picked.map(RecommendCard.book));
        _novelTurn++;
        _generatedAt = DateTime.now().millisecondsSinceEpoch;
        lastRetired = retired;
        _error = null;
        await _persist();
      }
    } catch (e) {
      _error = '小说刷新失败：$e';
    } finally {
      _refreshing = false;
      _loadingNovels = false;
      notifyListeners();
    }
  }

  /// 只重拉漫画，不动小说那 24 本。
  Future<void> refreshManga() async {
    if (_refreshing) return;
    _refreshing = true;
    _loadingManga = true;
    _error = null;
    notifyListeners();
    try {
      final pool = await _loadManga();
      final picked = _pickNext(
        pool,
        _manga.map((c) => c.identity),
        _mangaTurn,
        _mangaId,
      );
      final cards = await _enrichSelected(picked);
      if (cards.isEmpty) {
        _error = '漫画没拿到内容，稍后再试';
      } else {
        final retired = _coversOf(_manga);
        _manga
          ..clear()
          ..addAll(cards.map(RecommendCard.manga));
        _mangaTurn++;
        _generatedAt = DateTime.now().millisecondsSinceEpoch;
        lastRetired = retired;
        _error = null;
        await _persist();
      }
    } catch (e) {
      _error = '漫画刷新失败：$e';
    } finally {
      _refreshing = false;
      _loadingManga = false;
      notifyListeners();
    }
  }

  /// 选中的腾讯漫画去详情页补全被榜单截断的书名；失败就保留榜单标题。
  Future<List<MangaBrief>> _enrichSelected(List<MangaBrief> picked) async {
    if (picked.isEmpty) return picked;
    final qq = mangaRepo.sources['qq'];
    if (qq is! QqComicSource) return picked;
    final targets = picked.where((b) => b.sourceId == 'qq').toList();
    if (targets.isEmpty) return picked;
    try {
      final full = await qq.enrich(targets);
      final byId = {for (final b in full) b.id: b};
      return [
        for (final b in picked)
          if (b.sourceId == 'qq' && byId.containsKey(b.id)) byId[b.id]! else b,
      ];
    } catch (_) {
      return picked;
    }
  }

  static List<String> _coversOf(Iterable<RecommendCard> cards) => [
    for (final c in cards)
      if (c.cover.isNotEmpty) c.cover,
  ];

  static void _trim(List<RecommendCard> list) {
    if (list.length > sectionSize) list.removeRange(sectionSize, list.length);
  }

  /// 从候选池里取 24 本：优先避开当前这一批，再按 turn 换起点。
  /// 候选不够时才允许复用当前的书，保证页面始终 24 本。
  static List<T> _pickNext<T>(
    List<T> pool,
    Iterable<String> blocked,
    int turn,
    String Function(T) idOf,
  ) {
    final out = <T>[];
    if (pool.isEmpty) return out;
    final pickedIds = <String>{};
    final blockedIds = blocked.toSet();
    final start = turn % pool.length;

    void pass({required bool honorBlocked}) {
      for (var k = 0; k < pool.length && out.length < sectionSize; k++) {
        final item = pool[(start + k) % pool.length];
        final id = idOf(item);
        if (pickedIds.contains(id)) continue;
        if (honorBlocked && blockedIds.contains(id)) continue;
        pickedIds.add(id);
        out.add(item);
      }
    }

    pass(honorBlocked: true);
    if (out.length < sectionSize) pass(honorBlocked: false);
    return out;
  }

  String _bookId(Book b) => 'book:${b.bookUrl}';
  String _mangaId(MangaBrief b) => 'manga:${b.sourceId}:${b.id}';

  /// 仅供测试：钉住「随机平台、只留带封面的、会走 ranking 兜底」这条。
  @visibleForTesting
  Future<List<MangaBrief>> loadMangaForTest() => _loadManga();

  Future<void> _persist() async {
    final f = _file;
    if (f == null) return;
    try {
      await atomicWriteString(
        f,
        jsonEncode({
          'generatedAt': _generatedAt,
          'novels': [for (final c in _novels) c.toJson()],
          'manga': [for (final c in _manga) c.toJson()],
        }),
      );
    } catch (_) {}
  }

  // ---------------- 小说批次 ----------------

  /// 拉小说池，再**过一遍 [recommendAllowed]**。
  ///
  /// 加载器（`exploreNovels`）内部已经逐条过闸，这里再拦一次是防守：
  /// ① 以后有人换掉 `loadNovels` 的注入实现（工具 / 测试 / 旧路径）时，
  /// 这道闸还在；② 缓存与池子混流过的地方（老版本升级）漏网的盗版书也在这里挡。
  Future<List<Book>> _loadNovels() async {
    final raw = await loadNovels();
    return [
      for (final b in raw)
        if (recommendAllowed(b)) b,
    ];
  }

  // ---------------- 漫画批次 ----------------

  /// 返回一整池候选，由仓库再按 turn 取 24 本。
  ///
  /// 【v1.26.25 随机平台】不再固定「腾讯 + 快看 + 包子各几个种子」。现在把
  /// **全部图源洗牌**，每个源用随机的漫画关键词搜一下，只留**有封面**的。
  /// 这样每次刷新出来的平台和作品都不是同一批（用户口径：「随机平台点」）。
  /// 腾讯榜单仍作为一路补充保留 —— 它的 ranking 是唯一现成的「整站榜单」，
  /// 命中质量高，但不再独占。
  Future<List<MangaBrief>> _loadManga() async {
    final out = <MangaBrief>[];
    final seen = <String>{};

    void add(MangaBrief b) {
      final k = '${b.sourceId}:${b.id}';
      if (b.title.trim().isEmpty || b.cover.trim().isEmpty) return;
      // 【v1.28.0】成人内容闸：漫画栏只查成人信号，不查「漫画 / 资源」这类
      // 非书标记 —— 那边标题天然带「漫画」二字。
      if (looksAdultContent(name: b.title, checkNonBook: false)) return;
      if (!seen.add(k)) return;
      out.add(b);
    }

    final random = Random(DateTime.now().microsecond);

    // 1) 全部图源洗牌，每个源随机搜一个关键词，只取有封面的前几条。
    //
    // 【v1.26.30】mangadex 显式排除：它的作品**没有封面**（站点只按
    // relationships 里的 cover_art 给，且中译本大多缺这一项），而探索页是
    // 「封面瀑布流」。以前它虽然被 `add()` 里的「空封面」挡掉了，但它仍占
    // 着洗牌后的一个源名额 —— 轮询走到它就是一整个源白跑一趟，白等几秒
    // 还挤掉了一个真正有封面的源。用户明确要求它不进探索页展示。
    final srcs =
        mangaRepo.sources.values
            .where(
              (s) =>
                  s.canSearch &&
                  s.id != 'mangadex' &&
                  s.id != 'jmdw' &&
                  s.ageRating == MangaAgeRating.general &&
                  !s.name.contains('禁漫'),
            )
            .toList()
          ..shuffle(random);
    final kws = List<String>.from(_mangaKeywords)..shuffle(random);
    for (var i = 0; i < srcs.length; i++) {
      if (out.length >= kSectionPoolCap) break;
      final src = srcs[i];
      final kw = kws[i % kws.length];
      try {
        final list = await src.search(kw);
        var took = 0;
        for (final b in list) {
          if (took >= 4 || out.length >= kSectionPoolCap) break;
          if (b.cover.trim().isEmpty) continue;
          add(b);
          took++;
        }
      } catch (_) {}
    }

    // 2) 腾讯整站榜单当补充（有就直接并，去重交给 add）。
    final qq = mangaRepo.sources['qq'];
    if (qq != null && out.length < kSectionPoolCap) {
      try {
        for (final b in await qq.ranking()) {
          if (out.length >= kSectionPoolCap) break;
          add(b);
        }
      } catch (_) {}
    }
    return out;
  }
}

/// 漫画随机搜索用的关键词池（覆盖面广、各家站都认的通用词）。
const List<String> _mangaKeywords = <String>[
  '热血',
  '恋爱',
  '玄幻',
  '校园',
  '搞笑',
  '悬疑',
  '科幻',
  '冒险',
  '少女',
  '治愈',
  '后宫',
  '运动',
  '格斗',
  '奇幻',
  '日常',
  '恐怖',
];

/// 漫画候选池上限：多凑一些给仓库换批去重留余量。
const int kSectionPoolCap = 40;
