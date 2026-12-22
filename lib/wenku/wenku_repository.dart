/// 业务编排层：把「搜索 / 详情 / 目录 / 正文 / 书架」串起来。
///
/// 职责：决定先请求哪个页面、需要几次请求、缓存怎么用、错误怎么包装成
/// 用户能看懂的提示。**不碰 HTML 细节**（Parser 负责），**不碰 Cookie**（Session 负责）。
library;

import '../data/book_query.dart';
import '../data/chapter_images.dart';
import '../data/cover_store.dart' show looksLikeImage;
import 'wenku_exception.dart';
import 'wenku_models.dart';
import 'wenku_parser.dart';
import 'wenku_rules.dart';
import 'wenku_session.dart';

class WenkuRepository {
  WenkuRepository(this.session);

  final WenkuSession session;

  /// 详情缓存：目录/正文都需要 groupId，重复请求很浪费
  final Map<int, WenkuBook> _bookCache = {};

  /// 目录缓存，key = "gid/bid"
  final Map<String, List<WenkuChapter>> _tocCache = {};

  void clearCache() {
    _bookCache.clear();
    _tocCache.clear();
  }

  // ------------------------------------------------------------------ //
  // 搜索
  // ------------------------------------------------------------------ //

  /// 按范围搜索。
  ///
  /// 对齐参考项目 `docs/SEARCH.md` 的行为：「全部」会同时查书名与作者并
  /// 合并去重；多个关键词分别请求后按相关度排序。站点一次只认一个词，
  /// 所以这里最多拆 2 个词 × 2 个范围 = 4 次并发，避免触发限流。
  /// 站点要求登录后才能搜索，未登录会返回登录页而不是空结果。
  Future<List<WenkuBookBrief>> search(
    String keyword, {
    BookSearchField field = BookSearchField.all,
  }) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return const [];

    if (field == BookSearchField.id) {
      final id = int.tryParse(kw.replaceAll(RegExp(r'[^0-9]'), ''));
      if (id == null) {
        throw WenkuException(WenkuErrorKind.parse, '书籍 ID 需要输入纯数字');
      }
      final book = await detail(id);
      return [
        WenkuBookBrief(
          id: id,
          name: book.name,
          cover: book.cover,
          lastUpdate: book.lastUpdate,
        ),
      ];
    }

    final query = BookSearch(kw, field: field);
    // 站点限流较严：「全部」最多 2 个词 × 书名/作者 = 4 次并发请求。
    final words = query.networkWords.take(2).toList();
    final authorFlags = field == BookSearchField.all
        ? const <bool>[false, true]
        : <bool>[field == BookSearchField.author];
    final jobs = <Future<List<WenkuBookBrief>>>[
      for (final w in words)
        for (final byAuthor in authorFlags) _searchOnce(w, byAuthor: byAuthor),
    ];
    final errors = <Object>[];
    final merged = <int, WenkuBookBrief>{};
    final batches = await Future.wait(
      jobs.map(
        (f) => f.then<List<WenkuBookBrief>>(
          (v) => v,
          onError: (e) {
            errors.add(e);
            return <WenkuBookBrief>[];
          },
        ),
      ),
    );
    for (final list in batches) {
      for (final b in list) {
        merged.putIfAbsent(b.id, () => b);
      }
    }
    if (merged.isEmpty && errors.isNotEmpty) {
      final first = errors.first;
      if (first is WenkuException) throw first;
      throw WenkuException(
        WenkuErrorKind.unknown,
        '搜索失败，稍后再试',
        detail: '$first',
      );
    }
    final out = merged.values.toList();
    if (words.length > 1) {
      // 多个关键词时，书名/ID 全部命中的排前面（只影响顺序，不丢结果）
      out.sort((a, b) {
        final hitA = query.matches(
          title: a.name,
          author: '',
          tags: '',
          id: '${a.id}',
        );
        final hitB = query.matches(
          title: b.name,
          author: '',
          tags: '',
          id: '${b.id}',
        );
        return (hitB ? 1 : 0) - (hitA ? 1 : 0);
      });
    }
    return out;
  }

  /// 站点把请求导到登录页 = 会话失效。
  ///
  /// **必须在解析之前拦下**。登录页是 HTTP 200，`parseSearchResults` 找不到
  /// 结果表时会退化成「整页取书链接」，于是把登录页上的推荐位当成搜索结果，
  /// 用户点进去就是另一本书——「搜到 A 点进去变成 B」有一半是这么来的。
  ///
  /// 公开是为了能被单测直接钉住；业务代码只在这里调用。
  static void guardLogin(String finalUrl, String html) {
    if (finalUrl.contains('login.php') ||
        html.contains('frmlogin') ||
        html.contains('type="password"')) {
      throw WenkuException(
        WenkuErrorKind.notLoggedIn,
        '登录状态已失效，站点把请求转到了登录页。请重新登录后再试。',
        detail: finalUrl,
      );
    }
  }

  /// 单次站点查询（GBK 表单 POST + 编码/登录态判断）。
  Future<List<WenkuBookBrief>> _searchOnce(
    String kw, {
    required bool byAuthor,
  }) async {
    final fields = <String, String>{
      WenkuRules.searchFieldType: byAuthor
          ? WenkuRules.searchTypeByAuthor
          : WenkuRules.searchTypeByName,
      WenkuRules.searchFieldKey: kw,
      WenkuRules.searchFieldCharset: WenkuRules.charset,
      WenkuRules.searchFieldSubmit: WenkuRules.searchSubmitLabel,
    };

    final page = await session.postPage(
      WenkuRules.searchPage(session.baseUrl),
      fields,
      referer: session.referer,
    );
    final html = page.html;
    guardLogin(page.finalUrl, html);

    if (WenkuParser.looksThrottled(html)) {
      throw WenkuException(WenkuErrorKind.throttled, '搜索太频繁，站点限制了访问。等一两分钟再试。');
    }
    // 精确命中时站点会 302 到 /book/{id}.htm。**id 必须取自最终地址**：
    // 详情页 HTML 里也有大量别的书的 /book/N.htm 链接，从正文里正则捞第一个
    // 会捞到侧栏推荐，于是「搜 A 点进去变成 B」。
    final hit = WenkuRules.bookIdInHref.firstMatch(page.finalUrl);
    final hitId = int.tryParse(hit?.group(1) ?? '');
    if (hitId != null) {
      final book = WenkuParser.parseBookInfo(html, hitId);
      if (book.name.isNotEmpty) {
        return [WenkuBookBrief(id: hitId, name: book.name, cover: book.cover)];
      }
    }
    if (WenkuParser.looksLikeLoginPage(html) && !html.contains('book/')) {
      throw WenkuException(
        WenkuErrorKind.notLoggedIn,
        '文库要求登录后才能搜索，请先在「轻小说文库」里登录账号。',
      );
    }

    return WenkuParser.parseSearchResults(html);
  }

  // ------------------------------------------------------------------ //
  // 详情
  // ------------------------------------------------------------------ //

  Future<WenkuBook> detail(int id, {bool refresh = false}) async {
    final cached = _bookCache[id];
    if (!refresh && cached != null) return cached;

    final page = await session.fetchPage(
      WenkuRules.bookDetail(session.baseUrl, id),
      referer: session.referer,
    );
    guardLogin(page.finalUrl, page.html);
    // 站点若把请求导到另一个 id，以最终地址为准（这是站点自己的判定）。
    final landing = int.tryParse(
      WenkuRules.bookIdInHref.firstMatch(page.finalUrl)?.group(1) ?? '',
    );
    final realId = landing ?? id;

    final book = WenkuParser.parseBookInfo(page.html, realId);
    if (book.name.isEmpty) {
      throw WenkuException(
        WenkuErrorKind.parse,
        '没能解析出这本书的信息。可能是站点改版，或这本书已被下架。',
        detail: 'bookId=$realId',
      );
    }

    // 自检：这一页里应该有指向本书的目录/正文链接。如果只有别的书的链接，
    // 说明拿回来的是别人的页面（串书），宁可报错也不要安静地显示成另一本书。
    final ids = WenkuParser.bookIdsIn(page.html);
    if (ids.isNotEmpty && !ids.contains(realId)) {
      throw WenkuException(
        WenkuErrorKind.parse,
        '站点返回的不是这本书的页面（可能被跳转到别的书）。请返回重新搜索一次。',
        detail: 'bookId=$realId, 页面里的书=${ids.take(8).join(",")}',
      );
    }

    _bookCache[realId] = book;
    if (realId != id) _bookCache[id] = book;
    return book;
  }

  /// 目录分组 id：详情页给不出时，按站点规则 `bookId ~/ 1000`（至少 1）兜底。
  ///
  /// 对齐参考实现 `Wenku8Reader` 的 `bookGroupId`：
  /// `info.groupId ?: (info.id / 1000).coerceAtLeast(1)`。
  /// 以前兜底用 `book.id`（拿 bid 当 gid），请求到的目录/正文既不是本书，
  /// 站点有时还照常返回别的书，看起来就是「串书」。
  static int groupIdOf(WenkuBook book) =>
      book.groupId ?? (book.id ~/ 1000).clamp(1, 1 << 30);

  // ------------------------------------------------------------------ //
  // 目录
  // ------------------------------------------------------------------ //

  Future<List<WenkuChapter>> toc(WenkuBook book, {bool refresh = false}) async {
    var gid = groupIdOf(book);
    final key = '$gid/${book.id}';
    final cached = _tocCache[key];
    if (!refresh && cached != null) return cached;

    var html = await _fetchToc(gid, book);

    // 分组 id 猜错时，站点不一定报 404，而是照常给一页**别的书**的目录。
    // 这里做一次身份自检：页面里若有书链接却都不是本书，就换成按站点规则
    // 算出的 gid 再试一次；仍旧对不上宁可报错，也不要把别人的目录当成本书。
    if (!_pageIsFor(html, book.id)) {
      final fallback = (book.id ~/ 1000).clamp(1, 1 << 30);
      if (fallback != gid) {
        gid = fallback;
        html = await _fetchToc(gid, book);
      }
      if (!_pageIsFor(html, book.id)) {
        throw WenkuException(
          WenkuErrorKind.parse,
          '站点返回的目录不是这本书的（书号对不上）。请退回搜索结果重新打开一次。',
          detail:
              'gid=$gid bid=${book.id} '
              '页面里的书=${WenkuParser.bookIdsIn(html).take(8).join(",")}',
        );
      }
    }

    final volumes = WenkuParser.parseToc(html);
    final chapters = WenkuParser.flattenToc(volumes);
    if (chapters.isEmpty) {
      throw WenkuException(
        WenkuErrorKind.parse,
        '这本书没有取到章节列表。可能尚未更新，或站点结构变了。',
        detail: 'gid=$gid bid=${book.id} name=${book.name}',
      );
    }
    _tocCache[key] = chapters;
    return chapters;
  }

  Future<String> _fetchToc(int gid, WenkuBook book) async {
    final page = await session.fetchPage(
      WenkuRules.toc(session.baseUrl, gid, book.id),
      referer: WenkuRules.bookDetail(session.baseUrl, book.id),
    );
    guardLogin(page.finalUrl, page.html);
    return page.html;
  }

  /// 页面里没有书链接时无法判断，按「是本书」放过（避免误拦登录页/改版页）。
  static bool _pageIsFor(String html, int bookId) {
    final ids = WenkuParser.bookIdsIn(html);
    return ids.isEmpty || ids.contains(bookId);
  }

  // ------------------------------------------------------------------ //
  // 正文
  // ------------------------------------------------------------------ //

  Future<WenkuChapterContent> chapter(
    WenkuBook book,
    WenkuChapter chapter,
  ) async {
    final got = await _fetchChapterVerified(
      groupIdOf(book),
      book.id,
      chapter.id,
    );
    final html = got.html;

    final content = WenkuParser.parseChapter(html);
    if (content.text.trim().isEmpty && content.images.isEmpty) {
      throw WenkuException(
        WenkuErrorKind.parse,
        '这一章没有正文。可能被站点删除，或需要登录才能查看。',
        detail: 'gid=${got.gid} bid=${book.id} cid=${chapter.id}',
      );
    }
    return content;
  }

  /// 取章节 HTML，并在「页面书号对不上」时按站点规则重算 gid 重试一次。
  ///
  /// 书架里已经存下的章节地址可能带着旧的（错的）gid，这里顺手自愈，
  /// 不需要用户删书重加。
  Future<({String html, int gid})> _fetchChapterVerified(
    int gid,
    int bookId,
    int chapterId,
  ) async {
    var g = gid;
    var html = await _fetchChapter(g, bookId, chapterId);
    if (!_pageIsFor(html, bookId)) {
      final alt = (bookId ~/ 1000).clamp(1, 1 << 30);
      if (alt != g) {
        g = alt;
        html = await _fetchChapter(g, bookId, chapterId);
      }
    }
    return (html: html, gid: g);
  }

  Future<String> _fetchChapter(int gid, int bookId, int chapterId) async {
    final page = await session.fetchPage(
      WenkuRules.chapter(session.baseUrl, gid, bookId, chapterId),
      referer: WenkuRules.toc(session.baseUrl, gid, bookId),
    );
    guardLogin(page.finalUrl, page.html);
    return page.html;
  }

  // ------------------------------------------------------------------ //
  // 按 id 直接取正文（供阅读页使用，不需要完整的 WenkuBook 对象）
  // ------------------------------------------------------------------ //

  /// 返回按行拆好的正文段落，空行已过滤。
  ///
  /// 阅读页会先把结果写进章节缓存，第二次打开这本书就不再联网。
  ///
  /// **插图**：站点把章节中间夹的图写成 `<img>`，解析后正文里留下
  /// `image://img:<序号>` 这样的占位行。这里负责把那些图**真的下载下来**，
  /// 暂存进 [PendingChapterImages]，并把占位行改写成
  /// `image://wk<bid>_<cid>:<落盘序号>`（见 [AppState.writeCached]）。
  ///
  /// 为什么要在这一层取图而不是交给阅读页：`WenkuSession` 带着登录 Cookie、
  /// 并且有 WebView 兜底通道（文库在 Cloudflare 后面，阅读页直接用
  /// `Image.network` 大概率拿到 403 挑战页）。取完一次就落盘，之后完全离线。
  Future<List<String>> chapterLines({
    required int bookId,
    required int groupId,
    required int chapterId,
  }) async {
    final got = await _fetchChapterVerified(groupId, bookId, chapterId);
    final content = WenkuParser.parseChapter(got.html);
    if (content.text.trim().isEmpty && content.images.isEmpty) {
      throw WenkuException(
        WenkuErrorKind.parse,
        '这一章没有正文。可能被站点删除，或需要登录才能查看。',
        detail: 'gid=${got.gid} bid=$bookId cid=$chapterId',
      );
    }
    var lines = content.text
        .split('\n')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (content.images.isNotEmpty) {
      lines = await _attachImages(lines, content.images, bookId, chapterId);
    }
    return lines;
  }

  /// 把正文里的 `image://img:<序号>` 换成「已下载好」的图片行。
  ///
  /// 单张失败不影响整章：失败的占位行删掉（不留下永远空白的坑），
  /// 成功的按**下载顺序**重新编号，与 `writeChapterImages` 的
  /// `0.png / 1.png …` 对齐。
  Future<List<String>> _attachImages(
    List<String> lines,
    List<String> urls,
    int bookId,
    int chapterId,
  ) async {
    final key = 'wk${bookId}_$chapterId';
    final pages = <List<int>>[];
    final remap = <int, int>{};
    for (var i = 0; i < urls.length; i++) {
      final bytes = await _fetchImage(urls[i]);
      if (bytes.isEmpty) continue;
      remap[i] = pages.length;
      pages.add(bytes);
    }
    if (pages.isEmpty) {
      // 一张都没取到：**保留标记**，只把文字照常给出去。
      //
      // 【v1.26.30 改】以前这里把图片行整行抹掉。抹掉之后正文里再没有任何
      // 「这里本该有张图」的线索：阅读页既不会显示「插图缺失」，也不会触发
      // 回站点补取（补取的判据正是「有标记、没文件」）。用户看到的就是
      // 「插图凭空消失，重开多少次都一样」。保留标记则至少是诚实的：
      // 位置还在，图能补回来（见 `reader_page._recoverWenkuFigures`）。
      return lines;
    }
    PendingChapterImages.put(key, pages);
    return remarkImageLines(lines, remap, key);
  }

  /// 取一张插图的原始字节。失败返回空列表，由调用方决定怎么退化。
  ///
  /// 走 [WenkuSession.rawGet]：它带 Cookie、走同一套代理/协议升级，
  /// 并且在需要时可以用 WebView 通道绕 Cloudflare 质询 —— 直接
  /// `Image.network` 拿不到图正是因为这个。
  ///
  /// 【v1.26.27】不能只判「长度 ≥ 100」。Cloudflare 质询页 / 403 页 /
  /// 「图片已删除」的 HTML 都远超 100 字节，而且 HTTP 200；落盘后
  /// `readChapterImages` 只按后缀挑文件，这坨 HTML 会以 `.png` 的身份
  /// 被阅读页当插图渲染成破图。改为按容器魔数校验，认不出就当失败。
  Future<List<int>> _fetchImage(String url) async {
    final u = WenkuRules.normalizeImage(url);
    if (u.isEmpty || u.startsWith('data:')) return const [];
    // 【v1.26.30】站点图床偶发超时/半包，一次失败就整张丢掉太脆。重试一次
    // 并把 Referer 补成章页地址：图床对「无 Referer 的直连」有时回 403
    // 的 HTML 挑战页，那正是「一张图都取不到」的常见成因。
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final bytes = await session.rawGet(u);
        // 小于 100 字节基本是错误页 / 1×1 占位，落盘只会得到一个打不开的图
        if (bytes.length < 100) continue;
        if (!looksLikeImage(bytes)) continue;
        return bytes;
      } catch (_) {
        // 下一轮再试
      }
    }
    return const [];
  }

  // ------------------------------------------------------------------ //
  // 在线书架
  // ------------------------------------------------------------------ //

  Future<List<WenkuShelfItem>> shelf() async {
    final page = await session.fetchPage(
      WenkuRules.shelfPage(session.baseUrl),
      referer: session.referer,
    );
    guardLogin(page.finalUrl, page.html);
    final html = page.html;
    if (WenkuParser.looksLikeLoginPage(html) &&
        !html.contains('readbookcase')) {
      throw WenkuException(WenkuErrorKind.notLoggedIn, '登录状态已过期，请重新登录后查看在线书架。');
    }
    return WenkuParser.parseShelf(html);
  }

  // ------------------------------------------------------------------ //
  // 连通性自检
  // ------------------------------------------------------------------ //

  /// 上一次探测通过的线路与时间（v1.26.37）。
  ///
  /// 探测本身很贵：每个候选都要真发一次 `/login.php`，而文库站点的连接超时
  /// 是 12 秒、接收 20 秒 —— 四个候选全挂最坏能挂两分钟。用户点一次「检测线路」
  /// 等两分钟只会以为 App 死了。
  ///
  /// 所以：① 记住上次通过的线路，10 分钟内直接返回，不再重复探测；
  /// ② 每个候选加一个硬超时（[probeTimeout]），把「一个死站吃掉全部预算」
  /// 变成「每个站最多花 7 秒」。真挂了还是得等，但等的是 28 秒而不是 128 秒。
  String? _probeGoodBase;
  DateTime? _probeGoodAt;

  /// 正在探测中：第二次点击直接返回上次结果，不插进第一次的探测里。
  bool _probing = false;

  /// 单个候选的探测上限。7 秒的依据：`/login.php` 是个几百字节的表单页，
  /// 正常网络下国内镜像 1~2 秒就回；超过 7 秒多半是被墙或被 CF 拦着，再等没用。
  static const Duration probeTimeout = Duration(seconds: 7);

  /// 探测结果的保鲜期。超过就重探一次 —— 站点换域名/线路切换是常态，
  /// 但也不该每次点「检测线路」都从头试一遍。
  static const Duration probeTtl = Duration(minutes: 10);

  /// 这个地址是不是「真能登录」。纯函数，可单测。
  ///
  /// 判定标准：`/login.php` 是否返回真正的登录表单（含 `type="password"`），
  /// 而不是首页的「本站正式关闭」公告——挂着公告的死镜像首页也 >500 字符，
  /// 只看体积会误选死站。
  static bool looksLoginable(String html) =>
      html.contains('type="password"') ||
      html.contains('frmlogin') ||
      html.contains('name="password"');

  /// 依次试各候选地址，返回第一个「真能登录」的地址。
  ///
  /// 用户在「设置 → 轻小说文库」里点「检测线路」时调用。
  ///
  /// 【为什么不做并发竞速】文库现在整个站在 Cloudflare 后面，请求必须走
  /// [WenkuBridge] 那个常驻 WebView（Dio 过不了质询）。而 WebView 的导航
  /// 只有一把钥匙（见 `_navGate`）：A 刚跳过去、B 又跳走，A 读到的就是 B
  /// 的页面。跨源 `fetch()` 也会被 CORS 挡。所以这里只能串行，能优化的
  /// 是「串行多久」而不是「并行几路」。
  Future<String?> probeMirror() async {
    // 记住上次通过的线路：10 分钟内重复点「检测线路」不该再等一次。
    final good = _probeGoodBase;
    final at = _probeGoodAt;
    if (good != null && at != null) {
      if (DateTime.now().difference(at) < probeTtl) return good;
    }
    // 正在探测就别让并发的另一次插进来：两次探测会互相改 baseUrl，
    // 结果是两边都读到对方的页面、两边都判失败。
    if (_probing) return _probeGoodBase;
    _probing = true;
    try {
      final candidates = <String>[session.baseUrl, ...WenkuRules.mirrors];
      final seen = <String>{};
      for (final base in candidates) {
        final u = Uri.tryParse(base);
        if (u == null || !u.host.contains('.')) continue;
        if (!seen.add(u.host)) continue; // 同一 host 只试一次

        final old = session.baseUrl;
        session.setBase(base);
        try {
          final html = await session
              .fetchHtml('/login.php', retries: 0)
              .timeout(probeTimeout);
          if (looksLoginable(html)) {
            _probeGoodBase = base;
            _probeGoodAt = DateTime.now();
            return base;
          }
          session.setBase(old);
        } catch (_) {
          session.setBase(old);
        }
      }
      // 全不通：清掉缓存，下次重新探（可能是刚好赶上一次网络抖动）
      _probeGoodBase = null;
      _probeGoodAt = null;
      return null;
    } finally {
      _probing = false;
    }
  }
}
