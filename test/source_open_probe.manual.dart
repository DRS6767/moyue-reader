/// 详情页打开链路逐源体检：**完全照 `lib/ui/detail_page.dart` 的 `_load()` 走**，
/// 只为了回答一个问题：「有些源点进去就加载失败，是源的问题还是目录的问题」。
///
/// 详情页真实链路（detail_page.dart:98-102）：
///   1. `sources.sourceByUrl(book.sourceUrl)`  → 不在注册表里就抛「书源已被删除」
///   2. `sources.loadBookInfo(book, src)`      → 抓详情页
///   3. `sources.loadToc(info, src)`           → 抓目录
///   4. toc 为空 → 抛「目录为空，这个源可能已失效」→ 用户看到的就是「加载失败」
///
/// 本脚本按 1→2→3 顺序逐源跑，并把失败拆到「阶段 + 原因 + 真实状态码」。
///
/// 【v3 新增两件事】
///   A. 假搜索检测：每个源先用 3 个互不相关的关键词各搜一次（凡人 / 斗破 / 诡秘），
///      三次拿到的**首条 bookUrl 完全相同** → 判 `fakeSearch`，不再跑详情/目录。
///      （实测 ebookbao 不管搜什么词都返回同一本首页热书，旧判据把它记成 ok。）
///      只要有一个词返回不同 bookUrl，就正常走原流程，**正式关键词取第一个能出
///      结果的那个** —— 某站没有《凡人修仙传》不等于源坏。
///   B. 书页判据统一换成 `lib/data/source_diag.dart` 的 `looksLikeBookPage`
///      （纯函数，零网络）：`/class_1/`、`/sort/4/1/`、`?s=` 这类栏目/检索页一律
///      不过，直接判 `notBookPage`。旧脚本自写的 junk 判据被 `/class_1/` 骗过。
///
/// 另有 `?shortToc=1` 的短目录定性阶段（默认也跑，结果写另一个文件），
/// 专门查「目录只有 20~33 章」的 5 条源是书短还是被截断。
///
/// 运行（需要联网）：
///   cd D:\NovelApp && flutter test test/source_open_probe.manual.dart
///
/// 输入：assets/sources_live.json（62 条实网验收过的源）
/// 输出：tool/source_open_probe.jsonl（一行一源，边跑边写，中断不丢）
///       tool/source_open_probe_shorttoc.jsonl（一行一书，短目录定性取证）
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html_parser;

import 'package:moyue_reader/assistant/search/page_pager.dart';
import 'package:moyue_reader/assistant/search/toc_reader.dart';
import 'package:moyue_reader/assistant/tools/volume_expand.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/net.dart';
import 'package:moyue_reader/data/rule_engine.dart';
import 'package:moyue_reader/data/rule_eval.dart';
import 'package:moyue_reader/data/source_diag.dart';
import 'package:moyue_reader/data/source_repo.dart';

/// 本机 `http_proxy` 指着一个本地代理，对本机外站点一律 502。体检要的是站点
/// 真实反应，强制直连（与 test/verify100.manual.dart 同一套做法）。
class _Direct extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) => super
      .createHttpClient(context)
    ..findProxy = ((_) => 'DIRECT')
    ..connectionTimeout = const Duration(seconds: 12);
}

const String kIn = 'assets/sources_live.json';
const String kOut = 'tool/source_open_probe.jsonl';
const String kOutShort = 'tool/source_open_probe_shorttoc.jsonl';

/// 假搜索检测用的 3 个关键词：**互不相关**（仙侠 / 玄幻 / 克苏鲁），
/// 一个真搜索不可能对这三个词返回同一本书。
const List<String> kProbeWords = ['凡人', '斗破', '诡秘'];

/// 3 个 2 字词全 0 条时的补探长词：区分「站内不支持 2 字检索」与「搜索死了」。
const String kFallbackWord = '凡人修仙传';

/// 「目录只有 20~33 章」的 5 条源 —— 单独立项查是书短还是被截断。
const Set<String> kShortTocHosts = {
  '23.225.143.232',
  '23.224.242.55',
  '2kxs.me',
  'www.16kbook.net',
  'm.douyinxs.com',
};

/// v2 体检里「目录偏少」那 5 条源的**那一本书**（v2 的 bookUrl 原样搬来）。
/// 短目录定性必须钉在同一本书上，否则「换一本 1230 章的书」证明不了原来那本
/// 是书短还是被截断。搜索挂了的源（m.douyinxs 本轮 POST 搜索回 0 条）也靠它绕过。
const Map<String, String> kShortTocBooks = {
  '23.225.143.232': 'http://23.225.143.232/ldks/34341/',
  '23.224.242.55': 'http://23.224.242.55/book/21838/',
  '2kxs.me': 'http://2kxs.me/bqg/27999/',
  'www.16kbook.net': 'https://www.16kbook.net/111/111968/',
  'm.douyinxs.com': 'https://m.douyinxs.com/bqg/1357560/',
};

const int kWorkers = 4;
const int kAttemptMs = 70000; // 单次尝试上限（3 次搜索 + 详情 + 目录，比 v2 宽）
const int kRetryMs = 55000; // 重试那一次的上限
const int kGlobalMs = 13 * 60 * 1000; // 整体 13 分钟（test 外层卡 15 分钟）

final SourceRepo _repo = SourceRepo();

// ---------------- 小工具 ----------------

String _firstLine(Object e) {
  final s = e.toString().replaceFirst('Exception: ', '');
  final i = s.indexOf('\n');
  return (i < 0 ? s : s.substring(0, i)).trim();
}

/// 网络异常分型：超时 / 连接被拒 / DNS / TLS 必须分开记，别都写成「失败」。
String _errKind(Object e) {
  final s = e.toString().toLowerCase();
  if (s.contains('connection refused')) return 'Connection refused';
  if (s.contains('failed host lookup') ||
      s.contains('nodename nor servname') ||
      s.contains('name or service not known')) {
    return 'Failed host lookup';
  }
  if (s.contains('certificate') ||
      s.contains('handshake') ||
      s.contains('tls')) {
    return 'CERTIFICATE/TLS';
  }
  if (s.contains('timed out') || s.contains('timeout')) return 'Timeout';
  if (s.contains('connection closed') || s.contains('connection reset')) {
    return 'Connection closed';
  }
  if (s.contains('connection terminated')) return 'Connection terminated';
  return 'Error';
}

bool _isNetworkKind(String k) =>
    k == 'Connection refused' ||
    k == 'Failed host lookup' ||
    k == 'CERTIFICATE/TLS' ||
    k == 'Timeout' ||
    k == 'Connection closed' ||
    k == 'Connection terminated';

/// 风控/验证页特征词。
///
/// 刻意**不收裸 `cloudflare` / `challenge-platform`**：Cloudflare 会给正常页面
/// 塞 `static.cloudflareinsights.com` 与 `/cdn-cgi/challenge-platform/scripts/jsd/`
/// 两段脚本，按裸词判会把一堆好站误判成风控（本次首轮就误判了 3 条，实测这些
/// 页面的 title 是正常的书页标题）。
const List<String> kRiskWords = [
  'Just a moment',
  'Attention Required',
  'cf-browser-verification',
  'cf_chl_opt',
  'challenge-form',
  '访问验证',
  '安全验证',
  '人机验证',
  '请开启JavaScript',
  'Checking your browser',
];

/// 目录结构特征词：页面上明明有目录容器，规则却抓出 0 条 → 强证据「选择器失效」。
const List<String> kTocMarkers = [
  'listmain',
  '<dd',
  '<option',
  'chapterlist',
  'chapter-list',
  'id="list"',
  'class="list',
  '章节列表',
];

String? _hitRisk(String body) {
  for (final w in kRiskWords) {
    if (body.toLowerCase().contains(w.toLowerCase())) return w;
  }
  return null;
}

String _hitMarker(String body) {
  for (final w in kTocMarkers) {
    if (body.toLowerCase().contains(w.toLowerCase())) return w;
  }
  return '';
}

/// 被误当成书名的导航项（自动配源常把「手机版」「首页」这类链接的第一条
/// 当书）。
const Set<String> kNavNames = {
  '手机版',
  '电脑版',
  '首页',
  '目录',
  '登录',
  '注册',
  '排行榜',
  '全部小说',
  '加入书架',
  '开始阅读',
};

/// 按状态码 + body 判「打不开」的子类。
String _verdictOfStatus(int status) {
  if (status == 404 || status == 410) return 'notFound';
  if (status == 403 || status == 412 || status == 429 || status == 503) {
    return 'blocked';
  }
  if (status >= 500) return 'serverError';
  if (status >= 400) return 'blocked';
  return '';
}

/// 「为什么不是书页」——只用于写证据文字，判定本身**只用** `looksLikeBookPage`。
String _whyNotBookPage(String url) {
  final u = Uri.tryParse(url.trim());
  if (u == null) return 'URL 无法解析（$url）';
  final p = u.path.toLowerCase();
  final q = u.query.toLowerCase();
  const home = {'', '/', '/m', '/m/', '/index.html', '/index.htm'};
  if (home.contains(p)) return '指向站点首页（$url）';
  if (RegExp(
    r'/(author|sort|category|class|tag|top|paihang|shuku|search)(?:[-_]?\d+)*(?:[/.:]|$)',
  ).hasMatch(p)) {
    return '指向栏目/分类页（$p）';
  }
  if (RegExp(r'(?:^|&)(s|keyword|searchid)=').hasMatch(q)) {
    return '是搜索结果页（?$q）';
  }
  return '未命中书页判据（$url）';
}

/// 失败隔 2 s 重试一次，两次都失败才算失败（网络抖动口径）。
Future<T> _retry<T>(Future<T> Function() fn, Duration perTry) async {
  try {
    return await fn().timeout(perTry);
  } catch (_) {
    await Future<void>.delayed(const Duration(seconds: 2));
    return await fn().timeout(perTry);
  }
}

/// 搜索阶段失败时补打一次站点首页：区分「站活着只是搜不到书」与「站本身挂了」。
/// 只是取证，不参与主要判据。
Future<void> _probeHome(
  BookSource s,
  Map<String, dynamic> row,
  List<String> notes,
) async {
  try {
    final h = await Net.get(
      s.effectiveUrl,
      timeout: const Duration(seconds: 15),
    );
    row['homeStatus'] = h.status;
    final risk = _hitRisk(h.body);
    row['homeRisk'] = risk;
    if (risk != null) {
      notes.add('首页命中风控词「$risk」（HTTP ${h.status}）');
    } else if (h.status >= 400) {
      notes.add('首页 HTTP ${h.status}');
    } else {
      notes.add('站点首页 HTTP ${h.status} / ${h.body.length}B 正常，站是活的');
    }
  } catch (e) {
    row['homeStatus'] = -1;
    notes.add('首页也打不通 [${_errKind(e)}]');
  }
}

/// 一次搜索：成功返回书单，失败抛异常（调用方分型）。
Future<List<Book>> _search(BookSource s, String word) =>
    _repo.searchOne(s, word).timeout(const Duration(seconds: 20));

// ---------------- 主流程：一源一行 ----------------

Future<Map<String, dynamic>> _attempt(BookSource src) async {
  final row = <String, dynamic>{
    'host': Uri.tryParse(src.url)?.host.toLowerCase() ?? '',
    'sourceName': src.name,
    'sourceUrl': src.url,
    'enabled': src.enabled,
    'searchOk': false,
    'searchWord': '',
    'probeWords': <String>[],
    'probeResults': <Map<String, dynamic>>[],
    'fakeSearch': false,
    'bookPageOk': null,
    'notBookPageReason': '',
    'bookUrl': '',
    'detailStatus': 0,
    'detailMs': 0,
    'detailOk': false,
    'detailErr': null,
    'tocCount': 0,
    'tocMs': 0,
    'tocOk': false,
    'tocErr': null,
    'verdict': 'unreachable',
    'evidence': '',
    'schemeFallback': false,
    'retried': false,
  };
  final notes = <String>[];

  // ---- 阶段 0：sourceByUrl（详情页第一步，注册表里查不到就直接死）----
  // 注册表没装载起来（assets 在 test 环境里读不到）时记 'unknown'，不诬告成
  // 「书源已被删除」。
  final loaded = _repo.all;
  final src2 = loaded.isEmpty ? null : _repo.sourceByUrl(src.url);
  row['inRegistry'] = loaded.isEmpty ? 'unknown' : (src2 != null);
  final s = src2 ?? src;

  // ---- 阶段 1：3 个关键词各搜一次 ----
  // 既做假搜索检测，又顺手选出「这个站真能搜到东西」的那个正式关键词。
  final probe = <Map<String, dynamic>>[];
  final lists = <String, List<Book>>{};
  String? firstErr;
  for (final w in kProbeWords) {
    final rec = <String, dynamic>{'word': w, 'ok': false, 'hits': 0, 'first': ''};
    try {
      final books = await _search(s, w);
      lists[w] = books;
      rec['ok'] = true;
      rec['hits'] = books.length;
      rec['first'] = books.isEmpty ? '' : books.first.bookUrl;
      rec['firstName'] = books.isEmpty ? '' : books.first.name;
      rec['urls'] = books.take(40).map((b) => b.bookUrl).toList();
      rec['nameHits'] =
          books.where((b) => b.name.contains(w)).length;
    } catch (e) {
      rec['err'] = _firstLine(e);
      firstErr ??= e.toString();
      final m = RegExp(r'HTTP (\d{3})').firstMatch(e.toString());
      if (m != null) rec['status'] = int.parse(m.group(1)!);
      row['probeErrKind'] = _errKind(e);
    }
    probe.add(rec);
  }
  row['probeWords'] = kProbeWords;
  row['probeResults'] = probe;

  final okProbes = probe.where((p) => p['ok'] == true && (p['hits'] as int) > 0).toList();

  // ---- 阶段 1b：假搜索判定 ----
  // 判据不能只看「首条相同」：`#main a` 这种宽选择器会把站内**固定推荐位**
  // （「我的书架」/ 首页热榜第一条）抓成首条，那个链接与关键词无关、但整页
  // 搜索结果其实是变的 —— 那种源能用，只是首条碍眼。所以：
  //   · 3 个词返回的**完整书单逐条相同** → 搜索根本没看关键词 → `fakeSearch`；
  //   · 只有首条相同、书单不同 → 记 `pinnedFirst`，照常跑详情/目录，
  //     并在选书时跳过这条固定推荐位。
  /// 「两份书单几乎一样」= 交集覆盖 ≥90%。首页热榜会在侧栏随机换一两条推荐，
  /// 逐条全等太脆（shuq.net 就会因一条随机广告在两次运行间反复翻判），
  /// 但真搜索对不同词的命中集合几乎无交集，90% 足够把两者分开。
  double overlap(List<Book> a, List<Book> b) {
    if (a.isEmpty || b.isEmpty) return 0;
    final x = a.map((e) => e.bookUrl).toSet();
    final y = b.map((e) => e.bookUrl).toSet();
    final inter = x.intersection(y).length;
    return inter / (x.length > y.length ? x.length : y.length);
  }

  var sameList = false;
  var over = 0.0;
  var pinnedFirst = false;
  if (okProbes.length == kProbeWords.length) {
    final a = lists[kProbeWords[0]]!;
    final o1 = overlap(a, lists[kProbeWords[1]]!);
    final o2 = overlap(a, lists[kProbeWords[2]]!);
    over = o1 < o2 ? o1 : o2;
    sameList = over >= 0.9;
    final firsts = okProbes.map((p) => p['first'] as String).toSet();
    final nameHits = okProbes.fold<int>(
      0,
      (s, p) => s + (p['nameHits'] as int? ?? 0),
    );
    // 判据二：首条三个词都一样，而且**三次结果里没有任何一本书的书名含关键词**。
    // 真搜索不可能对「凡人」给不出一本名字带「凡人」的书；出现这种组合就是
    // 搜索端点没吃关键词（页面上剩下的书名匹配都是首页热榜里碰巧有的）。
    final keywordIgnored = firsts.length == 1 && nameHits == 0;
    pinnedFirst = !sameList && !keywordIgnored && firsts.length == 1;
    row['probeNameHits'] = nameHits;
    row['probeListOverlap'] = (over * 100).round() / 100;
    if (sameList || keywordIgnored) {
      final u = okProbes.first['first'] as String;
      row['fakeSearch'] = true;
      row['sameListAcrossWords'] = sameList;
      row['bookUrl'] = u;
      row['bookName'] = okProbes.first['firstName'];
      row['searchOk'] = true;
      row['searchWord'] = kProbeWords.join('/');
      row['verdict'] = 'fakeSearch';
      row['evidence'] = sameList
          ? '3 个互不相关关键词（${kProbeWords.join('、')}）返回的书单几乎逐条相同'
              '（各 ${a.length} 条，交集覆盖 ${(over * 100).round()}%，'
              '首条均为 $u「${okProbes.first['firstName']}」）→ 搜索没看关键词'
          : '3 个互不相关关键词的首条均为 $u「${okProbes.first['firstName']}」，'
              '且 ${a.length} 条结果里**没有一本书名含关键词**'
              '（凡人/斗破/诡秘各 0 条）→ 搜索没看关键词';
      return row;
    }
  }
  row['sameListAcrossWords'] = sameList;
  if (pinnedFirst) {
    notes.add('首条固定为 ${okProbes.first['first']}「${okProbes.first['firstName']}」'
        '（3 个词都一样），但书单本身随关键词变 → 固定推荐位，已跳过');
  }

  // ---- 阶段 1c：正式关键词 = 第一个能出结果的那个 ----
  if (okProbes.isEmpty) {
    // 全部搜不到 / 全部异常：按 v2 口径分型。
    if (probe.every((p) => p['err'] != null)) {
      final e = firstErr ?? 'error';
      final k = _errKind(e);
      final m = RegExp(r'HTTP (\d{3})').firstMatch(e);
      if (m != null) {
        final code = int.parse(m.group(1)!);
        row['searchStatus'] = code;
        row['verdict'] =
            _verdictOfStatus(code).isEmpty ? 'searchFail' : _verdictOfStatus(code);
      } else {
        row['verdict'] = _isNetworkKind(k) ? 'unreachable' : 'searchFail';
      }
      notes.add('3 个关键词搜索全部抛异常 [$k] ${_firstLine(e)}');
    } else {
      // 三个词都「没报错但 0 条」→ 基线必须是 searchFail；后面再用首页把
      // 「站本身挂了」拆出去。别让初值 unreachable 混进来（m.douyinxs 踩过：
      // 站首页 200 正常，只是搜索回 0 条，记成 unreachable 是诬告）。
      row['verdict'] = 'searchFail';
      notes.add('3 个关键词（${kProbeWords.join('、')}）搜索都返回 0 条');
      // 【补探】有些站对 2 字关键词直接返回空壳（m.douyinxs：POST
      // `searchkey=凡人` 回 77 B，`searchkey=凡人修仙传` 回 16608 B 正常）。
      // 用一个长词确认「是短词不支持」还是「搜索真死了」，只作证据不入判据链。
      try {
        final fb = await _search(s, kFallbackWord);
        row['fallbackWord'] = kFallbackWord;
        row['fallbackHits'] = fb.length;
        if (fb.isNotEmpty) {
          row['verdict'] = 'searchNeedsLongerKey';
          notes.add('补探：用 5 字关键词「$kFallbackWord」能出 ${fb.length} 条'
              '（首条「${fb.first.name}」）→ 站点对 2 字短词不支持，搜索接口本身没死');
        }
      } catch (e) {
        row['fallbackHits'] = -1;
        notes.add('补探「$kFallbackWord」也失败 [${_errKind(e)}]');
      }
    }
    await _probeHome(s, row, notes);
    if (row['homeRisk'] != null) {
      row['verdict'] = 'riskPage';
    } else if (row['verdict'] == 'searchFail') {
      final home = row['homeStatus'] as int? ?? 0;
      if (home == -1) {
        row['verdict'] = 'unreachable';
      } else if (home >= 500) {
        row['verdict'] = 'serverError';
      }
    }
    row['evidence'] = notes.join('；');
    return row;
  }

  final winProbe = okProbes.first;
  final word = winProbe['word'] as String;
  row['searchWord'] = word;
  row['searchOk'] = true;
  row['searchHits'] = winProbe['hits'];

  // 直接用探测阶段那一次的书单对象，**不再重跑搜索**：这些站对连续搜索有
  // 限流/换页，重跑一次拿回来的可能是首页（dawenxue 踩过：第二请求返回导航
  // 列表，于是「书架」被当成书），而且白花 62 次请求。
  final books = lists[word] ?? const <Book>[];

  // 优先取真正沾边的那本：书名含关键词 + 过 `looksLikeBookPage` 的第一条。
  // 站内搜索页常把「历史」「书架」「分类」这类导航链接排在结果前面
  // （dawenxue 的 `#main a`、biqugere 的 `#wrapper a` 都踩过），导航链接
  // 也是 200 的正常页，`looksLikeBookPage` 认不出它是导航 —— 挑书名才对得上。
  Book? match;
  for (final b in books) {
    if (b.name.contains(word) &&
        looksLikeBookPage(b.bookUrl, sourceHost: s.effectiveUrl)) {
      match = b;
      break;
    }
  }
  Book picked = match ?? books.first;
  row['bookUrl'] = picked.bookUrl;
  row['bookName'] = picked.name;
  row['searchHits'] = books.length;

  // ---- 阶段 1d：bookUrl 必须真是书页 ----
  final pageOk = looksLikeBookPage(picked.bookUrl, sourceHost: s.effectiveUrl);
  row['bookPageOk'] = pageOk;
  if (!pageOk) {
    final why = _whyNotBookPage(picked.bookUrl);
    row['notBookPageReason'] = why;
    var st = 0;
    var len = 0;
    try {
      final r = await Net.get(
        picked.bookUrl,
        referer: s.effectiveUrl,
        timeout: const Duration(seconds: 20),
      );
      st = r.status;
      len = r.body.length;
    } catch (_) {}
    row['detailStatus'] = st;
    row['bodyLen'] = len;
    row['verdict'] = 'notBookPage';
    row['evidence'] = '搜「$word」首条 $why → 搜索命中的不是书页；'
        '该地址 HTTP $st / ${len}B，未跑目录';
    return row;
  }

  // ---- 阶段 2a：详情页真实链路的 loadBookInfo ----
  Book info;
  final swDetail = Stopwatch()..start();
  try {
    info = await _repo
        .loadBookInfo(picked, s)
        .timeout(const Duration(seconds: 25));
    row['detailOk'] = true;
  } catch (e) {
    row['detailOk'] = false;
    row['detailErr'] = _firstLine(e);
    notes.add('loadBookInfo 抛异常 [${_errKind(e)}]');
    info = picked;
  }
  row['detailMs'] = swDetail.elapsedMilliseconds;

  // ---- 阶段 2b：同一条 bookUrl 用 Net.get 单独打一次，取真实状态码 + body ----
  var status = 0;
  var body = '';
  String netErr = '';
  try {
    final res = await Net.get(
      picked.bookUrl,
      referer: s.effectiveUrl,
      timeout: const Duration(seconds: 25),
    );
    status = res.status;
    body = res.body;
    row['schemeFallback'] =
        Net.isHttpOnly(row['host'] as String) && s.url.startsWith('https');
  } catch (e) {
    netErr = _errKind(e);
    row['netErr'] = _firstLine(e);
  }
  row['detailStatus'] = status;
  row['bodyLen'] = body.length;

  // ---- 阶段 3：loadToc ----
  List<Chapter> toc = const [];
  final swToc = Stopwatch()..start();
  try {
    toc = await _repo
        .loadToc(info, s)
        .timeout(const Duration(seconds: 40));
    row['tocOk'] = true;
  } catch (e) {
    row['tocOk'] = false;
    row['tocErr'] = _firstLine(e);
    notes.add('loadToc 抛异常 [${_errKind(e)}]');
  }
  row['tocMs'] = swToc.elapsedMilliseconds;
  row['tocCount'] = toc.length;

  if (toc.isNotEmpty) {
    row['verdict'] = 'ok';
    row['evidence'] =
        '「$word」→ 详情 ${status > 0 ? status : '—'}，目录 ${toc.length} 章（${row['tocMs']}ms）';
    return row;
  }

  // ---- 目录 0 条：判子类 ----
  final risk = body.isEmpty ? null : _hitRisk(body);
  if (risk != null) {
    row['verdict'] = 'riskPage';
    row['evidence'] = '详情页命中风控词「$risk」，状态 $status，body ${body.length}B';
    return row;
  }
  if (netErr.isNotEmpty) {
    row['verdict'] = 'unreachable';
    row['evidence'] = '详情页请求失败 [$netErr]';
    return row;
  }
  final byStatus = _verdictOfStatus(status);
  if (byStatus.isNotEmpty) {
    row['verdict'] = byStatus;
    row['evidence'] = '详情页 HTTP $status';
    return row;
  }
  if (status == 0 || (status >= 200 && status < 300 && body.length < 600)) {
    row['verdict'] = 'shellPage';
    row['evidence'] = '状态 ${status == 0 ? '—' : status}，body 仅 ${body.length}B（空壳）';
    return row;
  }
  final marker = _hitMarker(body);
  row['verdict'] = 'tocEmpty';
  row['evidence'] = marker.isEmpty
      ? '详情页 $status / ${body.length}B 正常，但目录规则抓出 0 条（无目录结构特征）'
      : '详情页 $status / ${body.length}B 却含「$marker」目录结构 → 选择器失效';
  if (notes.isNotEmpty) row['evidence'] = '${row['evidence']}；${notes.join('；')}';
  return row;
}

const Set<String> kFailVerdicts = {
  'searchFail',
  'unreachable',
  'tocEmpty',
  'blocked',
  'notFound',
  'serverError',
  'riskPage',
  'shellPage',
  'fakeSearch',
  'notBookPage',
};

/// 一次尝试在链路上走到了多深。
///
/// 两次都失败时要以「走得更远」的那次为准 —— 它拿到的证据更接近真实死因。
int _depth(Map<String, dynamic> r) {
  if (r['verdict'] == 'ok') return 4;
  if (r['searchOk'] != true) return r['verdict'] == 'unreachable' ? 0 : 1;
  if (r['tocOk'] == true) return 3;
  if ((r['detailStatus'] as int? ?? 0) > 0 || r['detailOk'] == true) return 2;
  return 1;
}

Future<Map<String, dynamic>> _probe(BookSource src) async {
  Map<String, dynamic> row;
  try {
    row = await _attempt(src).timeout(const Duration(milliseconds: kAttemptMs));
  } on TimeoutException {
    row = <String, dynamic>{
      'host': Uri.tryParse(src.url)?.host.toLowerCase() ?? '',
      'sourceName': src.name,
      'sourceUrl': src.url,
      'searchOk': false,
      'bookUrl': '',
      'detailStatus': 0,
      'detailMs': 0,
      'detailOk': false,
      'detailErr': 'Timeout',
      'tocCount': 0,
      'tocMs': 0,
      'tocOk': false,
      'tocErr': null,
      'verdict': 'unreachable',
      'evidence': '单次尝试超过 ${kAttemptMs ~/ 1000}s（Timeout）',
      'schemeFallback': false,
      'retried': false,
      'fakeSearch': false,
      'bookPageOk': null,
    };
  }
  if (kFailVerdicts.contains(row['verdict'])) {
    // 网络有瞬时抖动：隔 2s 再来一次，两次都失败才算失败。
    await Future<void>.delayed(const Duration(seconds: 2));
    Map<String, dynamic> again;
    try {
      again = await _attempt(src).timeout(
        const Duration(milliseconds: kRetryMs),
      );
    } on TimeoutException {
      again = Map<String, dynamic>.from(row)
        ..['evidence'] = '两次尝试均超时（Timeout）';
    }
    final first = row;
    // 以走得更远的那次为准；一样深就用后一次（更新）。
    final keepFirst = _depth(first) > _depth(again);
    final win = keepFirst ? first : again;
    final lose = keepFirst ? again : first;
    win['retried'] = true;
    win['firstVerdict'] = first['verdict'];
    win['firstEvidence'] = first['evidence'];
    win['otherVerdict'] = lose['verdict'];
    win['otherEvidence'] = lose['evidence'];
    if (!kFailVerdicts.contains(win['verdict'])) {
      win['evidence'] = '${win['evidence']}（另一次 ${lose['verdict']}，重试后恢复）';
    } else if (keepFirst) {
      win['evidence'] =
          '${win['evidence']}（重试那次只到 ${lose['verdict']}：${lose['evidence']}）';
    } else {
      win['evidence'] =
          '${win['evidence']}（两次一致：首 ${first['verdict']} / 重 ${again['verdict']}）';
    }
    row = win;
  }
  return row;
}

// ---------------- 短目录定性（5 条源） ----------------

/// 从目录页 HTML 里数「看着像章节的链接数」（按首章 URL 所在目录前缀匹配）。
///
/// **按 URL 去重**：目录页顶部常有「最新章节」块，里面的章节在下面正文目录里
/// 是重复的；不去重会把 31 章的书数出 33 条，误判成「规则只解析了一部分」。
int _htmlChapterLinks(String html, String baseUrl, String sampleChapterUrl) {
  final sample = Uri.tryParse(sampleChapterUrl);
  final path = sample?.path ?? '';
  final cut = path.lastIndexOf('/');
  final dir = cut > 0 ? path.substring(0, cut + 1) : '';
  final seen = <String>{};
  for (final a in html_parser.parse(html).querySelectorAll('a[href]')) {
    final href = (a.attributes['href'] ?? '').trim();
    if (href.isEmpty || href.startsWith('javascript:') || href.startsWith('#')) {
      continue;
    }
    final u = RuleEngine.resolveUrl(baseUrl, href);
    if (u.isEmpty) continue;
    if (dir.isNotEmpty && !u.contains(dir)) continue;
    seen.add(u);
  }
  return seen.length;
}

/// 页面自己声明的总章数：`共 27 章` / `第1章 - 20章` / `101 - 101章` 里的最大值。
int? _declaredTotal(String html) {
  final doc = html_parser.parse(html);
  final text = doc.documentElement?.text ?? html;
  final m1 = RegExp(r'共\s*(\d+)\s*章').firstMatch(text);
  if (m1 != null) return int.tryParse(m1.group(1)!);
  var hi = 0;
  final re = RegExp(r'(\d+)\s*[-~]\s*(\d+)\s*章');
  for (final m in re.allMatches(text)) {
    final v = int.tryParse(m.group(2)!) ?? 0;
    if (v > hi) hi = v;
  }
  return hi == 0 ? null : hi;
}

/// 目录页上的分页痕迹（只看有没有，不猜）。
Map<String, dynamic> _pageTraces(String html, String baseUrl) {
  final doc = html_parser.parse(html);
  final nextTexts = <String>[];
  for (final a in doc.querySelectorAll('a[href]')) {
    final t = (a.text).replaceAll(RegExp(r'\s+'), ' ').trim();
    if (t.contains('下一页') || t.contains('下页')) nextTexts.add(t);
  }
  final opts = <String>[
    for (final o in doc.querySelectorAll('option')) o.text.trim(),
  ].where((t) => t.isNotEmpty).take(12).toList();
  final plan = findTocPages(html, baseUrl: baseUrl);
  // 「1/6」这种「当前页/总页数」文本：页码条只渲染 1 2 3 时，总页数只在这里。
  final tot = RegExp(r'>\s*(\d{1,3})\s*/\s*(\d{1,3})\s*<').firstMatch(html);
  final nums = <String>[
    for (final a in doc.querySelectorAll('a[href]'))
      if (RegExp(r'^\d{1,3}$').hasMatch((a.attributes['href'] ?? '').isEmpty
          ? ''
          : a.text.replaceAll(RegExp(r'\s+'), '').trim()))
        a.text.replaceAll(RegExp(r'\s+'), '').trim(),
  ];
  return {
    'nextLinks': nextTexts.length,
    'nextSample': nextTexts.isEmpty ? '' : nextTexts.first,
    'select': html.contains('<select'),
    'options': opts,
    'pageNumberTexts': nums.take(15).toList(),
    'totalPagesText': tot == null ? '' : '${tot.group(1)}/${tot.group(2)}',
    'findTocPages': plan.mode,
    'findTocPagesCount': plan.pages.length,
  };
}

/// 详情页「最新章节」第一条锚文本（规则没解析出 lastChapter 时兜底取证）。
String _latestAnchor(String html) {
  final i = html.indexOf('最新章节');
  if (i < 0) return '';
  final tail = html.substring(i, (i + 1500).clamp(0, html.length));
  final m = RegExp(r'<a[^>]*>([^<]{2,60})</a>').firstMatch(tail);
  return m == null ? '' : m.group(1)!.trim();
}

/// 一本书的短目录定性：详情 → 目录 → 目录页 HTML 三层取证。
Future<Map<String, dynamic>> _shortTocOne(
  BookSource s,
  String host,
  String label,
  Book book, {
  bool fixed = false,
}) async {
  final rec = <String, dynamic>{
    'phase': 'shortToc',
    'host': host,
    'sourceName': s.name,
    'word': label,
    'fixedBook': fixed,
    'bookName': book.name,
    'bookUrl': book.bookUrl,
  };

  var info = book;
  try {
    info = await _retry(
      () => _repo.loadBookInfo(book, s),
      const Duration(seconds: 25),
    );
    rec['lastChapterFromInfo'] = info.lastChapter;
  } catch (e) {
    rec['detailErr'] = _firstLine(e);
  }

  var toc = const <Chapter>[];
  try {
    toc = await _retry(
      () => _repo.loadToc(info, s),
      const Duration(seconds: 40),
    );
  } catch (e) {
    rec['tocErr'] = _firstLine(e);
  }
  // 0 章时再跑一次：同一条 bookUrl 上的 0 章要么是规则失效，要么是抓到了
  // 风控/半截页 —— 两次都 0 才算稳定结果。
  if (toc.isEmpty) {
    try {
      final again =
          await _repo.loadToc(info, s).timeout(const Duration(seconds: 40));
      if (again.isNotEmpty) {
        rec['chaptersFirstTry'] = 0;
        toc = again;
      }
    } catch (_) {}
  }
  rec['chapters'] = toc.length;
  rec['firstChapter'] = toc.isEmpty ? '' : toc.first.name;
  rec['lastChapter'] = toc.isEmpty ? '' : toc.last.name;

  // 目录页 HTML 取证：规则解析条数 vs 页面可见章节链接数 vs 页面声明总章数
  var html = '';
  var tocUrl = '';
  try {
    final r = await _retry(
      () => Net.get(
        info.bookUrl,
        referer: s.effectiveUrl,
        timeout: const Duration(seconds: 25),
      ),
      const Duration(seconds: 30),
    );
    html = r.body;
    rec['tocStatus'] = r.status;
    tocUrl = r.finalUrl.isEmpty ? info.bookUrl : r.finalUrl;
  } catch (e) {
    rec['tocFetchErr'] = _firstLine(e);
  }
  if (html.isEmpty) return rec;

  rec['tocBodyLen'] = html.length;
  try {
    final doc = RuleDoc(
      raw: html,
      baseUrl: tocUrl,
      vars: {'bookName': info.name, 'bookAuthor': info.author},
      prelude: s.jsLib,
    );
    final items = await RuleEval.list(s.ruleToc['chapterList'] ?? '', doc);
    rec['ruleItemsOnPage1'] = items.length;
    // 分卷判据：把这条规则在这份真实 HTML 上的解析结果喂给纯函数，离线验
    final entries = <TocEntry>[];
    for (var i = 0; i < items.length; i++) {
      final title =
          await RuleEval.str(s.ruleToc['chapterName'] ?? 'text', items[i]);
      final href =
          await RuleEval.str(s.ruleToc['chapterUrl'] ?? 'href', items[i]);
      if (href.trim().isEmpty) continue;
      entries.add(TocEntry(
        title: title,
        url: RuleEngine.resolveUrl(tocUrl, href),
        index: i,
      ));
    }
    final vol = planVolumeExpansion(entries);
    rec['volumeToc'] = vol.isVolumeToc;
    rec['volumeReason'] = vol.reason;
  } catch (e) {
    rec['ruleErr'] = _firstLine(e);
  }
  rec['htmlChapterLinks'] = _htmlChapterLinks(
    html,
    tocUrl,
    toc.isEmpty ? tocUrl : toc.first.url,
  );
  rec['declaredTotal'] = _declaredTotal(html);
  rec.addAll(_pageTraces(html, tocUrl));
  rec['latestAnchor'] = _latestAnchor(html);

  // ---- 定性 ----
  final declared = rec['declaredTotal'] as int?;
  final ruleItems = rec['ruleItemsOnPage1'] as int? ?? 0;
  final links = rec['htmlChapterLinks'] as int? ?? 0;
  final pagesFound = rec['findTocPagesCount'] as int? ?? 0;
  final hasPageUi = (rec['nextLinks'] as int? ?? 0) > 0 ||
      rec['select'] == true ||
      pagesFound > 0 ||
      ((rec['pageNumberTexts'] as List?)?.isNotEmpty ?? false) ||
      ((rec['totalPagesText'] as String?)?.isNotEmpty ?? false);
  final why = <String>[];
  String verdict;

  if (declared != null && declared <= toc.length) {
    // 拿到的章数已经等于（或超过）页面声明的总数 → 全书到手，书就这么短
    verdict = 'shortBook';
    why.add('loadToc ${toc.length} 章 = 页面声明 $declared 章（全书到手）');
  } else if (declared != null && declared > toc.length) {
    if (hasPageUi) {
      verdict = 'tocTruncated';
      why.add('页面声明 $declared 章，loadToc 只拿到 ${toc.length} 章');
      if (pagesFound > 0) {
        why.add('findTocPages 认出了 $pagesFound 页（${rec['findTocPages']}），'
            '但章数仍不足 → 分页跟随有漏');
      } else {
        why.add('页面有分页痕迹（页码文本 ${rec['pageNumberTexts']} / '
            '总页数「${rec['totalPagesText']}」/ 下一页 ${rec['nextLinks']} 处 / '
            'select=${rec['select']}），findTocPages 却判「${rec['findTocPages']}」'
            '→ 分页形态没被认出');
      }
      why.add((rec['volumeToc'] as bool?) == true
          ? 'planVolumeExpansion 判为分卷目录（${rec['volumeReason']}）'
          : 'planVolumeExpansion 判为非分卷目录（分卷不是本因）');
    } else {
      // 页面没有任何分页入口，静态 HTML 里就是缺那几章 → 站点侧上限，不是我们的 bug
      verdict = 'tocSiteCapped';
      why.add('页面标题写「$declared 章」，静态 HTML 里只有 $ruleItems 条章节链接'
          '（可见章节链接 $links 条），且**无分页入口**'
          '（下一页 0 / select=${rec['select']} / findTocPages「${rec['findTocPages']}」）');
    }
  } else if (toc.isEmpty && ruleItems > 0) {
    verdict = 'tocParseMismatch';
    why.add('同一条地址：规则离线解析出 $ruleItems 条，loadToc 却 0 章（两次）');
  } else if (toc.isEmpty) {
    verdict = 'tocEmpty';
    why.add('规则离线解析 0 条，页面可见章节链接 $links 条');
  } else if (declared == null && links > toc.length + 5 && links > ruleItems) {
    verdict = 'tocPartial';
    why.add('页面可见章节链接 $links 条（去重后）> 规则解析 $ruleItems 条'
        '（loadToc ${toc.length} 章）→ 规则只匹配到一部分');
  } else {
    verdict = 'shortBook';
    why.add('loadToc ${toc.length} 章，页面无总分声明也无分页痕迹'
        '（下一页 ${rec['nextLinks']} 处 / select=${rec['select']}），'
        '章数与可见链接 $links 条相当');
    if ((rec['latestAnchor'] as String?)?.isNotEmpty == true) {
      why.add('详情页「最新章节」首条「${rec['latestAnchor']}」');
    }
  }
  rec['shortTocVerdict'] = verdict;
  rec['shortTocWhy'] = why.join('；');
  return rec;
}

Future<List<Map<String, dynamic>>> _shortTocFor(
  BookSource s,
  Stopwatch global,
) async {
  final host = Uri.tryParse(s.url)?.host.toLowerCase() ?? '';
  final rows = <Map<String, dynamic>>[];

  // ① 先钉在 v2 那本书上：同一本书才谈得上「是书短还是被截断」，
  //    也顺手绕开那些搜索已挂的源（m.douyinxs 本轮 POST 搜索回 0 条）。
  final fixedUrl = kShortTocBooks[host];
  if (fixedUrl != null) {
    final book = Book(
      name: 'v2 记录的那一本',
      bookUrl: fixedUrl,
      sourceUrl: s.url,
      sourceName: s.name,
    );
    final r = await _shortTocOne(s, host, 'v2书页', book, fixed: true);
    rows.add(r);
    // ignore: avoid_print
    print('[shortToc/v2书] $host → ${r['chapters'] ?? '-'} 章 '
        '${r['shortTocVerdict'] ?? ''}（${r['shortTocWhy'] ?? r['err'] ?? ''}）');
  }

  // ② 再用 3 个关键词各跑一本：章数若恒定在 33，才是「被截断」的强证据。
  for (final w in kProbeWords) {
    if (global.elapsedMilliseconds > kGlobalMs - 60000) {
      rows.add({
        'phase': 'shortToc',
        'host': host,
        'word': w,
        'skipped': '整体耗时限到，未跑',
      });
      continue;
    }
    List<Book> books = const [];
    try {
      books = await _retry(() => _search(s, w), const Duration(seconds: 20));
    } catch (e) {
      rows.add({
        'phase': 'shortToc',
        'host': host,
        'word': w,
        'skipped': '搜索异常：${_firstLine(e)}',
      });
      continue;
    }
    final usable = books
        .where((b) => looksLikeBookPage(b.bookUrl, sourceHost: s.effectiveUrl))
        .toList();
    if (usable.isEmpty) {
      rows.add({
        'phase': 'shortToc',
        'host': host,
        'word': w,
        'skipped': books.isEmpty ? '搜索 0 条' : '无书页条目',
      });
      continue;
    }
    final r = await _shortTocOne(s, host, w, usable.first);
    rows.add(r);
    // ignore: avoid_print
    print('[shortToc] $host「$w」${r['bookName'] ?? '-'} → '
        '${r['chapters'] ?? '-'} 章 ${r['shortTocVerdict'] ?? ''}');
  }
  return rows;
}

// ---------------- main ----------------

void main() {
  HttpOverrides.global = _Direct();
  test('详情页打开链路逐源体检', () async {
    final raw = jsonDecode(File(kIn).readAsStringSync()) as List;
    final srcs = <BookSource>[];
    for (final j in raw) {
      final s = BookSource.fromJson(Map<String, dynamic>.from(j as Map));
      if (s.url.isEmpty || s.type != MediaKind.novel) continue;
      srcs.add(s);
    }
    // 调试用：PROBE_HOSTS=a.com,b.com 只跑这几条（不留空则跑全量）。
    final only = (Platform.environment['PROBE_HOSTS'] ?? '')
        .split(',')
        .map((e) => e.trim().toLowerCase())
        .where((e) => e.isNotEmpty)
        .toSet();
    if (only.isNotEmpty) {
      srcs.removeWhere((s) =>
          !only.contains(Uri.tryParse(s.url)?.host.toLowerCase() ?? ''));
      // ignore: avoid_print
      print('PROBE_HOSTS 生效：只跑 ${srcs.length} 条');
    }
    final enabledN = srcs.where((s) => s.enabled).length;
    // ignore: avoid_print
    print('源池 ${srcs.length} 条（assets/sources_live.json），'
        '其中 enabled=$enabledN、停用 ${srcs.length - enabledN} 条'
        '（停用的也照跑一遍，只在行里标 enabled=false 作对照）');
    // 把内置源装进注册表，好让 `sourceByUrl` 这一步与详情页一致（读不到
    // assets 时降级，只影响 `inRegistry` 字段，不影响后续链路）。
    try {
      final dir = Directory.systemTemp.createTempSync('probe_srcs');
      await _repo.init(dir);
      // ignore: avoid_print
      print('注册表装载 ${_repo.all.length} 条源');
    } catch (e) {
      // ignore: avoid_print
      print('注册表装载失败（忽略）：${_firstLine(e)}');
    }

    final out = File(kOut).openWrite(mode: FileMode.write);
    final global = Stopwatch()..start();
    var idx = 0;
    var done = 0;
    final counts = <String, int>{};
    var truncated = false;

    Future<void> worker() async {
      while (true) {
        if (global.elapsedMilliseconds > kGlobalMs) {
          truncated = true;
          return;
        }
        final i = idx++;
        if (i >= srcs.length) return;
        final row = await _probe(srcs[i]);
        out.writeln(jsonEncode(row));
        done++;
        final v = row['verdict'] as String;
        counts[v] = (counts[v] ?? 0) + 1;
        // ignore: avoid_print
        print(
          '[$done/${srcs.length}] ${row['host']} → $v '
          '（${global.elapsedMilliseconds ~/ 1000}s）',
        );
      }
    }

    await Future.wait([for (var i = 0; i < kWorkers; i++) worker()]);
    await out.close();
    final mainMs = global.elapsedMilliseconds;
    // ignore: avoid_print
    print('主表跑完 $done/${srcs.length} 条，耗时 ${mainMs ~/ 1000}s'
        '${truncated ? '（触发 ${kGlobalMs ~/ 60000} 分钟上限，剩余未跑）' : ''}');

    // ---- 短目录定性（5 条，独立文件）----
    final shortSrcs =
        srcs.where((s) => kShortTocHosts.contains(Uri.tryParse(s.url)?.host.toLowerCase())).toList();
    // ignore: avoid_print
    print('短目录定性：命中 ${shortSrcs.length} 条源（${kShortTocHosts.join('、')}）');
    final shortOut = File(kOutShort).openWrite(mode: FileMode.write);
    for (final s in shortSrcs) {
      if (global.elapsedMilliseconds > kGlobalMs) break;
      final rows = await _shortTocFor(s, global);
      for (final r in rows) {
        shortOut.writeln(jsonEncode(r));
      }
    }
    await shortOut.close();

    // ---- 汇总 ----
    final totalMs = global.elapsedMilliseconds;
    counts.forEach((k, v) {
      // ignore: avoid_print
      print('  $k: $v 条');
    });
    // ignore: avoid_print
    print('总耗时 ${totalMs ~/ 1000}s（主表 ${mainMs ~/ 1000}s / '
        '短目录 ${(totalMs - mainMs) ~/ 1000}s），主表 $done/${srcs.length} 条，'
        '短目录 ${shortSrcs.length} 条源');
  }, timeout: const Timeout(Duration(minutes: 15)));
}
