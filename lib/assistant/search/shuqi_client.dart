/// 书旗小说（阿里文学）第二源：补书籍详情 / 搜索 / 目录。
///
/// 【为什么做第二源】番茄（`fanqie`）是主源，但偶尔搜不到、或搜索页缺
/// 作者/简介/封面。书旗有一个**公开的 PC 网页版**（`www.shuqi.com`），
/// 搜索结果页 / 详情页 / 目录页都能直接抓 HTML，无需登录、无需签名，
/// 正好用来在番茄信息缺时兜底。
///
/// 【链路（已用 `tool/probe_shuqi.py` 实测，2026-12）】
///   - 搜索 `https://www.shuqi.com/search?keyword=<kw>`      200
///   - 详情 `https://www.shuqi.com/book/<bid>.html`          200
///   - 目录 `https://www.shuqi.com/chapter?bid=<bid>`        200
///
/// 【WAF 注意】`www.shuqi.com` 有阿里 WAF：**只带 UA（哪怕最新桌面 Chrome
/// UA）也会 403「检测到浏览器版本异常」**；必须同时带 `sec-ch-ua` /
/// `sec-ch-ua-mobile` / `sec-ch-ua-platform` / `sec-fetch-*` 等现代浏览器头，
/// 才放行 200。下面 [_webHeaders] 就是实测能过的头集合，别删。
///
/// 本文件的 book id 命名空间是「书旗 bookId」，与番茄 id 不通，
/// 返回的 [Book.source] 一律为 `'shuqi'`，防止把书旗 id 误送番茄。
library;

import '../../data/models.dart';
import '../../data/net.dart';
import 'shuqi_native.dart';

const String kShuqiSourceUrl = 'https://www.shuqi.com';
const String kShuqiSourceName = '书旗小说';

/// 实测能绕过 WAF 的现代桌面 Chrome 头（缺 sec-* 会被 403）。
const Map<String, String> _webHeaders = {
  'User-Agent':
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
  'Accept':
      'text/html,application/xhtml+xml,application/xml;q=0.9,'
      'image/avif,image/webp,*/*;q=0.8',
  'Accept-Language': 'zh-CN,zh;q=0.9',
  'sec-ch-ua': '"Chromium";v="131", "Not_A Brand";v="24"',
  'sec-ch-ua-mobile': '?0',
  'sec-ch-ua-platform': '"Windows"',
  'sec-fetch-dest': 'document',
  'sec-fetch-mode': 'navigate',
  'sec-fetch-site': 'none',
  'upgrade-insecure-requests': '1',
};

/// 书旗搜索/详情/目录字段解析用的静态正则（热路径：每张卡片、每个字段都会匹配，
/// 现编 RegExp 在整页解析里占大头）。
final RegExp _kSearchCardRe = RegExp(
  r'<li>\s*<a class="book-cover"[^>]*href="(/book/\d+\.html)"[^>]*>\s*'
  r'<img src="([^"]+)"[^>]*>\s*</a>\s*'
  r'<a class="ellipsis"[^>]*href="[^"]*"[^>]*>(.*?)</a>(.*?)</li>',
  dotAll: true,
);
final RegExp _kSearchAuthorRe = RegExp(
  r'class="book-autor"[^>]*>\s*<a[^>]*>(.*?)</a>',
  dotAll: true,
);
final RegExp _kSearchKindRe = RegExp(
  r'<div class="category">(.*?)</div>',
  dotAll: true,
);
final RegExp _kSearchIntroRe = RegExp(
  r'<p class="book-newc">(.*?)</p>',
  dotAll: true,
);
final RegExp _kDetailNameRe = RegExp(
  r'<span class="bname">(.*?)</span>',
  dotAll: true,
);
final RegExp _kDetailCoverRe = RegExp(r'<img src="([^"]+)" class="cover"');
final RegExp _kDetailAuthorRe = RegExp(
  r'class="bauthor">.*?<a[^>]*>(.*?)</a>',
  dotAll: true,
);
final RegExp _kDetailShowDescRe = RegExp(
  r'class="show js-showDesc"[^>]*data-text="([^"]*)"',
  dotAll: true,
);
final RegExp _kDetailDescContentRe = RegExp(
  r'<span class="js-descContent">(.*?)</span>',
  dotAll: true,
);
final RegExp _kDetailBookDescRe = RegExp(
  r'<p class="bookDesc">(.*?)</p>',
  dotAll: true,
);
final RegExp _kExpandTailRe = RegExp(r'\s*(展开|收起)\s*$');
final RegExp _kDetailTagsBlockRe = RegExp(
  r'class="tags clear">(.*?)</div>',
  dotAll: true,
);
final RegExp _kDetailTagAnchorRe = RegExp(
  r'<a[^>]*>(.*?)</a>',
  dotAll: true,
);
final RegExp _kDetailMetaBlockRe = RegExp(
  r'class="lastchapter clear">(.*?)</div>',
  dotAll: true,
);
final RegExp _kDetailLiRe = RegExp(r'<li>(.*?)</li>', dotAll: true);
final RegExp _kDateRe = RegExp(r'\d{4}-\d{2}-\d{2}');
final RegExp _kHeatRe = RegExp(r'热度：([^<]+)');
final RegExp _kNormBookRe = RegExp(r'/book/(\d+)');
final RegExp _kNormBidRe = RegExp(r'[?&]bid=(\d+)');
final RegExp _kNormDigitsRe = RegExp(r'^(\d+)$');
final RegExp _kStripTagsRe = RegExp(r'<[^>]+>');
final RegExp _kNumericEntityRe = RegExp(r'&#(\d+);');
final RegExp _kWsRe = RegExp(r'\s+');
final RegExp _kStripAuthorRe = RegExp(r'^\s*作者[:：]\s*');

class ShuqiClient {
  ShuqiClient();

  /// 最近一次请求的 URL/状态，供命令行探针排查（与七猫客户端同惯例）。
  String lastUrl = '';
  int lastStatus = 0;

  Future<FetchResult> _get(String url, {String? referer}) async {
    lastUrl = url;
    final res = await Net.get(
      url,
      headers: _webHeaders,
      referer: referer ?? '$kShuqiSourceUrl/',
      cookies: false, // 公开页无需登录态，带 Cookie 反而可能触发风控
      timeout: const Duration(seconds: 16),
    );
    lastStatus = res.status;
    return res;
  }

  /// 搜索：返回书旗结果列表（书名/作者/封面/简介/分类）。
  Future<List<Book>> search(String keyword) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return const [];
    final url =
        '$kShuqiSourceUrl/search?keyword=${Uri.encodeQueryComponent(kw)}';
    final res = await _get(url);
    if (res.status != 200 || res.body.isEmpty) return const [];
    return _parseSearch(res.body);
  }

  /// 详情：按 bookId 取一本书的完整信息。拿不到就返回 null。
  ///
  /// [bookId] 可以是纯数字 id（`53258`），也可以是 `/book/53258.html`
  /// 这种地址，统一在这里归一。
  Future<Book?> fetchDetail(String bookId) async {
    final id = _normId(bookId);
    if (id.isEmpty) return null;
    final url = '$kShuqiSourceUrl/book/$id.html';
    final res = await _get(url);
    if (res.status != 200 || res.body.isEmpty) return null;
    final b = _parseDetail(res.body, id);
    if (b == null || b.name.isEmpty) return null;
    return b;
  }

  /// 便捷：给一本已有的 [Book] 补详情（书旗 id 从其 bookUrl 里取）。
  Future<Book> bookInfo(Book book) async {
    final id = _normId(book.bookUrl);
    if (id.isEmpty) return book;
    final got = await fetchDetail(id);
    if (got == null) return book;
    return book.copyWith(
      name: got.name.ifEmpty(book.name),
      author: got.author.ifEmpty(book.author),
      coverUrl: got.coverUrl.ifEmpty(book.coverUrl),
      intro: got.intro.ifEmpty(book.intro),
      kind: got.kind.ifEmpty(book.kind),
      status: got.status.ifEmpty(book.status),
      wordCount: got.wordCount.ifEmpty(book.wordCount),
      heat: got.heat.ifEmpty(book.heat),
      tags: got.tags.ifEmpty(book.tags),
      updateTime: got.updateTime.ifEmpty(book.updateTime),
      lastChapter: got.lastChapter.ifEmpty(book.lastChapter),
    );
  }

  /// 目录：按 bookId 取章节列表。chapter.url 指向书旗 reader 地址。
  Future<List<Chapter>> toc(String bookId) async {
    final id = _normId(bookId);
    if (id.isEmpty) return const [];
    final url = '$kShuqiSourceUrl/chapter?bid=$id';
    final res = await _get(url, referer: '$kShuqiSourceUrl/book/$id.html');
    if (res.status != 200 || res.body.isEmpty) return const [];
    return _parseToc(res.body, id);
  }

  // ----------------------------- 解析 -----------------------------

  static List<Book> _parseSearch(String html) {
    // 原生优先：整页 5 条 dotAll 懒匹配正则 + 每张卡片多次去标签/实体清洗。
    final native = ShuqiNative.parseSearch(html: html);
    if (native != null) {
      return [
        for (final e in native)
          Book(
            name: e.name,
            author: e.author,
            coverUrl: e.cover,
            intro: e.intro,
            kind: e.kind,
            bookUrl: '$kShuqiSourceUrl/book/${e.id}.html',
            sourceUrl: kShuqiSourceUrl,
            sourceName: kShuqiSourceName,
            source: 'shuqi',
          ),
      ];
    }
    final out = <Book>[];
    // 搜索结果卡片：<li><a class="book-cover" href="/book/123.html"><img src=""></a>
    //   <a class="ellipsis" href="/book/123.html">书名</a> ... <p class="book-autor"><a>作者：x</a>
    //   <div class="category">分类</div> <p class="book-newc">简介</p>
    // 批 110 修复：author/kind/intro 之前未 `_text`，高亮 `<em>`、实体会原样进 UI；
    // 且去重名额现在等书名非空后才占用（以前同 id 首条空名会吞掉后面有效卡片）。
    final cardRe = _kSearchCardRe;
    final seen = <String>{};
    for (final m in cardRe.allMatches(html)) {
      final href = m.group(1) ?? '';
      final id = _normId(href);
      if (id.isEmpty) continue;
      final name = _text(m.group(3) ?? '');
      if (name.isEmpty) continue;
      if (!seen.add(id)) continue;
      final cover = _abs(m.group(2) ?? '');
      final rest = m.group(4) ?? '';
      final author = _text(_first(rest, _kSearchAuthorRe));
      final kind = _text(_first(rest, _kSearchKindRe));
      final intro = _text(_first(rest, _kSearchIntroRe));
      out.add(
        Book(
          name: name,
          author: _stripAuthor(author),
          coverUrl: cover,
          intro: intro,
          kind: kind,
          bookUrl: '$kShuqiSourceUrl/book/$id.html',
          sourceUrl: kShuqiSourceUrl,
          sourceName: kShuqiSourceName,
          source: 'shuqi',
        ),
      );
    }
    return out;
  }

  static Book? _parseDetail(String html, String id) {
    // 原生优先：详情页整页跑 8 条 dotAll 正则 + 标签/元信息清洗。
    final native = ShuqiNative.parseDetail(html: html);
    if (native != null) {
      if (!native.found) return null;
      return Book(
        name: native.name,
        author: native.author,
        coverUrl: native.cover,
        intro: native.intro,
        kind: native.kind,
        status: native.status,
        wordCount: native.wordCount,
        heat: native.heat,
        tags: native.tags,
        updateTime: native.updateTime,
        bookUrl: '$kShuqiSourceUrl/book/$id.html',
        sourceUrl: kShuqiSourceUrl,
        sourceName: kShuqiSourceName,
        source: 'shuqi',
      );
    }
    // 批 110 修复：name/author/heat 之前未 `_text`，标签、实体与换行会原样进 UI。
    final name = _text(_first(html, _kDetailNameRe));
    if (name.isEmpty) return null;
    final cover = _abs(_first(html, _kDetailCoverRe));
    final author = _stripAuthor(_text(_first(html, _kDetailAuthorRe)));
    // 简介：优先取「展开」按钮的 data-text（完整纯文本），否则取 bookDesc 正文。
    var intro = _first(html, _kDetailShowDescRe);
    if (intro.trim().isEmpty) {
      intro = _first(html, _kDetailDescContentRe);
    }
    if (intro.trim().isEmpty) {
      intro = _first(html, _kDetailBookDescRe);
    }
    intro = _text(intro).replaceAll(_kExpandTailRe, '').trim();

    // 标签
    final tagsBlock = _first(html, _kDetailTagsBlockRe);
    final tags = _kDetailTagAnchorRe
        .allMatches(tagsBlock)
        .map((m) => _text(m.group(1) ?? ''))
        .where((s) => s.isNotEmpty)
        .take(8)
        .join(',');

    // lastchapter：<li>分类</li><li>522.50万字</li><li>完结</li><li>2025-06-25 09:49更新</li>
    final metaBlock = _first(html, _kDetailMetaBlockRe);
    final lis = _kDetailLiRe
        .allMatches(metaBlock)
        .map((m) => _text(m.group(1) ?? ''))
        .where((s) => s.isNotEmpty)
        .toList();
    String kind = '';
    String wordCount = '';
    String status = '';
    String updateTime = '';
    for (final s in lis) {
      if (s.contains('万字')) {
        wordCount = s;
      } else if (s == '完结' || s.contains('完结')) {
        status = '完结';
      } else if (s == '连载中' || s.contains('连载')) {
        status = '连载中';
      } else if (_kDateRe.hasMatch(s)) {
        final d = _kDateRe.firstMatch(s)!.group(0)!;
        updateTime = d;
      } else {
        kind = kind.isEmpty ? s : kind;
      }
    }

    // 热度：<span>热度：601.72W</span>
    final heat = _text(_first(html, _kHeatRe));

    return Book(
      name: name,
      author: author,
      coverUrl: cover,
      intro: intro,
      kind: kind,
      status: status,
      wordCount: wordCount,
      heat: heat,
      tags: tags,
      updateTime: updateTime,
      bookUrl: '$kShuqiSourceUrl/book/$id.html',
      sourceUrl: kShuqiSourceUrl,
      sourceName: kShuqiSourceName,
      source: 'shuqi',
    );
  }

  static List<Chapter> _parseToc(String html, String id) {
    // 原生优先：真站目录页 800KB+，Dart 正则整页懒匹配约 30ms+。
    final native = ShuqiNative.parseToc(html: html, id: id);
    if (native != null) {
      return [
        for (final e in native)
          Chapter(
            name: e.name,
            url: '$kShuqiSourceUrl/reader?bid=$id&cid=${e.cid}',
          ),
      ];
    }
    final out = <Chapter>[];
    final seen = <String>{};
    final re = RegExp(
      r'href="/reader\?bid=' +
          RegExp.escape(id) +
          r'&amp;cid=(\d+)"[^>]*>(.*?)</a>',
      dotAll: true,
    );
    for (final m in re.allMatches(html)) {
      final cid = m.group(1) ?? '';
      final name = _text(m.group(2) ?? '');
      if (cid.isEmpty || name.isEmpty || !seen.add(cid)) continue;
      out.add(
        Chapter(name: name, url: '$kShuqiSourceUrl/reader?bid=$id&cid=$cid'),
      );
    }
    return out;
  }

  /// 仅供测试：与线上 `toc()` 走同一条 `_parseToc` 路径（含原生装配 / 回落）。
  static List<Chapter> parseTocForTest(String html, String id) =>
      _parseToc(html, id);

  /// 仅供测试 / 对拍：走线上 `_parseSearch` 同一条解析路径。
  static List<Book> parseSearchForTest(String html) => _parseSearch(html);

  /// 仅供测试 / 对拍：走线上 `_parseDetail` 同一条解析路径。
  static Book? parseDetailForTest(String html, String id) =>
      _parseDetail(html, id);

  // ----------------------------- 小工具 -----------------------------

  static String _normId(String raw) {
    final m =
        _kNormBookRe.firstMatch(raw) ??
        _kNormBidRe.firstMatch(raw) ??
        _kNormDigitsRe.firstMatch(raw.trim());
    return m == null ? '' : (m.groupCount >= 1 ? (m.group(1) ?? '') : '');
  }

  static String _abs(String url) {
    final u = url.trim();
    if (u.isEmpty) return '';
    if (u.startsWith('//')) return 'https:$u';
    if (u.startsWith('http')) return u;
    if (u.startsWith('/')) return '$kShuqiSourceUrl$u';
    return u;
  }

  static String _first(String s, RegExp re) {
    final m = re.firstMatch(s);
    return m == null ? '' : (m.group(1) ?? '');
  }

  /// 去标签 + 解 HTML 实体 + 折叠空白。
  static String _text(String s) {
    var t = s.replaceAll(_kStripTagsRe, '');
    // 卡片/标签里大部分片段根本没有 `&`：跳过 7 次实体替换和数字实体正则。
    if (t.contains('&')) {
      t = t
          .replaceAll('&amp;', '&')
          .replaceAll('&lt;', '<')
          .replaceAll('&gt;', '>')
          .replaceAll('&quot;', '"')
          .replaceAll('&#39;', "'")
          .replaceAll('&nbsp;', ' ');
      if (t.contains('&#')) {
        t = t.replaceAllMapped(
          _kNumericEntityRe,
          (m) => String.fromCharCode(int.tryParse(m.group(1)!) ?? 32),
        );
      }
    }
    return t.replaceAll(_kWsRe, ' ').trim();
  }

  /// 搜索/详情页作者字段常带「作者：」前缀，去掉。
  static String _stripAuthor(String s) =>
      s.replaceFirst(_kStripAuthorRe, '').trim();
}

extension _IfEmptyShuqi on String {
  String ifEmpty(String fallback) => trim().isEmpty ? fallback : this;
}
