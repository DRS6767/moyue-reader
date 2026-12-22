/// AI 助手 · 多源搜书聚合服务
///
/// 复用现有 `lib/lit/` 六源引擎（LibGen / Gutenberg / Standard Ebooks / arXiv /
/// Crossref / Sci-Hub），再补 Z-Library 与 Anna's Archive 两个适配器。
///
/// 下载：lit 系走 `LitRepo.download`（生产级：一次性票据、断点续传、类型闸门）；
/// zlib/anna 走「详情页找下载链接」的尽力而为方案，拿不到就给可读原因。
/// 下载完成后统一 `AppState.importLocalFile` 入库（原有导入接口，零改动）。
library;

import 'dart:async';
import 'dart:io';

import '../../core/native.dart';
import '../../lit/arxiv_source.dart';
import '../../lit/gutenberg_source.dart';
import '../../lit/libgen_source.dart';
import '../../lit/lit_fingerprint.dart';
import '../../lit/lit_models.dart';
import '../../lit/lit_net.dart';
import '../../lit/lit_repo.dart';
import '../../lit/standard_ebooks_source.dart';
import '../../main.dart' show app;
import 'anna_source.dart';
import 'zlib_account.dart';
import 'zlib_eapi.dart' show asLitError;
import 'zlib_source.dart';

/// 下载链接解析与归一化热路径的静态正则（每个候选链接/结果都会用）。
final RegExp _kHrefRe = RegExp(
  r'''href\s*=\s*["']([^"']+)["']''',
  caseSensitive: false,
);
final RegExp _kDownloadExtRe = RegExp(
  r'\.(epub|pdf|mobi|azw3|djvu|fb2|cbz|cbr|txt)(\?|$)',
);
final RegExp _kNormRe = RegExp(r'[\s\-_·・:：,，.。()（）\[\]【】]');
final RegExp _kUnsafeNameRe = RegExp(r'[\\/:*?"<>|\r\n\t]');
final RegExp _kWsRe = RegExp(r'\s+');

class BookSearchService {
  BookSearchService._();
  static final BookSearchService instance = BookSearchService._();

  final _zlib = ZlibSource();
  final _anna = AnnaSource();

  /// 已检索到的结果登记表：key → LitHit，供 download_book(hitId) 反查
  final Map<String, LitHit> _registry = {};

  /// 按 key 取回一条命中；登记表里没有（比如重启后）返回 null。
  LitHit? hitByKey(String key) => _registry[key];

  /// 登记一条命中（书单卡片从会话 JSON 还原后回填，保证之后能直连下载）。
  void register(LitHit hit) => _registry[hit.key] = hit;

  /// 默认参与聚合的 lit 源（跳过 Crossref/Sci-Hub：它们要 DOI，不适合书名搜）
  static const _defaultLitSources = <String>{
    LibgenSource.id,
    GutenbergSource.id,
    StandardEbooksSource.id,
    ArxivSource.id,
  };

  /// 聚合检索。[only] 为空 = 全部内置源 + zlib + anna。
  Future<({List<LitHit> hits, List<String> errors})> search(
    String query, {
    Set<String>? only,
    Duration sourceBudget = const Duration(seconds: 12),
  }) async {
    final q = query.trim();
    if (q.isEmpty) return (hits: const <LitHit>[], errors: const <String>[]);

    final want = only ?? ({..._defaultLitSources, 'zlib', 'anna'});
    final wantLit = want.intersection(_defaultLitSources);
    final hits = <LitHit>[];
    final errors = <String>[];

    // lit 系：用内置引擎的流式通道拿到合并结果
    if (wantLit.isNotEmpty) {
      try {
        final r = await LitRepo.instance.search(
          q,
          only: wantLit,
          sourceBudget: sourceBudget,
        );
        hits.addAll(r.hits);
        errors.addAll(r.errors);
      } catch (e) {
        errors.add('内置文献源：$e');
      }
    }

    // 额外源：并发，单个失败只记一条
    final extras = <String, Future<List<LitHit>>>{};
    if (want.contains('zlib')) extras['zlib'] = _zlib.search(q);
    if (want.contains('anna')) extras['anna'] = _anna.search(q);

    await Future.wait(
      extras.entries.map((e) async {
        try {
          final list = await e.value.timeout(sourceBudget);
          hits.addAll(list);
        } on TimeoutException {
          errors.add(
            '${_extraName(e.key)}：这一轮没等到（>${sourceBudget.inSeconds}s）',
          );
        } catch (err) {
          errors.add('${_extraName(e.key)}：$err');
        }
      }),
    );

    // 登记
    for (final h in hits) {
      _registry[h.key] = h;
    }

    // 去重（同书名+同格式只留第一条，避免卡片刷屏）
    final seen = <String>{};
    final dedup = <LitHit>[];
    for (final h in hits) {
      final sig = '${_norm(h.title)}|${h.ext}';
      if (seen.add(sig)) dedup.add(h);
    }

    // 【v1.26.31】按相关性排序，而不是按源的拼接顺序。
    //
    // 以前这里是 `hits.addAll(lit)` → `zlib` → `anna` 的流水顺序：搜「三体」
    // 时，Libgen 里一堆八竿子打不着的同名/近似条目会排在最前，真正那本反而
    // 沉在下面。用户要的是「相关性高的排前面」。
    //
    // 复用网文搜索那套打分口径（整串命中 > 前缀/包含命中 > 反向包含），
    // 再叠一点点「信息完整度」：有作者、有年份的条目更像正主，同分时优先。
    // 排序是稳定的，同分保持源原有顺序，不会打乱同源内的相关性。
    final hitsSorted = rankByRelevance(dedup, q);

    return (hits: hitsSorted, errors: errors);
  }

  /// 按与 [query] 的相关性给命中排序（稳定性：同分保持原顺序）。
  ///
  /// 公开静态方法是为了能单测打分口径，不必真去联网搜一遍。
  static List<LitHit> rankByRelevance(List<LitHit> hits, String query) {
    final qNorm = _norm(query.trim());
    final scored = <_ScoredHit>[
      for (var i = 0; i < hits.length; i++)
        _ScoredHit(hits[i], _relevanceOf(hits[i], qNorm), i),
    ];
    scored.sort((a, b) {
      final d = b.score.compareTo(a.score);
      return d != 0 ? d : a.order.compareTo(b.order);
    });
    return [for (final s in scored) s.hit];
  }

  /// 一条命中对查询词的相关性分数。纯函数，便于单测。
  static int _relevanceOf(LitHit h, String qNorm) {
    final t = _norm(h.title);
    var s = 0;
    if (t == qNorm) {
      s += 1000; // 书名完全一致
    } else if (t.startsWith(qNorm)) {
      s += 760; // 以查询词开头（「三体」→「三体全集」）
    } else if (t.contains(qNorm)) {
      s += 620; // 查询词是书名的子串
    } else if (qNorm.length >= 3 && qNorm.contains(t) && t.length >= 2) {
      s += 360; // 书名是查询词的子串（用户把副标题也打进来了）
    } else {
      s += 120; // 只在作者 / 简介里沾边（或完全无关）—— 排后面但保留
    }
    // 命中越长越像正主（短词会匹配一堆）
    if (t.contains(qNorm)) s += (qNorm.length * 5).clamp(0, 180);
    // 信息完整度：有作者 / 有年份，更像真书
    if (h.author.trim().isNotEmpty) s += 24;
    if (h.year.trim().isNotEmpty) s += 8;
    return s;
  }

  /// 按 hitId 下载并入库。
  Future<LitDownload> downloadAndImport(
    String hitKey, {
    void Function(double? progress, int received, int total)? onProgress,
    void Function(String status)? onStatus,
  }) async {
    final hit = _registry[hitKey];
    if (hit == null) {
      throw LitNetException('这条结果已过期，请重新搜索一次。');
    }
    final file = await _download(
      hit,
      onProgress: onProgress,
      onStatus: onStatus,
    );
    onStatus?.call('正在加入书架…');
    final pf = PickedFile(file.path, file.filename);
    try {
      await app.importLocalFile(pf);
    } catch (e) {
      throw LitNetException('已下载，但入库失败：$e（文件在 ${file.path}）');
    }
    return file;
  }

  Future<LitDownload> _download(
    LitHit hit, {
    void Function(double? progress, int received, int total)? onProgress,
    void Function(String status)? onStatus,
  }) async {
    switch (hit.source) {
      case ZlibSource.id:
        // 【v1.26.6】EAPI 命中（id 形如 `id:hash`）走下载直链；没登录或旧 HTML
        // 命中（`id/hash`）退回「详情页找链接」的尽力而为方案。
        if (hit.id.contains(':')) {
          return _downloadZlibEapi(
            hit,
            onProgress: onProgress,
            onStatus: onStatus,
          );
        }
        return _downloadFromDetailPage(
          hit,
          onProgress: onProgress,
          onStatus: onStatus,
        );
      case AnnaSource.id:
        return _downloadFromDetailPage(
          hit,
          onProgress: onProgress,
          onStatus: onStatus,
        );
      default:
        // lit 系：复用生产级下载器（含镜像票据、断点续传、类型闸门）
        return LitRepo.instance.download(
          hit,
          onProgress: onProgress,
          onStatus: onStatus,
        );
    }
  }

  /// Z-Library EAPI 下载：`id:hash` → `/eapi/book/{id}/{hash}/file` → 真实直链
  /// → 带 remix 凭证头流式下载。需要账号已登录；未登录给出可操作提示。
  Future<LitDownload> _downloadZlibEapi(
    LitHit hit, {
    void Function(double? progress, int received, int total)? onProgress,
    void Function(String status)? onStatus,
  }) async {
    final acc = ZlibAccount.instance;
    if (!acc.loggedIn) {
      throw LitNetException(
        'Z-Library 下载需要登录：打开「AI 助手设置 → Z-Library 账号」登录后重试。'
        '（搜索不需要登录，下载要。）',
      );
    }
    onStatus?.call('正在解析 Z-Library 下载地址…');
    final eapi = ZlibSource.eapiClient();
    String link;
    try {
      link = await eapi.resolveDownloadUrl(hit.id);
    } catch (e) {
      throw asLitError(e);
    }
    if (link.isEmpty) {
      throw LitNetException('Z-Library 没有返回可用的下载链接（可能需要额度或该书籍已下架）。');
    }
    onStatus?.call('正在下载…');
    final dir = await _downloadDir();
    final ext = hit.ext.isEmpty ? 'bin' : hit.ext;
    final safeTitle = _safe(hit.title, 60);
    final out = File('${dir.path}/${safeTitle}_${_fp(hit.id)}.$ext');
    await LitNet.download(
      Uri.parse(link),
      out,
      headers: eapi.downloadHeaders(referer: hit.detailUrl),
      retries: 2,
      onProgress: (got, total) => onProgress?.call(
        total <= 0 ? null : (got / total).clamp(0.0, 1.0),
        got,
        total,
      ),
    );
    return LitDownload(
      path: out.path,
      filename: out.uri.pathSegments.last,
      bytes: await out.length(),
    );
  }

  /// zlib / anna：进详情页找一个可下载链接，然后流式下载。
  Future<LitDownload> _downloadFromDetailPage(
    LitHit hit, {
    void Function(double? progress, int received, int total)? onProgress,
    void Function(String status)? onStatus,
  }) async {
    onStatus?.call('正在打开详情页…');
    // Anna's Archive 的详情页和检索页在同一层 DDoS-Guard 后面，纯 HttpClient
    // 只会拿到 403 挑战页。这里必须走 AnnaSource 的「HTTP → 浏览器通道」两级
    // 兜底，否则会出现「搜索能出结果、点下载必然失败」的割裂。
    String? page;
    if (hit.source == AnnaSource.id) {
      page = await AnnaSource.fetchDetailHtml(
        hit.detailUrl,
        _originOf(hit.detailUrl),
      );
      if (page == null) {
        throw LitNetException(
          "Anna's Archive 详情页被浏览器的安全检查拦下了，"
          '请稍后重试（该站点对每个镜像都有频率限制）。',
        );
      }
    } else {
      final res = await LitNet.getRetry(
        Uri.parse(hit.detailUrl),
        tries: 2,
        timeout: const Duration(seconds: 20),
      );
      if (!res.ok) {
        throw LitNetException('详情页打不开（HTTP ${res.status}），可能需要在设置里登录或换镜像。');
      }
      page = res.text;
    }
    final link = _pickDownloadLink(page, hit.detailUrl);
    if (link == null) {
      throw LitNetException(
        '没有找到可下载链接。Z-Library / Anna\'s Archive 通常需要登录或存在每日额度限制，'
        '请在设置里登录账号后重试。',
      );
    }
    onStatus?.call('正在下载…');
    final dir = await _downloadDir();
    final ext = hit.ext.isEmpty ? 'bin' : hit.ext;
    final safeTitle = _safe(hit.title, 60);
    final out = File('${dir.path}/${safeTitle}_${_fp(hit.id)}.$ext');
    await LitNet.download(
      Uri.parse(link),
      out,
      headers: LitNet.baseHeaders(referer: hit.detailUrl),
      retries: 2,
      onProgress: (got, total) => onProgress?.call(
        total <= 0 ? null : (got / total).clamp(0.0, 1.0),
        got,
        total,
      ),
    );
    return LitDownload(
      path: out.path,
      filename: out.uri.pathSegments.last,
      bytes: await out.length(),
    );
  }

  /// 从详情页 HTML 里挑一个最像「下载」的链接。
  ///
  /// 【Anna's Archive 的路径形态】它的下载入口是 `/slow_download/<md5>/<n>`
  /// 与 `/fast_download/<md5>/<n>` —— 注意 **`/slow_download/` 里并没有
  /// `/download/` 这个子串**（`slow_` 把词切开了），旧正则一个都匹配不到，
  /// 所以「搜索有结果、点下载永远说找不到链接」。`/dyn/api/fast_download` 同理。
  ///
  /// 【多个候选时的取舍】按「最像真文件」排序，而不是拿到第一个就用：
  /// 详情页里 `.pdf` 往往出现在「相关推荐」的封面/简介链接上，先命中那个
  /// 会下回来一张图片。所以优先 `_download` 路径，其次 `get.php`/`/fd/`，
  /// 最后才是裸的文件后缀。
  static String? pickDownloadLinkForTest(String page, String baseUrl) =>
      _pickDownloadLink(page, baseUrl);

  static String? _pickDownloadLink(String page, String baseUrl) {
    final re = _kHrefRe;
    final scored = <({int score, String url})>[];
    final seen = <String>{};
    for (final x in re.allMatches(page)) {
      final href = x.group(1)?.trim() ?? '';
      if (href.isEmpty || href.startsWith('#')) continue;
      final u = Uri.tryParse(href);
      if (u == null) continue;
      final abs = u.hasScheme
          ? href
          : Uri.parse(baseUrl).resolveUri(u).toString();
      if (!seen.add(abs)) continue;

      final score = _linkScore(abs);
      if (score <= 0) continue;
      scored.add((score: score, url: abs));
    }
    if (scored.isEmpty) return null;
    scored.sort((a, b) => b.score.compareTo(a.score));
    return scored.first.url;
  }

  /// 一个链接有多「像真下载」。<=0 表示不是。
  static int _linkScore(String url) {
    final u = url.toLowerCase();
    // 明确的下载端点最高分（Anna's / Z-Library / Libgen 都是这一类）
    if (u.contains('/fast_download/') ||
        u.contains('/slow_download/') ||
        u.contains('fast_download.php') ||
        u.contains('/dl/') ||
        u.contains('/download/') ||
        u.contains('get.php')) {
      return 100;
    }
    if (u.contains('/fd/')) return 80;
    // 裸文件后缀：可能是「相关推荐」的封面图，压到最低
    if (_kDownloadExtRe.hasMatch(u)) {
      return 40;
    }
    return 0;
  }

  Future<Directory> _downloadDir() async {
    final base = await Native.filesDir();
    final d = Directory('$base/lit');
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  static String _extraName(String id) =>
      id == 'zlib' ? ZlibSource.name : (id == 'anna' ? AnnaSource.name : id);

  /// 从一个 URL 取 `scheme://host`。浏览器通道需要它把 WebView 送到同源页面
  /// 上（同源才带得到 Cookie、才过得了 DDoS-Guard）。
  static String _originOf(String url) {
    final u = Uri.tryParse(url);
    if (u == null || u.host.isEmpty) return AnnaSource.hosts.first;
    return '${u.scheme}://${u.host}';
  }

  static String _norm(String s) =>
      s.toLowerCase().replaceAll(_kNormRe, '');

  static String _safe(String s, int max) {
    final cleaned = s
        .replaceAll(_kUnsafeNameRe, ' ')
        .replaceAll(_kWsRe, ' ')
        .trim();
    if (cleaned.isEmpty) return 'untitled';
    return cleaned.length <= max ? cleaned : cleaned.substring(0, max).trim();
  }

  /// 落盘指纹。与 `LitRepo._pathFor` 用**同一个算法**（[litFingerprint]），
  /// 否则同一条结果从「文献库」和「AI 找书」两条路下载会落到两个文件名，
  /// 重复下载判定失效。原实现「去标点截 12 位」对 DOI 会撞车。
  static String _fp(String id) => litFingerprint(id);
}

/// 排序用的中间结构：命中 + 分数 + 原始顺序（同分时保持源顺序）。
class _ScoredHit {
  final LitHit hit;
  final int score;
  final int order;
  const _ScoredHit(this.hit, this.score, [this.order = 0]);
}
