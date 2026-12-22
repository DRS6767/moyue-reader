/// 文献检索/下载的统一入口。
///
/// 设计要点：
/// - 每个源一个适配器，检索并发跑，单源失败只记一条错误，不拖垮整页；
/// - 下载统一落到 `files/lit/`，文件名用「书名_md5」，重下覆盖；
/// - 直链解析和下载分开：Libgen 需要先换票据，其它源直接给 URL。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:html/parser.dart' as html;

import '../core/atomic_io.dart';
import '../core/native.dart';
import '../data/cache_revision.dart';
import '../data/go_html_native.dart';
import 'arxiv_source.dart';
import 'crossref_source.dart';
import 'github_source.dart';
import 'gutenberg_source.dart';
import 'libgen_source.dart';
import 'lit_fingerprint.dart';
import 'lit_models.dart';
import 'lit_net.dart';
import 'scihub_source.dart';
import 'standard_ebooks_source.dart';
import 'unpaywall_source.dart';

class LitRepo {
  LitRepo._();

  /// 只供测试构造可控替身；生产代码始终使用 [instance]。
  LitRepo.forTest();

  /// 文献目录内容版本：下载完成、删除、导入落盘后自增。
  ///
  /// 下载管理页复用自己刚枚举到的 `List<LitFile>` 快照回填书架时，用它判断
  /// 快照是否已经过期（期间有别的入口改了文件就回退重新枚举）。
  static final ValueNotifier<int> listRevision = ValueNotifier<int>(0);
  static int get revision => listRevision.value;
  static void _markListChanged() {
    listRevision.value = listRevision.value + 1;
  }

  /// 测试用：替换目录枚举入口，用来计数 / 阻断。
  @visibleForTesting
  static Future<List<LitFile>> Function()? debugListFiles;

  /// 测试用：模拟期间有别的入口改了文献目录。
  @visibleForTesting
  static void debugMarkListChanged() => _markListChanged();

  static final LitRepo instance = LitRepo._();

  final libgen = LibgenSource();
  final scihub = SciHubSource();
  final se = StandardEbooksSource();
  final arxiv = ArxivSource();
  final gutenberg = GutenbergSource();
  final crossref = CrossrefSource();
  final unpaywall = UnpaywallSource();
  final github = GithubSource();

  /// 所有源，按「用户最可能想先看的」排序（检索结果按源顺序拼接）。
  static const allSources = <String>[
    LibgenSource.id,
    GutenbergSource.id,
    StandardEbooksSource.id,
    ArxivSource.id,
    CrossrefSource.id,
    // Unpaywall 排 Sci-Hub 之前：同样是 DOI，先给合法 OA 全文，再考虑灰色渠道。
    UnpaywallSource.id,
    SciHubSource.id,
    // 【v1.26.40】GitHub 排在最后：它命中的多是技术书 / 作者自托管书稿，
    // 和前面几家的「正规书目」不完全重合，放末尾不会把经典书目挤下去；
    // 但它要两次请求、还带限流，也不适合排前面拖慢首屏。
    GithubSource.id,
  ];

  Directory? _dir;

  /// 这一轮**真正会发请求**的源。
  ///
  /// 为什么不能让界面直接拿 [allSources] 当「还在等谁」：Unpaywall 是查询器
  /// 不是检索器 —— 查询里没有 DOI 时它根本不会被调起（见 [search] 里的
  /// `doiOf` 判断）。界面若照 [allSources] 显示，就会永远挂着一条
  /// 「⏳ 还在等：Unpaywall」，用户以为检索卡住了。把同一套判据收敛到这一处，
  /// 界面直接问它要，就不会再和真实调度逻辑对不上。
  static List<String> sourcesFor(String query, {Set<String>? only}) {
    final want = only ?? allSources.toSet();
    final hasDoi = UnpaywallSource.doiOf(query) != null;
    return <String>[
      for (final id in allSources)
        if (want.contains(id) && (id != UnpaywallSource.id || hasDoi)) id,
    ];
  }

  /// 浏览古登堡中文公版书目录。
  Future<List<LitHit>> browseChinese() => gutenberg.browse(language: 'zh');

  /// 下载目录：`<files>/lit`。
  Future<Directory> dir() async {
    final cached = _dir;
    if (cached != null) return cached;
    final base = await Native.filesDir();
    final d = Directory('$base/lit');
    if (!await d.exists()) await d.create(recursive: true);
    _dir = d;
    return d;
  }

  /// 跨源检索。
  ///
  /// [only] 为空表示全部源。Sci-Hub 只认 DOI，没 DOI 时它自己返回空，不算错。
  ///
  /// **不要用 `Future.wait` 等全部源**：Libgen 常常 6~20 秒，Sci-Hub 更慢，
  /// 古登堡/arXiv 一两秒就有结果。等全部返回 = 「全部」一直转圈，
  /// 用户看到的是空白。改成流式：哪个源先回就先吐出去，界面随到随显。
  ///
  /// [onPartial] 每有一个源落地就被调用一次，带上**刚落地那个源的 id** 与
  /// 累计结果 / 错误；返回的 Future 在全部源收完（或全部到期）时完成。
  Future<({List<LitHit> hits, List<String> errors})> search(
    String query, {
    Set<String>? only,
    int libgenPage = 1,
    void Function(String source, List<LitHit> hits, List<String> errors)?
    onPartial,

    /// 单个源的等待上限，超时即视为该源失败。
    ///
    /// 实网测过（2026-11-20，境内无代理，`dickens`）：Crossref 987ms、
    /// arXiv 1013ms、标准电子书 3.6s、Libgen 5.3s、古登堡 **77s**
    /// （Cloudflare 首连 000 → 8s×8 重试）。古登堡因为是八次重试串起来，
    /// 一次搜索能把「全部」拖到一分半。有了这个上限，慢源自己在该死的
    /// 地方死掉，其余人的结果早就摆上屏了。
    ///
    /// 默认 30 秒：Libgen 的实测分布是 5~20 秒（偶尔 20s+），给到 30 才不误杀；
    /// 而古登堡那条 8s×8 = 64 秒的重试链一定会被截断。截断的语义是
    /// 「这一轮不再等它」，不是「它坏了」—— 界面文案照此写。
    Duration sourceBudget = const Duration(seconds: 30),
  }) async {
    final q = query.trim();
    if (q.isEmpty) return (hits: const <LitHit>[], errors: const <String>[]);

    final want = only ?? allSources.toSet();
    // 键是**源 id**，不是名字：名字是给人看的，id 是给逻辑用的。
    final jobs = <String, Future<List<LitHit>>>{};

    if (want.contains(LibgenSource.id)) {
      jobs[LibgenSource.id] = libgen.search(q, page: libgenPage);
    }
    if (want.contains(GutenbergSource.id)) {
      jobs[GutenbergSource.id] = gutenberg.search(q);
    }
    if (want.contains(StandardEbooksSource.id)) {
      jobs[StandardEbooksSource.id] = se.search(q);
    }
    if (want.contains(GithubSource.id)) {
      jobs[GithubSource.id] = github.search(q);
    }
    if (want.contains(ArxivSource.id)) {
      jobs[ArxivSource.id] = arxiv.search(q);
    }
    if (want.contains(CrossrefSource.id)) {
      jobs[CrossrefSource.id] = crossref.search(q);
    }
    if (want.contains(SciHubSource.id)) {
      jobs[SciHubSource.id] = scihub.lookup(q);
    }
    // Unpaywall 只在查询里带 DOI 时才有意义（它是查询器不是检索器）：
    // 没有 DOI 时 `lookup` 自己返回空，不占一次网络请求。
    if (want.contains(UnpaywallSource.id) && UnpaywallSource.doiOf(q) != null) {
      jobs[UnpaywallSource.id] = unpaywall
          .lookup(q)
          .then((h) => h == null ? <LitHit>[] : [h]);
    }

    return channel(jobs, onPartial: onPartial, sourceBudget: sourceBudget);
  }

  /// 把「一堆已在飞的源」合并成流式输出。抽成静态函数是为了可测：
  /// 传几个可控的 `Completer` 进来，就能精确断言「慢源不拖住快源」。
  ///
  /// 合并顺序**固定按 [allSources]**，不按到达顺序：列表几秒内反复重排，
  /// 用户刚要点的那条会被挤走（点下去点到别的书）。
  ///
  /// 回调带的是**刚落地那个源的 id**：调用方要据此从「还在等」里划掉一家。
  /// 不能靠「结果里有没有这个源」反推 —— 一个源正常返回 0 条时两边都没有痕迹。
  ///
  /// [sourceBudget] 是**每源**的等待上限。超时的源记一条错就放行，
  /// 不再让它的重试链拖住整轮检索。注意：这是我们**放弃等待**，
  /// 源内部的请求仍在飞（Dart 没法取消 Future），所以不会误杀它是谁的问题 ——
  /// 界面只会说「古登堡：超时未返回」。
  static Future<({List<LitHit> hits, List<String> errors})> channel(
    Map<String, Future<List<LitHit>>> jobs, {
    void Function(String source, List<LitHit> hits, List<String> errors)?
    onPartial,
    Duration sourceBudget = const Duration(seconds: 30),
  }) async {
    final landed = <String, List<LitHit>>{};
    final errors = <String, String>{};
    final hits = <LitHit>[];
    final errorsOut = <String>[];

    void flush() {
      hits
        ..clear()
        ..addAll(<LitHit>[for (final s in allSources) ...?landed[s]]);
      errorsOut
        ..clear()
        ..addAll(<String>[
          for (final s in allSources)
            if (errors[s] case final err?) '${nameOf(s)}：$err',
        ]);
    }

    // 并发，但**不等齐**：每个 future 一落地就 flush + 回调。
    await Future.wait(
      jobs.entries.map((e) async {
        final id = e.key;
        try {
          landed[id] = await e.value.timeout(sourceBudget);
        } on TimeoutException {
          // 措辞必须是「这一轮不等了」，不是「源坏了」：古登堡那类源常常
          // 只是首连被 Cloudflare 挡了一下，下一次就 400ms 回。写成
          // 「不可用」会让用户直接把这个源判死刑。
          errors[id] = '这一轮没等到（超过 ${sourceBudget.inSeconds}s），结果未计入';
        } catch (err) {
          errors[id] = err.toString();
        }
        flush();
        onPartial?.call(
          id,
          List<LitHit>.unmodifiable(hits),
          List<String>.unmodifiable(errorsOut),
        );
      }),
    );

    flush();
    return (hits: hits, errors: errorsOut);
  }

  /// 源 id → 界面上的名字。
  static String nameOf(String id) => switch (id) {
    LibgenSource.id => LibgenSource.name,
    GutenbergSource.id => GutenbergSource.name,
    StandardEbooksSource.id => StandardEbooksSource.name,
    ArxivSource.id => ArxivSource.name,
    CrossrefSource.id => CrossrefSource.name,
    UnpaywallSource.id => UnpaywallSource.name,
    SciHubSource.id => SciHubSource.name,
    GithubSource.id => GithubSource.name,
    _ => id,
  };

  /// 把一条命中落成文件。返回的 path 可以直接交给阅读器 / 分享 / 外部打开。
  ///
  /// [onStatus] 用于报告**阶段**（「正在取直链…」「正在下载…」）。这是必要的：
  /// Libgen 要先换票据、Crossref 要先问 Sci-Hub、古登堡要先探明 epub/txt 在不在，
  /// 这些阶段一个字节都还没下，`onProgress` 一次都不会触发 —— 用户看到的就是
  /// 「下载中点下去、转半天、什么都不动」。有了阶段文案，至少知道卡在哪一步。
  Future<LitDownload> download(
    LitHit hit, {
    void Function(double? progress, int received, int total)? onProgress,
    void Function(String status)? onStatus,
  }) async {
    // 古登堡要先把「epub 还是 txt」问出来，扩展名跟着结果走，
    // 所以落盘路径不能在解析前算。
    var target = hit;

    onStatus?.call('正在获取下载地址…');

    Uri uri;
    Map<String, String> headers = LitNet.baseHeaders();
    Uri Function(Uri next)? rewrite;
    // 一次性票据不能重放：重试时得重新问一次 ads.php 换 key
    Future<Uri> Function()? replay;
    switch (hit.source) {
      case LibgenSource.id:
        // ticket 只能消费一次 → 拿到票据后一次请求走到底，跳转自己改写
        uri = await libgen.resolveDownload(hit);
        headers = LitNet.baseHeaders(
          referer: '${LibgenSource.hosts.first}/ads.php?md5=${hit.id}',
        );
        rewrite = LibgenSource.rewriteHop;
        replay = () => libgen.resolveDownload(hit);
        break;
      case GutenbergSource.id:
        // 镜像不是一次性票据，可以先探明格式再下；探不通就换 host。
        final r = await GutenbergSource.resolve(hit);
        uri = r.uri;
        if (r.ext != hit.ext) {
          target = LitHit(
            source: hit.source,
            id: hit.id,
            title: hit.title,
            author: hit.author,
            year: hit.year,
            language: hit.language,
            publisher: hit.publisher,
            pages: hit.pages,
            summary: hit.summary,
            ext: r.ext,
            size: hit.size,
            detailUrl: hit.detailUrl,
            directUrl: r.uri.toString(),
          );
        }
        break;
      case CrossrefSource.id:
        // Crossref 只有元数据。取全文分两步：
        // 1. 先问 Unpaywall —— 作者/出版社自己放出来的合法 OA 版本；
        // 2. 没有合法全文才退回 Sci-Hub（灰色渠道，能不碰就不碰）。
        //
        // 以前这里直接跳 Sci-Hub，等于对每篇有 OA 的论文都绕了一次付费墙。
        onStatus?.call('正在查开放获取全文…');
        final oa = await unpaywall.lookup(hit.id);
        String? pdf = oa?.directUrl;
        if (pdf == null) {
          // 注意：这里**不能**说「没有开放获取版本」。可能是「有 OA 全文
          // 但没有 PDF 直链」（PMC / 机构库落地页，要人点一下进页面再下载）。
          // 两种情况对用户的意义完全不同，所以分两句说。
          onStatus?.call(
            oa == null ? '没有开放获取版本，正在尝试其它来源…' : '开放获取版本没有直链，正在尝试其它来源…',
          );
          final found = await scihub.lookup(hit.id);
          pdf = found.isEmpty ? null : found.first.directUrl;
        }
        if (pdf == null) {
          final landing = oa?.detailUrl ?? '';
          final hasFree = oa != null;
          throw LitNetException(
            'Crossref 只有书目信息，全文没取到。\n'
            'DOI 是 ${hit.id} —— '
            '${hasFree ? 'Unpaywall 显示它有合法免费全文，但没有 PDF 直链' : 'Unpaywall 没找到开放获取版本'}，'
            'Sci-Hub 也没有它的 PDF。'
            '${hasFree && landing.isNotEmpty ? '\n可以点上面的「打开原文页」自己下载一份。' : '可以复制 DOI 去别处取。'}',
            // 链接给按钮，不给文案：文案里那句「点上面的…」不依赖 URL 是否
            // 能被正则抠出来，界面直接读这个字段决定要不要出按钮。
            landingUrl: hasFree && landing.isNotEmpty ? landing : null,
          );
        }
        uri = Uri.parse(pdf);
        break;
      case StandardEbooksSource.id:
        uri = se.downloadUri(hit);
        break;
      default:
        final direct = hit.directUrl;
        if (direct == null || direct.isEmpty) {
          // Unpaywall 的命中可能一开始就没有直链（`probeLanding` 那条路）：
          // 这不是「数据坏了」，是「有合法全文但要过一层页面」。
          final landing = hit.detailUrl;
          final isUnpaywall = hit.source == UnpaywallSource.id;
          if (isUnpaywall && landing.toLowerCase().startsWith('http')) {
            throw LitNetException(
              'Unpaywall 只给出原文页、没有 PDF 直链 —— 这种全文一般要进页面'
              '（PMC / 机构库）再点一次下载。\n'
              '点下面的「打开原文页」可以用浏览器取。',
              landingUrl: landing,
            );
          }
          throw LitNetException('这条结果没有直链');
        }
        uri = Uri.parse(direct);
    }

    final file = File(await _pathFor(target));

    onStatus?.call('正在下载…');
    await LitNet.download(
      uri,
      file,
      headers: headers,
      rewriteRedirect: rewrite,
      // 网络抖三次以内自己扛过去，用户不用手动点重试
      retries: 2,
      replay: replay,
      // GitHub 的 raw 对 .txt 书回 text/plain，只有这条路放开闸门。
      allowPlainText: hit.source == GithubSource.id,
      onProgress: (got, total) {
        // 服务端没给长度时 percentage 为 null，但**字节数永远有**——
        // 界面靠它显示「已下载 xx MB」，用户能看出到底有没有在动。
        onProgress?.call(
          total <= 0 ? null : (got / total).clamp(0.0, 1.0),
          got,
          total,
        );
      },
    );
    final bytes = await file.length();
    await _writeMeta(file, target);
    _markListChanged();
    markCacheContentChanged();
    return LitDownload(
      path: file.path,
      filename: file.uri.pathSegments.last,
      bytes: bytes,
    );
  }

  /// 已经下过的路径；没下过返回 null。
  ///
  /// 古登堡的扩展名要探测才知道（epub / txt 二选一），所以这里两个都查：
  /// 命中哪个返回哪个。
  Future<String?> existingPath(LitHit hit) async {
    final p = await _pathFor(hit);
    if (await File(p).exists()) return p;
    if (hit.source == GutenbergSource.id) {
      final other = hit.ext == 'epub' ? 'txt' : 'epub';
      final alt = await _pathFor(
        LitHit(source: hit.source, id: hit.id, title: hit.title, ext: other),
      );
      if (await File(alt).exists()) return alt;
    }
    return null;
  }

  /// 已有文件就不重复下（同一条结果反复点不会写一堆副本）。
  Future<bool> hasFile(LitHit hit) async => (await existingPath(hit)) != null;

  // ---------- 简介 ----------

  final Map<String, String> _summaryCache = <String, String>{};

  /// 取简介。arXiv 的摘要检索时就带回来了；标准电子书要进详情页抓一次；
  /// Libgen 没有简介——返回空串，详情页只展示元信息，不编内容。
  Future<String> summaryOf(LitHit hit) async {
    final inline = hit.summary.trim();
    if (inline.isNotEmpty) return inline;
    final cached = _summaryCache[hit.key];
    if (cached != null) return cached;

    var text = '';
    if (hit.source == StandardEbooksSource.id && hit.detailUrl.isNotEmpty) {
      try {
        final res = await LitNet.getRetry(
          Uri.parse(hit.detailUrl),
          tries: 1,
          timeout: const Duration(seconds: 10),
        );
        if (res.ok) text = parseSeDescription(res.text);
      } catch (_) {
        // 抓不到就当没有简介，详情页照常可用。
      }
    }
    _summaryCache[hit.key] = text;
    return text;
  }

  static final RegExp _kSeWsRe = RegExp(r'\s+');
  static final RegExp _kLowerAlnumRe = RegExp(r'^[0-9a-z]+$');
  static final RegExp _kUnsafeFileRe = RegExp(r'[\\/:*?"<>|\r\n\t]');
  static final RegExp _kSafeWsRe = RegExp(r'\s+');

  static bool _isSeDonationLine(String t) =>
      t.contains('donation') || t.contains('support our efforts');

  /// 标准电子书详情页的 `#description`：第一段是募捐话术，跳过。
  static String parseSeDescription(String source) {
    final parts = <String>[];
    void consume(Iterable<String> rawTexts) {
      for (final raw in rawTexts) {
        final t = raw.replaceAll(_kSeWsRe, ' ').trim();
        if (t.isEmpty || _isSeDonationLine(t)) continue;
        parts.add(t);
      }
    }

    final native = GoHtmlNative.query(source, const [
      GoQuery.allText('#description p'),
    ]);
    if (native != null && native.length == 1) {
      consume(native[0]);
      return parts.join('\n\n');
    }
    final doc = html.parse(source);
    final box = doc.querySelector('#description');
    if (box == null) return '';
    consume(box.querySelectorAll('p').map((p) => p.text));
    return parts.join('\n\n');
  }

  // ---------- 本地文件 ----------

  /// 下载目录里已有的文件（下载管理页「文献」一节用）。
  Future<List<LitFile>> listFiles() {
    final hook = debugListFiles;
    if (hook != null) return hook();
    return _listFilesIo();
  }

  Future<List<LitFile>> _listFilesIo() async {
    final d = await dir();
    if (!await d.exists()) return const [];

    final metas = <String, Map<String, dynamic>>{};
    final files = <File>[];
    await for (final e in d.list()) {
      if (e is! File) continue;
      final name = e.uri.pathSegments.last;
      if (name.endsWith('.meta.json')) {
        try {
          final j = jsonDecode(await e.readAsString());
          if (j is Map) {
            metas[name.substring(0, name.length - 10)] =
                Map<String, dynamic>.from(j);
          }
        } catch (_) {}
      } else {
        files.add(e);
      }
    }

    // 每个文件都要一次 stat 取大小；原来在 for 里逐个 await，文献多了
    // 下载管理页就得串行等 N 次磁盘往返。改成并发 stat（大小 + mtime 一次
    // 拿到），再把结果按顺序拼回去。
    //
    // 【v1.26.30】顺带收 mtime：下载页要按「最近下载」倒序，不能还按书名排。
    final sizes = <int>[];
    final mtimes = <int>[];
    const batch = 64;
    for (var start = 0; start < files.length; start += batch) {
      final end = (start + batch).clamp(0, files.length);
      final part = await Future.wait(
        files.sublist(start, end).map((f) async {
          try {
            final st = await f.stat();
            return (st.size, st.modified.millisecondsSinceEpoch);
          } catch (_) {
            return (0, 0);
          }
        }),
      );
      for (final (s, t) in part) {
        sizes.add(s);
        mtimes.add(t);
      }
    }

    final out = <LitFile>[];
    for (var i = 0; i < files.length; i++) {
      final f = files[i];
      final name = f.uri.pathSegments.last;
      final dot = name.lastIndexOf('.');
      final ext = dot > 0 ? name.substring(dot + 1).toLowerCase() : '';
      if (ext.isEmpty) continue;
      final stem = name.substring(0, dot);
      final meta = metas[stem];
      out.add(
        LitFile(
          path: f.path,
          filename: name,
          bytes: sizes[i],
          modifiedAt: mtimes[i],
          title: (meta?['title'] as String?)?.trim().isNotEmpty == true
              ? meta!['title'] as String
              : _titleFromName(stem),
          author: (meta?['author'] as String?) ?? '',
          source: (meta?['source'] as String?) ?? '',
          ext: ext,
        ),
      );
    }
    // 【v1.26.30】最近下载的排前面（与小说 / 漫画两节一致），
    // 同一时刻再按书名，保证顺序稳定不跳。
    out.sort((a, b) {
      final d = b.modifiedAt.compareTo(a.modifiedAt);
      return d != 0 ? d : a.title.compareTo(b.title);
    });
    return out;
  }

  /// 落盘文件名是「书名_指纹」，从里面把指纹剪掉还原书名。
  static String _titleFromName(String stem) {
    final i = stem.lastIndexOf('_');
    if (i <= 0) return stem;
    final tail = stem.substring(i + 1);
    if (tail.length >= 6 && _kLowerAlnumRe.hasMatch(tail)) {
      return stem.substring(0, i);
    }
    return stem;
  }

  /// 删掉一个下载文件（连同名 sidecar 一起）。
  Future<void> deleteFile(String path) async {
    var changed = false;
    try {
      final f = File(path);
      if (await f.exists()) {
        await f.delete();
        changed = true;
      }
      final dot = path.lastIndexOf('.');
      if (dot > 0) {
        final meta = File('${path.substring(0, dot)}.meta.json');
        if (await meta.exists()) await meta.delete();
      }
    } catch (_) {}
    if (changed) {
      _markListChanged();
      markCacheContentChanged();
    }
  }

  /// 下载完成时写一份元数据，下载管理页不用再看文件名猜作者。
  Future<void> _writeMeta(File file, LitHit hit) async {
    try {
      final dot = file.path.lastIndexOf('.');
      if (dot <= 0) return;
      await atomicWriteString(
        File('${file.path.substring(0, dot)}.meta.json'),
        jsonEncode({
          'title': hit.title,
          'author': hit.author,
          'year': hit.year,
          'source': hit.source,
          'ext': hit.ext,
        }),
      );
    } catch (_) {}
  }

  /// 同一条命中永远落到同一个路径：书名（截断到 60）+ id 指纹 + 扩展名。
  ///
  /// 指纹走 [litFingerprint]：**不能用「去标点截 12 位」** —— DOI 那样做会
  /// 系统性撞车（`10.1016/j.cell.2020.01.001` 与 `…002` 只差最后一位，
  /// 截完完全一样），后下的会静默覆盖先下的。
  Future<String> _pathFor(LitHit hit) async {
    final d = await dir();
    final ext = hit.ext.isEmpty ? 'bin' : hit.ext;
    return '${d.path}/${_safe(hit.title, 60)}_${litFingerprint(hit.id)}.$ext';
  }

  /// 系统「用其他应用打开」。PDF / DOC / CAJ 走这条，不在应用内解析。
  Future<bool> openExternal(String path, String mime) =>
      Native.openFile(path, mime: mime);

  static String _safe(String s, int max) {
    final cleaned = s
        .replaceAll(_kUnsafeFileRe, ' ')
        .replaceAll(_kSafeWsRe, ' ')
        .trim();
    if (cleaned.isEmpty) return 'untitled';
    return cleaned.length <= max ? cleaned : cleaned.substring(0, max).trim();
  }
}
