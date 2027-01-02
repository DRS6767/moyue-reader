/// 书源仓库：加载/持久化书源，并完成 搜索 → 详情 → 目录 → 正文 四个环节
library;

import '../core/recent_deletes.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart' show rootBundle;
import 'package:html/dom.dart' show Element;
import 'package:html/parser.dart' as html_parser;

import '../core/atomic_io.dart';
import '../core/native.dart';
import '../recommend/content_gate.dart' show isLegitPlatform;
import '../assistant/search/page_pager.dart'
    show findContentNextPage, findTocPages;
import '../assistant/search/toc_reader.dart' show fallbackTocForRule;
import '../assistant/search/content_pager.dart'
    show nextSamePageUrl, pageSaysMultiPage, samePageSeries;
import 'adult_gate.dart';
import 'book_query.dart';
import 'go_site_adapters.dart';
import 'landing_probe_native.dart';
import 'models.dart';
import 'net.dart';
import 'search_compat.dart';
import 'legado_rule.dart';
import 'rule_engine.dart';
import 'rule_eval.dart';
import 'response_reuse.dart';
import 'source_bin.dart';
import 'source_cookies.dart';
import 'source_diag.dart';
import 'source_sync.dart';

class SourceRepo {
  // Dart 的默认 Map 保留插入顺序。url 不可变，开关和镜像仍修改原对象。
  final _byUrl = <String, BookSource>{};
  final _builtinUrls = <String>{};
  Iterable<BookSource> get _sources => _byUrl.values;
  _SourceAliases? _aliases;

  void _store(BookSource src, {bool moveToEnd = false}) {
    if (moveToEnd) _byUrl.remove(src.url);
    _byUrl[src.url] = src;
    _aliases = null;
  }

  final Map<String, int> _failCount = {};

  /// 最近一次失败的时间（配合 [_failCount]）。
  ///
  /// 连续失败只该是「暂时别打它」。以前计数一旦到 3 就在整个会话里拉黑，
  /// 没有冷却也没有复位入口 —— 地铁里搜一次把几个源打成「暂停」，
  /// 出站之后怎么搜都是少几个源，只能重启应用。
  final Map<String, DateTime> _failAt = {};

  /// 连续失败冷却时长。超过这个时间自动把计数清零，让源重新参与搜索。
  static const Duration failCooldown = Duration(seconds: 90);

  final Set<String> _deadUrls = <String>{};

  /// 成人书源总开关：默认关闭，开启后成人源才进入搜索/列表。
  bool _adultUnlocked = false;
  bool get adultUnlocked => _adultUnlocked;
  int get adultSourceCount => _sources.where((s) => s.isAdult).length;
  int get hiddenAdultCount =>
      _adultUnlocked ? 0 : _sources.where((s) => s.isAdult).length;

  bool _adultVisible(BookSource s) => _adultUnlocked || !s.isAdult;

  /// 开启/关闭成人书源。默认关闭；开启后仍需用户在书源管理页手动启用具体源。
  Future<void> setAdultUnlocked(bool on) async {
    if (_adultUnlocked == on) return;
    final old = _adultUnlocked;
    _adultUnlocked = on;
    try {
      await persist();
    } catch (_) {
      _adultUnlocked = old;
      rethrow;
    }
  }

  /// 【v1.26.17】每个源的历史表现：成了几次、挂了几次、累计耗时。
  ///
  /// 2460 个源里有一大半是死的或极慢。仅靠「连续失败冷却 90 秒」只能躲开
  /// 刚刚挂掉的那几个，躲不开**一直**很慢的那一批 —— 搜索时它们排在前面，
  /// 20 秒预算就被它们吃掉了。这里按「成功率 + 平均耗时」打分，排序时用上。
  final Map<String, _SourceStat> _stat = {};
  File? _statFile;
  Timer? _statSave;

  /// 在途搜索共享表（性能卡 D3）。
  ///
  /// 同一身份（来源 / 关键词 / 登录会话代次 / 规则版本 / 请求参数）的并发
  /// 搜索只发一次真实请求：边打边出的联想轮与提交轮撞到同词同源时，
  /// 复用同一份在途结果。身份键见 [_searchIdentityKey]。
  final Map<String, Future<List<Book>>> _inflightSearch = {};

  /// 搜索请求身份键：来源、关键词、登录代次、规则模板与请求参数任一不同
  /// 都不合并在途请求。
  static String _searchIdentityKey(BookSource src, String keyword) {
    final rules = src.ruleSearch.entries
        .map((e) => '${e.key}=${e.value}')
        .toList()
      ..sort();
    return [
      'search',
      src.url,
      keyword,
      SourceCookies.revision,
      src.effectiveUrl,
      src.searchUrl,
      src.searchPreUrl,
      src.goSite,
      src.catalogSearch ? '1' : '0',
      src.jsLib,
      src.userAgent,
      ...rules,
    ].join('\u0001');
  }

  /// 由「成了几次 / 挂了几次 / 累计耗时」算一个健康分（-40 ~ +36）。
  ///
  /// 抽成纯函数是为了能直接测：这套分数决定搜索先打哪些源，算错了用户
  /// 感知到的就是「搜半天没结果」。
  static int scoreFrom({required int ok, required int fail, required int ms}) {
    final n = ok + fail;
    if (n == 0) return 0;
    // 【v1.26.89】从没成功过的源直接给下界 -40。
    //
    // 旧算法用「ok==0 时按 6 秒兜底」再下移 40，算出来是 -64 —— 于是
    // 「-40 ~ +36」这个口径只写在注释里，实际值是 -64，用户看到的清单里
    // 十来个源并列 -64，看着像算错了；而且它们和「-41 分的慢源」拉不开
    // 区别。现在硬夹到 [-40, 36]。
    if (ok == 0) return -40;
    final rate = ok / n;
    final avgSec = (ms / ok / 1000).clamp(0.0, 15.0);
    // 成功率占大头（0~80），速度是惩罚项（每秒扣 4），再整体下移 40：
    // 全成功 1 秒 ≈ +36，全挂 = -40。未知源 0 分，夹在中间。
    return (((rate * 80) - avgSec * 4).round() - 40).clamp(-40, 36);
  }

  static const String kDeadSourcesAsset = 'assets/dead_sources.json';

  /// 【漫画图源钩子】由 main.dart 注入，避免 data 层反向依赖 manga 层。
  /// 入参是虚拟章节地址 `manga:{源}:{书}:{话}`，返回该话的图片地址数组。
  /// 命中后完全跳过通用 HTML 规则引擎，其余小说书源行为不变。
  static Future<List<String>> Function(String chapterUrl)? comicPageResolver;

  /// 【番茄小说钩子】由 main.dart 注入，避免 data 层反向依赖番茄客户端。
  /// 番茄搜索/目录/正文走官方签名接口 + AES 解密，不能用通用 HTML 规则引擎。
  static const String fanqieSourceUrl = 'https://fanqienovel.com';
  static Future<List<Book>> Function(String keyword)? fanqieSearch;
  static Future<Book> Function(Book book)? fanqieBookInfo;
  static Future<List<Chapter>> Function(Book book)? fanqieToc;
  static Future<List<String>> Function(Chapter chapter)? fanqieContent;

  /// 【七猫书源钩子】同样走独立 App 接口：签名 + 正文 AES 解密。
  static const String qimaoSourceUrl = 'https://www.qimao.com';
  static Future<List<Book>> Function(String keyword)? qimaoSearch;
  static Future<Book> Function(Book book)? qimaoBookInfo;
  static Future<List<Chapter>> Function(Book book)? qimaoToc;
  static Future<List<String>> Function(Chapter chapter)? qimaoContent;

  static bool _isFanqie(BookSource src) => src.url == fanqieSourceUrl;
  static bool _isQimao(BookSource src) => src.url == qimaoSourceUrl;

  /// 搜索结果排序权重，数值越大越靠前。
  ///
  /// 番茄是内置官方源：独家书最全、目录最准、正文解密后质量稳定，
  /// 同名书默认用它、整页结果也把它排在最前。其它源维持原有相对顺序。
  static const int kFanqieWeight = 1200;
  static const int kQimaoWeight = 1100;

  /// 【v1.35.0】人人书库：私有 REST 网关，与 `lib/data/renren_api.dart` 的
  /// `kRenrenBase` 必须一致（那边只用于请求，这里用于排序）。
  ///
  /// 权重压过番茄是有依据的：结构化 JSON（不用解析 HTML）、目录一页 500 章、
  /// 正文免登录、字段齐全（作者/封面/简介/字数/评分）。用户口径「人人书库的
  /// 搜索顺序提前」——它既是搜索池里第一个被摸的源，也是同一本书多源命中时
  /// 被选中的那个版本（见 `search_merge` 的 `weightOfBook`）。
  static const String renrenSourceUrl = 'https://v1.renrenapi.com';
  static const int kRenrenWeight = 1000;

  /// 【v1.35.24】正规 / 官方授权平台（起点、SF 轻小说、刺猬猫、飞卢、17K、
  /// QQ 阅读……见 `recommend/content_gate.dart` 的 [isLegitPlatform] 白名单）
  /// 排在聚合站前面，但低于番茄 / 七猫 / 人人书库这三个内置官方源。
  ///
  /// 用户口径「所有书的原作一定排前面，正规源排前面」：同一本书在正规平台
  /// 和采集站都能搜到时，卡片打头的版本用正规平台的；相关性同档时，有正规
  /// 平台版本的书也排在只有采集站版本的书前面（见 SearchResultIndex）。
  static const int kLegitWeight = 900;

  static const Map<String, int> sourceWeights = <String, int>{
    renrenSourceUrl: kRenrenWeight,
    fanqieSourceUrl: kFanqieWeight,
    qimaoSourceUrl: kQimaoWeight,
  };

  static int weightOfSource(String url) => sourceWeights[url] ?? 0;

  /// 一本书的排序权重：内置官方源 > 其它正规平台 > 聚合站（0）。
  static int weightOfBook(Book book) {
    final w = weightOfSource(book.sourceUrl);
    if (w > 0) return w;
    return isLegitPlatform(book.sourceUrl, sourceName: book.sourceName)
        ? kLegitWeight
        : 0;
  }

  /// 【v1.30.3】实网探活分级：`assets/source_ranks.json`，由
  /// `tool/_rank_sources.dart` 逐条真连生成。
  ///
  /// 用户要求「排序，优先那些网站」。只靠 [healthScore] 排不出来 —— 从没搜过的
  /// 源健康分是 0，跟「刚失败一次」的源混在一起，而真正 2xx、规则齐全、
  /// 141ms 就能返回搜索页的源也是 0。分级把「一次都没打过」变成已知：
  ///   0 = 2xx 且 >3KB 且 搜索/目录/正文 规则齐全  → 该最先打
  ///   1 = 2xx 但页面偏瘦 / 规则不全             → 备选
  ///   3 = 4xx（多为站死或要登录）                → 沉底
  ///   4 = 连不上 / 超时 / 5xx                    → 沉底
  /// 没探过的源（老用户自定义源、订阅源）给 [kRankUnknown]，排在 0/1 之后、
  /// 死源之前 —— 没证据不等于坏，但也不能压过已经验证过的。
  static const int kRankUnknown = 2;
  static final Map<String, int> _ranks = <String, int>{};
  static final Map<String, int> _rankMs = <String, int>{};

  /// 读分级资产。缺文件时降级为空表（老版本升级上来可能没有这份资产）。
  Future<void> _loadRanks() async {
    try {
      final raw = await rootBundle.loadString('assets/source_ranks.json');
      final m = jsonDecode(raw) as Map;
      final items = (m['items'] as Map?) ?? const {};
      items.forEach((k, v) {
        if (v is! Map) return;
        final r = (v['r'] as num?)?.toInt();
        if (r != null) _ranks[k.toString()] = r;
        final ms = (v['ms'] as num?)?.toInt();
        if (ms != null && ms > 0) _rankMs[k.toString()] = ms;
      });
    } catch (_) {}
  }

  /// 源的实测等级（越小越好）。没探过 → [kRankUnknown]。
  int rankOf(String url) => _ranks[url] ?? kRankUnknown;

  /// 源的实测响应毫秒数；没探过或超时返回 0。
  int probeMsOf(String url) => _rankMs[url] ?? 0;

  /// 搜索排池用的一体化权重：官方源 > 实测等级 > 历史健康分 > 实测速度。
  ///
  /// 分档拉到互不重叠的量级，避免「一个超快的死源」盖过「一个稍慢的活源」：
  /// 官方源 +100000；等级每差一档扣 10000；健康分 -40~+36 折算成 0~76；
  /// 速度 0~999ms 折算成 999~0（越快越高）。
  static int poolWeightOf(
    String url, {
    required int healthScore,
    required int rank,
    required int probeMs,
  }) {
    final official = weightOfSource(url) * 100;
    final rankPart = (4 - rank.clamp(0, 4)) * 10000;
    final healthPart = (healthScore + 40).clamp(0, 80) * 10;
    final speedPart = probeMs > 0 ? (1000 - probeMs.clamp(0, 999)) : 500;
    return official + rankPart + healthPart + speedPart;
  }

  /// 按权重降序重排，同权重保留输入顺序（Dart 的 List.sort 不稳定）。
  static List<T> sortByWeight<T>(List<T> items, int Function(T) weight) {
    final weights = <int>[for (final item in items) weight(item)];
    final order = List<int>.generate(items.length, (i) => i);
    order.sort((a, b) {
      final c = weights[b].compareTo(weights[a]);
      return c != 0 ? c : a.compareTo(b);
    });
    return order.map((i) => items[i]).toList();
  }

  /// 书名/作者与搜索关键词的文本相关性，数值越大越贴合关键词。
  ///
  /// 搜索页先按这个排「哪些书在前」，再按 [weightOfBook] 决定「同一本书用哪个源
  /// 打头」。分档刻意拉开（每档 ×10），让「书名精确命中」稳定盖过「作者命中」，
  /// 也盖过番茄那 1000 的源权重——相关性是主序，源权重只是同分时的次序。
  ///
  /// 归一化复用 [normalizeBookText]：全角、分隔符、大小写不干扰判断。
  /// 单源整体超时：规则源可能「搜索前置页 12s + 主请求 16s + 302 跟随」串联，
  /// 单个慢源会一直占着并发槽位，拖到整轮搜索预算结束。这里在共享入口统一
  /// 兜底，超时按失败记账并释放槽位，其它源照常返回。
  static Duration searchSourceTimeout = const Duration(seconds: 15);

  static int relevanceOf(String keyword, String title, String author) {
    final terms = relevanceTerms(keyword);
    if (terms.isEmpty) return 0;
    return relevanceWithTerms(terms, title, author);
  }

  /// 一本书（含曾用名、作者匹配标记）与关键词的相关性。
  static int relevanceOfBook(String keyword, Book book) {
    final terms = relevanceTerms(keyword);
    if (terms.isEmpty) return 0;
    return relevanceWithTerms(
      terms,
      book.name,
      book.author,
      aliases: book.aliases,
      authorMatched: book.authorMatched,
    );
  }

  /// 关键词拆词 + 归一化（一次搜索内可复用，避免每次打分都现拆正则）。
  static List<String> relevanceTerms(String keyword) {
    // 多关键词逐词打分累加：「十日终焉 杀虫队」应同时奖励书名和作者，
    // 整串归一化会导致两边都不命中。
    final terms = [
      for (final part in keyword.split(_wsRunRe))
        if (part.isNotEmpty) normalizeBookText(part),
    ]..removeWhere((s) => s.isEmpty);
    return terms;
  }

  /// 用已归一化的关键词词表打分，判据与 [relevanceOf] 完全一致。
  static int relevanceWithTerms(
    List<String> terms,
    String title,
    String author, {
    Iterable<String> aliases = const <String>[],
    bool authorMatched = false,
  }) {
    if (terms.isEmpty) return 0;
    final t = normalizeBookText(cleanSearchText(title));
    final aliasNorms = <String>[
      for (final a in aliases)
        if (normalizeBookText(cleanSearchText(a)).isNotEmpty)
          normalizeBookText(cleanSearchText(a)),
    ];
    final a = normalizeBookText(cleanSearchAuthor(author));
    var total = 0;
    for (final kw in terms) {
      var titleBest = 0;
      // 主书名分档与原口径完全一致：精确 > 前缀（补得少优先）> 包含（靠前优先）。
      if (t == kw) {
        titleBest = 10000000;
      } else if (t.startsWith(kw)) {
        titleBest = 8000000 + _closer((t.length - kw.length) * 60000);
      } else if (t.contains(kw)) {
        titleBest = 6000000 + _closer(t.indexOf(kw) * 60000);
      }
      // 曾用名/别名单独一档：精确命中放最前，但略低于主书名精确，
      // 前缀/包含也略低于主书名同档，避免别名压过正主。
      for (final alias in aliasNorms) {
        int score = 0;
        if (alias == kw) {
          score = 9600000;
        } else if (alias.startsWith(kw)) {
          score = 7800000 + _closer((alias.length - kw.length) * 60000);
        } else if (alias.contains(kw)) {
          score = 5800000 + _closer(alias.indexOf(kw) * 60000);
        }
        if (score > titleBest) titleBest = score;
      }
      total += titleBest;
      // 作者分档：精确命中 < 书名包含档（保持「书名命中优先」的旧口径），
      // 但作者搜索拉回来的作品（authorMatched）在同档里再靠前一点。
      if (a == kw) {
        total += 4000000 + (authorMatched ? 100000 : 0);
      } else if (a.contains(kw)) {
        total += 2000000;
      }
    }
    return total;
  }

  /// 余量 900000 → 0：前缀补齐越少、书名命中位置越靠前，得分越高，
  /// 但最多只到 0.9 档，跨不过相邻的相关性档位。
  static int _closer(int penalty) {
    final v = 900000 - penalty;
    return v < 0 ? 0 : v;
  }

  /// 输入中联想候选的排序：书名精确 > 书名前缀 > 书名包含 > 作者。
  /// 同档里前缀补得少的、包含位置靠前的优先，再按原顺序。
  static List<String> rankSuggestions(
    String keyword, {
    required Iterable<String> history,
    required Iterable<Book> shelf,
    Iterable<String> extraTitles = const <String>[],
    Iterable<String> extraTerms = const <String>[],
    int limit = 8,
  }) {
    final q = normalizeBookText(keyword);
    if (q.isEmpty) return const [];
    final seen = <String>{};
    final scored = <(int rank, int near, int order, String text)>[];
    var order = 0;

    void add(String raw, {required bool title, String? match}) {
      final v = raw.trim();
      if (v.isEmpty || seen.contains(v)) return;
      final n = normalizeBookText(match == null ? v : match);
      if (n.isEmpty) return;
      int rank;
      int near = 0;
      if (title) {
        if (n == q) {
          rank = 5;
        } else if (n.startsWith(q)) {
          rank = 4;
          near = n.length - q.length;
        } else if (n.contains(q)) {
          rank = 3;
          near = n.indexOf(q);
        } else {
          return;
        }
      } else {
        if (n.startsWith(q)) {
          rank = 2;
          near = n.length - q.length;
        } else if (n.contains(q)) {
          rank = 1;
          near = n.indexOf(q);
        } else {
          return;
        }
      }
      seen.add(v);
      scored.add((rank, near, order++, v));
    }

    for (final h in history) {
      add(h, title: true);
    }
    for (final b in shelf) {
      add(b.name, title: true);
      // 书架里记的是新书名时，旧书名/别名也能把这本书联想出来。
      for (final a in b.aliases) {
        add(b.name, title: true, match: a);
      }
      add(b.author, title: false);
    }
    // 本地热词（人人书库发现页书名）与分类名也参与联想，零网络请求。
    for (final x in extraTitles) {
      add(x, title: true);
    }
    for (final x in extraTerms) {
      add(x, title: false);
    }
    scored.sort((x, y) {
      final r = y.$1.compareTo(x.$1);
      if (r != 0) return r;
      final n = x.$2.compareTo(y.$2);
      if (n != 0) return n;
      return x.$3.compareTo(y.$3);
    });
    return [for (final s in scored.take(limit)) s.$4];
  }

  /// 输入联想的在线结果：同名去重（留权重高的源）、丢掉与关键词无关的、
  /// 按相关性排序后只留前几条。番茄搜「诡秘」会返回一堆同人，书名里根本
  /// 没有这两个字，这类不能拿来当联想。
  static List<Book> rankBooks(
    String keyword,
    Iterable<Book> books, {
    int limit = 6,
  }) {
    final best = <String, Book>{};
    for (final b in books) {
      final k =
          '${normalizeBookText(cleanSearchText(b.name))}|${normalizeBookText(cleanSearchAuthor(b.author))}';
      final cur = best[k];
      if (cur == null || weightOfBook(b) > weightOfBook(cur)) best[k] = b;
    }
    final list = best.values.where((b) => relevanceOfBook(keyword, b) > 0).toList();
    final sorted = sortByRelevanceThenWeight(
      list,
      keyword: keyword,
      title: (b) => b.name,
      author: (b) => b.author,
      aliases: (b) => b.aliases,
      authorMatched: (b) => b.authorMatched,
      weight: weightOfBook,
    );
    return limit > 0 && sorted.length > limit
        ? sorted.sublist(0, limit)
        : sorted;
  }

  /// 搜索结果两级稳定排序：文本相关性优先，同分再看书源权重（番茄靠前），
  /// 完全相同则保留原始到达顺序（Dart 的 List.sort 不稳定）。
  static List<T> sortByRelevanceThenWeight<T>(
    List<T> items, {
    required String keyword,
    required String Function(T) title,
    required String Function(T) author,
    Iterable<String> Function(T)? aliases,
    bool Function(T)? authorMatched,
    required int Function(T) weight,
  }) {
    final terms = relevanceTerms(keyword);
    final scores = <int>[
      for (final item in items)
        relevanceWithTerms(
          terms,
          title(item),
          author(item),
          aliases: aliases?.call(item) ?? const <String>[],
          authorMatched: authorMatched?.call(item) ?? false,
        ),
    ];
    final weights = <int>[for (final item in items) weight(item)];
    final order = List<int>.generate(items.length, (i) => i);
    order.sort((x, y) {
      final relevance = scores[y].compareTo(scores[x]);
      if (relevance != 0) return relevance;
      final w = weights[y].compareTo(weights[x]);
      if (w != 0) return w;
      return x.compareTo(y);
    });
    return order.map((i) => items[i]).toList();
  }

  /// 搜索结果组排序：关键词相关性优先，其次书源优先级（权重），同分保持到达顺序。
  ///
  /// 用于「聚合小说搜索」的默认展示：先按与关键词的相关性排，完全无关（得分为 0）的排最后；相关性相同时再按 番茄 → 七猫 → 人人书库 → 其它书源。
  static List<T> sortBySourcePriority<T>(
    List<T> items, {
    required String keyword,
    required String Function(T) title,
    required String Function(T) author,
    Iterable<String> Function(T)? aliases,
    bool Function(T)? authorMatched,
    required int Function(T) weight,
  }) {
    final terms = relevanceTerms(keyword);
    final scores = <int>[
      for (final item in items)
        relevanceWithTerms(
          terms,
          title(item),
          author(item),
          aliases: aliases?.call(item) ?? const <String>[],
          authorMatched: authorMatched?.call(item) ?? false,
        ),
    ];
    final weights = <int>[for (final item in items) weight(item)];
    final order = List<int>.generate(items.length, (i) => i);
    order.sort((x, y) {
      final relevance = scores[y].compareTo(scores[x]);
      if (relevance != 0) return relevance;
      final w = weights[y].compareTo(weights[x]);
      if (w != 0) return w;
      return x.compareTo(y);
    });
    return order.map((i) => items[i]).toList();
  }

  /// 【漫画图片请求头钩子】按虚拟章节地址里的图源 id 返回 UA / Referer / Origin。
  /// 多图源下每个 CDN 的防盗链规则不同，阅读页不能再用写死的 Referer。
  static Map<String, String> Function(String chapterUrl, String imageUrl)?
  comicImageHeaders;

  /// 规则图源在图片规则里写的请求头（`...@Header:{Referer:host}`）。
  ///
  /// 规则里的 Referer 是作者按站点防盗链调好的，比「按章节页 origin 猜」
  /// 准得多，所以取图时要优先用。章节地址本身不带源信息，只能在这里记一份。
  static final Map<String, Map<String, String>> _chapterRuleHeaders = {};

  /// 取某一话在图片规则里声明的请求头；没有则返回 null。
  static Map<String, String>? ruleHeadersFor(String chapterUrl) =>
      _chapterRuleHeaders[chapterUrl];

  /// 记一份章节页请求头。条目只增不减会慢慢变大，超过 400 条就整批清空
  /// ——丢掉的只是「本进程内还记得的图片请求头」，下一次 loadComicPages
  /// 会重新写回来，不影响正确性。
  static void _rememberChapterHeaders(String url, Map<String, String> h) {
    if (_chapterRuleHeaders.length > 400) _chapterRuleHeaders.clear();
    _chapterRuleHeaders[url] = h;
  }

  /// 注册代码内置的图源（不写进 assets/sources.json）。
  void registerBuiltin(BookSource src) {
    _store(src);
    _builtinUrls.add(src.url);
  }

  List<BookSource> get all => List.unmodifiable(_sources);

  /// 普通列表/管理页可见的源：成人源在总开关关闭时隐藏。
  List<BookSource> get visibleAll =>
      List.unmodifiable(_sources.where(_adultVisible));

  List<BookSource> get enabled => _sources
      .where((s) => _adultVisible(s) && s.enabled && s.canSearch)
      .toList();

  List<BookSource> byKind(MediaKind kind) =>
      _sources.where((s) => _adultVisible(s) && s.type == kind).toList();

  List<BookSource> enabledOf(MediaKind kind) {
    final list = _sources
        .where(
          (s) => _adultVisible(s) && s.enabled && s.canSearch && s.type == kind,
        )
        .toList();
    // 默认搜索源顺序：番茄免费小说 > 七猫免费小说 > 人人书库 > 其它。
    // 权重相同的保持内置顺序（List.sort 不保证稳定性，这里带原下标）。
    final indexed = list.asMap().entries.toList()
      ..sort((a, b) {
        final w = weightOfSource(b.value.url)
            .compareTo(weightOfSource(a.value.url));
        return w != 0 ? w : a.key.compareTo(b.key);
      });
    return [for (final e in indexed) e.value];
  }

  /// 成人小说源：已开启成人门禁时返回全部可搜索的 18+ 文本源。
  /// 这里不看单源 enabled（资产里大量成人源默认是关的），18+ 页统一按
  /// 门禁接管，搜索时由并发池按结果自然过滤掉失效源。
  List<BookSource> get adultNovelSources => adultUnlocked
      ? _sources
            .where((s) => s.isAdult && s.canSearch && s.type == MediaKind.novel)
            .toList(growable: false)
      : const <BookSource>[];

  File? _userFile;

  /// 内置源默认开关的「体检版本」。
  ///
  /// 每次重新跑体检、调整默认启用的源之后把它 +1：老用户的
  /// user_sources.json 里存着上一版的开关状态，如果无条件套用，
  /// 新体检判定为失效的源会被旧的 true 重新拉起来。
  ///
  /// v3：异次元加密规则解密后重跑体检，扩展源从 377 条裁到 9 条。
  /// v6：按真实搜索/目录/正文链路重跑，稳定源默认开启，失效源默认关闭。
  /// v7：清掉 301 到死链 / 假搜索的 10 条源（biqubao9、biqudu、biquge345、biqvge99、shuq、vipsk、ebookbao、znxdxs、xuankuge 旧域名、iqiyi 文学），玄幻阁换到新域名 xuanhuange.net 并修正目录选择器。
  /// v8：【v1.30.6】对 1222 个域名做了一遍根地址探活（curl 级，http/https 各试），
  ///     284 个域名彻底连不上（DNS 失败 / 连接拒绝 / 超时，响应码 0），
  ///     对应 301 条源。这些源的 `enabled` 在资产里改成 false ——
  ///     规则留着（想试可以手动开），但不该在默认搜索里占预算。
  ///     403/5xx 的 76 条**没有动**：那是反爬/限流，换个 UA 或过一会儿能过，
  ///     不等于站点死了。
  /// v9：【批29】逐条实网搜索复检（3 个关键词 + 繁体转简体 + 失败源二轮复核 +
  ///     根地址两探）：252 个完全连不上的源从资产中删除并加入 dead_sources.json；
  ///     673 条可达但搜不到的源保留规则、默认 enabled=false；
  ///     280 条搜索命中源全部 enabled=true，默认参与搜索。
  static const int kHealthVersion = 9;

  Future<void> init(Directory dir) async {
    _userFile = File('${dir.path}/user_sources.json');
    _statFile = File('${dir.path}/source_stats.json');
    try {
      if (await _statFile!.exists()) {
        final j = jsonDecode(await _statFile!.readAsString());
        if (j is Map) {
          for (final e in j.entries) {
            final v = e.value;
            if (v is! Map) continue;
            _stat[e.key.toString()] = _SourceStat(
              ok: (v['ok'] as num?)?.toInt() ?? 0,
              fail: (v['fail'] as num?)?.toInt() ?? 0,
              ms: (v['ms'] as num?)?.toInt() ?? 0,
              lastFailAt: (v['last_fail_at'] as num?)?.toInt() ?? 0,
            );
          }
        }
      }
    } catch (_) {
      // 统计坏了不影响搜索，从零开始。
    }

    // 先读黑名单。按优先级装入各包，同址保留第一份规则。
    // 【批 124】优先读预编译二进制 `assets/sources_bin.bin`：省掉 6 次
    // JSON 解码与中间 Map，资产缺失/损坏时自动回落原来的 JSON 包路径。
    await Future.wait([_loadDeadSources(), _loadRanks()]);
    final builtinFromBin = await _loadBuiltinBin();
    if (!builtinFromBin) {
      for (final asset in const [
        'sources',
        'sources_extra',
        'sources_live',
        'sources_pool',
        'sources_fresh',
        'sources_pack',
      ]) {
        await _loadAsset('assets/$asset.json');
      }
    }

    // 3. 用户遗留的开关状态 / 自定义源
    if (await _userFile!.exists()) {
      try {
        final saved = jsonDecode(await _userFile!.readAsString()) as Map;
        _adultUnlocked = saved['adultUnlocked'] == true;
        // 旧版本留下的开关可能指向已经失效的源，体检版本对不上就整批忽略，
        // 采用资产里的新默认值；用户之后的手动开关照常保存。
        final ver = (saved['healthVersion'] as int?) ?? 0;
        if (ver >= kHealthVersion) {
          final states =
              (saved['states'] as Map?)?.cast<String, bool>() ??
              <String, bool>{};
          for (final s in _sources) {
            if (states.containsKey(s.url)) s.enabled = states[s.url]!;
          }
        }
        // 用户手动选过的镜像域名：与 healthVersion 无关，升级也要保留。
        final mirrors =
            (saved['mirrors'] as Map?)?.cast<String, String>() ??
            <String, String>{};
        for (final s in _sources) {
          final pick = mirrors[s.url];
          if (pick != null && s.hostOptions.contains(pick)) {
            s.selectedMirror = pick;
          }
        }
        for (final j in (saved['custom'] as List? ?? [])) {
          final src = BookSource.fromJson(j as Map<String, dynamic>);
          if (_deadUrls.contains(src.url)) continue;
          if (!_byUrl.containsKey(src.url)) _store(src);
        }
      } catch (_) {}
    }

    // 4. 订阅状态（哪些仓库参与自动更新、上次同步时间、上游地址集）
    await _loadSubs(dir);
    // 5. 老用户升级：订阅包里已经导入但被旧逻辑关掉的稳定源，补开一次。
    await _applySubDefaultsOnce();
  }

  /// 把实测通过的订阅源补开一次。
  ///
  /// 只在版本号落后时执行：用户之后在源商店手动关掉的源不会被再次拉起。
  Future<void> _applySubDefaultsOnce() async {
    if (_subDefaultsVersion >= kSubDefaultsVersion) return;
    final urls = <String>{};
    for (final sub in _subs) {
      if (!sub.enabled) continue;
      final healthy = kHealthySubscriptionSources[sub.url];
      if (healthy != null) urls.addAll(healthy);
    }
    for (final url in urls) {
      if (_deadUrls.contains(url)) continue;
      _byUrl[url]?.enabled = true;
    }
    _subDefaultsVersion = kSubDefaultsVersion;
    await _persistSubs();
  }

  /// 读历史体检里判定 dead 的 URL。资产缺失时降级为空集，不影响启动。
  Future<void> _loadDeadSources() async {
    try {
      final raw = await rootBundle.loadString(kDeadSourcesAsset);
      final list = jsonDecode(raw) as List;
      for (final u in list) {
        final s = (u as String).trim();
        if (s.isNotEmpty) _deadUrls.add(s);
      }
    } catch (_) {}
  }

  /// 预编译书源索引（`tool/build_sources_bin.dart` 生成）。
  static const String kSourcesBinAsset = 'assets/sources_bin.bin';

  /// 读预编译书源二进制；全部注册成功返回 true，任一环节异常返回 false
  /// 由调用方整条回落 JSON 包（半截注册会漏源，所以先完整解码再注册）。
  Future<bool> _loadBuiltinBin() async {
    try {
      final data = await rootBundle.load(kSourcesBinAsset);
      final bytes = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      final list = decodeSourcesBin(bytes);
      if (list == null) return false;
      for (final src in list) {
        if (src.url.isEmpty || _deadUrls.contains(src.url)) continue;
        if (!_byUrl.containsKey(src.url)) registerBuiltin(src);
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 读一个内置资产；同一个 bookSourceUrl 只保留第一条（精选源优先于扩展源）。
  Future<void> _loadAsset(String path) async {
    try {
      final raw = await rootBundle.loadString(path);
      final list = jsonDecode(raw) as List;
      for (final j in list) {
        final src = BookSource.fromJson(j as Map<String, dynamic>);
        if (src.url.isEmpty || _deadUrls.contains(src.url)) continue;
        if (!_byUrl.containsKey(src.url)) registerBuiltin(src);
      }
    } catch (_) {
      // 资产缺失不应阻断启动（老版本升级上来时可能没有 sources_extra.json）
    }
  }

  Future<void> persist() async {
    if (_userFile == null) return;
    final data = {
      'healthVersion': kHealthVersion,
      'adultUnlocked': _adultUnlocked,
      'states': {for (final s in _sources) s.url: s.enabled},
      'mirrors': {
        for (final s in _sources)
          if (s.selectedMirror != null && s.selectedMirror!.isNotEmpty)
            s.url: s.selectedMirror!,
      },
      'custom': _sources
          .where((s) => !_builtinUrls.contains(s.url))
          .map((s) => s.toJson())
          .toList(),
    };
    await atomicWriteString(_userFile!, jsonEncode(data));
  }

  /// 兼容三种常见上游形制：裸数组、单个书源对象、`{sources:[...]}` / `{data:[...]}` 包装。
  static List<dynamic> _legadoItems(dynamic data) {
    if (data is List) return data;
    if (data is Map && data['sources'] is List) {
      return data['sources'] as List;
    }
    if (data is Map && data['data'] is List) {
      return data['data'] as List;
    }
    return <dynamic>[data];
  }

  /// 导入 Legado 书源（单条或数组）或本 App 格式
  Future<int> importFromJson(String text) async {
    dynamic data;
    try {
      data = jsonDecode(text);
    } catch (_) {
      throw const FormatException('不是合法的 JSON');
    }
    final items = _legadoItems(data);
    var added = 0;
    for (final j in items) {
      if (j is! Map) continue;
      final src = BookSource.fromJson(j.cast<String, dynamic>());
      if (src.url.isEmpty || _deadUrls.contains(src.url)) continue;
      // 新导入的源一律默认关闭，由用户自己决定要不要启用（站点可用性未知）
      src.enabled = false;
      // 用户导入与内置包不同，后到的规则覆盖同址条目并移至末尾。
      _store(src, moveToEnd: true);
      added++;
    }
    if (added > 0) await persist();
    return added;
  }

  // ---------------- 搜索 ----------------

  /// 跨源搜索。
  ///
  /// [onlySource] 非空时只搜这一个源（书源地址，`BookSource.url`），
  /// 用于「找书 → 指定书源」：用户明知哪家书全，就不必等 300 个源全跑一遍。
  ///
  /// [skipUrls] 本轮不搜的源（两段式搜索的第二段用它跳过第一段已经扫过的），
  /// 传的是 `BookSource.url`，不是域名 —— 同一域名的镜像算两个源。
  ///
  /// [includeDisabled] 连**未启用的**源一起搜（v1.26.42）。
  /// 默认关：开关是用户省流量的手段，不能因为 AI 好奇就绕开。但 AI 在
  /// 「用户明确要找一本某处确实有的书」时需要一个更宽的网 —— 启用源只有
  /// 十来个，而库里躺着几百个。由调用方显式传 true，语义是「这一轮陪我
  /// 广撒网」，不改任何源的持久化开关。
  Stream<SourceSearchResult> search(
    String keyword, {
    int concurrency = 6,
    MediaKind? kind,
    String? onlySource,
    bool onlyAdult = false,
    int maxSources = 0,
    Set<String> skipUrls = const {},
    bool includeDisabled = false,
    void Function(int count)? onTargetCount,
  }) {
    final controller = StreamController<SourceSearchResult>();
    // 输入联想会在每次停顿时开一轮，上一轮必须能真停：只 cancel 订阅的话
    // 排队中的源还会继续发请求，打字快一点就会堆几十个并发。
    var cancelled = false;
    controller.onCancel = () {
      cancelled = true;
    };
    final pool = includeDisabled
        ? _sources
              .where(
                (s) =>
                    _adultVisible(s) &&
                    s.canSearch &&
                    (kind == null || s.type == kind),
              )
              .toList()
        : (kind == null ? enabled : enabledOf(kind));
    final adultPool = onlyAdult
        ? pool.where((s) => s.isAdult).toList(growable: false)
        : pool;
    final scoped = onlySource == null
        ? adultPool
        : pool.where((s) => s.url == onlySource).toList(growable: false);
    var targets = scoped
        .where((s) => !_pausing(s.url) && !skipUrls.contains(s.url))
        .toList(growable: true);
    // 权重优先（番茄 / 七猫这类内置源永远在前），然后实测等级，再按健康度，
    // 最后按实测速度：能搜、能扒、141ms 就回页的源先跑，4xx/连不上的沉底。
    // 20 秒预算才花在能出结果的源上。
    // 一轮内每个源只查一次健康度和探测信息，比较时直接读分值。
    if (targets.length > 1) {
      final ranked =
          [
            for (var i = 0; i < targets.length; i++)
              (
                targets[i],
                poolWeightOf(
                  targets[i].url,
                  healthScore: healthScore(targets[i].url),
                  rank: rankOf(targets[i].url),
                  probeMs: probeMsOf(targets[i].url),
                ),
                i,
              ),
          ]..sort((a, b) {
            final score = b.$2.compareTo(a.$2);
            // 大量未探测来源的分值相同；显式用原位兜底，避免 Dart 不稳定的
            // List.sort 让同一批书源在不同搜索轮次里换序。
            return score != 0 ? score : a.$3.compareTo(b.$3);
          });
      targets = [for (final item in ranked) item.$1];
    }
    if (maxSources > 0 && targets.length > maxSources) {
      targets = targets.sublist(0, maxSources);
    }
    // 同步告知实际参与搜索的数量，已跳过、冷却或被限量的源不计作超时。
    onTargetCount?.call(targets.length);
    if (targets.isEmpty) {
      final note = scoped.isEmpty
          ? (onlySource != null
                ? '该来源未启用'
                : (includeDisabled ? '书源库里没有可搜索的源' : '没有启用中的书源'))
          : '${scoped.length} 个书源连续请求失败，请稍后重试';
      controller.add(SourceSearchResult.empty(note));
      controller.close();
      return controller.stream;
    }

    var running = 0;
    var index = 0;
    var finished = 0;

    void pump() {
      if (cancelled) return;
      while (running < concurrency && index < targets.length) {
        final src = targets[index++];
        running++;
        // 健康统计 / 失败计数在 [searchOne] 的共享层按「真实请求只记一次」
        // 落库；这里只负责把每个源的结果交给当前这一轮 UI。取消后旧结果
        // 不回写控制器（`cancelled` 守卫），也不再重复记账。
        searchOne(src, keyword)
            .then((books) {
              // 空结果也上报，UI 才能统计真正返回的源数量
              if (!cancelled) controller.add(SourceSearchResult(src, books));
            })
            .catchError((e) {
              if (!cancelled) controller.add(SourceSearchResult.failure(src));
            })
            .whenComplete(() {
              running--;
              finished++;
              if (finished == targets.length) {
                if (!cancelled) controller.close();
              } else {
                pump();
              }
            });
      }
    }

    pump();
    return controller.stream;
  }

  /// 把属于该源域名族的请求 URL 重写到当前选中的域名。
  ///
  /// 只在请求发出前改 host，不改 BookSource.url / Book.sourceUrl（身份标识
  /// 永远用主域名，收藏进度才不会因切换镜像而错位）。外链 CDN 不在域名族里，
  /// 一律原样放过。
  static String applyMirror(String url, BookSource src) {
    final eff = Uri.tryParse(src.effectiveUrl);
    final u = Uri.tryParse(url);
    if (eff == null || u == null || !u.hasScheme) return url;
    final family = src.hostOptions
        .map((h) => Uri.tryParse(h)?.host.toLowerCase())
        .whereType<String>()
        .toSet();
    if (!family.contains(u.host.toLowerCase())) return url;
    return u
        .replace(scheme: eff.scheme, host: eff.host, port: eff.port)
        .toString();
  }

  /// 搜索结果的**稳定分区**：像书页的排前面，不像的（作者页/分类页/站首页/
  /// 搜索结果页）挪到末尾。
  ///
  /// 【为什么不删】实网体检里「点进去加载失败」的 4 条源，全是搜索把
  /// `/author/2818/`、`/sort/4/1/`、别站首页当成了书 —— 这类地址存进书架后再点
  /// 详情，`loadToc` 在栏目页上抓不到目录。但删空会让搜索页一片空白，用户只会
  /// 以为源坏了：这些结果里也可能有判据认不出的真书页，排后面让用户自己翻。
  ///
  /// 【为什么不用 `List.sort`】Dart 的 `sort` 不保证稳定（相同键的相对次序可能
  /// 被打乱，页序就随机跳）。两次 `where` 拼成 `[...ok, ...bad]`，两组内部各自
  /// 保持解析出的原始次序。
  List<Book> _bookPagesFirst(List<Book> books, BookSource src) {
    if (books.length < 2) return books;
    final ok = <Book>[];
    final bad = <Book>[];
    for (final b in books) {
      if (looksLikeBookPage(b.bookUrl, sourceHost: src.effectiveUrl)) {
        ok.add(b);
      } else {
        bad.add(b);
      }
    }
    // 一条合格的都没有 → 原样返回。返回空列表等于把「判据认不出」告诉用户
    // 成「这个源搜不到书」。
    if (ok.isEmpty) return books;
    return [...ok, ...bad];
  }

  static final RegExp _kEncryptedCookieValue = RegExp(
    r'encryptedCookieValue\s*=\s*("(?:\\.|[^"\\])*")',
  );

  // 搜索/落地页/目录首项判断里反复用到的正则：全部静态化，别在热循环里现编。
  static final RegExp _wsRunRe = RegExp(r'\s+');
  static final RegExp _searchParamJsonRe = RegExp(r',\s*\{');
  static final RegExp _junkDirPathRe = RegExp(
    r'/(?:sort|category|class|catalog|list)(?:/|$)',
    caseSensitive: false,
  );
  static final RegExp _junkLongDigitsRe = RegExp(r'\d{3,}');
  static final RegExp _landingTitleSplitRe = RegExp(r'[_|\-–—,，]');
  static final RegExp _landingTocLikeRe = RegExp(
    r'第\s*[0-9一二三四五六七八九十百]+\s*[章回节话]|[0-9]{1,4}\s*[~～]',
  );
  static final RegExp _landingAuthorStripRe = RegExp(r'作\s*者[：:\s]*');
  static final RegExp _landingAuthorSplitRe = RegExp(r'[\s|｜]');

  /// 17mb 模板站（773buy / systemos / ehxl 等）的搜索前置反机器人页：
  /// 页面下发一段 encryptedCookieValue，需要作为 is_human Cookie 原样回传。
  /// 内容每次随机、约 1 小时有效，所以每次命中原样解析、不落盘。
  static Future<FetchResult?> _retryHumanChallenge(
    BookSource src,
    FetchResult res,
    String fetchUrl,
    String method,
    String? body,
    Map<String, String> headers,
  ) async {
    final html = res.body;
    if (!html.contains('encryptedCookieValue') && !html.contains('访问验证')) {
      return null;
    }
    final m = _kEncryptedCookieValue.firstMatch(html);
    if (m == null) return null;
    String value;
    try {
      value = jsonDecode(m.group(1)!) as String;
    } catch (_) {
      return null;
    }
    if (value.isEmpty) return null;
    final h = <String, String>{...headers};
    final existing = h['Cookie'] ?? h['cookie'];
    final token = 'is_human=${Uri.encodeQueryComponent(value)}';
    h['Cookie'] = existing == null || existing.isEmpty
        ? token
        : '$existing; $token';
    h.remove('cookie');
    try {
      return await Net.get(
        fetchUrl,
        method: method,
        body: body,
        headers: h,
        referer: src.effectiveUrl,
        timeout: const Duration(seconds: 16),
      );
    } catch (_) {
      return null;
    }
  }

  /// 按单源搜索（性能卡 D3：在途共享入口）。
  ///
  /// 同身份（来源 / 关键词 / 登录代次 / 规则 / 请求参数）的并发调用共用同一
  /// 笔在途请求：联想轮与提交轮撞到同词同源时，后到的消费者直接挂到已有
  /// Future 上，真实网络/适配器请求只发一次。每个消费者独立持有自己的
  /// Future，取消自己的订阅不会打断其他人；健康统计与失败计数只在真实
  /// 请求结算时记一次。
  Future<List<Book>> searchOne(BookSource src, String keyword) {
    final key = _searchIdentityKey(src, keyword);
    final pending = _inflightSearch[key];
    if (pending != null) return pending;

    final completer = Completer<List<Book>>();
    final future = completer.future;
    _inflightSearch[key] = future;
    final watch = Stopwatch()..start();
    performSearch(src, keyword)
        .timeout(searchSourceTimeout)
        .then((books) {
      watch.stop();
      _markStat(src.url, ok: true, ms: watch.elapsedMilliseconds);
      _clearFail(src.url);
      completer.complete(books);
    }).catchError((Object e) {
      watch.stop();
      _markStat(src.url, ok: false, ms: watch.elapsedMilliseconds);
      _failCount[src.url] = (_failCount[src.url] ?? 0) + 1;
      _failAt[src.url] = DateTime.now();
      completer.completeError(e);
    }).whenComplete(() {
      // 只移除仍指向本次 Future 的登记；后到的新请求要能重新发起。
      if (identical(_inflightSearch[key], future)) {
        _inflightSearch.remove(key);
      }
    });
    return future;
  }

  /// 真实搜索请求本体。测试可覆写此方法注入受控替身并计数底层请求次数。
  @visibleForTesting
  Future<List<Book>> performSearch(BookSource src, String keyword) async {
    if (GoSiteAdapters.supports(src)) {
      final raw = await GoSiteAdapters.search(src, keyword);
      return _bookPagesFirst(prepareSearchBooks(raw, keyword), src);
    }
    if (_isFanqie(src)) {
      final resolver = fanqieSearch;
      if (resolver == null) throw Exception('番茄书源尚未初始化');
      final raw = await resolver(keyword);
      return _bookPagesFirst(prepareSearchBooks(raw, keyword), src);
    }
    if (_isQimao(src)) {
      final resolver = qimaoSearch;
      if (resolver == null) throw Exception('七猫书源尚未初始化');
      final raw = await resolver(keyword);
      return _bookPagesFirst(prepareSearchBooks(raw, keyword), src);
    }
    // 分页：只有搜索地址显式写了 {{page}} 的规则源才翻页，最多 3 页；
    // 不写 page 的源多请求只会拿回同一页，反而白耗超时预算。
    final pageAware = src.searchUrl.contains('{{page}}');
    final maxPages = pageAware && !src.catalogSearch ? 3 : 1;
    final collected = <Book>[];
    final seenUrls = <String>{};
    for (var page = 1; page <= maxPages; page++) {
      List<Book> got;
      try {
        got = await _fetchRuleSearchPage(src, keyword, page);
      } catch (_) {
        if (page == 1) rethrow;
        break;
      }
      if (got.isEmpty) break;
      var added = 0;
      for (final b in got) {
        if (seenUrls.add(b.bookUrl)) {
          collected.add(b);
          added++;
        }
      }
      // 后一页全是重复/没有新书：站方不分页或已到底。
      if (page > 1 && added == 0) break;
      // 只有 1 条多半是「搜索命中即跳转」的落地页结果，不再翻。
      if (got.length < 2) break;
    }
    final prepared = prepareSearchBooks(collected, keyword);
    // 【v1.30.5】「目录当检索」的源：搜索页返回的是全站书目，必须在这里
    // 按关键词筛一遍。否则用户搜「恶役少爷」，列出来的是全站 58 本 ——
    // 看着像搜索坏了，其实只是没筛。
    if (src.catalogSearch) {
      final hit = prepared
          .where((b) => relevanceOfBook(keyword, b) > 0)
          .toList(growable: false);
      return _bookPagesFirst(hit, src);
    }
    return _bookPagesFirst(prepared, src);
  }

  /// 抓取并解析规则书源的某一页搜索结果。
  ///
  /// page=1 时还负责「搜索命中即跳转到书页」的落地兜底；之后页失败只丢失
  /// 后续页，不推翻前面已经拿到的结果。
  Future<List<Book>> _fetchRuleSearchPage(
    BookSource src,
    String keyword,
    int page,
  ) async {
    final parsed = _parseSearchUrl(
      src.searchUrl,
      keyword,
      src.effectiveUrl,
      page: page,
    );
    if (parsed == null) throw Exception('搜索规则无效');
    final fetchUrl = applyMirror(parsed.url, src);
    if (src.searchPreUrl.trim().isNotEmpty) {
      try {
        var pre = _fillSearchTemplate(
          src.searchPreUrl.trim(),
          keyword,
          src.effectiveUrl,
        );
        pre = applyMirror(RuleEngine.resolveUrl(src.effectiveUrl, pre), src);
        await Net.get(
          pre,
          headers: src.requestHeaders,
          referer: src.effectiveUrl,
          timeout: const Duration(seconds: 12),
        );
      } catch (_) {}
    }
    final baseHeaders = {...src.requestHeaders, ...?parsed.headers};
    var res = await Net.get(
      fetchUrl,
      method: parsed.method,
      body: parsed.body,
      headers: baseHeaders,
      referer: src.effectiveUrl,
      timeout: const Duration(seconds: 16),
      charset: parsed.charset,
    );
    final challenged = await _retryHumanChallenge(
      src,
      res,
      fetchUrl,
      parsed.method,
      parsed.body,
      baseHeaders,
    );
    if (challenged != null) res = challenged;
    // POST 302：Dart http 不对 POST 302 自动改 GET 跟随（浏览器会），只拿到空
    // body。33言情/醉爱的搜索正是 POST /search.html → 302 /search/<id>/1.html。
    // 这里按浏览器语义手动 GET 一次 Location（最多 3 跳），带 host Cookie。
    var hop = 0;
    while (res.status >= 301 && res.status <= 308 && hop < 3) {
      final loc = res.headers['location'] ?? '';
      if (loc.isEmpty) break;
      final next = RuleEngine.resolveUrl(
        res.finalUrl.trim().isEmpty ? fetchUrl : res.finalUrl.trim(),
        loc,
      );
      res = await Net.get(
        next,
        headers: baseHeaders,
        referer: fetchUrl,
        timeout: const Duration(seconds: 16),
        charset: parsed.charset,
      );
      hop++;
    }
    if (res.status >= 400) throw Exception('HTTP ${res.status}');

    final doc = RuleDoc(
      raw: res.body,
      baseUrl: fetchUrl,
      vars: {'key': keyword},
      prelude: src.jsLib,
    );
    final items = await RuleEval.list(src.ruleSearch['bookList'] ?? '', doc);
    if (items.isEmpty) {
      if (page == 1) {
        // 【命中即跳转】不少站（杰奇系的 `search.php?searchkey=` 最典型）在
        // **只命中一本**时不返回结果列表，而是 302 直接落到那本书的详情页。
        // 这时候 `bookList` 永远是空 —— 以前一律当「搜不到」，131 个能搜到目标
        // 书的源里有 115 个死在这一步（结果页无容器可匹配）。
        // 判据只认「地址真的变了 + 落到的页面像书页」，不猜：
        //   · 最终地址 ≠ 请求地址（跟随了跳转）
        //   · 页面上有书名（h1 或 title）与「作者/目录」这类书页特征
        final landing = await landingBook(src, keyword, fetchUrl, res);
        if (landing != null) return [landing];
      }
      return [];
    }

    // 相对地址的基准是「最终落到的那个页面」，不是我们请求的那个地址：
    // 搜索页 302 到 /book/123 之后，结果里的 `./1.html` 指的是 /book/1.html。
    // 用 fetchUrl 补全会拼成 /modules/article/1.html —— 每一条都打不开。
    final pageUrl = res.finalUrl.trim().isEmpty
        ? fetchUrl
        : res.finalUrl.trim();
    // 13 个基础字段 + 可选 alias 规则字段；原生可用时整页结果 × 全部字段
    // 一次网格算完，单格不支持的再逐格回落。
    final aliasRule = const <String>[
      'alias',
      'aliases',
      'originalName',
      'originalBookName',
      'formerName',
      'oldName',
      'original_name',
      'former_name',
    ].map((k) => src.ruleSearch[k] ?? '').firstWhere(
      (v) => v.trim().isNotEmpty,
      orElse: () => '',
    );
    final fieldRules = <String>[
      src.ruleSearch['name'] ?? '',
      src.ruleSearch['bookUrl'] ?? '',
      src.ruleSearch['coverUrl'] ?? '',
      src.ruleSearch['author'] ?? '',
      src.ruleSearch['intro'] ?? '',
      src.ruleSearch['kind'] ?? '',
      src.ruleSearch['lastChapter'] ?? '',
      src.ruleSearch['updateTime'] ?? '',
      src.ruleSearch['status'] ?? '',
      src.ruleSearch['wordCount'] ?? '',
      src.ruleSearch['score'] ?? '',
      src.ruleSearch['readCount'] ?? '',
      src.ruleSearch['tags'] ?? '',
      aliasRule,
    ];
    final grid = await RuleEval.strGrid(items, fieldRules);
    final books = <Book>[];
    for (var idx = 0; idx < items.length; idx++) {
      final n = items[idx];
      final row = grid[idx];
      final rawJson = n.json is Map ? n.json : null;
      var name = cleanSearchText(row[0]);
      if (name.isEmpty && rawJson != null) {
        name = cleanSearchText(jsonBookName(rawJson));
      }
      if (isJunkSearchName(name)) continue;

      var bookUrl = row[1].trim();
      if (bookUrl.isEmpty && rawJson != null) {
        bookUrl = jsonBookUrl(rawJson);
      }
      if (bookUrl.isEmpty) continue;
      bookUrl = RuleEngine.resolveUrl(pageUrl, bookUrl);
      if (!isUsableBookUrl(bookUrl)) continue;

      var author = cleanSearchAuthor(row[3]);
      if (author.isEmpty && rawJson != null) {
        author = jsonAuthor(rawJson);
      }
      if (author.isEmpty && n.isHtml) {
        author = _inferHtmlAuthor(n) ?? '';
      }

      var cover = row[2].trim();
      if (cover.isEmpty && rawJson != null) cover = jsonCover(rawJson);
      // 很多源的搜索规则不写封面，但条目里其实带缩略图，直接兜底。
      // 兜底规则是纯 CSS，只在 HTML 条目上试 —— JSON 条目上套 CSS 只会把
      // 整个对象当文本返回，封面会变成一串 JSON。
      if (cover.isEmpty && n.isHtml) {
        for (final sel in const [
          'img@data-src',
          'img@data-original',
          'img@data-lazy-src',
          'img@data-echo',
          'img@data-url',
          'img@src',
        ]) {
          final v = await RuleEval.str(sel, n);
          if (v.trim().isNotEmpty) {
            cover = v;
            break;
          }
        }
      }

      final introRaw = row[4].trim().isNotEmpty
          ? row[4]
          : (rawJson == null ? '' : jsonIntro(rawJson));
      final lastChapterRaw = row[6].trim().isNotEmpty
          ? row[6]
          : (rawJson == null ? '' : jsonLastChapter(rawJson));
      final wordCountRaw = row[9].trim().isNotEmpty
          ? row[9]
          : (rawJson == null ? '' : jsonWordCount(rawJson));

      final aliases = <String>[
        ..._splitAliasCell(row[13]),
        ...aliasesFromJson(rawJson, primary: name),
        ...extractAliasesFromText(row[4]),
      ];

      books.add(
        Book(
          name: name,
          author: author,
          coverUrl: cover.trim().isEmpty
              ? ''
              : RuleEngine.resolveUrl(pageUrl, cover),
          intro: cleanSearchText(introRaw),
          kind: cleanSearchText(row[5]),
          lastChapter: cleanSearchText(lastChapterRaw),
          updateTime: cleanSearchText(row[7]),
          status: cleanSearchText(row[8]),
          wordCount: cleanSearchText(wordCountRaw),
          rating: cleanSearchText(row[10]),
          heat: cleanSearchText(row[11]),
          tags: cleanSearchText(row[12]),
          bookUrl: bookUrl,
          sourceUrl: src.url,
          sourceName: src.name,
          mediaType: src.type,
          aliases: aliases,
        ),
      );
    }
    return books;
  }

  static List<String> _splitAliasCell(String raw) {
    final s = cleanSearchText(raw);
    if (s.isEmpty) return const <String>[];
    return <String>[
      for (final part in s.split(RegExp(r'[、,，/|;；]')))
        if (cleanSearchText(part).isNotEmpty) cleanSearchText(part),
    ];
  }

  /// 作者规则缺失时的保守兜底：只认列表条目文本里明确写了「作者：xxx」的。
  String? _inferHtmlAuthor(RuleItem item) {
    try {
      final text = item.text;
      final m =
          RegExp(r'作\s*者\s*[:：]?\s*([^\s/|｜,，;；<>]{1,24})').firstMatch(text);
      if (m == null) return null;
      final a = cleanSearchAuthor(m.group(1) ?? '');
      return a.isEmpty ? null : a;
    } catch (_) {
      return null;
    }
  }

  /// 「搜索命中即跳转到书页」的兜底：从落地页里拼出一本书。
  ///
  /// 只在 [res] 的最终地址真的变了、且落地页是书页时返回；否则 null（当作
  /// 真·搜不到）。不做全文猜测 —— 猜错的代价是给用户一本不是他要的书。
  @visibleForTesting
  Future<Book?> landingBook(
    BookSource src,
    String keyword,
    String fetchUrl,
    FetchResult res,
  ) async {
    final landing = res.finalUrl.trim();
    if (landing.isEmpty) return null;
    final from = Uri.tryParse(fetchUrl);
    final to = Uri.tryParse(landing);
    if (from == null || to == null) return null;
    // 地址没变也不一定没跳：有的站把结果页和书页做在同一个地址上（按命中
    // 数量就地渲染）。所以「地址没变」只提高证据门槛（必须有实打实的目录
    // 容器 + h1），不直接否决。
    final samePath = from.path == to.path && from.query == to.query;

    final probe = res.body.isEmpty ? null : LandingProbeNative.probe(res.body);
    final String h1;
    final String titleTag;
    final int tocLike;
    final bool hasTocContainer;
    final String author;
    final String rawCover;
    if (probe != null) {
      h1 = probe.h1;
      titleTag = probe.title;
      tocLike = probe.tocLike;
      hasTocContainer = probe.hasTocContainer;
      author = probe.author;
      rawCover = probe.cover;
    } else {
      final root = html_parser.parse(
        res.body.isEmpty ? '<html></html>' : res.body,
      );
      h1 = _plain(root.querySelector('#info h1') ?? root.querySelector('h1'));
      titleTag = _plain(root.querySelector('title'));
      tocLike = root
          .querySelectorAll('a[href]')
          .where((a) => _landingTocLikeRe.hasMatch(a.text))
          .length;
      hasTocContainer =
          root.querySelector(
            '#list, #chapterlist, .listmain, .chapterlist, #acontent, .book_list, .catalog-grid',
          ) !=
          null;
      var a = '';
      for (final p in root.querySelectorAll(
        '#info p, .book-info p, .bookinfo p',
      )) {
        final t = _plain(p);
        if (t.contains('作') && t.contains('者')) {
          a = t
              .replaceAll(_landingAuthorStripRe, '')
              .split(_landingAuthorSplitRe)
              .first
              .trim();
          if (a.isNotEmpty) break;
        }
      }
      author = a;
      var raw = '';
      for (final sel in const [
        '#fmimg img',
        '#info img',
        '.book-img img',
        '.cover img',
      ]) {
        final img = root.querySelector(sel);
        var v = (img?.attributes['src'] ?? '').trim();
        if (v.isEmpty) v = (img?.attributes['data-src'] ?? '').trim();
        if (v.isNotEmpty) {
          raw = v;
          break;
        }
      }
      rawCover = raw;
    }

    // 书名：h1 优先；没有就用 title 的第一段（去掉站名尾巴）。
    var name = h1;
    if (name.isEmpty && titleTag.isNotEmpty) {
      name = titleTag
          .split(_landingTitleSplitRe)
          .map((s) => s.trim())
          .firstWhere((s) => s.length >= 2, orElse: () => '')
          .trim();
    }
    if (name.isEmpty) return null;

    // 书页特征：有目录容器，或者页面上明说「作者 / 目录 / 最新章节」。
    // 目录容器不按站名写死：数「长得像章节的链接」更稳 —— 二十条以上，
    // 这页就是目录，不管它用 .catalog-grid 还是 #list。
    final hasToc = tocLike >= 20 || hasTocContainer;
    // 【v1.26.94】只认「页面上真有目录」这一条。
    //
    // 以前还允许「页面上出现『作者』或『目录』两个字」—— 这两个字在首页、
    // 分类页、帮助页上到处都是。于是「搜不到 → 站方把页面 302 回首页」会被
    // 当成一本叫「首页」的书塞进结果，用户点进去才发现是站点的门脸。
    if (!hasToc) return null;
    // 落地页是站点根域 = 首页，不可能是书页。
    if (to.path.isEmpty || to.path == '/') return null;
    // 同地址就地渲染时证据还要更硬：书名和目录都得有。
    if (samePath && h1.isEmpty) return null;

    final cover = rawCover.isEmpty
        ? ''
        : RuleEngine.resolveUrl(landing, rawCover);

    return Book(
      name: name,
      author: author,
      coverUrl: cover,
      intro: '',
      kind: '',
      lastChapter: '',
      updateTime: '',
      status: '',
      wordCount: '',
      rating: '',
      heat: '',
      tags: '',
      bookUrl: landing,
      sourceUrl: src.url,
      sourceName: src.name,
      mediaType: src.type,
    );
  }

  /// 节点纯文本，压掉连续空白。
  String _plain(Element? e) => (e?.text ?? '').replaceAll(_wsRunRe, ' ').trim();

  /// 【与验证器共用】**App 唯一**的搜索地址解析实现。
  ///
  /// 单独开成 static 是为了让「书源体检 / 爬站池验证」调的就是这条链，
  /// 而不是各自抄一份近似品 —— 抄出来的那份一旦顺序或编码处理不同，
  /// 测出来「能用」的源装进 App 就搜不到，反之亦然（实测差过两批）。
  static ({
    String url,
    String method,
    String? body,
    Map<String, String>? headers,
    String? charset,
  })?
  parseSearchUrlForTest(
    String raw,
    String keyword,
    String baseUrl, {
    int page = 1,
  }) {
    final r = _parseSearchUrl(raw, keyword, baseUrl, page: page);
    if (r == null) return null;
    return (
      url: r.url,
      method: r.method,
      body: r.body,
      headers: r.headers,
      charset: r.charset,
    );
  }

  static _SearchReq? _parseSearchUrl(
    String raw,
    String keyword,
    String baseUrl, {
    int page = 1,
  }) {
    final s = raw.trim();
    if (s.isEmpty) return null;
    String url = s;
    String method = 'GET';
    String? body;
    String? charset;
    Map<String, String>? headers;

    // Legado 的搜索参数是 `url,{json}` 后缀。JSON 常被格式化过（`, \n {`），
    // 只认紧挨着的 `,{` 会把整串当成 URL，请求出去就是 404 —— 表现为「搜不到」。
    final m = _searchParamJsonRe.firstMatch(s);
    if (m != null && m.start > 0) {
      url = s.substring(0, m.start);
      final optRaw = s.substring(m.start + 1);
      Map<String, dynamic>? opt;
      try {
        opt = (jsonDecode(optRaw) as Map).cast<String, dynamic>();
      } catch (_) {
        // 老版 Legado 源大量使用单引号写法：
        //   `{'method':'POST','charset':'gbk','body':'...'}`
        // 以前 jsonDecode 失败就整段忽略 → POST 变 GET、GBK 声明丢失。
        try {
          final fixed = optRaw.replaceAllMapped(
            RegExp(r"'([^']*)'"),
            (x) => jsonEncode(x.group(1)!),
          );
          opt = (jsonDecode(fixed) as Map).cast<String, dynamic>();
        } catch (_) {
          opt = null;
        }
      }
      if (opt != null) {
        method = (opt['method'] as String? ?? 'GET').toUpperCase();
        body = opt['body'] as String?;
        final cs = opt['charset'];
        if (cs is String && cs.trim().isNotEmpty) charset = cs.trim();
        final h = opt['headers'];
        if (h is Map) headers = h.map((k, v) => MapEntry('$k', '$v'));
      }
    }

    // 【顺序不能反】先填占位符，再补全相对路径。
    //
    // 反过来的后果不是「少填一个参数」，而是**整批源搜不到**：
    // `Uri.parse().resolve()` 会把 URL 里的 `{` `}` 当成非法字符编码掉，
    // `/search.php?searchkey={{key}}` 变成 `...searchkey=%7B%7Bkey%7D%7D`，
    // 之后 `fillTemplate` 再也认不出那个占位符，请求出去搜的就是字面量
    // 「{{key}}」—— 站方返回 404 或空结果页，看起来像「源已死」。
    //
    // 实测 351 条候选里有 10 条卡在这一步（全部 `{{key}}` 未展开 + 404）。
    final pageStr = '$page';
    url = _fillSearchTemplate(
      url.trim(),
      keyword,
      baseUrl,
      page: pageStr,
    );
    url = RuleEngine.resolveUrl(baseUrl, url);
    if (body != null) {
      body = _fillSearchTemplate(
        body,
        keyword,
        baseUrl,
        page: pageStr,
      );
    }
    return _SearchReq(url, method, body, headers, charset: charset);
  }

  /// 展开搜索 URL 里的占位符。规则语法统一放在 [LegadoRule.fillTemplate]，
  /// 体检脚本也调同一个函数，保证「测出来能用」和「实际能用」是一条链路。
  static String _fillSearchTemplate(
    String s,
    String keyword,
    String baseUrl, {
    String page = '1',
  }) => LegadoRule.fillTemplate(
    s,
    key: keyword,
    baseUrl: baseUrl,
    page: page,
  );

  // ---------------- 详情 ----------------

  /// so-novel 的规则格式不定义封面，简介也只有少数源有。
  /// 这里用各站通用的选择器兜底，否则详情页永远是空白封面 + 无简介。
  static const List<String> _coverFallbacks = [
    '#fmimg img@src',
    '#maininfo img@src',
    '.book-img img@src',
    '.bookimg img@src',
    '.book-cover img@src',
    '.cover img@src',
    '#sidebar img@src',
    'meta[property="og:image"]@content',
  ];

  static const List<String> _introFallbacks = [
    '#intro@text',
    '#bookintro@text',
    '.intro@text',
    '.book-intro@text',
    '#bookIntro@text',
    '.intro-info@text',
    '#maininfo p@text',
    'meta[name="description"]@content',
  ];

  Future<String> _firstMatch(List<String> sels, RuleDoc page) async {
    for (final s in sels) {
      try {
        final v = (await RuleEval.strOfDoc(s, page)).trim();
        if (v.isNotEmpty) return v;
      } catch (_) {}
    }
    return '';
  }

  /// 详情 / 目录页面抓取（性能卡 D4）。单独拎一层：测试可覆写它计数底层
  /// 请求次数，单次动作内的响应复用也挂在这一层。
  @visibleForTesting
  Future<FetchResult> fetchDetailPage(
    String url, {
    String? referer,
    Map<String, String>? headers,
  }) => Net.get(url, referer: referer, headers: headers);

  /// 详情 / 目录规则指纹：规则版本、UA、JS 库任一变化都得到不同身份，
  /// 不与旧规则的在途/缓存响应合并。
  static String _detailRuleStamp(BookSource src) {
    final info = src.ruleBookInfo.entries
        .map((e) => '${e.key}=${e.value}')
        .toList()
      ..sort();
    final toc = src.ruleToc.entries
        .map((e) => '${e.key}=${e.value}')
        .toList()
      ..sort();
    return [
      src.url,
      src.effectiveUrl,
      src.goSite,
      src.jsLib,
      src.userAgent,
      ...info,
      ...toc,
    ].join('\u0001');
  }

  /// [diag] 是可选的体检记录：只填数据，**不改变**任何异常/返回行为。
  /// 有十几个调用方（搜索、书架同步、章节比对、封面预热），判错仍由调用方做。
  Future<Book> loadBookInfo(
    Book book,
    BookSource src, {
    SourceLoadDiag? diag,
    ActionResponseScope? reuse,
  }) async {
    diag?.stage = 'detail';
    if (GoSiteAdapters.supports(src)) {
      diag?.viaAdapter = true;
      return GoSiteAdapters.detail(src, book);
    }
    if (_isFanqie(src)) {
      diag?.viaAdapter = true;
      final resolver = fanqieBookInfo;
      if (resolver != null) return resolver(book);
      return book;
    }
    if (_isQimao(src)) {
      diag?.viaAdapter = true;
      final resolver = qimaoBookInfo;
      if (resolver != null) return resolver(book);
      return book;
    }
    final fetchUrl = applyMirror(book.bookUrl, src);
    final headers = src.requestHeaders.isEmpty ? null : src.requestHeaders;
    final reuseScope = reuse;
    final rkey = reuseScope?.keyFor(
      method: 'GET',
      url: fetchUrl,
      headers: headers,
      referer: src.effectiveUrl,
      sourceUrl: src.url,
      ruleStamp: _detailRuleStamp(src),
    );
    var res = rkey != null ? reuseScope!.lookup(rkey) : null;
    if (res == null) {
      res = await fetchDetailPage(
        fetchUrl,
        referer: src.effectiveUrl,
        headers: headers,
      );
      if (rkey != null) reuseScope!.store(rkey, res);
    }
    if (diag != null) {
      diag.status = res.status;
      diag.url = fetchUrl;
    }
    final page = RuleDoc(
      raw: res.body,
      baseUrl: fetchUrl,
      vars: {'bookName': book.name, 'bookAuthor': book.author},
      prelude: src.jsLib,
    );
    final r = src.ruleBookInfo;
    if (r.isEmpty) return book;

    // 详情页 12 个字段一次原生网格求值（旧版逐字段 strOfDoc 串行 12 次 FFI），
    // 且封面/简介通用兜底改到主规则为空时才跑，避免命中规则还白扫 16 个选择器。
    final info = (await RuleEval.strGrid(
      [RuleEval.docItem(page)],
      [
        for (final k in const [
          'coverUrl',
          'intro',
          'name',
          'author',
          'kind',
          'lastChapter',
          'updateTime',
          'status',
          'wordCount',
          'score',
          'readCount',
          'tags',
        ])
          r[k] ?? '',
      ],
    )).first;

    // 注意：resolveUrl(base, '') 会返回 base 本身，
    // 空值必须单独拦住，否则封面会被填成书页地址，取回来是 HTML。
    String absUrl(String raw) =>
        raw.trim().isEmpty ? '' : RuleEngine.resolveUrl(fetchUrl, raw.trim());

    final coverRule = absUrl(info[0]);
    final cover = coverRule.isNotEmpty
        ? coverRule
        : _or(absUrl(await _firstMatch(_coverFallbacks, page)), book.coverUrl);

    final intro = info[1].isNotEmpty
        ? info[1]
        : _or(await _firstMatch(_introFallbacks, page), book.intro);

    return book.copyWith(
      name: _or(info[2], book.name),
      author: _or(info[3], book.author),
      coverUrl: cover,
      intro: intro,
      kind: _or(info[4], book.kind),
      lastChapter: _or(info[5], book.lastChapter),
      updateTime: _or(info[6], book.updateTime),
      status: _or(info[7], book.status),
      wordCount: _or(info[8], book.wordCount),
      rating: _or(info[9], book.rating),
      heat: _or(info[10], book.heat),
      tags: _or(info[11], book.tags),
    );
  }

  // ---------------- 目录 ----------------

  /// 目录首项常见垃圾：站点把分类/导航/「开始阅读」按钮混进目录容器。
  /// 这些一旦被当成第 1 章，阅读器就从分类页/导航页开始读，正文自然空。
  static const List<String> _tocFirstJunk = [
    '欢迎收藏',
    '展开目录',
    '收起目录',
    '最新章节',
    '玄幻奇幻',
    '修真武侠',
    '开始阅读',
    '加入书架',
    '章节目录',
    '返回目录',
    '目录',
  ];

  /// 判断一条**目录条目**是否是不该出现的垃圾首项。
  ///
  /// 纯函数，便于单测。判据宁可窄：只在「标题命中已知导航词」或「链接本身就是
  /// 目录/首页地址」时判 true，不按 URL 形态瞎猜，免得把合法短章名误杀。
  @visibleForTesting
  static bool isJunkTocFirstItem(String name, String url, {String? baseUrl}) {
    final n = name.replaceAll(_wsRunRe, '').trim();
    if (n.isEmpty) return true;
    for (final k in _tocFirstJunk) {
      if (n.contains(k)) return true;
    }
    final u = url.trim();
    if (u.isEmpty) return true;
    final p = Uri.tryParse(u);
    final b = baseUrl == null ? null : Uri.tryParse(baseUrl);
    // 指回目录页本身（相等）、或者指到根/裸域 —— 都不是章节。
    if (b != null && u == baseUrl) return true;
    final path = (p?.path ?? '').trim();
    if (path.isEmpty ||
        path == '/' ||
        path == '/index.html' ||
        path == '/index.htm') {
      return true;
    }
    // 分类/列表页：…/list（末尾无章节数字）、…/sort/、…/category/、…/class/
    if (_junkDirPathRe.hasMatch(path) && !_junkLongDigitsRe.hasMatch(path)) {
      return true;
    }
    return false;
  }

  /// 若目录首项是垃圾就丢掉（只在第 1 条判，避免误杀中间的真章节）。
  @visibleForTesting
  static List<Chapter> dropJunkFirstItem(
    List<Chapter> chapters, {
    String? baseUrl,
  }) {
    if (chapters.isEmpty) return chapters;
    if (!isJunkTocFirstItem(
      chapters.first.name,
      chapters.first.url,
      baseUrl: baseUrl,
    )) {
      return chapters;
    }
    return chapters.sublist(1);
  }

  /// 决定目录请求的「详情页级 tocUrl 规则」用不用、用哪个。
  ///
  /// 返回 null 表示走旧的「无独立目录页」路径（直接抓 bookUrl 出目录）。
  /// 否则 [useBookInfo] 为 true 时需先把 [rule] 在详情页上求值再当目录地址，
  /// 为 false 时直接用 [url]（已含 %s 的顶层模板，id 也一并算好）。
  ///
  /// 【核心修复】很多 Legado 源把完整目录地址写在 `ruleBookInfo.tocUrl`，
  /// 顶层 `tocUrl` 是空的 —— 旧实现只认顶层，于是目录抓不到/抓错。
  @visibleForTesting
  static ({bool useBookInfo, String rule, String url, String id}) pickTocPlan({
    required String topTocUrl,
    required String topTocIdPattern,
    required String bookInfoTocRule,
    required String bookUrl,
  }) {
    final top = topTocUrl.trim();
    final biRule = bookInfoTocRule.trim();
    if (top.isNotEmpty) {
      var id = '';
      if (topTocIdPattern.isNotEmpty) {
        try {
          id = RegExp(topTocIdPattern).firstMatch(bookUrl)?.group(1) ?? '';
        } catch (_) {}
      }
      var url = top;
      if (id.isNotEmpty || !top.contains('%s')) {
        url = top.replaceAll('%s', id);
      }
      return (useBookInfo: false, rule: '', url: url, id: id);
    }
    if (biRule.isNotEmpty) {
      return (useBookInfo: true, rule: biRule, url: '', id: '');
    }
    return (useBookInfo: false, rule: '', url: '', id: '');
  }

  /// [diag] 同 [loadBookInfo]：可选的体检记录，只填数据，不改行为。
  /// [reuse] 为本次动作内的响应复用范围：身份完全一致时复用详情页已抓的页面。
  Future<List<Chapter>> loadToc(
    Book book,
    BookSource src, {
    SourceLoadDiag? diag,
    ActionResponseScope? reuse,
  }) async {
    diag?.stage = 'toc';
    if (GoSiteAdapters.supports(src)) {
      diag?.viaAdapter = true;
      return GoSiteAdapters.toc(src, book);
    }
    if (_isFanqie(src)) {
      diag?.viaAdapter = true;
      final resolver = fanqieToc;
      if (resolver == null) throw Exception('番茄书源尚未初始化');
      return resolver(book);
    }
    if (_isQimao(src)) {
      diag?.viaAdapter = true;
      final resolver = qimaoToc;
      if (resolver == null) throw Exception('七猫书源尚未初始化');
      return resolver(book);
    }
    // ----- 1. 解析独立目录页地址：顶层 tocUrl 优先，回退 ruleBookInfo['tocUrl'] -----
    final plan = pickTocPlan(
      topTocUrl: src.tocUrl,
      topTocIdPattern: src.tocIdPattern,
      bookInfoTocRule: src.ruleBookInfo['tocUrl'] ?? '',
      bookUrl: book.bookUrl,
    );

    var target = book.bookUrl;
    if (plan.useBookInfo) {
      // ruleBookInfo.tocUrl 是一条规则，要先在**详情页**上求值才拿到目录地址。
      final fromInfo = await _resolveBookInfoToc(book, src, plan.rule, reuse: reuse);
      if (fromInfo.isNotEmpty) target = fromInfo;
    } else if (plan.url.isNotEmpty) {
      target = RuleEngine.resolveUrl(book.bookUrl, plan.url);
    }

    // 目录规则也可能带 `@Header:{...}`（部分站点目录页要 Referer/UA 才给全量）
    final tocRule = src.ruleToc['chapterList'] ?? '';
    final tocHeaders = LegadoRule.headersOf(tocRule, baseUrl: src.effectiveUrl);
    final tocAll = {...src.requestHeaders, ...tocHeaders};
    final fetchTarget = applyMirror(target, src);
    final tocHeaderAll = tocAll.isEmpty ? null : tocAll;
    final reuseScope = reuse;
    final tocKey = reuseScope?.keyFor(
      method: 'GET',
      url: fetchTarget,
      headers: tocHeaderAll,
      referer: src.effectiveUrl,
      sourceUrl: src.url,
      ruleStamp: _detailRuleStamp(src),
    );
    var res = tocKey != null ? reuseScope!.lookup(tocKey) : null;
    if (res == null) {
      res = await fetchDetailPage(
        fetchTarget,
        referer: src.effectiveUrl,
        headers: tocHeaderAll,
      );
      if (tocKey != null) reuseScope!.store(tocKey, res);
    }
    if (diag != null) {
      diag.status = res.status;
      diag.url = res.finalUrl.isEmpty ? fetchTarget : res.finalUrl;
    }

    // ----- 2. 多页目录：首屏 + findTocPages 识别到的后续页（旧实现只取首屏）-----
    final bodies = <({String body, String url})>[
      (body: res.body, url: res.finalUrl.isEmpty ? fetchTarget : res.finalUrl),
    ];
    try {
      final firstUrl = bodies.first.url;
      final p1 = findTocPages(res.body, baseUrl: firstUrl);
      // 每一页单独兜底 + 失败重试一次。
      //
      // 【为什么必须隔离】旧实现把整段分页抓取包在一个 try 里：第 5 页
      // `Net.get` 超时抛异常 → 直接跳到外层 catch → 第 6 页连试都没试。
      // www.16kbook.net 实测就是这样从 514 章掉到 400 章的（页面声明 `1/6`，
      // 前 4 页到手，第 5 页偶发超时把第 6 页也带走了）。
      // 这类站是「偶发慢」，隔 2 秒重试一次基本就回 200。
      Future<FetchResult?> fetchPage(String url, String referer) async {
        final headers = {...src.requestHeaders, ...tocHeaders};
        for (var attempt = 0; attempt < 2; attempt++) {
          try {
            final r = await Net.get(
              url,
              referer: referer,
              headers: headers.isEmpty ? null : headers,
            );
            if (r.status >= 200 && r.status < 300) return r;
            if (attempt == 1) return r;
          } catch (_) {
            if (attempt == 1) return null;
          }
          await Future<void>.delayed(const Duration(seconds: 2));
        }
        return null;
      }

      if (p1.isPaged) {
        if (p1.mode == 'next-link') {
          // 单链式：顺着「下一页」一页页走（地址要从上一页里读）。
          var cur = p1.pages.first;
          var ref = firstUrl;
          final visited = <String>{firstUrl};
          for (var hop = 0; hop < 60; hop++) {
            if (!visited.add(cur)) break;
            final r = await fetchPage(cur, ref);
            if (r == null || r.status < 200 || r.status >= 300) {
              if (diag != null) {
                diag.status = r?.status ?? 0;
                diag.url = cur;
              }
              break;
            }
            final actual = r.finalUrl.isEmpty ? cur : r.finalUrl;
            bodies.add((body: r.body, url: actual));
            ref = actual;
            final p = findTocPages(r.body, baseUrl: actual);
            if (!p.isPaged) break;
            cur = p.pages.first;
          }
        } else {
          // 页码组 / 区间组：地址一次性给全，**顺序**抓取，保证目录顺序不抖。
          final visited = <String>{firstUrl};
          for (final cur in p1.pages) {
            if (bodies.length > 80) break;
            if (!visited.add(cur)) continue;
            final r = await fetchPage(cur, firstUrl);
            if (r == null || r.status < 200 || r.status >= 300) {
              if (diag != null) {
                diag.status = r?.status ?? 0;
                diag.url = cur;
              }
              continue;
            }
            final actual = r.finalUrl.isEmpty ? cur : r.finalUrl;
            bodies.add((body: r.body, url: actual));
          }
        }
      }
    } catch (_) {
      // 多页识破失败不能连累首屏：首屏已经拿到。
    }

    // ----- 3. 逐页解析（跳过空 href / 重复 url）-----
    final chapters = <Chapter>[];
    final seen = <String>{};
    for (final b in bodies) {
      final page = RuleDoc(
        raw: b.body,
        baseUrl: b.url,
        vars: {'bookName': book.name, 'bookAuthor': book.author},
        prelude: src.jsLib,
      );
      final items = await RuleEval.list(tocRule, page);
      if (diag != null) diag.parsedItems += items.length;
      if (items.isEmpty) continue;
      // 目录一次几十到上千条：章名/章址两条规则用原生网格整页批量求值，
      // 不再每条 `await RuleEval.str` 两次（上千次 FFI + 微任务）。
      final nameRule = src.ruleToc['chapterName'] ?? 'text';
      final urlRule = src.ruleToc['chapterUrl'] ?? 'href';
      final grid = await RuleEval.strGrid(items, [nameRule, urlRule]);
      for (var idx = 0; idx < items.length; idx++) {
        final name = grid[idx][0];
        final href = grid[idx][1];
        // 空 href 时 resolveUrl 会返回页地址本身，会造出指向目录/书页的假章节
        if (href.trim().isEmpty) continue;
        final u = RuleEngine.resolveUrl(b.url, href);
        if (name.isEmpty || u.isEmpty) continue;
        if (!seen.add(u)) continue;
        chapters.add(Chapter(name: name, url: u));
      }
    }

    // ----- 3b. 规则抓到空 → 走 toc-repair 的通用兜底选择器（纯增益，零额外请求）-----
    if (chapters.isEmpty) {
      final fbBase = bodies.isNotEmpty ? bodies.first.url : fetchTarget;
      final fb = fallbackTocForRule(
        res.body,
        baseUrl: fbBase,
        ruleSelector: tocRule,
      );
      if (fb != null && fb.entries.isNotEmpty) {
        for (final e in fb.entries) {
          if (seen.add(e.url)) chapters.add(Chapter(name: e.title, url: e.url));
        }
      }
    }

    // ----- 4. 首项垃圾跳过（分类页/导航/「开始阅读」按钮…）-----
    final cleaned = dropJunkFirstItem(chapters, baseUrl: fetchTarget);

    final ordered = (src.ruleToc['isDesc'] == 'true' || src.ruleToc['isDesc'] == '1')
        ? cleaned.reversed.toList()
        : cleaned.toList();
    _mergeExtraChapters(ordered, src, fetchTarget);
    return ordered;
  }

  /// 把书源规则里声明的「目录漏列的章节」合入最终目录。
  ///
  /// 有些站点的目录只抓取了标题为阿拉伯数字的章节，中文数字标题（如
  /// 「第两百章」）会被采集器漏掉，但正文页仍可直接阅读。规则在
  /// ruleToc['extraChapters'] 放一个 JSON 数组：
  ///   [{"name": "第两百章 …", "url": "/read/1/2.html",
  ///     "afterUrl": "/read/1/1.html"}]
  /// afterUrl / beforeUrl 可选，指向目录里已有的章节；都没命中则追加到末尾。
  /// 仅补目录展示，不伪造正文、不绕过源站访问限制；解析失败时正常目录照旧返回。
  static void _mergeExtraChapters(
    List<Chapter> ordered,
    BookSource src,
    String baseUrl,
  ) {
    final raw = (src.ruleToc['extraChapters'] ?? '').trim();
    if (raw.isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      final present = ordered.map((c) => c.url).toSet();
      for (final entry in decoded) {
        if (entry is! Map) continue;
        final name = (entry['name'] ?? '').toString().trim();
        final href = (entry['url'] ?? '').toString().trim();
        if (name.isEmpty || href.isEmpty) continue;
        final url = RuleEngine.resolveUrl(baseUrl, href);
        if (url.isEmpty || !present.add(url)) continue;
        final beforeHref = (entry['beforeUrl'] ?? '').toString().trim();
        final afterHref = (entry['afterUrl'] ?? '').toString().trim();
        final before = beforeHref.isEmpty
            ? -1
            : ordered.indexWhere(
                (c) => c.url == RuleEngine.resolveUrl(baseUrl, beforeHref),
              );
        final after = afterHref.isEmpty
            ? -1
            : ordered.indexWhere(
                (c) => c.url == RuleEngine.resolveUrl(baseUrl, afterHref),
              );
        final chapter = Chapter(name: name, url: url);
        if (before >= 0) {
          ordered.insert(before, chapter);
        } else if (after >= 0) {
          ordered.insert(after + 1, chapter);
        } else {
          ordered.add(chapter);
        }
      }
    } catch (_) {
      // 附加目录只是增益：配置损坏时保留源站返回的正常目录。
    }
  }

  /// 在详情页上求 `ruleBookInfo.tocUrl` 的值并绝对化。空值返回 ''。
  ///
  /// [reuse] 为本次动作内的响应复用范围：身份与 `loadBookInfo` 那轮完全一致时
  /// 直接复用已抓的详情页，不再重复 GET。规则带 `@Header` 时请求头不同，
  /// 身份键自然不命中——这是期望行为。
  Future<String> _resolveBookInfoToc(
    Book book,
    BookSource src,
    String rule, {
    ActionResponseScope? reuse,
  }) async {
    try {
      final infoUrl = applyMirror(book.bookUrl, src);
      // ruleBookInfo.tocUrl 也可能带 `@Header:{...}`（如详情页要 Referer/UA），
      // 旧实现只发了源级 requestHeaders，这类源的独立目录页会 403/拿空。
      final infoHeaders = {
        ...src.requestHeaders,
        ...LegadoRule.headersOf(rule, baseUrl: src.effectiveUrl),
      };
      final infoHeaderAll = infoHeaders.isEmpty ? null : infoHeaders;
      // 身份键与 loadBookInfo 逐字段一致：URL / 头 / Referer / sourceUrl / 规则指纹。
      final reuseScope = reuse;
      final infoKey = reuseScope?.keyFor(
        method: 'GET',
        url: infoUrl,
        headers: infoHeaderAll,
        referer: src.effectiveUrl,
        sourceUrl: src.url,
        ruleStamp: _detailRuleStamp(src),
      );
      var res = infoKey != null ? reuseScope!.lookup(infoKey) : null;
      if (res == null) {
        res = await fetchDetailPage(
          infoUrl,
          referer: src.effectiveUrl,
          headers: infoHeaderAll,
        );
        if (infoKey != null) reuseScope!.store(infoKey, res);
      }
      final realBase = res.finalUrl.isEmpty ? infoUrl : res.finalUrl;
      final doc = RuleDoc(
        raw: res.body,
        baseUrl: realBase,
        vars: {'bookName': book.name, 'bookAuthor': book.author},
        prelude: src.jsLib,
      );
      final raw = (await RuleEval.strOfDoc(rule, doc)).trim();
      if (raw.isEmpty) return '';
      return RuleEngine.resolveUrl(realBase, raw);
    } catch (_) {
      return '';
    }
  }

  // ---------------- 正文 ----------------

  Future<List<String>> loadContent(Chapter ch, BookSource src) async {
    if (GoSiteAdapters.supports(src)) {
      return GoSiteAdapters.content(src, ch);
    }
    if (_isFanqie(src)) {
      final resolver = fanqieContent;
      if (resolver == null) throw Exception('番茄书源尚未初始化');
      return resolver(ch);
    }
    if (_isQimao(src)) {
      final resolver = qimaoContent;
      if (resolver == null) throw Exception('七猫书源尚未初始化');
      return resolver(ch);
    }
    final contentRule = src.ruleContent['content'] ?? '';
    final contentHeaders = LegadoRule.headersOf(
      contentRule,
      baseUrl: src.effectiveUrl,
    );
    final fetchUrl = applyMirror(ch.url, src);
    final contentAll = {...src.requestHeaders, ...contentHeaders};
    final res = await Net.get(
      fetchUrl,
      referer: src.effectiveUrl,
      headers: contentAll.isEmpty ? null : contentAll,
    );

    // 【v1.26.99】同一章被拆成 `(第1/3页)` 时，把后半段拼起来。
    //
    // 之前这里只抓一页就收工。凡是正文分页的站（biqu5200 / xiguaks 这类，
    // 实测首屏只有「第(1/3)页」+ 百来字），抓到的就是**页脚**而不是正文 ——
    // 验收里表现为 paras=1、chars=100 出头、评分却莫名其妙 100（那些字本身
    // 不算垃圾，只是不是正文）。
    //
    // 判据全在 page_pager.findContentNextPage 里：同模板 + 页码相邻才算
    // 「同一章的后半段」，跳跃的、文字写着「下一章」的一律不认。这里只负责
    // 循环，最多 8 页 —— 再多就不是分页而是出问题了，硬停下来好过无限抓。
    //
    // 【后半页标「下一章」的那批站】biqu5200 / 4020xs / fushubook / qudushu
    // 把后半页链接的字面写成「下一章」，findContentNextPage 按硬规则必须拒绝
    // （它分不清那到底是同章后半段还是真·下一章），于是首屏永远只有 1/3。
    // 这类站只能由书源自己的 `nextContentUrl` 声明「后半页在哪」：
    // 规则取出地址后由 content_pager.chapterKey 判同章 —— 基址变了
    // （`119756_2` → `119757`）就当场停，绝不把下一章开头拼进本章。
    final nextRule = src.ruleContent['nextContentUrl'] ?? '';
    var body = res.body;
    var pageUrl = res.finalUrl;
    final collected = <String>[body];
    for (var i = 0; i < 8; i++) {
      var next = findContentNextPage(body, currentUrl: pageUrl);
      // 【同章闸】page_pager 的「同模板 + 页码 +1」分不清同章第二页和下一章：
      // biquw 的 `63961893.html → 63961894.html` 两条都满足，实测把后面几十章
      // 全拼了进来（1060 段 / 30089 字）。同章只可能是「同文件 _N 后缀」或
      // 「页面自报 第 x/y 页」。两条都不成立 → 那就是下一章，必须弃用。
      if (next != null &&
          !samePageSeries(next, pageUrl) &&
          !pageSaysMultiPage(body)) {
        next = null;
      }
      next ??= await nextSamePageUrl(body, currentUrl: pageUrl, rule: nextRule);
      if (next == null || next.isEmpty) break;
      final r2 = await Net.get(
        next,
        referer: pageUrl,
        // 同章后续页同样要带 content 规则的 @Header（防盗链/Referer/UA），
        // 旧实现只发了源级 requestHeaders，首屏之后的页会丢。
        headers: contentAll.isEmpty ? null : contentAll,
      );
      if (r2.status < 200 || r2.status >= 300) break;
      collected.add(r2.body);
      body = r2.body;
      pageUrl = r2.finalUrl;
    }

    // 【v1.26.99】拼页后，站点自带的「第(1/3)页」「第 2 / 3 页」这类页码标记
    // 会混进正文首尾（它原本是翻页说明，不是小说内容）。各书源的 cleanTxt 没
    // 覆盖到这种写法，所以在拼页这一层统一剔掉，避免读者在正文里看到「第(1/3)页」。
    final page = RuleDoc(
      raw: _stripPageMarkers(
        collected.length == 1 ? collected.first : collected.join('\n'),
      ),
      baseUrl: fetchUrl,
      vars: {'title': ch.name},
      prelude: src.jsLib,
    );
    final raw = await RuleEval.strOfDoc(contentRule, page);
    if (raw.trim().isEmpty) return const ['（本章内容为空，可能是源站限制或规则失效）'];
    // parseContent 的 scope 参数（包:html 的 Document）在函数体内从未被读取，
    // 以前这里写 `final doc = page.doc;` 只为传它，白付一次 40ms 整页解析；
    // 传 null 完全等价，原生规则引擎成功时整条正文链路不再建 Dart DOM。
    return RuleEngine.parseContent(
      raw,
      null,
      cleanTxt: src.cleanTxt,
      cleanTag: src.cleanTag,
    );
  }

  // ---------------- 漫画 ----------------

  /// 一行里只有页码标记（可带全角括号、空格、中文「页」字）
  static final RegExp _pageMarkerLine = RegExp(
    r'^\s*第?\s*[（(【\[]?\s*\d+\s*/\s*\d+\s*[）)】\]]?\s*页?\s*$',
    multiLine: true,
  );

  /// 行首/行尾粘着的「第(1/3)页」
  static final RegExp _pageMarkerInline = RegExp(
    r'第\s*[（(【\[]?\s*\d+\s*/\s*\d+\s*[）)】\]]?\s*页',
  );

  /// 两个页码标记正则都必须先命中「数字/数字」，但原预检 `contains('/')`
  /// 在所有 HTML 闭合标签上恒为真 —— 等于每章都对整页做两次 replaceAll 并
  /// 复制整份 HTML（正常章节根本没页码标记）。先用一条只扫不分配的预检。
  static final RegExp _pageMarkerNeedRe = RegExp(r'\d\s*/\s*\d');

  /// 剔掉正文里夹带的翻页页码标记行，如「第(1/3)页」「第 2 / 3 页」「（1/3）」。
  ///
  /// 只在**拼页场景**（collected.length > 1）或单页里真的出现这种标记时才生效；
  /// 命中一行内的标记就整行删掉，不动其它文字。分母必须 >1 —— 「第(1/1)页」
  /// 是「只有一页」的正常说明，留着也不碍事，但一并删掉更干净。
  static String _stripPageMarkers(String html) {
    if (!html.contains('/')) return html;
    if (!_pageMarkerNeedRe.hasMatch(html)) return html;
    return html
        .replaceAll(_pageMarkerLine, '')
        .replaceAll(_pageMarkerInline, '');
  }

  static final RegExp _imgTag = RegExp(r'<img\b[^>]*>', caseSensitive: false);
  static final RegExp _attrRe = RegExp(
    r'''(?:data-src|data-original|data-echo|data-lazy-src|src)\s*=\s*["']([^"']+)["']''',
    caseSensitive: false,
  );

  /// 抓一章漫画的所有图片地址（已解析为绝对 URL）
  Future<List<String>> loadComicPages(Chapter ch, BookSource src) async {
    // 内置漫画图源：交给 MangaRepository 的独立解析器。
    // 这样现有「规则引擎 + HTML 图片提取」链路一行都不用动。
    final resolver = comicPageResolver;
    if (resolver != null && ch.url.startsWith('manga:')) {
      return await resolver(ch.url);
    }

    // 本地下载过的章节不走网络
    final rule = src.ruleContent['content'] ?? '';
    // 规则可以在末尾用 `@Header:{Referer:host}` 指定请求头，
    // 章节页和图片本身都要带上，否则防盗链站点直接 403。
    final ruleHeaders = LegadoRule.headersOf(rule, baseUrl: src.effectiveUrl);
    if (ruleHeaders.isNotEmpty) {
      _rememberChapterHeaders(ch.url, ruleHeaders);
    }

    final fetchUrl = applyMirror(ch.url, src);
    final comicAll = {...src.requestHeaders, ...ruleHeaders};
    final res = await Net.get(
      fetchUrl,
      referer: src.effectiveUrl,
      headers: comicAll.isEmpty ? null : comicAll,
    );
    final page = RuleDoc(
      raw: res.body,
      baseUrl: fetchUrl,
      vars: {'title': ch.name},
      prelude: src.jsLib,
    );
    final raw = await RuleEval.strOfDoc(rule, page);
    if (raw.trim().isEmpty) return const [];

    final urls = <String>[];
    final seen = <String>{};

    void add(String u) {
      var v = u.trim();
      if (v.isEmpty) return;
      if (v.startsWith('data:')) return;
      v = RuleEngine.resolveUrl(fetchUrl, v);
      if (v.isEmpty) return;
      if (!seen.add(v)) return;
      urls.add(v);
    }

    // 路径一：图片规则本身就是「多节点的属性」，例如 `amp-img@data-src`、
    // `.viewer img@src`。这时 extract 只能拿到第一张，必须按节点逐个取属性，
    // 否则长图漫画会被截成单页。
    if (_imgAttrRule.hasMatch(
      rule.trim().split('@').last.trim().toLowerCase(),
    )) {
      for (final n in await RuleEval.list(rule, page)) {
        if (!n.isHtml) continue;
        for (final a in _imgAttrs) {
          final v = n.attr(a);
          if (v != null && v.trim().isNotEmpty) {
            add(v);
            break;
          }
        }
      }
    }

    // 路径二：规则返回一段 HTML，从 <img> 标签里提地址
    if (urls.isEmpty) {
      for (final m in _imgTag.allMatches(raw)) {
        final tag = m.group(0)!;
        final a = _attrRe.firstMatch(tag);
        if (a != null) add(a.group(1)!);
      }
    }

    // 路径三：规则直接返回图片地址列表（一行一个或用逗号分隔）
    if (urls.isEmpty) {
      for (final line in raw.split(_urlSplitRe)) {
        if (_httpUrlRe.hasMatch(line.trim())) {
          add(line);
        }
      }
    }
    return urls;
  }

  static final RegExp _urlSplitRe = RegExp(r'[\n,\s]+');
  static final RegExp _httpUrlRe = RegExp(r'^https?://', caseSensitive: false);

  /// 图片属性规则（决定走「按节点逐个取属性」还是「正则扫 <img>」）
  static final RegExp _imgAttrRule = RegExp(
    r'^(data-src|data-original|data-lazy-src|data-echo|data-url|src|content)$',
  );

  static const List<String> _imgAttrs = [
    'data-src',
    'data-original',
    'data-lazy-src',
    'data-echo',
    'data-url',
    'src',
  ];

  // ---------------- 书源体检 ----------------

  /// 探测一个源是否还能用：只发一次搜索请求，看是否拿到结构化的书籍列表
  Future<SourceHealth> checkHealth(BookSource src) async {
    final sw = Stopwatch()..start();
    try {
      // 关键词要挑站内一定有的热门书；用「小说」「漫画」这种类别词
      // 去搜，多数站会返回 0 结果，看上去像源坏了。
      final books = await searchOne(
        src,
        src.type == MediaKind.comic ? '海贼' : '斗破',
      ).timeout(const Duration(seconds: 18));
      sw.stop();
      // 体检是「这个源现在到底能不能用」的唯一可信来源：测通了就把
      // 搜索侧的失败计数一起清掉，否则会出现「体检说可用、搜索里没有它」。
      if (books.isEmpty) {
        _clearFail(src.url);
        return SourceHealth(
          src,
          SourceHealthState.empty,
          sw.elapsedMilliseconds,
        );
      }
      _clearFail(src.url);
      return SourceHealth(src, SourceHealthState.ok, sw.elapsedMilliseconds);
    } catch (_) {
      sw.stop();
      return SourceHealth(src, SourceHealthState.dead, sw.elapsedMilliseconds);
    }
  }

  void resetFailures() {
    _failCount.clear();
    _failAt.clear();
  }

  /// 连续失败几次就先不打它。
  static const int failLimit = 3;

  /// 连续失败是否还在冷却期（纯函数，可单测）。
  ///
  /// [lastFailAt] 缺失（老版本升级上来只有计数、没有时间）时直接放行：
  /// 宁可多打一次请求，也不要让一个源在整个会话里无声消失。
  @visibleForTesting
  static bool pauseAfterFailures({
    required int fails,
    required DateTime? lastFailAt,
    required DateTime now,
    Duration cooldown = failCooldown,
  }) {
    if (fails < failLimit) return false;
    if (lastFailAt == null) return false;
    return now.difference(lastFailAt) < cooldown;
  }

  void _clearFail(String url) {
    _failCount.remove(url);
    _failAt.remove(url);
  }

  /// 这个源要不要在这一轮搜索里跳过。
  ///
  /// 冷却过了就顺手把计数清零 —— 否则它会一直挂在「已暂停」上，
  /// 直到用户重启应用才有机会证明自己已经恢复。
  /// 这个源的健康分（-40 ~ +36，见 [_SourceStat]）。
  int healthScore(String url) {
    final s = _stat[url];
    if (s == null) return 0;
    return SourceRepo.scoreFrom(ok: s.ok, fail: s.fail, ms: s.ms);
  }

  /// 【v1.26.68】给「书源健康度」报告用：把所有**有实际战绩**的源按健康分
  /// 从差到好排出来。只读，不改任何统计。
  ///
  /// 只收 `ok+fail > 0` 的源 —— 从没搜过的源没有战绩，分是 0，
  /// 混进来只会让「最差的 10 个」被一堆没打过仗的源占满。
  List<Map<String, dynamic>> healthSnapshot({int limit = 20}) {
    final rows = <Map<String, dynamic>>[];
    for (final e in _stat.entries) {
      final s = e.value;
      if (s.ok + s.fail == 0) continue;
      final src = _byUrl[e.key];
      rows.add({
        'url': e.key,
        'name': src?.name ?? e.key,
        'enabled': src?.enabled ?? false,
        'ok': s.ok,
        'fail': s.fail,
        'avg_ms': s.ok > 0 ? (s.ms / s.ok).round() : 0,
        'score': SourceRepo.scoreFrom(ok: s.ok, fail: s.fail, ms: s.ms),
        // 【v1.26.89】「这个源该不该关」说得明白点：一次没成功过、失败够多，
        // 且现在正处在熔断期 —— 关掉它不会损失任何命中。
        'dead': shouldBreakDead(
          ok: s.ok,
          fail: s.fail,
          lastFailAtMs: s.lastFailAt,
          now: DateTime.now(),
        ),
      });
    }
    rows.sort((a, b) => (a['score'] as int).compareTo(b['score'] as int));
    return rows.take(limit).toList();
  }

  void _markStat(String url, {required bool ok, required int ms}) {
    final s = _stat.putIfAbsent(url, () => _SourceStat());
    if (ok) {
      s.ok++;
      s.ms += ms;
    } else {
      s.fail++;
      s.lastFailAt = DateTime.now().millisecondsSinceEpoch;
    }
    // 落盘节流：搜索一轮会回调几百次，每次都写盘是自找卡顿。
    _statSave?.cancel();
    _statSave = Timer(const Duration(seconds: 3), () {
      _statSave = null;
      unawaited(_saveStat());
    });
  }

  Future<void> _saveStat() async {
    final f = _statFile;
    if (f == null) return;
    try {
      await atomicWriteString(
        f,
        jsonEncode({
          for (final e in _stat.entries)
            e.key: {
              'ok': e.value.ok,
              'fail': e.value.fail,
              'ms': e.value.ms,
              'last_fail_at': e.value.lastFailAt,
            },
        }),
      );
    } catch (_) {}
  }

  /// 死源熔断时长：0 胜 + 失败 20 次以上的源，6 小时内不再参与搜索。
  ///
  /// 【v1.26.89】用户实测：启用源里 5~10 个是 -64 分的死源（69书吧 0胜26败、
  /// Kadokado 0胜33败），失败次数还在涨 —— 说明每轮搜索都在重撞。90 秒的
  /// 连续失败冷却太短，一轮搜索跑完就过期了。这里加一条「长期战绩」判据：
  /// 一次成功都没有、失败够多的源，认它已经死了，半天内不再试。
  /// 用户手动 source_test 成功一次（ok>0）就自动解除。
  static const Duration deadCooldown = Duration(hours: 6);

  /// 多少次失败（且一次没成功）算「死源」。
  static const int deadFailThreshold = 20;

  /// 纯函数：这个源要不要按「死源」跳过（可单测）。
  @visibleForTesting
  static bool shouldBreakDead({
    required int ok,
    required int fail,
    required int lastFailAtMs,
    required DateTime now,
    Duration cooldown = deadCooldown,
    int threshold = deadFailThreshold,
  }) {
    if (ok > 0 || fail < threshold || lastFailAtMs <= 0) return false;
    return now.millisecondsSinceEpoch - lastFailAtMs < cooldown.inMilliseconds;
  }

  bool _pausing(String url) {
    // 长期死源：先按战绩拦掉，省下的是整轮搜索的预算。
    final st = _stat[url];
    if (st != null &&
        shouldBreakDead(
          ok: st.ok,
          fail: st.fail,
          lastFailAtMs: st.lastFailAt,
          now: DateTime.now(),
        )) {
      return true;
    }
    final fails = _failCount[url] ?? 0;
    if (fails < failLimit) return false;
    final paused = pauseAfterFailures(
      fails: fails,
      lastFailAt: _failAt[url],
      now: DateTime.now(),
    );
    if (!paused) _clearFail(url);
    return paused;
  }

  /// 旧书架地址依次尝试原址、规范化地址、同主机首条。
  /// 统计和订阅更新必须只查 [_byUrl]，避免误改同主机的其他源。
  BookSource? sourceByUrl(String? url) {
    final raw = url?.trim() ?? '';
    if (raw.isEmpty) return null;
    final exact = _byUrl[raw];
    if (exact != null) return exact;
    final uri = Uri.tryParse(raw);
    if (uri == null || uri.host.isEmpty) return null;
    final aliases = _aliases ??= _SourceAliases(_sources);
    return aliases.normalized[_normSourceUrl(uri)] ?? aliases.host[uri.host];
  }

  @visibleForTesting
  static BookSource? matchSource(List<BookSource> pool, String? url) {
    final repo = SourceRepo();
    for (final s in pool) {
      repo._byUrl.putIfAbsent(s.url, () => s);
    }
    return repo.sourceByUrl(url);
  }

  /// [matchSource] 第 2 级用的归一键：`host[:非默认端口][path][?query]`。
  ///
  /// 故意**不含 scheme**（http/https 是同一个站）、不含默认端口（`:80`/
  /// `:443` 只是写法不同）、不带尾斜杠（`/` 与空路径等价）。
  static String _normSourceUrl(Uri u) {
    final host = u.host.toLowerCase();
    if (host.isEmpty) return '';
    var path = u.path;
    while (path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    final port = (u.hasPort && u.port != 80 && u.port != 443)
        ? ':${u.port}'
        : '';
    final query = u.hasQuery ? '?${u.query}' : '';
    return '$host$port$path$query';
  }

  /// 用户在书源页选了某个镜像域名。空串 = 回到主域名。
  Future<void> setMirror(BookSource src, String? host) async {
    final pick = (host == null || host.isEmpty || host == src.url)
        ? null
        : host;
    if (pick != null && !src.hostOptions.contains(pick)) return;
    src.selectedMirror = pick;
    await persist();
  }

  static String _or(String a, String b) => a.trim().isEmpty ? b : a.trim();

  // ---------------- 订阅更新 ----------------

  /// 内置源地址集合（资产 + 代码注册的图源）。这些才允许被上游覆盖。
  Set<String> get builtinUrls => Set.unmodifiable(_builtinUrls);

  List<SourceSubscription> _subs = List.of(kDefaultSubscriptions);
  List<SourceSubscription> get subscriptions => List.unmodifiable(_subs);

  /// 上一次同步时上游给出的全部书源地址；用来识别「上游下线了哪些」。
  final Set<String> _lastUpstreamUrls = {};

  /// 上次成功同步的时间戳（秒），0 = 从未同步过。
  int _lastSyncAt = 0;
  int get lastSyncAt => _lastSyncAt;

  /// 每个订阅地址上次抓到的时间戳，用来跳过「没更新」的仓库。
  final Map<String, int> _subFetchedAt = {};

  int subFetchedAt(String url) => _subFetchedAt[url] ?? 0;

  File? _subFile;

  /// 订阅健康源「默认开启」只补一次的版本号，避免每次同步都把用户手动
  /// 关掉的源重新拉起来。
  static const int kSubDefaultsVersion = 1;
  int _subDefaultsVersion = 0;

  Future<void> _loadSubs(Directory dir) async {
    _subFile = File('${dir.path}/source_subs.json');
    if (!await _subFile!.exists()) return;
    try {
      final j = jsonDecode(await _subFile!.readAsString()) as Map;
      final list = (j['subs'] as List?) ?? const [];
      if (list.isNotEmpty) {
        _subs = [
          for (final e in list)
            if (e is Map)
              SourceSubscription.fromJson(e.cast<String, dynamic>()),
        ].where((s) => s.url.isNotEmpty).toList();
      }
      _lastSyncAt = (j['lastSyncAt'] as num?)?.toInt() ?? 0;
      _subDefaultsVersion = (j['subDefaultsVersion'] as num?)?.toInt() ?? 0;
      for (final e in (j['upstream'] as List?) ?? const []) {
        if (e is String) _lastUpstreamUrls.add(e);
      }
      final fa = (j['fetchedAt'] as Map?) ?? const {};
      for (final e in fa.entries) {
        _subFetchedAt[e.key.toString()] = (e.value as num?)?.toInt() ?? 0;
      }
      // 老版本没有订阅文件时用默认清单；有则尊重用户的启用 / 停用，
      // 只把新版本新增的默认订阅补进去（停用过的不会被这一句改回启用）。
      final deadCount = _subs
          .where((s) => kDeadSubscriptionUrls.contains(s.url))
          .length;
      _subs.removeWhere((s) => kDeadSubscriptionUrls.contains(s.url));
      final known = {for (final s in _subs) s.url};
      for (final d in kDefaultSubscriptions) {
        if (!known.contains(d.url)) _subs.add(d);
      }
      // 真删掉了死订阅就写回一次，别让磁盘上一直留着这几个地址。
      if (deadCount > 0) await _persistSubs();
    } catch (_) {}
  }

  Future<void> _persistSubs() async {
    final f = _subFile;
    if (f == null) return;
    final data = {
      'subs': [for (final s in _subs) s.toJson()],
      'lastSyncAt': _lastSyncAt,
      'subDefaultsVersion': _subDefaultsVersion,
      'upstream': _lastUpstreamUrls.toList()..sort(),
      'fetchedAt': _subFetchedAt,
    };
    await atomicWriteString(f, jsonEncode(data));
  }

  /// 改某个订阅的启用状态。
  Future<void> setSubscriptionEnabled(String url, bool on) async {
    final i = _subs.indexWhere((s) => s.url == url);
    if (i < 0) return;
    final old = _subs[i];
    _subs[i] = old.copyWith(enabled: on);
    try {
      await _persistSubs();
    } catch (_) {
      _subs[i] = old;
      rethrow;
    }
  }

  /// 新增 / 覆盖一条订阅（v1.26.42）。
  ///
  /// AI 侧「我找到一个书源包，帮我加进来」走这里。同名同址视作**覆盖**：
  /// 用户重发一次地址只是想把名字改准，不该在清单里叠出两条一模一样的。
  /// 返回 true 表示这次是新加的。
  Future<bool> addSubscription(SourceSubscription sub) async {
    final i = _subs.indexWhere((s) => s.url == sub.url);
    final isNew = i < 0;
    if (isNew) {
      _subs.add(sub);
    } else {
      _subs[i] = sub;
    }
    await _persistSubs();
    return isNew;
  }

  /// 删掉一条订阅。**不删已导入的源** —— 那些源可能已经被书架里的书依赖着
  /// （读正文还要靠它的规则），删订阅只表示「以后不再跟这个上游同步」。
  Future<bool> removeSubscription(String url) async {
    final index = _subs.indexWhere((s) => s.url == url);
    if (index < 0) return false;
    final deleted = _subs.removeAt(index);
    RecentDeletes.instance.record('书源订阅', () async {
      if (!_subs.any((s) => s.url == url)) {
        _subs.insert(index.clamp(0, _subs.length), deleted);
      }
      await _persistSubs();
    });
    await _persistSubs();
    return true;
  }

  /// 从订阅地址拉一份规则，返回上游源列表；失败抛异常（不返回半份）。
  Future<List<BookSource>> _fetchSubscription(SourceSubscription sub) async {
    final res = await Net.get(
      sub.url,
      timeout: const Duration(seconds: 90),
      headers: const {'Accept': 'application/json, text/plain, */*'},
    );
    if (res.status >= 400) throw Exception('HTTP ${res.status}');
    final body = res.body.trim();
    // CDN 或站点把 JSON 弄丢时会回一页 HTML；直接判失败，
    // 免得把错误页当书源写进库里（那会让整个书源列表变脏）。
    if (body.isEmpty || body.startsWith('<')) {
      throw const FormatException('返回的不是 JSON');
    }
    final dynamic data = jsonDecode(body);
    final items = _legadoItems(data);
    final out = <BookSource>[];
    for (final e in items) {
      if (e is! Map) continue;
      final src = BookSource.fromJson(e.cast<String, dynamic>());
      if (src.url.isEmpty) continue;
      out.add(src);
    }
    if (out.isEmpty) throw const FormatException('这份订阅里没有书源');
    return out;
  }

  /// 订阅同步的串行门：启动期自动同步与手动刷新 / AI 工具触发不能同时跑，
  /// 否则会重复联网、互相覆盖 `_lastUpstreamUrls`，还会提前关掉原生进度通知。
  Future<void> _syncGate = Future<void>.value();

  /// 拉全部（或指定）订阅，比对后应用更新。
  ///
  /// [onlyUrl] 非空时只处理这一个订阅地址（源商店里单独刷新某一份）。
  Future<SourceSyncResult> syncSources({
    bool force = false,
    String? onlyUrl,
    int concurrency = 4,
    void Function(String note)? onProgress,
  }) {
    final task = _syncGate.then(
      (_) => _syncSources(
        force: force,
        onlyUrl: onlyUrl,
        concurrency: concurrency,
        onProgress: onProgress,
      ),
    );
    _syncGate = task.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return task;
  }

  Future<SourceSyncResult> _syncSources({
    bool force = false,
    String? onlyUrl,
    int concurrency = 4,
    void Function(String note)? onProgress,
  }) async {
    final subs = _subs
        .where((s) => s.enabled && (onlyUrl == null || s.url == onlyUrl))
        .toList();
    if (subs.isEmpty) {
      return SourceSyncResult(
        plan: SourceUpdatePlan.empty(),
        failed: const [],
        fetched: 0,
      );
    }

    final upstream = <BookSource>[];
    final upstreamUrls = <String>{};
    final failed = <String>[];
    final defaultEnable = <String>{};
    var fetched = 0;

    // 订阅包可能有很多份，串行拉会让大包把后面的全堵住。这里用固定并发
    // 的小工作池：同时只打 [concurrency] 个站点/CDN，避免把手机网络打满。
    final total = subs.length;
    final workers = concurrency.clamp(1, total);
    final results = <int, _SubFetchResult>{};
    var nextIndex = 0;
    var done = 0;

    for (final sub in subs) {
      defaultEnable.addAll(kHealthySubscriptionSources[sub.url] ?? const {});
    }

    await Native.startSourceSync(
      title: '正在更新书源',
      text: '并行下载 $total 份订阅（同时 $workers 份）',
      total: total,
    );
    onProgress?.call('并行拉取 $total 份订阅（同时 $workers 份）');
    unawaited(
      Native.updateSourceSync(text: '开始并行下载 $total 份', total: total, done: 0),
    );

    Future<void> worker() async {
      while (true) {
        final i = nextIndex++;
        if (i >= total) return;
        final sub = subs[i];
        try {
          final list = await _fetchSubscription(sub);
          _subFetchedAt[sub.url] =
              DateTime.now().millisecondsSinceEpoch ~/ 1000;
          results[i] = _SubFetchResult(list, null);
        } catch (e) {
          // 单个仓库失败不拖累其它仓库：已经拉到的照常参与比对。
          results[i] = _SubFetchResult(null, '${sub.name}：$e');
        }
        done++;
        final note = done >= total
            ? '并行下载完成 $done/$total'
            : '已完成 $done/$total 份';
        onProgress?.call(note);
        unawaited(
          Native.updateSourceSync(text: note, total: total, done: done),
        );
      }
    }

    try {
      await Future.wait([for (var i = 0; i < workers; i++) worker()]);
    } finally {
      await Native.stopSourceSync();
    }

    for (var i = 0; i < total; i++) {
      final r = results[i];
      if (r == null) continue;
      if (r.error != null) {
        failed.add(r.error!);
        continue;
      }
      fetched++;
      for (final s in r.sources!) {
        // 多仓库重复时以订阅顺序为准。
        if (upstreamUrls.add(s.url)) upstream.add(s);
      }
    }

    if (upstream.isEmpty) {
      return SourceSyncResult(
        plan: SourceUpdatePlan.empty(),
        failed: failed,
        fetched: fetched,
      );
    }

    final local = _sources.toList(growable: false);
    final plan = planSourceUpdate(
      upstream: upstream,
      local: local,
      // 只刷新单份订阅时不能拿「这一份的地址集」去判其它仓库的源下线，
      // 否则每刷一次单个仓库就会误标几十个源为「已下线」。
      previousUrls: (force || onlyUrl != null)
          ? const <String>{}
          : _lastUpstreamUrls,
      builtinUrls: _builtinUrls,
    );

    if (!plan.isEmpty) {
      final merged = applySourceUpdate(
        local,
        plan: plan,
        defaultEnabledUrls: defaultEnable,
        blockedUrls: _deadUrls,
      );
      // 合并只会替换或追加，不会删除、重排原有条目。
      for (final src in merged) {
        _store(src);
      }
      // 下线的源不删，只打标记：书架里已经建好的书还要靠这份规则取正文。
      final stamp = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      for (final u in plan.retired) {
        final s = _byUrl[u];
        if (s != null && !s.isRetired) s.retiredAt = stamp;
      }
      // 上游重新提供的源，把下线标记清掉。
      for (final s in upstream) {
        final here = _byUrl[s.url];
        if (here != null && here.isRetired) here.retiredAt = 0;
      }
      // 上游新增的地址补进内置集合，否则下次更新会被当成用户自定义源跳过。
      for (final s in plan.added) {
        _builtinUrls.add(s.url);
      }
    }

    // 老用户已经把订阅源导进库里了，这些源不会走 `added` 分支；按版本
    // 补开一次实测通过的地址，之后用户手动关闭就不再覆盖。
    if (onlyUrl == null && _subDefaultsVersion < kSubDefaultsVersion) {
      for (final url in defaultEnable) {
        final s = _byUrl[url];
        if (s != null && !s.enabled) s.enabled = true;
      }
      _subDefaultsVersion = kSubDefaultsVersion;
    }

    if (onlyUrl == null) {
      _lastUpstreamUrls
        ..clear()
        ..addAll(upstreamUrls);
    } else {
      for (final u in upstreamUrls) {
        _lastUpstreamUrls.add(u);
      }
    }
    _lastSyncAt = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    await _persistSubs();
    if (!plan.isEmpty) await persist();

    return SourceSyncResult(plan: plan, failed: failed, fetched: fetched);
  }

  /// 启动时用：距上次同步超过 [minInterval] 才真的联网。
  ///
  /// 由启动链路「尾后」调用且不 await：规则更新不该让应用启动变慢，
  /// 没网时也不该弹错误。
  Future<SourceSyncResult?> syncSourcesIfDue({
    Duration minInterval = const Duration(hours: 12),
  }) async {
    if (_subFile == null) return null;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if (_lastSyncAt > 0 && now - _lastSyncAt < minInterval.inSeconds) {
      return null;
    }
    try {
      final r = await syncSources();
      return r;
    } catch (_) {
      return null;
    }
  }
}

/// 一次订阅拉取的中间结果：成功时带书源，失败时带错误文案。
class _SubFetchResult {
  const _SubFetchResult(this.sources, this.error);

  final List<BookSource>? sources;
  final String? error;
}

/// 一次同步的结果，供 UI 汇报。
class SourceSyncResult {
  const SourceSyncResult({
    required this.plan,
    required this.failed,
    required this.fetched,
  });

  final SourceUpdatePlan plan;

  /// 拉取失败的订阅（名字 + 原因）
  final List<String> failed;

  /// 成功拉到的订阅数
  final int fetched;

  bool get ok => failed.isEmpty;
  int get changed => plan.changed;

  String get summary {
    if (changed == 0 && failed.isEmpty) return '已是最新（$fetched 份订阅）';
    final parts = <String>[];
    if (plan.added.isNotEmpty) parts.add('新增 ${plan.added.length}');
    if (plan.updated.isNotEmpty) parts.add('更新 ${plan.updated.length}');
    if (plan.retired.isNotEmpty) parts.add('下线 ${plan.retired.length}');
    if (parts.isEmpty) parts.add('无变化');
    return parts.join(' · ');
  }
}

class _SearchReq {
  final String url;
  final String method;
  final String? body;
  final Map<String, String>? headers;
  final String? charset;
  _SearchReq(
    this.url,
    this.method,
    this.body,
    this.headers, {
    this.charset,
  });
}

class SourceSearchResult {
  final BookSource? source;
  final List<Book> books;
  final String? note;

  /// 该源请求失败（超时/解析异常）。UI 需要区分「没有结果」和「源挂了」。
  final bool failed;
  SourceSearchResult(this.source, this.books) : note = null, failed = false;
  SourceSearchResult.empty(this.note)
    : source = null,
      books = const [],
      failed = false;
  SourceSearchResult.failure(this.source)
    : books = const [],
      note = null,
      failed = true;
}

enum SourceHealthState { ok, empty, dead }

class SourceHealth {
  final BookSource source;
  final SourceHealthState state;
  final int ms;
  const SourceHealth(this.source, this.state, this.ms);
}

/// 一个书源的累计表现（只用于排序，不进任何上报）。
class _SourceStat {
  int ok = 0;
  int fail = 0;

  /// 成功请求的累计耗时（毫秒）。
  int ms = 0;

  /// 最后一次失败的时间（毫秒时间戳）。【v1.26.89】死源熔断用：
  /// 0 成功 + 失败二十多次的源，不该每轮搜索都再撞一次。
  int lastFailAt = 0;

  _SourceStat({this.ok = 0, this.fail = 0, this.ms = 0, this.lastFailAt = 0});
}

/// 仅在遇到旧地址时创建。插入、替换或重排书源后由 _store 统一失效。
class _SourceAliases {
  final normalized = <String, BookSource>{};
  final host = <String, BookSource>{};

  _SourceAliases(Iterable<BookSource> sources) {
    for (final s in sources) {
      final uri = Uri.tryParse(s.url.trim());
      if (uri == null || uri.host.isEmpty) continue;
      normalized.putIfAbsent(SourceRepo._normSourceUrl(uri), () => s);
      host.putIfAbsent(uri.host, () => s);
    }
  }
}
