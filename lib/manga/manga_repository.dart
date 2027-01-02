/// 漫画仓库：图源注册、切换、错误收敛、图片代理、章节页地址解析。
///
/// 它是 UI 与图源之间的唯一入口；UI 不认识具体站点，
/// 阅读页也不认识它——阅读页只通过 `SourceRepo.comicPageResolver`
/// 拿「一话的图片地址数组」。
library;

import '../core/recent_deletes.dart';
import 'dart:convert';
import 'dart:io';

import '../core/atomic_io.dart';
import '../core/t2s.dart';
import '../data/models.dart';
import '../data/search_compat.dart';
import '../data/net.dart';
import 'manga_binder.dart';
import 'manga_models.dart';
import 'manga_rating.dart';
import 'manga_source.dart';
import 'sources/baozimh_comic_source.dart';
import 'sources/kanman_comic_source.dart';
import 'sources/manhuagui_comic_source.dart';
import 'sources/manhuahao_comic_source.dart';
import 'sources/manhuaren_comic_source.dart';
import 'sources/manwa_comic_source.dart';
import 'sources/mangakatana_comic_source.dart';
import 'sources/mangapill_comic_source.dart';
import 'sources/dm5_comic_source.dart';
import 'sources/jmdw_comic_source.dart';
import 'sources/jm_comic_source.dart';
import 'sources/kuaikan_comic_source.dart';
import 'sources/mangadex_comic_source.dart';
import 'sources/mirror_rule_comic_source.dart';
import 'sources/onekkk_comic_source.dart';
import 'sources/qq_comic_source.dart';
import 'sources/rule_comic_source.dart';

/// 聚合搜索的进度回调（性能卡 A1）。
///
/// [results] 是到此刻为止可展示的结果：已按旧规则去重、标题过滤，并按
/// 相关性排好序，页面拿到就能直接显示。[done] / [total] 是已结算的图源数
/// 与本轮图源总数（成功和失败都算结算）。
typedef MangaSearchProgress =
    void Function(List<MangaBrief> results, int done, int total);

class MangaRepository {
  /// 图源注册表。
  /// - 内置源：新建 `sources/xxx_source.dart` + 这里加一行；
  /// - 自定义源：用户导入一段 JSON 规则，由 [RuleComicSource] 接管，
  ///   与内置源在搜索/详情/阅读/下载上完全等价（Mihon 扩展 / Cimoc 图源的思路）。
  late final Map<String, MangaSource> sources = {
    'qq': QqComicSource(),
    'baozimh': BaozimhComicSource(),
    'kuaikan': KuaikanComicSource(),
    '1kkk': OneKkkComicSource(),
    'dm5': Dm5ComicSource(),
    'mangadex': MangadexComicSource(),
    // 【v1.26.60】Yukina 规格里的 6 个免费源，去掉与上面重复的
    // mangadex-zh（= mangadex）和 baozimh-org-zh（= baozimh）后剩这 4 个。
    // 四个都是独立适配器，和内置源一样可搜、可看、可下载。
    'manhuagui': ManhuaguiComicSource(),
    // 【v1.31.2 下线 ComicABC】主域名 403（Cloudflare「Attention Required」），
    // 备用域名 articles.onemoreplace.tw 已被回收成一个桌游博客 —— 站点没了，
    // 适配器留着只会在书城里多一个点开就报错的图标。源文件保留（解析逻辑
    // 还带着 1kkk 同族的混淆解码用例，测试在用），注册表里不再出现。
    'mangapill': MangapillComicSource(),
    'mangakatana': MangakatanaComicSource(),
    // 【v1.30.6】禁漫大王：搜索是 POST，独立适配器；域名会漂，源内自带备用域名。
    'jmdw': JmdwComicSource(),
    // 【JM 官方 API】默认锁定，需在图源管理里确认成年后开启。
    'jm': JmComicSource(),
    // 【批29】漫蛙漫画：POST 搜索 + AES 章节图片参数，独立适配器。
    'manwamh': ManwaComicSource(),
    // 【批32】漫画人：静态搜索/详情 + 章节页 base62 packer 解包，独立适配器。
    'manhuaren': ManhuarenComicSource(),
    // 【批32】镜像站规则族：瓜子/松子/榛果/火龙果，选择器规则 + 章节倒序修正。
    'guazi': GuaziComicSource(),
    'songzi': SongziComicSource(),
    'hazel': HazelComicSource(),
    'hlg': HlgComicSource(),
    'mhguicc': ManhuaguiCcComicSource(),
    // 【批33】看漫网：JSON 搜索接口 + 静态详情 + getchapterinfov2 章节图。
    'kanman': KanmanComicSource(),
    // 【批33】漫画号：静态搜索/详情 + AES-128-CBC 章节图参数解密。
    'manhuahao': ManhuahaoComicSource(),
  };

  /// 所有内置图源都要在小说书源表里留一个「只 Referer、不搜索」的占位，
  /// 否则老书架里从别的图源加的书，重启后 `sourceByUrl` 找不到条目。
  void registerBuiltins(void Function(BookSource src) register) {
    for (final s in sources.values) {
      register(MangaBinder.bookSource(s));
    }
  }

  /// 一条漫画详情属于哪个图源（切换图源后老书架仍能对上号）。
  MangaSource sourceOf(MangaDetail d) => sources[d.brief.sourceId] ?? active;

  /// 规则书源声明的请求头（`@Header:{...}`）查询入口。
  ///
  /// 由 `main.dart` 注入 `SourceRepo.ruleHeadersFor`。做成静态钩子而不是直接
  /// import [SourceRepo]，是因为本文件被 `tool/source_health.dart` 等纯 Dart
  /// 工具链引用，反向依赖会把 Flutter 拉进来编译不过。
  static Map<String, String>? Function(String chapterUrl)? ruleHeaderLookup;

  /// 按虚拟章节地址里的 sourceId 给图片请求头。
  /// 阅读页只认这个回调，不再自己猜 Referer。
  ///
  /// 注意：**批量导入的规则书源（BookSource 体系）章节地址是普通网页 URL**，
  /// `parseChapterUrl` 解不出 sourceId。这类图如果落到 `active`（比如 qq），
  /// 会带上别的站点的 Referer，防盗链必然 403。
  /// 所以先取规则自己声明的 `@Header:`（作者按站点调好的，最准），
  /// 没有才退回到「按章节页 origin 猜 Referer」。
  Map<String, String> imageHeadersFor(String chapterUrl, String imageUrl) {
    final p = parseChapterUrl(chapterUrl);
    if (p == null) {
      final declared = ruleHeaderLookup?.call(chapterUrl);
      final origin = _originOf(chapterUrl);
      return {
        'User-Agent': kMangaUserAgent,
        if (origin.isNotEmpty) 'Referer': origin,
        'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8',
        // 规则里写明的键（含 Referer）覆盖上面的猜值
        ...?declared,
      };
    }
    final src = sources[p.sourceId] ?? active;
    return src.imageHeaders(imageUrl, chapterUrl: chapterUrl);
  }

  static String _originOf(String url) {
    final u = Uri.tryParse(url);
    if (u == null || u.host.isEmpty) return '';
    return '${u.scheme}://${u.host}/';
  }

  /// 用户导入的规则（用于持久化与「管理图源」列表）
  final Map<String, MangaSourceRule> customRules = {};

  String _activeId = 'qq';
  String get activeId => _activeId;

  /// 成人图源总开关（默认关闭，落盘在 manga.json）。
  bool _adultUnlocked = false;
  bool get adultUnlocked => _adultUnlocked;

  /// 当前可见的图源：成人源在未解锁前不进入选择器。
  List<MangaSource> get visibleSources => [
    for (final s in sources.values)
      if (_adultUnlocked || s.ageRating == MangaAgeRating.general) s,
  ];

  MangaSource get active {
    final s = sources[_activeId] ?? sources.values.first;
    if (s.ageRating == MangaAgeRating.adult && !_adultUnlocked) {
      for (final x in sources.values) {
        if (x.ageRating == MangaAgeRating.general) return x;
      }
    }
    return s;
  }

  List<MangaSource> get all => sources.values.toList(growable: false);

  /// 图片代理模板，空 = 直连。支持 `{url}` 占位符或 `url=` 参数形式。
  String imageProxy = '';

  File? _conf;

  Future<void> init(Directory dir) async {
    _conf = File('${dir.path}/manga.json');
    try {
      if (await _conf!.exists()) {
        final j = jsonDecode(await _conf!.readAsString()) as Map;
        imageProxy = j['imageProxy']?.toString() ?? '';
        final list = j['customSources'];
        if (list is List) {
          for (final e in list) {
            if (e is Map) {
              try {
                _registerRule(asMap(e));
              } catch (_) {}
            }
          }
        }
        _adultUnlocked = j['adultUnlocked'] == true;
        final id = j['activeId']?.toString() ?? '';
        if (sources.containsKey(id)) {
          final s = sources[id]!;
          if (s.ageRating == MangaAgeRating.general || _adultUnlocked) {
            _activeId = id;
          }
        }
      }
    } catch (_) {}
  }

  Future<void> _persist() async {
    if (_conf == null) return;
    try {
      await atomicWriteString(
        _conf!,
        jsonEncode({
          'activeId': _activeId,
          'adultUnlocked': _adultUnlocked,
          'imageProxy': imageProxy,
          'customSources': [for (final r in customRules.values) r.toJson()],
        }),
      );
    } catch (_) {}
  }

  /// 校验并注册一条规则图源。
  MangaSourceRule _registerRule(Map<String, dynamic> j) {
    final rule = MangaSourceRule.fromJson(j);
    if (!rule.valid) {
      throw MangaException(
        MangaErrorKind.parse,
        '图源规则不完整：需要 id / name / baseUrl / searchUrl / '
        'searchItem / chapterItem / pageImage',
      );
    }
    customRules[rule.id] = rule;
    sources[rule.id] = RuleComicSource(rule);
    return rule;
  }

  /// 导入图源：支持单个规则对象、`[{...},{...}]` 数组、
  /// 以及 `{"sources":[...]}` 的「图源订阅」格式（对应 Mihon 的扩展仓库）。
  Future<int> importSources(String text) async {
    final Object? decoded;
    try {
      decoded = jsonDecode(text.trim());
    } catch (e) {
      throw MangaException(MangaErrorKind.parse, '不是合法的 JSON', '$e');
    }
    late final List<Object?> items;
    if (decoded is List) {
      items = decoded;
    } else if (decoded is Map && decoded['sources'] is List) {
      items = decoded['sources'] as List;
    } else if (decoded is Map) {
      items = [decoded];
    } else {
      throw const MangaException(MangaErrorKind.parse, '图源格式应为 JSON 对象或数组');
    }
    var n = 0;
    for (final e in items) {
      if (e is! Map) continue;
      _registerRule(asMap(e));
      n++;
    }
    if (n == 0) {
      throw const MangaException(MangaErrorKind.parse, '没有解析出任何图源');
    }
    await _persist();
    clearCache();
    return n;
  }

  /// 从 URL 拉一份图源列表并导入（换网络/换源只需更新订阅地址）。
  Future<int> importSourcesFromUrl(String url) async {
    try {
      final r = await Net.get(url, timeout: const Duration(seconds: 15));
      if (r.status >= 400) {
        throw MangaException(
          MangaErrorKind.http,
          '图源订阅返回 HTTP ${r.status}',
          url,
        );
      }
      return await importSources(r.body);
    } on MangaException {
      rethrow;
    } catch (e) {
      throw MangaException(MangaErrorKind.network, '下载图源列表失败', '$e');
    }
  }

  /// 删除自定义图源（内置源不可删）。
  Future<void> removeSource(String id) async {
    if (!customRules.containsKey(id)) {
      throw const MangaException(MangaErrorKind.unknown, '内置图源不能删除');
    }
    final rule = customRules.remove(id)!;
    final source = sources.remove(id);
    final active = _activeId == id;
    RecentDeletes.instance.record('自定义漫画图源', () async {
      if (!customRules.containsKey(id) && !sources.containsKey(id)) {
        customRules[id] = rule;
        if (source != null) sources[id] = source;
        if (active && _activeId == 'qq') _activeId = id;
        clearCache();
      }
      await _persist();
    });
    if (_activeId == id) _activeId = 'qq';
    await _persist();
    clearCache();
  }

  /// 逐个体检：直接请求站点首页，返回「可达」或具体失败原因。
  /// 挂一堆连不上的源没意义，所以把结果摆在用户面前。
  Future<String> probe(MangaSource s) async {
    try {
      await s.fetchHtml(s.baseUrl, timeout: const Duration(seconds: 8));
      return '可达';
    } on MangaException catch (e) {
      return e.message;
    } catch (e) {
      return '$e';
    }
  }

  /// 成人图源统一门禁：关闭时连旧书架里已存的 JM 章节也不允许取图/详情。
  void _ensureSourceAllowed(MangaSource s) {
    if (s.ageRating == MangaAgeRating.adult && !_adultUnlocked) {
      throw const MangaException(
        MangaErrorKind.unknown,
        '成人图源默认关闭，请先在图源管理里确认开启',
      );
    }
  }

  Future<void> switchSource(String id) async {
    if (!sources.containsKey(id)) return;
    _ensureSourceAllowed(sources[id]!);
    _activeId = id;
    await _persist();
  }

  /// 开启/关闭成人图源总开关。关闭时如果正在用成人源，自动退回普通源。
  Future<void> setAdultUnlocked(bool on) async {
    if (_adultUnlocked == on) return;
    final oldUnlocked = _adultUnlocked;
    final oldActive = _activeId;
    _adultUnlocked = on;
    if (!on) {
      final cur = sources[_activeId];
      if (cur?.ageRating == MangaAgeRating.adult) {
        for (final x in sources.values) {
          if (x.ageRating == MangaAgeRating.general) {
            _activeId = x.id;
            break;
          }
        }
      }
    }
    try {
      await _persist();
    } catch (_) {
      _adultUnlocked = oldUnlocked;
      _activeId = oldActive;
      rethrow;
    }
  }

  Future<void> setImageProxy(String template) async {
    final old = imageProxy;
    imageProxy = template.trim();
    try {
      await _persist();
    } catch (_) {
      imageProxy = old;
      rethrow;
    }
  }

  String get sourceName => active.name;

  /// 搜索（统一 try-catch、超时、友好提示）
  Future<List<MangaBrief>> search(String keyword) async {
    try {
      return await active.search(keyword);
    } on MangaException {
      rethrow;
    } catch (e) {
      throw MangaException(MangaErrorKind.unknown, '搜索失败，稍后再试', '$e');
    }
  }

  /// 全部图源一起搜（「找书 → 漫画」默认走这条）。
  ///
  /// 每个源失败不影响其它源；结果只保留书名真的命中的，
  /// 同一源内同名只留一条；不同源同名都保留（各自带 sourceId 取详情）。
  Future<List<MangaBrief>> searchAll(String keyword) =>
      searchAllLive(keyword);

  /// 同 [searchAll]，但每个图源一结算就回调一次（性能卡 A1）。
  ///
  /// 以前要等最慢的源（或 10 秒超时）全部落地才给结果，第一部漫画其实
  /// 早就回来了却得干等。现在先回来的先展示；最终返回值与 [searchAll]
  /// 完全一致：按图源注册顺序合并、去重、标题过滤、[rankBriefsByRelevance]。
  ///
  /// [isLive] 返回 false 表示这一轮已经作废（页面换了词、退出或收起了成人
  /// 模式）：此后不再领新图源，已经发出去的迟到结果也直接丢弃，不再回调。
  Future<List<MangaBrief>> searchAllLive(
    String keyword, {
    MangaSearchProgress? onProgress,
    bool Function()? isLive,
  }) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return const [];
    final targets = sources.values
        .where(
          (s) => s.canSearch &&
              (s.ageRating == MangaAgeRating.general || _adultUnlocked),
        )
        .toList();
    final got = List<List<MangaBrief>>.generate(targets.length, (_) => []);
    final errors = List<MangaException?>.filled(targets.length, null);
    final kwLower = T2S.convert(kw).toLowerCase();
    // 每个源结算后先把自己这批按旧规则过滤好（去重键带 sourceId，跨源不会
    // 互相去重），流式阶段只是把已结算的批次按槽位顺序接起来排一次，
    // 不必每次重扫全部来源。
    final batches = List<List<MangaBrief>?>.filled(targets.length, null);
    var settled = 0;

    bool live() => isLive == null || isLive();

    void settle(int i, List<MangaBrief> list, MangaException? error) {
      errors[i] = error;
      got[i] = list;
      batches[i] = error == null ? _filterBatch(list, kwLower) : const [];
      settled++;
      if (onProgress == null) return;
      final soFar = <MangaBrief>[
        for (final batch in batches) ...?batch,
      ];
      onProgress(rankBriefsByRelevance(soFar, kw), settled, targets.length);
    }

    // 并发上限 6 的滑动任务池：哪个源先回来就立刻补下一个，
    // 不再等整批最慢源；结果按图源注册顺序汇总，保证排序稳定。
    var next = 0;
    Future<void> worker() async {
      while (true) {
        if (next >= targets.length) return;
        if (!live()) return;
        final i = next++;
        final s = targets[i];
        List<MangaBrief> list;
        MangaException? error;
        try {
          // 单源最多等 10 秒，别让一个超时源拖慢整轮聚合。
          list = await s.search(kw).timeout(const Duration(seconds: 10));
        } on MangaException catch (e) {
          error = e;
          list = const [];
        } catch (e) {
          error = MangaException(
            MangaErrorKind.unknown,
            '${s.name} 搜索失败',
            '$e',
          );
          list = const [];
        }
        // 迟到结果：这一轮已经作废（或这个源中途不再被允许）就丢弃。
        if (!live()) return;
        if (s.ageRating == MangaAgeRating.adult && !_adultUnlocked) continue;
        settle(i, list, error);
      }
    }

    final workers = targets.length < 6 ? targets.length : 6;
    await Future.wait([for (var w = 0; w < workers; w++) worker()]);
    MangaException? lastError;
    for (final e in errors) {
      if (e != null) {
        lastError = e;
        break;
      }
    }
    // 最终结果走这一遍与旧版逐行相同的合并：流式阶段只是提前展示，
    // 最后给出的那份必须和以前一模一样。
    final out = <MangaBrief>[];
    for (final list in got) {
      out.addAll(list);
    }
    final deduped = <MangaBrief>[];
    final seen = <String>{};
    for (final raw in out) {
      final cleaned = cleanSearchText(raw.title);
      if (isJunkSearchName(cleaned)) continue;
      final b = cleaned == raw.title ? raw : raw.copyWith(title: cleaned);
      final t = b.title.trim();
      if (t.isEmpty) continue;
      // 同一源里繁简只差字形的同名条目也只留一条；不同源同名都保留。
      final lower = T2S.convert(t).toLowerCase();
      if (!seen.add('${b.sourceId}:$lower')) continue;
      if (_titleHits(b.sourceId, lower, kwLower)) deduped.add(b);
    }
    final ranked = rankBriefsByRelevance(deduped, kw);
    if (ranked.isEmpty && lastError != null) throw lastError;
    return ranked;
  }

  /// 一个图源的结果先按旧规则过滤：去空标题、同源同名去重、剔掉推荐位。
  static List<MangaBrief> _filterBatch(List<MangaBrief> list, String kwLower) {
    final out = <MangaBrief>[];
    final seen = <String>{};
    for (final raw in list) {
      final cleaned = cleanSearchText(raw.title);
      if (isJunkSearchName(cleaned)) continue;
      final b = cleaned == raw.title ? raw : raw.copyWith(title: cleaned);
      final t = b.title.trim();
      if (t.isEmpty) continue;
      final lower = T2S.convert(t).toLowerCase();
      if (!seen.add('${b.sourceId}:$lower')) continue;
      if (_titleHits(b.sourceId, lower, kwLower)) out.add(b);
    }
    return out;
  }

  /// 书名是否算命中。
  ///
  /// 英文目录站用中文关键词搜到的条目，标题天然不含中文（例如 mangadex 的
  /// 中文别名匹配）；禁漫返回繁体标题/按作者标签命中的条目，同样不能按
  /// 标题文字误杀——它自身已经是站点搜索的命中结果。
  ///
  /// 【v1.26.32】站点搜不到时爱塞「推荐位」；书名里完全不含关键词的不要。
  /// 但「书名是关键词的一个片段」（用户把作者/卷号也打进来，如搜
  /// 「进击的巨人 最终季」而书名只叫「进击的巨人」）属于强匹配，不能一起
  /// 当推荐位丢掉——交给 [rankBriefsByRelevance] 打高分留在前面。片段匹配
  /// 要求书名至少 2 个字（1 个字的书名太容易误命中，按推荐位丢掉）。
  static bool _titleHits(String sourceId, String lower, String kwLower) {
    const noTitleFilterSources = {'mangadex', 'mangapill', 'mangakatana', 'jm'};
    return noTitleFilterSources.contains(sourceId) ||
        lower.contains(kwLower) ||
        (kwLower.contains(lower) && lower.length >= 2);
  }

  /// 按与 [keyword] 的相关性排序（稳定：同分保持原有到达顺序）。
  ///
  /// 【v1.26.32】以前 `searchAll` 用 3/2/1/0 的粗打分 + `List.sort`
  /// （不稳定），「进击的巨人」和「进击的巨人 最终季」这类同分条目的先后
  /// 每次都可能不同，用户来回搜同一部漫画会看到顺序在变。这里把口径对齐
  /// 小说 / 文献搜索，并按到达顺序兜底，结果稳定；同时补上「书名是关键词
  /// 片段」这一档，避免用户多打几个字就把唯一正确的那本丢掉。
  ///
  /// 公开静态方法是为了能直接单测排序口径，不必真去联网搜。
  static List<MangaBrief> rankBriefsByRelevance(
    List<MangaBrief> items,
    String keyword,
  ) {
    final kw = _normManga(keyword);
    if (kw.isEmpty) return List<MangaBrief>.of(items);
    final scored = <(int, int, MangaBrief)>[
      for (var i = 0; i < items.length; i++)
        (_mangaRelevance(items[i].title, kw), i, items[i]),
    ];
    scored.sort((a, b) {
      final d = b.$1.compareTo(a.$1);
      return d != 0 ? d : a.$2.compareTo(b.$2);
    });
    return [for (final s in scored) s.$3];
  }

  static int _mangaRelevance(String title, String kwNorm) {
    final t = _normManga(title);
    if (t.isEmpty) return 0;
    var s = 0;
    if (t == kwNorm) {
      s += 1000;
    } else if (t.startsWith(kwNorm)) {
      s += 760;
    } else if (t.contains(kwNorm)) {
      s += 620;
    } else if (kwNorm.contains(t) && t.length >= 2) {
      s += 360;
    } else {
      s += 120;
    }
    if (t.contains(kwNorm)) s += (kwNorm.length * 5).clamp(0, 180);
    return s;
  }

  static final RegExp _kNormMangaRe = RegExp(
    r'[\s《》〈〉·・_\-—–（）()\[\]【】]',
  );

  /// 与小说 / 文献搜索同一套归一化：繁转简、去空白、去书名号与常见分隔符。
  static String _normManga(String s) =>
      T2S.convert(s).toLowerCase().replaceAll(_kNormMangaRe, '');

  /// 详情缓存：从结果列表点进详情、再返回，不重复抓 900KB 的大页面
  ///
  /// 【v1.26.34】加上限：每个 `MangaDetail` 带一整本目录（有些站几千话），
  /// 以前是**无界增长** —— 一路探索点下来，几百本详情的目录常驻内存，
  /// 在低配机上会明显吃紧。超过 [maxDetailCache] 就丢掉最早插入的一条
  /// （`LinkedHashMap` 的插入顺序，首条即最旧）。
  static const int maxDetailCache = 48;
  final Map<String, MangaDetail> _detailCache = <String, MangaDetail>{};

  /// 取一本漫画的详情（目录 + 简介）。
  ///
  /// 【v1.26.30】图源缺失时不再偷偷退回 `active`。
  ///
  /// 以前 `sources[brief.sourceId] ?? active`：探索页 / 搜索页存下来的卡片
  /// 如果来自一个已经被删掉的（或没装上的）自定义图源，就会**拿另一个站的
  /// 解析器**去解析这个 id，站点当然给不出这本书 —— 用户看到的是一句
  /// 「没解析出漫画详情，站点可能改版或该作品已下架」，跟真实原因（源没了）
  /// 毫无关系。现在直接说清楚，界面就能给出可操作的提示。
  Future<MangaDetail> detail(MangaBrief brief) async {
    final src = sources[brief.sourceId];
    if (src == null) {
      throw MangaException(
        MangaErrorKind.notFound,
        '这本书的图源「${brief.sourceId}」已经不在了',
        '换一个来源或重新搜索一次',
      );
    }
    _ensureSourceAllowed(src);
    final key = '${brief.sourceId}:${brief.id}';
    final hit = _detailCache[key];
    if (hit != null && hit.chapters.isNotEmpty) return hit;
    try {
      final d = await src.detail(brief);
      _detailCache[key] = d;
      // 超上限就淘汰最早的一条（Map 迭代顺序 = 插入顺序）
      while (_detailCache.length > maxDetailCache) {
        _detailCache.remove(_detailCache.keys.first);
      }
      return d;
    } on MangaException {
      rethrow;
    } catch (e) {
      throw MangaException(MangaErrorKind.unknown, '获取详情失败', '$e');
    }
  }

  /// 图片地址数组（应用代理后）
  final Map<String, List<String>> _pageCache = {};

  Future<List<String>> pageUrls(MangaDetail d, MangaChapter ch) async {
    final src = sources[d.brief.sourceId] ?? active;
    _ensureSourceAllowed(src);
    final key = '${src.id}:${d.id}:${ch.id}';
    final hit = _pageCache[key];
    if (hit != null) return hit;
    final pages = await src.pages(d, ch);
    final urls = [
      for (final p in pages) _applyProxyKeepFragment(p.url),
    ];
    if (_pageCache.length > 24) _pageCache.remove(_pageCache.keys.first);
    _pageCache[key] = urls;
    return urls;
  }

  /// 给 SourceRepo 的回调：虚拟章节 url → 图片地址数组。
  ///
  /// 格式：`manga:{sourceId}:{comicId}:{cid}`
  /// 这样 ComicPage（含它的邻居预取、下载、缓存）完全不用改。
  Future<List<String>> pageUrlsByChapterUrl(String chapterUrl) async {
    final p = parseChapterUrl(chapterUrl);
    if (p == null) {
      throw const MangaException(MangaErrorKind.parse, '无法识别的漫画章节地址');
    }
    final src = sources[p.sourceId];
    if (src == null) {
      throw MangaException(
        MangaErrorKind.unknown,
        '图源 ${p.sourceId} 已移除，请到漫画书城重新添加',
      );
    }
    _ensureSourceAllowed(src);
    final d = _detailCache['${p.sourceId}:${p.comicId}'];

    final detail =
        d ??
        MangaDetail(
          brief: MangaBrief(
            id: p.comicId,
            title: '',
            cover: '',
            sourceId: p.sourceId,
            url: '',
          ),
          chapters: const [],
        );
    final ch = MangaChapter(id: p.cid, name: '', url: chapterUrl, index: 0);
    final pages = await src.pages(detail, ch);
    return [for (final x in pages) _applyProxyKeepFragment(x.url)];
  }

  /// 图片地址里的 `#jms=N` 是反混淆标记，走图片代理时不能把它编进代理参数。
  String _applyProxyKeepFragment(String raw) {
    final i = raw.indexOf('#');
    if (i < 0) return MangaSource.applyProxy(raw, imageProxy);
    final base = raw.substring(0, i);
    final frag = raw.substring(i);
    return '${MangaSource.applyProxy(base, imageProxy)}$frag';
  }

  static ({String sourceId, String comicId, String cid})? parseChapterUrl(
    String url,
  ) {
    final parts = url.split(':');
    if (parts.length != 4 || parts[0] != 'manga') return null;
    return (sourceId: parts[1], comicId: parts[2], cid: parts[3]);
  }

  static bool isMangaChapter(String url) => url.startsWith('manga:');

  void clearCache() {
    _detailCache.clear();
    _pageCache.clear();
  }
}
