/// AI 助手 · 封面工具（换封面 / 找候选封面）
///
/// 【用户的原话】「AI 去原来源或者其他来源找多个封面让用户选择作为书籍封面」。
///
/// 抓来的书经常一个封面都没有：`scrape_book` 拼出来的是纯 TXT，源站详情页上的
/// 那张图从来没被带出来。用户想要的是「这本书长什么样」——书架上一格灰底书名，
/// 几十本就分不清谁是谁。
///
/// 这里提供两件事：
///   · [Collector]：从**原站详情页** + **其它书源**一起捞封面地址，逐张验真
///     （回包是不是真图片），给出一组候选；
///   · [apply]：用户挑中之后，把那张图的字节**落成本地文件**再写进
///     `Book.coverUrl`（`file://`）。不直接存 http 地址 —— 源站要 Referer、
///     换 CDN、上防盗链，直连地址过几天就 403，书架又变回灰块。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:html/parser.dart' as html_parser;

import '../../core/native.dart';
import '../../data/cover_store.dart' show CoverStore, looksLikeImage;
import '../../data/go_html_native.dart';
import '../../data/models.dart' show Book;
import '../../data/net.dart';
import '../../main.dart' show app, sources;
import '../bridge/app_bridge.dart';
import '../search/web_novel_service.dart';
import 'tool.dart';

/// 一个封面候选：地址 + 它在哪个站 + 取图要带的 Referer。
class CoverCandidate {
  final String url;

  /// 给人看的来源名（「原站 · example.com」/ 书源名）。
  final String source;

  /// 取图时要带的 Referer（不少站按它判盗链）。
  final String referer;

  /// 1 开始的序号。用户说「用第 3 个」时模型传的就是它，界面上的圆形徽标
  /// 也读这一位 —— 两边必须同源，否则「第 3 张」会指到不同的图。
  final int index;

  const CoverCandidate({
    required this.url,
    required this.source,
    this.referer = '',
    this.index = 0,
  });

  Map<String, dynamic> toJson() => {
    'url': url,
    'source': source,
    'n': index,
    if (referer.isNotEmpty) 'referer': referer,
  };
}

class CoverTools {
  static List<Tool> all() => [
    _SetBookCoverTool(),
    _ProposeBookCoversTool(),
    _FixMissingCoversTool(),
  ];

  /// 最近一次 `collect` 的结果，按书 id 记。
  ///
  /// 【为什么要留一份】用户看过候选项之后，说话是「用第 3 个」而不是把那张
  /// 图的地址再念一遍。模型拿到的只有序号，得靠这份缓存把「第 3 个」还原成
  /// 具体的 url + referer —— 否则每个工具调用都要把整排候选塞进上下文。
  static final Map<String, List<CoverCandidate>> _lastByBook = {};

  /// 上一轮摆给用户看的候选（含 1 开始的序号）。没找过就是空表。
  static List<CoverCandidate> lastProposed(String bookId) =>
      _lastByBook[bookId] ?? const [];

  /// 1 开始的序号 → 候选。越界返回 null，调用方据此回「只有 N 张候选」。
  static CoverCandidate? pickByIndex(List<CoverCandidate> list, int index) {
    if (index < 1 || index > list.length) return null;
    return list[index - 1];
  }

  // ---------------- 对外：给 UI 复用的两个动作 ----------------

  /// 把 [url] 这张图取回来落成本地文件，再把书的 `coverUrl` 指向它。
  ///
  /// 返回给模型/界面看的一句话。取不到图就**不动**现有封面（换成空串等于
  /// 把书变回灰块，比不改更糟）。
  static Future<OpResult> apply(
    Book book,
    String url, {
    String referer = '',
  }) async {
    final u = url.trim();
    if (u.isEmpty) return OpResult.fail('没给封面地址。');
    if (!u.startsWith('http://') && !u.startsWith('https://')) {
      return OpResult.fail('封面地址要是 http(s) 开头：「$u」。');
    }
    Uint8List? bytes;
    try {
      bytes = await CoverStore.netFetch(
        u,
        referer.isEmpty ? null : referer,
      );
    } catch (_) {
      // 取图抛异常（DNS/超时/TLS 等）时不能往外抛：换封面面板的 pick 只接了
      // 返回值，异常会被静默吞掉，用户点一下候选什么反应都没有。
      return OpResult.fail('封面下载失败，请检查网络后换一张试试。');
    }
    if (bytes == null || bytes.length < 64 || !looksLikeImage(bytes)) {
      return OpResult.fail('这个地址取回来的不是图片（可能是 404 页或防盗链拦截），换一张试试。');
    }
    try {
      final dir = Directory('${await Native.filesDir()}/local/covers');
      if (!await dir.exists()) await dir.create(recursive: true);
      final bookKey = sha1
          .convert(utf8.encode(book.id))
          .toString()
          .substring(0, 16);
      // 【v1.33.x】文件名带内容指纹：同一本书换封面时 URL 跟着变 ——
      // `setBookCover` 遇到「新地址 == 旧地址」会直接 return（书架上换成
      // 另一张图却纹丝不动），`CoverStore` 的内存缓存也不会把上一张图当成
      // 新图交出去。
      final contentKey = sha1.convert(bytes).toString().substring(0, 10);
      final f = File('${dir.path}/${bookKey}_$contentKey.img');
      await f.writeAsBytes(bytes, flush: true);
      final fileUrl = 'file://${f.path}';
      // 换完顺手删掉这本书以前那张，别让 local/covers 攒一串没人用的 .img。
      try {
        await for (final e in dir.list(followLinks: false)) {
          if (e is! File || e.path == f.path) continue;
          final name = e.uri.pathSegments.last;
          if (name.startsWith('${bookKey}_') || name == '$bookKey.img') {
            await e.delete();
          }
        }
      } catch (_) {}
      await app.setBookCover(book.id, fileUrl);
      await CoverStore.instance.load(fileUrl);
      return OpResult.ok(
        '已把《${book.name}》的封面换成这一张（已存到本地，离线也在）。',
        data: {'bookId': book.id, 'cover': fileUrl},
      );
    } catch (e) {
      return OpResult.fail('封面存不下来：$e');
    }
  }

  /// 找一批**验过是真图**的封面候选。
  ///
  /// 两路并进：先看原站详情页（最像这本书的那张），再拿 [keyword] 去搜其它书源。
  /// [keyword] 留空时沿用 `book.name`；用户可改关键词（别名 / 原名 / 更短的搜书名），
  /// 不再被固定的书架书名绑死。
  /// 每一张都真取一次字节验真 —— 图片地址 200 + HTML 风控页是常态，不验就会
  /// 让用户点一个永远加载不出来的缩略图。
  static Future<List<CoverCandidate>> collect(
    Book book, {
    int limit = 8,
    String keyword = '',
  }) async {
    final kw = keyword.trim().isEmpty ? book.name.trim() : keyword.trim();
    if (kw.isEmpty) return const [];
    final raw = <CoverCandidate>[];
    final seen = <String>{};

    void add(String url, String source, {String referer = ''}) {
      final u = _abs(url, referer.isEmpty ? _siteOf(book) : referer);
      if (u.isEmpty) return;
      final low = u.toLowerCase();
      if (low.startsWith('data:') || low.endsWith('.svg')) return;
      if (!low.startsWith('http://') && !low.startsWith('https://')) return;
      if (!seen.add(_canon(u))) return;
      raw.add(CoverCandidate(url: u, source: source, referer: referer));
    }

    // ① 原站详情页：og:image 第一优先，其次是「书封容器」里的 img。
    final detail = book.sourceUrl2.trim().isNotEmpty
        ? book.sourceUrl2.trim()
        : (book.bookUrl.trim().startsWith('http') ? book.bookUrl.trim() : '');
    if (detail.isNotEmpty) {
      final host = Uri.tryParse(detail)?.host ?? '原站';
      final html = await _getHtml(detail);
      if (html.isNotEmpty) {
        final referer = '${Uri.parse(detail).scheme}://$host/';
        for (final u in coversInPage(html, base: detail)) {
          add(u, '原站 · $host', referer: referer);
        }
      }
    }

    // ② 其它来源：同名书的搜索命中里，各源详情页给的封面。
    //
    // 搜全**所有内置书源**：只扫前 40 个时，排在后面的源等于从没被问过，
    // 用户看到的候选就总是那几张老面孔。预算放到 14s 是因为源多了以后
    // 慢源会把整轮拖长，宁可多等几秒也要把覆盖面拿全。
    final missingCover = <({String url, String name})>[];
    try {
      final r = await WebNovelService.instance.search(
        kw,
        limitPerSource: 2,
        budget: const Duration(seconds: 14),
        headSources: math.max(40, sources.enabled.length),
        background: false,
      );
      // 用用户敲的关键词做「同名」门槛；原站那一路不受影响。
      final want = _norm(kw);
      final triedDetail = <String>{};
      for (final h in r.hits) {
        // 同名才算（搜「三体」会带出「三体前传」之类，别串书）。
        if (_norm(h.title) != want && !_norm(h.title).contains(want)) continue;
        final name = h.sourceName.isEmpty ? '书源' : h.sourceName;
        if (h.coverUrl.trim().isEmpty) {
          // 不少源的搜索列表不带封面，但详情页 og:image 是有的。记下详情页
          // 稍后补抓；上限 6 个，别为了封面把一次搜索拖成几十秒。
          final bu = h.bookUrl.trim();
          if (bu.startsWith('http') &&
              missingCover.length < 6 &&
              triedDetail.add(_canon(bu))) {
            missingCover.add((url: bu, name: name));
          }
          continue;
        }
        final referer = _rootOf(h.sourceUrl);
        add(h.coverUrl, name, referer: referer);
        if (raw.length >= limit * 2) break;
      }
    } catch (_) {
      // 搜不到不影响原站那一路的结果。
    }

    // ②b 详情页补抓：列表没封面、详情页有的源。并发 3，逐页取第一张候选位。
    if (missingCover.isNotEmpty) {
      var d = 0;
      Future<void> detailWorker() async {
        while (true) {
          final i = d++;
          if (i >= missingCover.length) return;
          final job = missingCover[i];
          final html = await _getHtml(job.url);
          if (html.isEmpty) continue;
          final found = coversInPage(html, base: job.url);
          if (found.isEmpty) continue;
          add(found.first, job.name, referer: _rootOf(job.url));
        }
      }

      await Future.wait([for (var i = 0; i < 3; i++) detailWorker()]);
    }

    // ③ 逐张验真（并发 4），只留真能画出图的。
    final out = <CoverCandidate>[];
    var cursor = 0;
    final probes = raw.take(limit * 2).toList();
    final ok = List<bool>.filled(probes.length, false);
    Future<void> worker() async {
      while (true) {
        final i = cursor++;
        if (i >= probes.length) return;
        final c = probes[i];
        final b = await CoverStore.netFetch(
          c.url,
          c.referer.isEmpty ? null : c.referer,
        );
        ok[i] = b != null && b.length >= 512 && looksLikeImage(b);
      }
    }

    await Future.wait([for (var i = 0; i < 4; i++) worker()]);
    for (var i = 0; i < probes.length && out.length < limit; i++) {
      if (!ok[i]) continue;
      // 序号在**验真之后**才定：用户在界面上点「第 3 张」时，数的是真正
      // 画出来的那一排，而不是中途被筛掉的原始地址表。
      final p = probes[i];
      out.add(
        CoverCandidate(
          url: p.url,
          source: p.source,
          referer: p.referer,
          index: out.length + 1,
        ),
      );
    }
    _lastByBook[book.id] = out;
    return out;
  }

  // ---------------- 解析 ----------------

  /// 从详情页 HTML 里挑出可能是封面的图片地址（顺序即优先级）。
  /// 原生可用时一次 FFI 抽完，失败/旧 so 回落下方 DOM 实现。
  static List<String> coversInPage(String html, {required String base}) {
    final native = GoHtmlNative.query(html, const [GoQuery.coverCandidates()]);
    if (native != null && native.length == 1) return native[0];
    final out = <String>[];
    final doc = html_parser.parse(html);

    void push(String? v) {
      final s = (v ?? '').trim();
      if (s.isEmpty) return;
      if (out.length < 12 && !out.contains(s)) out.add(s);
    }

    // og:image / twitter:image：详情页的标准封面位，命中率最高。
    for (final sel in [
      'meta[property="og:image"]',
      'meta[property="og:image:url"]',
      'meta[name="twitter:image"]',
      'meta[itemprop="image"]',
    ]) {
      for (final e in doc.querySelectorAll(sel)) {
        push(e.attributes['content']);
      }
    }
    // 封面容器里的 img：类名/父节点类名带 cover / fengmian / bookimg 的。
    const hints = [
      'cover',
      'fengmian',
      'bookimg',
      'book-img',
      'bookimg',
      'pic',
    ];
    for (final img in doc.querySelectorAll('img')) {
      final src =
          img.attributes['src'] ??
          img.attributes['data-src'] ??
          img.attributes['data-original'] ??
          img.attributes['srcset']?.split(',').first.split(' ').first;
      if (src == null || src.trim().isEmpty) continue;
      final self =
          '${img.attributes['class'] ?? ''} ${img.attributes['id'] ?? ''}'
          '${img.attributes['alt'] ?? ''}';
      final parent =
          '${img.parent?.attributes['class'] ?? ''} '
          '${img.parent?.attributes['id'] ?? ''}';
      final near = '${self.toLowerCase()} ${parent.toLowerCase()}';
      if (hints.any(near.contains)) push(src);
    }
    return out;
  }

  static String _abs(String url, String base) {
    final u = url.trim();
    if (u.isEmpty) return '';
    if (u.startsWith('http://') || u.startsWith('https://')) return u;
    final b = Uri.tryParse(base);
    if (b == null || b.host.isEmpty) return '';
    try {
      return b.resolve(u).toString();
    } catch (_) {
      return '';
    }
  }

  static String _siteOf(Book book) {
    for (final s in [book.sourceUrl2, book.bookUrl, book.sourceUrl]) {
      final u = Uri.tryParse(s.trim());
      if (u != null && u.host.isNotEmpty) return s.trim();
    }
    return '';
  }

  static String _rootOf(String url) {
    final u = Uri.tryParse(url.trim());
    if (u == null || u.host.isEmpty) return '';
    return '${u.scheme}://${u.host}/';
  }

  static Future<String> _getHtml(String url) async {
    try {
      final r = await Net.get(
        url,
        timeout: const Duration(seconds: 15),
        headers: const {
          'User-Agent':
              'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
              '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36',
          'Accept': 'text/html,*/*',
        },
      );
      if (r.status >= 400) return '';
      return r.body;
    } catch (_) {
      return '';
    }
  }

  static String _canon(String u) => u
      .replaceFirst(RegExp(r'^https?://'), '')
      .replaceAll(RegExp(r'/+$'), '')
      .toLowerCase();

  static String _norm(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[\s《》〈〉·・_\-—–（）()\[\]【】]'), '');
}

/// 用户在候选里点了一张（或模型直接指定一张）→ 换成封面。
class _SetBookCoverTool extends Tool {
  @override
  String get name => 'set_book_cover';

  @override
  String get description =>
      '把书架上某本书的封面换成指定的一张图（http/https 地址），或按候选序号换。\n'
      '【什么时候用】用户在封面候选里挑好了（「用第 3 个」→ 传 `index: 3`）、'
      '或者直接给了你一张图的地址时。'
      '如果用户还没挑，先调 `propose_book_covers` 把候选摆出来让他选 —— '
      '别自己随便选一张就换掉。\n'
      '候选用 `propose_book_covers` 摆出来后带编号（「第 1 张 原站 · xx」），'
      '用户说「用第 N 个」就传 `index: N`，此时不用再传 `cover_url`。\n'
      '图片会存成本地文件（源站防盗链/换 CDN 都不影响），取不到真图就**不会**'
      '动现有封面。';

  @override
  Map<String, dynamic> get parametersSchema => objectSchema(
    {
      'book': {'type': 'string', 'description': '书名（可模糊）或书 id'},
      'cover_url': {'type': 'string', 'description': '封面图片地址（http/https）'},
      'index': {
        'type': 'integer',
        'description': '用第几个候选（1 开始）。用户说「用第 3 个」时传 3，此时可以不传 cover_url',
      },
      'referer': {
        'type': 'string',
        'description': '可选：取图要带的 Referer（源站防盗链时需要，候选里会给）',
      },
    },
    required: ['book'],
  );

  @override
  Future<OpResult> run(ToolArgs args) async {
    final key = args.str('book');
    final url = args.str('cover_url')?.trim() ?? '';
    if (key == null) return OpResult.fail('要给哪本书换封面？');
    final want = args.integer('index');
    if (url.isEmpty && want == null) {
      return OpResult.fail('要换成哪张图？给我图片地址，或者说「用第几个」候选。');
    }
    final item = AppBridge.instance.findByTitle(key);
    if (item == null) {
      return OpResult.fail('书架里没有《$key》。先用 shelf_search 找准确书名。');
    }
    if (url.isNotEmpty) {
      return CoverTools.apply(
        item.book,
        url,
        referer: args.str('referer') ?? '',
      );
    }
    // 按序号取：候选取自上一轮摆出来的那排（界面上的徽标与它同源）。
    final list = CoverTools.lastProposed(item.book.id);
    if (list.isEmpty) {
      return OpResult.fail(
        '《${item.book.name}》还没有候选封面，先调 propose_book_covers 让用户挑。',
      );
    }
    final picked = CoverTools.pickByIndex(list, want!);
    if (picked == null) {
      return OpResult.fail(
        '《${item.book.name}》只有 ${list.length} 张候选，没有第 $want 张。',
      );
    }
    return CoverTools.apply(item.book, picked.url, referer: picked.referer);
  }
}

/// 找多个封面候选，让用户挑。
class _ProposeBookCoversTool extends Tool {
  @override
  String get name => 'propose_book_covers';

  @override
  String get description =>
      '给书架上某本书找**多个封面候选**（原站详情页 + 全部内置书源的详情页），'
      '界面上会摆成一排**带编号**的图让用户点选，点哪张就把封面换成哪张。\n'
      '【什么时候用】用户说「换个封面 / 这本书没封面 / 找几个封面我挑」，'
      '或者你刚把一本书抓完入库、它还没有封面时，主动调一次。\n'
      '【返回】`items` 是验过能显示的图片地址（每张带 `url`/`source`/`n`/`referer`），'
      '`count` 是候选数。挑中之后用 `set_book_cover` 落地：用户说「用第 N 个」'
      '就传 `index: N`（带上 `referer` 只在直接给地址时需要）。'
      '不要自己替用户决定用哪张。';

  @override
  Map<String, dynamic> get parametersSchema => objectSchema(
    {
      'book': {'type': 'string', 'description': '书名（可模糊）或书 id'},
      'limit': {'type': 'integer', 'description': '最多几个候选，1~12，默认 6'},
      'keyword': {
        'type': 'string',
        'description': '可选：自定义搜索关键词（别名/原名/更短的书名）。留空用书架书名',
      },
    },
    required: ['book'],
  );

  @override
  Future<OpResult> run(ToolArgs args) async {
    final key = args.str('book');
    if (key == null) return OpResult.fail('要给哪本书找封面？');
    final item = AppBridge.instance.findByTitle(key);
    if (item == null) {
      return OpResult.fail('书架里没有《$key》。先用 shelf_search 找准确书名。');
    }
    final book = item.book;
    final limit = (args.integer('limit') ?? 6).clamp(1, 12);
    final kw = (args.str('keyword') ?? '').trim();
    args.progress('正在找《${kw.isEmpty ? book.name : kw}》的封面候选…');
    final covers = await CoverTools.collect(book, limit: limit, keyword: kw);
    if (covers.isEmpty) {
      return OpResult.fail(
        '没找到能用的封面：《${book.name}》的原站详情页没给图片，'
        '其它源也没搜到同名书。可以让用户自己选一张图，或换个书名再试。',
        data: {'items': const [], 'count': 0, 'bookId': book.id},
      );
    }
    return OpResult.ok(
      '找到 ${covers.length} 张封面候选（已验过能显示）：'
      '${covers.map((c) => '第${c.index}张 ${c.source}').join(' / ')}。'
      '告诉用户可以直接说「用第几张」。',
      data: {
        'items': [for (final c in covers) c.toJson()],
        'count': covers.length,
        'bookId': book.id,
        'title': book.name,
        'current': book.coverUrl,
      },
    );
  }
}

/// 批量给「没封面的书」找封面：每个书找第一张验过能显示的，直接换上。
///
/// 【为什么是「直接换」而不是「摆出来让人挑」】用户说「把书架里没封面的书都
/// 补上」时，要的是结果不是选项 —— 一本一本点太累。挑封面那种交互留给单本的
/// `propose_book_covers`。这里只填空缺的，不动已经有封面的书。
class _FixMissingCoversTool extends Tool {
  @override
  String get name => 'fix_missing_covers';

  @override
  String get description =>
      '批量给书架里**还没有封面**的书补封面：逐本去原站 + 同名书源找一张验过能显示的图，'
      '直接换上（不覆盖已有封面）。\n'
      '【什么时候用】用户说「把没封面的书都补上 / 书架一堆灰块补一下」时。'
      '要一本一本挑封面用 `propose_book_covers`；这里只填空缺。\n'
      '【返回】补了几本 / 哪几本没找到。可以带 `limit` 限制一次处理几本（默认 10）。';

  @override
  Map<String, dynamic> get parametersSchema => objectSchema({
    'limit': {'type': 'integer', 'description': '一次最多补几本，1~30，默认 10'},
  });

  @override
  Future<OpResult> run(ToolArgs args) async {
    final limit = (args.integer('limit') ?? 10).clamp(1, 30);
    // 先挑出没封面的（封面为空才算；file:// 和 http 都算「有」）。
    final todo = [
      for (final it in app.shelf)
        if (it.book.coverUrl.trim().isEmpty) it,
    ];
    if (todo.isEmpty) {
      return OpResult.ok('书架里的书都已有封面，没有要补的。');
    }
    var done = 0;
    var tried = 0;
    final filled = <String>[];
    final missed = <String>[];
    for (final it in todo) {
      if (tried >= limit) break;
      tried++;
      args.progress('补封面 $tried/${todo.length}：《${it.book.name}》');
      final covers = await CoverTools.collect(it.book, limit: 1);
      if (covers.isEmpty) {
        missed.add(it.book.name);
        continue;
      }
      final r = await CoverTools.apply(
        it.book,
        covers.first.url,
        referer: covers.first.referer,
      );
      if (r.ok) {
        done++;
        filled.add(it.book.name);
      } else {
        missed.add(it.book.name);
      }
    }
    final left = todo.length - tried;
    return OpResult.ok(
      '补完 $done 本封面${missed.isEmpty ? '' : '，${missed.length} 本没找到：${missed.take(10).join('、')}'}'
      '${left > 0 ? '；还有 $left 本没处理，可以再调一次' : ''}。',
      data: {
        'filled': done,
        'filled_titles': filled,
        'missed': missed,
        'remaining': left,
      },
    );
  }
}
