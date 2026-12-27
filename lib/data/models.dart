/// 数据模型：书源、书籍、章节、书架条目
library;

/// 内容形态。小说走正文文本管道，漫画走图片列表管道，
/// 音频源（Legado `bookSourceType: 1`）单列一类 —— 它不是「漫画」，
/// 塞进漫画池会让漫画搜索里冒出一堆点开是音乐播放器的条目。
enum MediaKind { novel, comic, audio }

/// Legado 的 `bookSourceType` 语义：
///   0 = 文本  1 = 音频  2 = 图片（漫画）  3 = 文件
///
/// 【v1.30.6 修正了一处长期误判】以前 `type == 1 || type == 2` 一律当漫画，
/// 结果是「九酷音乐」这种音频站被塞进漫画搜索池 —— 用户打开漫画书城，
/// 搜出来的条目点进去是 mp3。音频单独成类，才能在书源页说清楚它是干什么的。
MediaKind mediaKindFromLegado(int? type) => switch (type) {
  1 => MediaKind.audio,
  2 => MediaKind.comic,
  _ => MediaKind.novel,
};

/// 反过来：内置类型 → Legado 的 `bookSourceType`。
///
/// 【v1.31.2 修了一处会污染磁盘的写反】旧代码是
/// `bookSourceType: type == comic ? 1 : 0` —— 漫画被写成 1，而 Legado 里
/// 1 是**音频**。写回磁盘的源再被别的工具（或本 App 的另一条读路径）读，
/// 漫画就成了音频站；音频源又被写成 0，直接变回小说。父子两个方向的映射
/// 必须是对称的：comic→2、audio→1、novel→0。
int legadoTypeOf(MediaKind kind) => switch (kind) {
  MediaKind.audio => 1,
  MediaKind.comic => 2,
  MediaKind.novel => 0,
};

/// 存盘时写的 `mediaType`（自定义字段，Legado 无此字段，供本 App 区分三档）。
String mediaTypeOf(MediaKind kind) => switch (kind) {
  MediaKind.audio => 'audio',
  MediaKind.comic => 'comic',
  MediaKind.novel => 'novel',
};

/// 解析一条源的形态。
///
/// 优先认自家的 `mediaType`（三档齐全），认不出来再退回 Legado 的
/// `bookSourceType`。旧代码是「只要有 mediaType 字段，不是 comic 就当小说」，
/// 于是 `mediaType: audio` 的源一存盘就变小说、`bookSourceType: 1` 被无视。
///
/// 声明之外还要再核一遍名字/域名：书源包里大量条目的 `bookSourceType` 是
/// 拍脑袋填的（`话本小说②` 被标成 2 图片、`包子漫画` 被标成 1 音频、
/// 一堆 FM/听书站被标成 0 文本）。只信声明，「漫画」档就会混进听书站。
MediaKind mediaKindOfJson(Map<String, dynamic> j) {
  final mt = j['mediaType'];
  MediaKind kind;
  if (mt is String && const {'comic', 'audio', 'novel'}.contains(mt)) {
    kind = switch (mt) {
      'comic' => MediaKind.comic,
      'audio' => MediaKind.audio,
      _ => MediaKind.novel,
    };
  } else {
    final t = j['bookSourceType'];
    kind = mediaKindFromLegado(t is num ? t.toInt() : int.tryParse('$t'));
  }
  return refineKind(
    kind,
    name: '${j['bookSourceName'] ?? ''}',
    url: '${j['bookSourceUrl'] ?? ''}',
    group: '${j['bookSourceGroup'] ?? ''}',
  );
}

/// 音频站的域名/名字特征。命中这些的源，不管声明成什么，都不该出现在
/// 「漫画」或「小说」档里 —— 点进去是播放器，用户只会以为 App 坏了。
const _audioMarkers = <String>[
  'fm',
  'radio',
  'music',
  'audio',
  'ximalaya',
  'qingting',
  'lizhi',
  '9ku',
  'tingshu',
  'yousheng',
  '有声',
  '有聲',
  '听书',
  '聽書',
  '评书',
  '評書',
  '相声',
  '相聲',
  '电台',
  '電台',
  '音乐',
  '音樂',
  '音频',
  '音頻',
  '广播',
  '廣播',
];

/// 漫画站的域名/名字特征。
///
/// 【不要把单个「漫」字放进来】「浪漫书屋」这类小说站会被判成漫画。
const _comicMarkers = <String>[
  '漫画', '漫畫', 'manga', 'comic', 'manhua', 'manhwa',
  'baozimh', 'bzmanga', 'dm5', 'jmdw', '动漫', '動漫',
  // 只认「X漫」这种带前缀的写法，不认光秃秃一个「漫」字：
  // 「浪漫书屋」会被误判成漫画站。
  '韩漫', '日漫', '国漫', '港漫', '漫吧', '漫屋', '漫畫屋',
];

/// 用名字/域名/分组名纠正声明错掉的形态。
///
/// 只做**单向降级**：特征指向音频的源，不管它声明成小说还是漫画，一律归音频。
/// 反方向（猜成漫画）刻意不做 —— 实测「🎨 好吧漫画」「🎨 韩漫吧」这种名字带
/// 「漫画」的站，打开全是文字书；按名字往上抬，只会把小说站塞进漫画档。
///
/// 两侧都命中（例如真有个站叫「漫画FM」）时不动，宁可信声明。
MediaKind refineKind(
  MediaKind declared, {
  String name = '',
  String url = '',
  String group = '',
}) {
  if (declared == MediaKind.audio) return declared;
  final hay = '$name $url $group'.toLowerCase();
  final audioHit = _audioMarkers.any(hay.contains);
  final comicHit = _comicMarkers.any(hay.contains);
  if (audioHit && !comicHit) return MediaKind.audio;
  return declared;
}

class BookSource {
  final String name;
  final String url; // bookSourceUrl
  final String group;
  final String comment;
  bool enabled;
  final MediaKind type;
  final String searchUrl;

  /// 搜索前需要先 GET 的地址（取会话 Cookie）。33言情/醉爱这类站先访问
  /// 搜索页拿 waf_sc，再 POST 同一地址才会返回结果。
  final String searchPreUrl;
  final Map<String, String> ruleSearch;
  final Map<String, String> ruleBookInfo;
  final Map<String, String> ruleToc;
  final Map<String, String> ruleContent;
  final String cleanTxt;
  final String cleanTag;
  final String paragraphTag;
  final bool paragraphTagClosed;

  /// 源级 JS 预置库（Legado 的 jsLib）：定义 tzs() 这类工具函数，
  /// 必须在跑任何规则脚本前注入，否则 `<js> ... tzs(result) ...` 直接 ReferenceError。
  final String jsLib;

  /// 独立目录页地址，可能含 %s 占位符
  final String tocUrl;

  /// 【v1.30.5】站点没有可用的搜索接口时，把「全量目录页」当检索索引。
  ///
  /// 背景：xiaoxiaoshuo8 这类站的服务端搜索对任何关键词都返回空表格
  /// （`/modules/article/search.php` POST 回去只有表头，没有一行结果），
  /// 站点自己在「全部小说」页写着「本站收录的全部小说均在此页，推荐 Ctrl+F」。
  /// 这种情况下 `searchUrl` 指向那个目录页，`bookList` 收下全站书目，
  /// 再由客户端按关键词过滤 —— 等于帮用户把 Ctrl+F 做进搜索框。
  ///
  /// 只有显式声明 `catalogSearch: true` 的源才走这条路径：普通源返回什么
  /// 就展示什么（有些站的关键词本身就很宽，客户端再筛会把合法结果筛没）。
  final bool catalogSearch;

  /// 从详情页 URL 提取书籍 id 的正则（捕获组 1）
  final String tocIdPattern;

  /// 该源需要站内登录才能用（体检判成 `login`，或用户自己标过）。
  /// 启用它时会先引导用户在应用内 WebView 里登录，Cookie 复用给后续请求。
  bool needsLogin;

  /// go-novel-dl 原项目站点适配器的 key（sfacg / ciweimao / ...）。
  /// 非空时搜索/详情/目录/正文一律走 [GoSiteAdapters]，不套通用 CSS 规则模板。
  final String goSite;

  /// 可以登录、但登录**不是**使用前提。
  ///
  /// 菠萝包这类站点：搜索、详情、目录、免费章都不需要账号，
  /// 只有已购付费章要走登录态。标 `needsLogin` 会把「启用开关」也挡住，
  /// 用户没登录就连免费书都搜不了；所以单独一个字段，只多显示一个登录入口。
  final bool optionalLogin;

  /// 源级 User-Agent（Legado 的 `httpUserAgent`）。
  ///
  /// 为什么必须支持它：同一个域名常常按 UA 返回**两套完全不同的页面**。
  /// sfacg 就是活例 —— 移动 UA 下书页的「点击阅读」指向 `/c/<首章id>/`，
  /// 目录页 class 是 `mulu_list`、正文页是 `.yuedu.Content_Frame`；而整套
  /// 书源规则（`class.catalog-list` / `id.ChapterBody`）是按 PC 页写的。
  /// 用默认移动 UA 去跑 PC 规则，结果就是「书页 200、目录规则匹配 0 条」。
  ///
  /// 空值 = 用全局默认 UA（移动），不影响其余 1200+ 个源。
  final String userAgent;

  /// 登录页地址。
  ///
  /// 空值时登录页用站点根域；但有些站的登录入口不在根域——
  /// SF 的 `bookSourceUrl` 是搜索域 `s.sfacg.com`，登录表却在
  /// `m.sfacg.com/login/`，直接打开根域用户找不到登录按钮。
  final String loginUrl;

  /// 官方备用域名（完整 base URL，如 `https://www.wenku8.cc`）。
  ///
  /// 只放真实可达的域名：go-novel-dl 的 registry 里一个源常注册多个 host，
  /// 境内可用性差异很大（例：wenku8.net/com 403、wenku8.cc 200）。
  /// 用户可在「书源」页下拉手动切换，App 不自动回退——自动切会让人以为
  /// 搜索出的书在正文阶段换了站，进度和收藏都错位。
  final List<String> mirrorUrls;

  /// 当前选中的域名；null / 空 / 不在 [hostOptions] 里都视为用主域名。
  String? selectedMirror;

  /// 该源可选的全部域名，主域名永远排第一。
  List<String> get hostOptions {
    final out = <String>[url];
    for (final m in mirrorUrls) {
      if (m.trim().isNotEmpty && !out.contains(m.trim())) out.add(m.trim());
    }
    return out;
  }

  /// 实际发请求的 base URL。搜索、详情、目录、正文统一走它。
  String get effectiveUrl {
    final s = selectedMirror;
    if (s != null && s.isNotEmpty && hostOptions.contains(s)) return s;
    return url;
  }

  bool get hasMirrors => mirrorUrls.isNotEmpty;

  /// 该源发请求时要带上的头。目前只有 UA 一项，但收敛成一个入口，
  /// 后续加 `httpHeaders`（Legado 原生支持）时只改这一处。
  Map<String, String> get requestHeaders =>
      userAgent.trim().isEmpty ? const {} : {'User-Agent': userAgent.trim()};

  /// 上游订阅已经不再提供这个源（非 0 = 下线时间戳，秒）。
  ///
  /// 刻意**不删除**本地条目：书架里已经用这个源建好的书，正文与目录还要
  /// 靠这份规则去取。标记只是让它不再参与「自动启用」与默认搜索池。
  int retiredAt = 0;

  bool get isRetired => retiredAt > 0;

  BookSource({
    required this.name,
    required this.url,
    this.group = '',
    this.comment = '',
    this.enabled = true,
    this.type = MediaKind.novel,
    this.searchUrl = '',
    this.searchPreUrl = '',
    this.ruleSearch = const {},
    this.ruleBookInfo = const {},
    this.ruleToc = const {},
    this.ruleContent = const {},
    this.cleanTxt = '',
    this.cleanTag = '',
    this.paragraphTag = '',
    this.paragraphTagClosed = false,
    this.jsLib = '',
    this.tocUrl = '',
    this.catalogSearch = false,
    this.tocIdPattern = '',
    this.needsLogin = false,
    this.optionalLogin = false,
    this.loginUrl = '',
    this.userAgent = '',
    this.goSite = '',
    this.mirrorUrls = const [],
    this.selectedMirror,
    this.retiredAt = 0,
  });

  factory BookSource.fromJson(Map<String, dynamic> j) => BookSource(
    name: j['bookSourceName'] as String? ?? '未命名',
    url: j['bookSourceUrl'] as String? ?? '',
    group: j['bookSourceGroup'] as String? ?? '',
    comment: j['bookSourceComment'] as String? ?? '',
    enabled: j['enabled'] as bool? ?? true,
    type: mediaKindOfJson(j),
    searchUrl: j['searchUrl'] as String? ?? '',
    searchPreUrl: j['searchPreUrl'] as String? ?? '',
    ruleSearch: _strMap(j['ruleSearch']),
    ruleBookInfo: _strMap(j['ruleBookInfo']),
    ruleToc: _strMap(j['ruleToc']),
    ruleContent: _strMap(j['ruleContent']),
    cleanTxt: j['cleanTxt'] as String? ?? '',
    cleanTag: j['cleanTag'] as String? ?? '',
    paragraphTag: j['paragraphTag'] as String? ?? '',
    paragraphTagClosed: j['paragraphTagClosed'] as bool? ?? false,
    jsLib: j['jsLib'] as String? ?? '',
    tocUrl: j['tocUrl'] as String? ?? '',
    catalogSearch: j['catalogSearch'] == true,
    tocIdPattern: j['tocIdPattern'] as String? ?? '',
    needsLogin: j['needsLogin'] as bool? ?? false,
    optionalLogin: j['optionalLogin'] as bool? ?? false,
    loginUrl: j['loginUrl'] as String? ?? '',
    userAgent: j['httpUserAgent'] as String? ?? '',
    goSite: j['goSite'] as String? ?? '',
    mirrorUrls: _strList(j['mirrorUrls']),
    selectedMirror: j['selectedMirror'] as String?,
    retiredAt: (j['retiredAt'] as num?)?.toInt() ?? 0,
  );

  Map<String, dynamic> toJson() => {
    'bookSourceName': name,
    'bookSourceUrl': url,
    'bookSourceGroup': group,
    'bookSourceComment': comment,
    'enabled': enabled,
    'mediaType': mediaTypeOf(type),
    'bookSourceType': legadoTypeOf(type),
    'searchUrl': searchUrl,
    if (searchPreUrl.isNotEmpty) 'searchPreUrl': searchPreUrl,
    'ruleSearch': ruleSearch,
    'ruleBookInfo': ruleBookInfo,
    'ruleToc': ruleToc,
    'ruleContent': ruleContent,
    'cleanTxt': cleanTxt,
    'cleanTag': cleanTag,
    'paragraphTag': paragraphTag,
    'paragraphTagClosed': paragraphTagClosed,
    if (jsLib.isNotEmpty) 'jsLib': jsLib,
    'tocUrl': tocUrl,
    if (catalogSearch) 'catalogSearch': true,
    'tocIdPattern': tocIdPattern,
    if (needsLogin) 'needsLogin': true,
    if (optionalLogin) 'optionalLogin': true,
    if (loginUrl.isNotEmpty) 'loginUrl': loginUrl,
    if (userAgent.isNotEmpty) 'httpUserAgent': userAgent,
    if (goSite.isNotEmpty) 'goSite': goSite,
    if (mirrorUrls.isNotEmpty) 'mirrorUrls': mirrorUrls,
    if (selectedMirror != null && selectedMirror!.isNotEmpty)
      'selectedMirror': selectedMirror,
    if (retiredAt > 0) 'retiredAt': retiredAt,
  };

  static List<String> _strList(dynamic v) {
    if (v is! List) return const [];
    return v.map((e) => e.toString()).where((e) => e.isNotEmpty).toList();
  }

  static Map<String, String> _strMap(dynamic v) {
    if (v is! Map) return const {};
    return v.map((k, val) => MapEntry(k.toString(), val?.toString() ?? ''));
  }

  /// 是否具备搜索能力
  bool get canSearch => searchUrl.trim().isNotEmpty;

  /// 这个源有没有「可以录账号」的入口。
  ///
  /// `needsLogin` 是必需的（不登录用不了），`optionalLogin` 只是加分项
  /// （登录后能读到已购付费章）。两者都该在书源列表里显示登录按钮，
  /// 所以用这个合成判断，界面不用分两套。
  bool get canLogin => needsLogin || optionalLogin;

  String get host {
    final u = Uri.tryParse(url);
    return u?.host ?? url;
  }
}

class Book {
  final String name;
  final String author;
  final String coverUrl;
  final String intro;
  final String kind;
  final String lastChapter;
  final String updateTime;
  final String status;
  final String wordCount;

  /// 书源给的评分（番茄是 9.9 这种一位小数；没有就空串）。
  final String rating;

  /// 书源给的在读/热度文案，例如「175.9万人在读」。
  final String heat;

  /// 书源给的书标签，英文逗号或中文逗号分隔，展示时再拆。
  final String tags;
  final String bookUrl; // 详情页
  final String sourceUrl; // 所属书源 bookSourceUrl
  final String sourceName;

  /// 【v1.26.66】抓取来源的「原始详情页」网址（AI 扒的书才有）。
  ///
  /// 本地书 `bookUrl` 是 `local://<key>`（正文在本机），原始的站内详情页会丢。
  /// 这里单独存一份，用于：① 在正文首页展示「抓取自 …」的可点来源；② 换封面时
  /// 回原站找图（`referer` 也用它）。为空表示没有（普通本地导入 / 书源书）。
  final String sourceUrl2;
  final MediaKind mediaType;

  /// 数据来源：'fanqie' 番茄主源 / 'shuqi' 书旗第二源。
  /// 两个源的 book id 不是同一套命名空间，混用会把书旗 id 送到番茄查一本不存在的书。
  final String source;

  /// 搜索结果是否来自「按作者名搜索」命中的作者作品列表（只用于结果卡片标注，
  /// 不参与持久化与正文阅读）。
  final bool authorMatched;

  /// 搜索/解析阶段提取到的曾用名、别名（只用于搜索匹配与展示，不持久化）。
  final List<String> aliases;

  const Book({
    required this.name,
    this.author = '',
    this.coverUrl = '',
    this.intro = '',
    this.kind = '',
    this.lastChapter = '',
    this.updateTime = '',
    this.status = '',
    this.wordCount = '',
    this.rating = '',
    this.heat = '',
    this.tags = '',
    required this.bookUrl,
    required this.sourceUrl,
    required this.sourceName,
    this.sourceUrl2 = '',
    this.mediaType = MediaKind.novel,
    this.source = 'fanqie',
    this.authorMatched = false,
    this.aliases = const <String>[],
  });

  /// 正文在设备上的书：没有远端书源可查。
  ///
  /// 【主判据看「正文在哪」，不看「从哪个入口进来的」】
  /// 本 App 落盘的本地书，正文一律在 `files/books/<key>/<章号>.txt`，
  /// 而它们的 `bookUrl` 一律是 `local://<key>`。所以 `bookUrl` 前缀才是
  /// 正文位置的直接证据：任何新入口只要用这套目录，就自动被认成本地书，
  /// 不需要再回来改这里。
  ///
  /// 为什么这次必须改：`fetch_txt_book` 下载网页 TXT 后调 `importParsed`
  /// 传的是 `sourceUrl: 'web'`（见 `txt_fetch_tool.dart`）。它不在下面那份
  /// sourceUrl 白名单里，于是 `isLocal == false` → 阅读器把这本书当远端书
  /// 去 `sources.sourceByUrl('web')` 查书源 → 查不到 → 抛「书源已被删除」。
  /// 用户实际看到的是：入库回「769 章 · 约 360 万字」，但 `book_health`
  /// 报 `words_total=0`、前 20 章全 missing，`export_book` 只导出 94 字节
  /// 的空壳 TXT，读第 1 章说「书源已被删除」。正文其实完整躺在磁盘上，
  /// 是这一条判据把**所有**读取路径（读正文 / 导出 / 体检 / 核对章数）
  /// 一起带偏了。
  ///
  /// 【为什么要保留 sourceUrl 白名单当兜底】
  /// 历史数据里存在 `bookUrl` 不规范的条目（早年版把书的地址存成别的形式，
  /// 或迁移时只改了 sourceUrl）。这类书正文同样在设备上，不能因为
  /// `bookUrl` 前缀不匹配就退化成远端书 —— 那正是「升级后老书打不开」。
  /// 两个条件取或，任一条成立即算本地：
  ///  · `local` —— 用户从系统选择器 / 分享导入的书；
  ///  · `lit`   —— 文献库把 EPUB / TXT 转成的本地书；
  ///  · `manual`—— AI 手工扒的书（见 [AppState.ensureLocalBook]）；
  ///  · `web`   —— `fetch_txt_book` 从网页直链下载的 TXT（本次修的就是它）。
  bool get isLocal =>
      bookUrl.startsWith('local://') ||
      sourceUrl == 'local' ||
      sourceUrl == 'lit' ||
      sourceUrl == 'manual' ||
      sourceUrl == 'web';
  bool get isComic => mediaType == MediaKind.comic;

  Book copyWith({
    String? name,
    String? author,
    String? coverUrl,
    String? intro,
    String? kind,
    String? lastChapter,
    String? updateTime,
    String? status,
    String? wordCount,
    String? rating,
    String? heat,
    String? tags,
    String? sourceUrl2,
    MediaKind? mediaType,
    String? source,

    /// 下面三个以前**不可改**（原样沿用 this）：详情页「重搜这本书」要换的
    /// 恰恰是「书页地址」，索引页地址修正不过来就只能整条 Book 重建。
    String? bookUrl,
    String? sourceUrl,
    String? sourceName,
    bool? authorMatched,
    List<String>? aliases,
  }) => Book(
    name: name ?? this.name,
    author: author ?? this.author,
    coverUrl: coverUrl ?? this.coverUrl,
    intro: intro ?? this.intro,
    kind: kind ?? this.kind,
    lastChapter: lastChapter ?? this.lastChapter,
    updateTime: updateTime ?? this.updateTime,
    status: status ?? this.status,
    wordCount: wordCount ?? this.wordCount,
    rating: rating ?? this.rating,
    heat: heat ?? this.heat,
    tags: tags ?? this.tags,
    bookUrl: bookUrl ?? this.bookUrl,
    sourceUrl: sourceUrl ?? this.sourceUrl,
    sourceName: sourceName ?? this.sourceName,
    sourceUrl2: sourceUrl2 ?? this.sourceUrl2,
    mediaType: mediaType ?? this.mediaType,
    source: source ?? this.source,
    authorMatched: authorMatched ?? this.authorMatched,
    aliases: aliases ?? this.aliases,
  );

  Map<String, dynamic> toJson() => {
    'name': name,
    'author': author,
    'coverUrl': coverUrl,
    'intro': intro,
    'kind': kind,
    'lastChapter': lastChapter,
    'updateTime': updateTime,
    'status': status,
    'wordCount': wordCount,
    'rating': rating,
    'heat': heat,
    'tags': tags,
    'bookUrl': bookUrl,
    'sourceUrl': sourceUrl,
    'sourceName': sourceName,
    if (sourceUrl2.isNotEmpty) 'sourceUrl2': sourceUrl2,
    'mediaType': mediaTypeOf(mediaType),
    'source': source,
  };

  factory Book.fromJson(Map<String, dynamic> j) => Book(
    name: j['name'] as String? ?? '',
    author: j['author'] as String? ?? '',
    coverUrl: j['coverUrl'] as String? ?? '',
    intro: j['intro'] as String? ?? '',
    kind: j['kind'] as String? ?? '',
    lastChapter: j['lastChapter'] as String? ?? '',
    updateTime: j['updateTime'] as String? ?? '',
    status: j['status'] as String? ?? '',
    wordCount: j['wordCount'] as String? ?? '',
    rating: j['rating'] as String? ?? '',
    heat: j['heat'] as String? ?? '',
    tags: j['tags'] as String? ?? '',
    bookUrl: j['bookUrl'] as String? ?? '',
    sourceUrl: j['sourceUrl'] as String? ?? '',
    sourceName: j['sourceName'] as String? ?? '',
    sourceUrl2: j['sourceUrl2'] as String? ?? '',
    mediaType: switch (j['mediaType']) {
      'comic' => MediaKind.comic,
      'audio' => MediaKind.audio,
      _ => MediaKind.novel,
    },
    source: j['source'] as String? ?? 'fanqie',
  );

  String get id => '$sourceUrl|$bookUrl';
}

class Chapter {
  final String name;
  final String url;

  /// 所属卷名（文库书按卷分组时有值，其它书源一般空）。
  /// 「按卷下载」「按卷分享」靠它划范围，不用去猜章节名里的「第 X 卷」。
  final String volume;

  /// 是否为 VIP / 付费章节（目前由七猫网页目录的 `is_vip=1` 标记）。
  /// 只用于明确提示与阻止误请求，不做任何解密或绕过。
  final bool isVip;

  const Chapter({
    required this.name,
    required this.url,
    this.volume = '',
    this.isVip = false,
  });

  Map<String, dynamic> toJson() => {
    'name': name,
    'url': url,
    if (volume.isNotEmpty) 'volume': volume,
    if (isVip) 'isVip': true,
  };

  factory Chapter.fromJson(Map<String, dynamic> j) => Chapter(
    name: j['name'] as String? ?? '',
    url: j['url'] as String? ?? '',
    volume: j['volume'] as String? ?? '',
    isVip: j['isVip'] == true,
  );
}

/// 书架条目：书籍 + 阅读进度
class ShelfItem {
  final Book book;
  final List<Chapter> chapters;

  /// 章节总数。章节表单独存盘（`toc/<bookKey>.json`），
  /// 所以 `chapters` 为空时也能靠它显示进度、判断「有没有目录」。
  final int chapterCount;

  final int chapterIndex;
  final int scrollOffset;

  /// 左右翻页模式下记住第几页
  final int pageIndex;

  /// 最近一次「翻开这本书」的时间，排序用。
  final int updatedAt;

  /// 加入书架的时间。老数据没有这个字段，读出来是 0（筛选时按未知处理）。
  final int addedAt;

  /// 发现新章节的时间。非 0 就在封面右上角挂「新」，读到最新一章清掉。
  final int freshAt;

  /// 最近一次联网检查更新目录的时间（用来做节流，避免每次冷启动都全量刷）。
  final int checkedAt;

  /// 置顶：常读的几本永远排在书架最前，与当前排序无关。
  final bool pinned;

  /// 自定义分组名；空串 = 未分组。
  final String group;

  final String? localCover;

  const ShelfItem({
    required this.book,
    this.chapters = const [],
    this.chapterCount = 0,
    this.chapterIndex = 0,
    this.scrollOffset = 0,
    this.pageIndex = 0,
    this.updatedAt = 0,
    this.addedAt = 0,
    this.freshAt = 0,
    this.checkedAt = 0,
  this.pinned = false,
  this.group = '',
    this.localCover,
  });

  /// 章节总数：优先用已加载的列表，其次用持久化的计数。
  int get totalChapters => chapters.isNotEmpty ? chapters.length : chapterCount;

  /// 当前章之后还有几章没读（当前章算读过）。
  int get unreadChapters {
    final total = totalChapters;
    if (total <= 0) return 0;
    final rest = total - chapterIndex - 1;
    return rest < 0 ? 0 : rest;
  }

  /// 有更新角标：发现过新章节，且还没读到最后一章。
  bool get hasFresh => freshAt > 0 && unreadChapters > 0;

  ShelfItem copyWith({
    Book? book,
    List<Chapter>? chapters,
    int? chapterCount,
    int? chapterIndex,
    int? scrollOffset,
    int? pageIndex,
    int? updatedAt,
    int? addedAt,
    int? freshAt,
    int? checkedAt,
  bool? pinned,
  String? group,
    String? localCover,
  }) => ShelfItem(
    book: book ?? this.book,
    chapters: chapters ?? this.chapters,
    chapterCount: chapterCount ?? this.chapterCount,
    chapterIndex: chapterIndex ?? this.chapterIndex,
    scrollOffset: scrollOffset ?? this.scrollOffset,
    pageIndex: pageIndex ?? this.pageIndex,
    updatedAt: updatedAt ?? this.updatedAt,
    addedAt: addedAt ?? this.addedAt,
    freshAt: freshAt ?? this.freshAt,
    checkedAt: checkedAt ?? this.checkedAt,
  pinned: pinned ?? this.pinned,
  group: group ?? this.group,
    localCover: localCover ?? this.localCover,
  );

  /// 章节表不进 `state.json`：一本书几千章时它会把整份状态撑到几 MB，
  /// 而书架每滚一下就要重写一次。章节表另存 `toc/<bookKey>.json`。
  Map<String, dynamic> toJson() => {
    'book': book.toJson(),
    'chapterCount': totalChapters,
    'chapterIndex': chapterIndex,
    'scrollOffset': scrollOffset,
    'pageIndex': pageIndex,
    'updatedAt': updatedAt,
    'addedAt': addedAt,
    'freshAt': freshAt,
    'checkedAt': checkedAt,
  'pinned': pinned,
  'group': group,
    'localCover': localCover,
  };

  factory ShelfItem.fromJson(Map<String, dynamic> j) {
    final raw = j['chapters'] as List?;
    return ShelfItem(
      book: Book.fromJson(j['book'] as Map<String, dynamic>),
      chapters: const [],
      chapterCount:
          (j['chapterCount'] as int?) ?? (raw == null ? 0 : raw.length),
      chapterIndex: j['chapterIndex'] as int? ?? 0,
      scrollOffset: j['scrollOffset'] as int? ?? 0,
      pageIndex: j['pageIndex'] as int? ?? 0,
      updatedAt: j['updatedAt'] as int? ?? 0,
      addedAt: j['addedAt'] as int? ?? 0,
      freshAt: j['freshAt'] as int? ?? 0,
      checkedAt: j['checkedAt'] as int? ?? 0,
  pinned: j['pinned'] as bool? ?? false,
  group: j['group'] as String? ?? '',
      localCover: j['localCover'] as String?,
    );
  }

  /// 旧版 `state.json` 里的章节表（迁移用）。新版写法下为 null。
  static List<Chapter> legacyChapters(Map<String, dynamic> j) {
    final raw = j['chapters'] as List?;
    if (raw == null) return const [];
    return raw.map((e) => Chapter.fromJson(e as Map<String, dynamic>)).toList();
  }

  double get progress {
    final total = totalChapters;
    if (total == 0) return 0;
    return (chapterIndex / total).clamp(0.0, 1.0);
  }

  Chapter? get currentChapter => chapters.isEmpty
      ? null
      : chapters[chapterIndex.clamp(0, chapters.length - 1)];
}

/// 缓存管理器里的一条章节记录
class CachedChapter {
  final String bookKey;
  final int index;
  final String path;
  final int bytes;
  final String bookName;
  final String chapterName;

  /// 是否为**用户主动下载**的章（v1.26.49）。
  ///
  /// 同一套文件里既有「目录里点下载」的，也有「翻到这一章顺手缓存」的。
  /// 这个标记让下载管理页把两个数分开说，也让「只清阅读缓存」能保留
  /// 刻意下的那些。记在 `chapters/dl_<书键>.json`，见 `download_manifest.dart`。
  final bool downloaded;

  const CachedChapter({
    required this.bookKey,
    required this.index,
    required this.path,
    required this.bytes,
    required this.bookName,
    required this.chapterName,
    this.downloaded = false,
  });

  CachedChapter copyWith({String? bookName, String? chapterName}) =>
      CachedChapter(
        bookKey: bookKey,
        index: index,
        path: path,
        bytes: bytes,
        bookName: bookName ?? this.bookName,
        chapterName: chapterName ?? this.chapterName,
      );
}

/// 导出 TXT 的一段内容。
///
/// 普通书源 / 文库书的正文在章节缓存文件里，用 [TxtPart.file]；
/// 本地导入的书本来就没有章节缓存文件，正文直接从内存给它，
/// 免得为了分享再往缓存里抄一份。
class TxtPart {
  const TxtPart.file(this.name, String filePath) : path = filePath, text = null;

  const TxtPart.text(this.name, String content) : path = null, text = content;

  final String name;
  final String? path;
  final String? text;
}

/// 按书聚合的缓存分组
class CachedBookGroup {
  final String bookKey;
  final String bookName;
  final bool orphan;
  final List<CachedChapter> chapters;

  /// 这一组的最近下载时间（毫秒）。
  ///
  /// 【v1.26.30】下载管理页要「刚下载的排前面、很久以前下载的排下面」。
  /// 以前按书名排（`a.bookName.compareTo`），完全看不出新旧。组级时间取
  /// 组内**最大的文件 mtime**：刚补过一章，这本书就自动浮到最上面，
  /// 不用再记一份「什么时候下的」的元数据（文件时间本身就是事实）。
  final int lastDownloadedAt;

  const CachedBookGroup({
    required this.bookKey,
    required this.bookName,
    required this.orphan,
    required this.chapters,
    this.lastDownloadedAt = 0,
  });

  int get bytes => chapters.fold(0, (s, c) => s + c.bytes);
}

/// 按书聚合的漫画缓存分组（下载管理页「漫画」一节）
class CachedComicGroup {
  final String bookKey;
  final String bookName;

  /// 已下载的章序号（升序）
  final List<int> chapters;
  final int bytes;

  /// 最近下载时间（毫秒），排序用。见 [CachedBookGroup.lastDownloadedAt]。
  final int lastDownloadedAt;

  const CachedComicGroup({
    required this.bookKey,
    required this.bookName,
    required this.chapters,
    required this.bytes,
    this.lastDownloadedAt = 0,
  });
}

/// 书签：定位到某一章（翻页模式下还含页码）
class Bookmark {
  final String bookId;
  final String bookName;
  final String sourceName;
  final int chapterIndex;
  final String chapterName;
  final int pageIndex;

  /// 用户备注，可为空
  final String note;
  final int createdAt;
  final bool isComic;

  const Bookmark({
    required this.bookId,
    required this.bookName,
    required this.sourceName,
    required this.chapterIndex,
    required this.chapterName,
    this.pageIndex = 0,
    this.note = '',
    required this.createdAt,
    this.isComic = false,
  });

  String get id => '$bookId|$chapterIndex|$pageIndex';
  DateTime get time => DateTime.fromMillisecondsSinceEpoch(createdAt);

  Map<String, dynamic> toJson() => {
    'bookId': bookId,
    'bookName': bookName,
    'sourceName': sourceName,
    'chapterIndex': chapterIndex,
    'chapterName': chapterName,
    'pageIndex': pageIndex,
    'note': note,
    'createdAt': createdAt,
    'isComic': isComic,
  };

  factory Bookmark.fromJson(Map<String, dynamic> j) => Bookmark(
    bookId: j['bookId'] as String? ?? '',
    bookName: j['bookName'] as String? ?? '',
    sourceName: j['sourceName'] as String? ?? '',
    chapterIndex: j['chapterIndex'] as int? ?? 0,
    chapterName: j['chapterName'] as String? ?? '',
    pageIndex: j['pageIndex'] as int? ?? 0,
    note: j['note'] as String? ?? '',
    createdAt: j['createdAt'] as int? ?? 0,
    isComic: j['isComic'] as bool? ?? false,
  );
}

/// 划线：只记到「哪一章的第几段」，段落内容一并存一份，方便在列表里预览。
///
/// 用段落下标（不是字符偏移）是刻意的：换字号、换翻页模式都不会让划线错位。
class UnderlineMark {
  final String bookId;
  final String bookName;
  final int chapterIndex;
  final String chapterName;
  final int lineIndex;
  final String text;
  final int createdAt;

  /// 读者自己写的想法（微信读书式划线想法）。空串 = 只划线没写东西。
  final String note;

  const UnderlineMark({
    required this.bookId,
    required this.bookName,
    required this.chapterIndex,
    required this.chapterName,
    required this.lineIndex,
    required this.text,
    required this.createdAt,
    this.note = '',
  });

  UnderlineMark copyWith({String? note}) => UnderlineMark(
    bookId: bookId,
    bookName: bookName,
    chapterIndex: chapterIndex,
    chapterName: chapterName,
    lineIndex: lineIndex,
    text: text,
    createdAt: createdAt,
    note: note ?? this.note,
  );

  String get id => '$bookId|$chapterIndex|$lineIndex';
  DateTime get time => DateTime.fromMillisecondsSinceEpoch(createdAt);

  Map<String, dynamic> toJson() => {
    'bookId': bookId,
    'bookName': bookName,
    'chapterIndex': chapterIndex,
    'chapterName': chapterName,
    'lineIndex': lineIndex,
    'text': text,
    'createdAt': createdAt,
    'note': note,
  };

  factory UnderlineMark.fromJson(Map<String, dynamic> j) => UnderlineMark(
    bookId: j['bookId'] as String? ?? '',
    bookName: j['bookName'] as String? ?? '',
    chapterIndex: j['chapterIndex'] as int? ?? 0,
    chapterName: j['chapterName'] as String? ?? '',
    lineIndex: j['lineIndex'] as int? ?? 0,
    text: j['text'] as String? ?? '',
    createdAt: j['createdAt'] as int? ?? 0,
    note: j['note'] as String? ?? '',
  );
}
