/// 轻小说文库（wenku8）抓取规则常量。
///
/// **站点改版时只需要改这一个文件**。所有 URL 模板、表单字段名、正则表达式
/// 都集中在此，其它模块不含任何硬编码的选择器/正则。
///
/// 规则来源：对照 TakaHoshino/Wenku8Reader 的 `Parsers.kt` / `Wenku8Client.kt`
/// 逐条移植（GPL-3.0，仅作规则参考，代码为独立实现）。
library;

class WenkuRules {
  WenkuRules._();

  // ------------------------------------------------------------------ //
  // 站点
  // ------------------------------------------------------------------ //

  /// 自动探测时优先尝试的镜像（第一个为默认）。
  ///
  /// 说明（2026-11 实测）：
  /// - `www.wenku8.cc` / `www.wenku8.net` 首页都挂着「本站正式关闭」公告，
  ///   但 **`.cc` 的登录/搜索/书架端点仍然可用**，`.net` 是纯静态死站。
  ///   所以探测不能只看「首页是否 >500 字符」（死站也会 >500），而要判
  ///   `/login.php` 是否真有登录表单（`type="password"`）。
  /// - `www.wenku8.com` 现在 CNAME 到 `cf.wenku8.cn`（Cloudflare），直连被拦，
  ///   不列入自动探测，仅保留在 [WenkuSession.knownBases] 供手动切换。
  static const mirrors = <String>[
    'https://www.wenku8.cc',
    'https://www.wenku8.net',
  ];

  static const defaultBase = 'https://www.wenku8.cc';

  /// 图片内容域名（页面里给的是明文 http，需升级到 https）
  static const imageHosts = <String>['img.wenku8.com', 'pic.777743.xyz'];

  static const imageBase = 'https://img.wenku8.com';

  /// 站点会拒绝没有 UA 的请求；安卓端 UA 更接近真实用户
  static const userAgent =
      'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36';

  /// 站点主要使用 GBK；少数接口返回 UTF-8。解码时先按 UTF-8 试，出现替换字符再回退 GBK。
  static const charset = 'gbk';

  // ------------------------------------------------------------------ //
  // URL 模板
  // ------------------------------------------------------------------ //

  static String home(String base) => '$base/index.php';

  static String bookDetail(String base, int bookId) => '$base/book/$bookId.htm';

  static String toc(String base, int groupId, int bookId) =>
      '$base/novel/$groupId/$bookId/index.htm';

  static String chapter(String base, int groupId, int bookId, int chapterId) =>
      '$base/novel/$groupId/$bookId/$chapterId.htm';

  static String searchPage(String base) => '$base/so.php';

  static String loginPage(String base) => '$base/login.php?do=submit';

  static String shelfPage(String base) => '$base/readbookcase.php';

  /// 分类/排行入口（站点的静态栏目页）
  static String category(String base, String key) => '$base/$key';

  // ------------------------------------------------------------------ //
  // 表单字段（登录 / 搜索都是 GBK 编码的 form-urlencoded）
  // ------------------------------------------------------------------ //

  static const loginFields = <String, String>{
    'usecookie': '315360000',
    'action': 'login',
    'submit': '\u00A0\u00A0登\u00A0\u00A0录\u00A0',
  };

  static const searchFieldType = 'searchtype';
  static const searchFieldKey = 'searchkey';
  static const searchFieldCharset = 'charset';
  static const searchFieldSubmit = 'Submit';
  static const searchTypeByName = 'articlename';
  static const searchTypeByAuthor = 'author';
  static const searchSubmitLabel = '轻小说搜索';

  /// 登录成功的判定依据：站点会下发 jieqiUserInfo 系列 Cookie
  static const sessionCookieKey = 'jieqiUserInfo';

  // ------------------------------------------------------------------ //
  // 正则 / 标记
  // ------------------------------------------------------------------ //

  /// 搜索结果表：`<caption>…结果…</caption><tr>…</table>`
  static final searchScope = RegExp(
    r'<caption>.*?结果.*?</caption>\s*<tr>(.*?)</table>',
    dotAll: true,
  );

  /// 搜索结果里的书籍链接：`href="book/123.htm">书名</a>`
  static final searchBookLink = RegExp(
    r'href="(?:/?)book/(\d+)\.htm"[^>]*>([^<]+)</a>',
  );

  /// 结果区内封面：`src="…/image/{gid}/{bookId}/{bookId}s.jpg"`
  static final coverInResult = RegExp(
    r'src="([^"]*/image/\d+/(\d+)/\d+s\.jpg)"',
  );

  /// 页面通用书籍链接（首页/标签/书单页共用）
  static final homeBookLink = RegExp(
    r'''<a[^>]+href=['"](?:/?)book/(\d+)\.htm['"][^>]*>(.*?)</a>''',
    dotAll: true,
  );

  static final linkTitleAttr = RegExp('''title=['"]([^'"]*)['"]''');
  static final imgSrcAttr = RegExp('''<img[^>]+src=['"]([^'"]+)['"]''');

  /// 首页栏目：`<div class="blocktitle">…</div>`
  static final homeBlockTitle = RegExp(
    r'<div class="blocktitle"[^>]*>(.*?)</div>',
    dotAll: true,
  );

  static const homeBlockSplit = '<div class="block">';

  // ---- 详情页 ----

  static final pageTitle = RegExp(r'<title>(.*?)</title>', dotAll: true);
  static final tableRow = RegExp(r'<tr>(.*?)</tr>', dotAll: true);
  static final tableCell = RegExp(r'<td[^>]*>(.*?)</td>', dotAll: true);

  /// 简介块
  static final bookDesc = RegExp(
    r'<span class="hottext">内容简介：</span><br[^>]*?><span[^>]*>(.*?)</span>',
    dotAll: true,
  );
  static final descSplit = RegExp(r'<br\s*/?>|</p>', caseSensitive: false);

  /// 详情页封面（`…s.jpg` 缩略图）
  static final bookCover = RegExp(r'<img[^>]+src="([^"]+s\.jpg)"');

  /// 作品 Tags
  static final bookTags = RegExp(
    r'作品Tags：\s*(?:</b>)?\s*(.*?)(?:</b>|<br|</span>|<b\s)',
    dotAll: true,
  );

  /// 从详情页反推目录分组 id（book id 与 novel group id 不是同一个值）
  ///
  /// ⚠️ 这两个正则只用于「整页找第一个」，详情页侧栏/推荐位里也会出现**别的书**
  /// 的 `/novel/{gid}/{bid}/` 链接。要拿本书的 gid，必须用 [groupIdForBook]。
  static final groupIdFromIndex = RegExp(r'href="/novel/(\d+)/\d+/index\.htm"');
  static final groupIdFromChapter = RegExp(r'href="/novel/(\d+)/\d+/\d+\.htm"');

  /// 页面里任意 `/novel/{gid}/{bid}/…` 链接（组 1 = gid，组 2 = bid）。
  ///
  /// 站点 URL 的第二段就是 book id，和 `/book/{id}.htm` 是同一个值，
  /// 因此可以用它反过来校验「这个页面到底是不是这本书」。
  /// 前缀允许相对（`novel/1/2/`）、绝对（`/novel/1/2/`）、全域名三种写法。
  static final novelLinkInPage = RegExp(
    'href=[\'"](?:[^\'"]*/)?novel/(\\d+)/(\\d+)/',
  );

  /// 地址里的书籍 id：`/book/123.htm` → 123。
  ///
  /// 搜索精确命中会 302 到详情页，最终地址里的 id 才是可信来源；
  /// 从 HTML 里捞第一个匹配可能捞到侧栏里别的书。
  static final bookIdInHref = RegExp(r'/book/(\d+)\.htm');

  /// 只匹配**本书**的目录/正文链接：`/novel/{gid}/{bookId}/…`。
  ///
  /// 这是「串书」的第一道防线：gid 必须由 bid 等于本书 id 的链接给出，
  /// 不能拿整页第一个匹配（侧栏推荐位里全是别的书）。
  static RegExp groupIdForBook(int bookId) => RegExp(
    'href=[\'"](?:[^\'"]*/)?novel/(\\d+)/$bookId/(?:index\\.htm|\\d+\\.htm)',
  );

  /// 详情页信息表格的字段标签（`单元格文本以该前缀开头` 即视为对应字段）
  static const bookInfoLabels = <String, String>{
    '文库分类': 'category',
    '小说作者': 'author',
    '文章状态': 'status',
    '最后更新': 'lastUpdate',
    '全文长度': 'wordCount',
  };

  // ---- 目录页 ----

  /// 卷标题（`vcss`）与章节（`ccss`）
  static final tocVolumeOrChapter = RegExp(
    r'<td[^>]*class="(vcss|ccss)"[^>]*>\s*(.*?)\s*</td>',
    dotAll: true,
  );
  static final tocChapterLink = RegExp(
    r'''<a[^>]+href="([^"]+)"[^>]*>([^<]+?)</a>''',
    dotAll: true,
  );
  static final chapterIdInHref = RegExp(r'(\d+)\.htm$');

  // ---- 章节正文 ----

  static final chapterTitle = RegExp(
    r'<div id="title">(.*?)</div>',
    dotAll: true,
  );

  /// 正文起点标记。用字符串定位而非正则，是为了正确跨过嵌套 div（插图容器）。
  static const contentStartMarker = '<div id="content">';
  static const contentEndMarker = '<div id="footlink"';

  /// 正文里混入的站点水印列表 `ul#contentdp`，需整体剔除
  static final contentWatermark = RegExp(
    r'<ul[^>]*id="contentdp"[^>]*>.*?</ul>',
    dotAll: true,
  );

  static final anyTag = RegExp(r'<[^>]+>');
  /// `<br>` 换行：HTML 标签大小写不敏感，`<BR>` / `<BR />` 也必须换行。
  static final lineBreak = RegExp(r'<br\s*/?>', caseSensitive: false);
  static final paragraphEnd = RegExp(r'</p>', caseSensitive: false);
  static final multiNewline = RegExp(r'\n{3,}');
  static final jsWsRe = RegExp(r'\s+');
  static final numericEntityRe = RegExp(r'&#(\d+);');

  /// 图片行（`image://img:<序号>`）两侧的空行，收成一个换行。
  ///
  /// 插图前后本来各是一个 `<div>`/`<br>`，清洗后留下两三行空白；正文里
  /// 图片行前后各有一串空行会让排版出现一个大洞（图片组件自己带下边距）。
  static final imageLineGap = RegExp(
    r'([ \t]*\n)*[ \t]*(image://img:\d+)[ \t]*(\n[ \t]*)*',
  );

  /// 正文插图（整个 `<img …>` 标签，属性单双引号都认、允许 `data-src`）。
  ///
  /// **必须匹配到标签结束的 `>`**：只匹配到 `src` 属性的话，`<img … />`
  /// 结尾的 `/>` 会留在正文里变成一行乱码 `/>`（自闭合写法本站也有）。
  static final chapterImg = RegExp(
    r'''<img\b[^>]*?\b(?:data-)?src\s*=\s*(?:"([^"]*)"|'([^']*)')[^>]*>''',
    caseSensitive: false,
  );

  // ---- 在线书架 ----

  static final shelfLink = RegExp(
    r'''<a[^>]+href="([^"]*readbookcase\.php[^"]*)"[^>]*>([^<]+?)</a>''',
    dotAll: true,
  );

  // ---- 失效判定 ----

  /// 未登录特征（首页登录表单 / 登录页路径）
  static const loginMarkers = ['frmlogin', 'login.php'];

  /// 触发站点限流
  static const throttleMarkers = ['出现错误', '访问过快'];

  // ------------------------------------------------------------------ //
  // 分类栏目（站点的静态入口，改版时在此调整）
  // ------------------------------------------------------------------ //

  static const categories = <String, String>{
    '全部小说': 'modules/article/index.php',
    '最近更新': 'modules/article/index.php?all=1',
    '热门排行': 'modules/article/toplist.php',
  };

  // ------------------------------------------------------------------ //
  // 工具：图片地址归一化
  // ------------------------------------------------------------------ //

  /// 把页面里的封面/插图地址补成绝对 https 地址。
  ///
  /// 站点在详情页给绝对 `http://`，在标签/搜索页给相对 `/image/…`，
  /// 也可能出现协议相对的 `//img.…`。不补全会按页面地址解析导致 404 或
  /// 被 Android 的明文流量策略拦截。
  static String normalizeImage(String raw) {
    final u = raw.trim();
    if (u.isEmpty) return u;
    if (u.startsWith('//')) return 'https:$u';
    if (u.startsWith('/')) return '$imageBase$u';
    if (u.contains(':')) {
      if (u.startsWith('http://')) return 'https://${u.substring(7)}';
      return u;
    }
    return '$imageBase/$u';
  }
}
