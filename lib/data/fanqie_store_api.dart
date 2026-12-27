/// 番茄书城数据层。
///
/// 只负责网络请求、Cookie 持久化和字段容错；不依赖 Flutter Widget。
/// 公开榜单/分类/热搜使用 SSDK 与网页接口，多类型搜索复用已签名的
/// [FanqieTabSearchGateway.searchTabRaw]，账号接口使用网页扫码流程。
library;

import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../core/atomic_io.dart';
import 'models.dart';
import 'search_compat.dart';

const String kFanqieWebOrigin = 'https://fanqienovel.com';
const String kFanqieLoginPage = '$kFanqieWebOrigin/main/writer/login';
const String kFanqieSdkOrigin = 'https://novel.snssdk.com';
const String kFanqieSdkReferer = 'https://api.fanqiesdk.com/';
const String kFanqieAndroidUA =
    'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36';
const String kFanqieWebUA =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';

/// 番茄接口业务错误。401/403、登录态失效码与登录文案都会转成
/// [FanqieAuthException]，UI 可据此把账号区域切回二维码。
class FanqieApiException implements Exception {
  const FanqieApiException(
    this.message, {
    this.code,
    this.statusCode,
  });

  final String message;
  final int? code;
  final int? statusCode;

  @override
  String toString() =>
      'FanqieApiException($statusCode/$code): $message';
}

class FanqieAuthException extends FanqieApiException {
  const FanqieAuthException(
    super.message, {
    super.code,
    super.statusCode,
  });
}

class FanqieFormatException extends FanqieApiException {
  const FanqieFormatException(super.message, {super.code, super.statusCode});
}

/// 多类型搜索能力。使用函数类型而不是接口类，这样无需修改正在由其他任务
/// 维护的 `fanqie_client.dart`；`FanqieClient.searchTabRaw` 的方法拆句即可传入。
typedef FanqieTabSearcher = Future<Map<String, dynamic>> Function(
  String keyword, {
  int tabType,
  int offset,
  String? cursor,
  int count,
});

class FanqieCategory {
  const FanqieCategory({
    required this.id,
    required this.name,
    this.cover = '',
    this.raw = const <String, dynamic>{},
  });

  final String id;
  final String name;
  final String cover;
  final Map<String, dynamic> raw;

  factory FanqieCategory.fromJson(Object? value) {
    final m = asMap(value);
    return FanqieCategory(
      id: firstString(m, <String>['category_id', 'id', 'categoryId']),
      name: firstString(m, <String>['category_name', 'name', 'title']),
      cover: firstString(m, <String>[
        'thumb_url',
        'thumbUrl',
        'cover',
      ]).ifEmpty(() {
        final firstCover = asList(m['thumb_url_list']).firstOrNull;
        if (firstCover is String) return firstCover.trim();
        return firstString(
          asMap(firstCover),
          <String>['url', 'thumb_url', 'image_url'],
        );
      }()),
      raw: m,
    );
  }
}

class FanqieBookItem {
  const FanqieBookItem({
    required this.id,
    required this.name,
    this.author = '',
    this.cover = '',
    this.intro = '',
    this.category = '',
    this.tags = const <String>[],
    this.status = '',
    this.wordCount = '',
    this.rating = '',
    this.heat = '',
    this.authorMatched = false,
    this.lastChapter = '',
    this.updateTime = '',
    this.itemId = '',
    this.progress = 0,
    this.raw = const <String, dynamic>{},
  });

  final String id;
  final String name;
  final String author;
  final String cover;
  final String intro;
  final String category;
  final List<String> tags;
  final String status;
  final String wordCount;
  final String rating;
  final String heat;
  final bool authorMatched;
  final String lastChapter;
  final String updateTime;
  final String itemId;

  /// 0..1；部分接口可能直接返回百分数，UI 用 [progressPercent] 统一展示。
  final double progress;
  final Map<String, dynamic> raw;

  bool get isNovel => id.isNotEmpty && name.isNotEmpty;

  String get statusText {
    if (status.isEmpty) return '';
    // 与现有 FanqieRepository 的已验证映射保持一致：番茄 creation_status=0
    // 在当前接口语义里表示已完结。
    return status == '0' ? '完结' : '连载中';
  }

  String get wordCountText {
    final n = int.tryParse(wordCount.trim());
    if (n == null || n <= 0) return wordCount;
    if (n >= 10000) {
      final w = n / 10000;
      return '${w.toStringAsFixed(w >= 100 ? 0 : 1)}万字';
    }
    return '$n字';
  }

  String get progressPercent {
    if (progress <= 0) return '0%';
    final p = progress <= 1 ? progress * 100 : progress;
    return '${p.clamp(0, 100).toStringAsFixed(0)}%';
  }

  factory FanqieBookItem.fromJson(Object? value, {int tabType = 3}) {
    final m = asMap(value);
    final id = firstString(m, <String>[
      'book_id',
      'bookId',
      'bookID',
      'series_id',
      'id',
    ]);
    final category = categoryName(m);
    var tags = stringList(m['tags']);
    if (tags.isEmpty) tags = stringList(m['pure_category_tags']);
    final word = firstString(m, <String>[
      'word_number',
      'wordNumber',
      'word_count',
      'wordCount',
    ]);
    final ts = firstString(m, <String>[
      'last_publish_time',
      'lastPublishTime',
      'update_time',
      'updateTime',
    ]);
    final status = firstString(m, <String>[
      'creation_status',
      'creationStatus',
      'status',
    ]);
    return FanqieBookItem(
      id: id,
      name: cleanSearchText(firstString(m, <String>[
        'search_display_name',
        'book_name',
        'bookName',
        'title',
        'series_name',
        'name',
        'original_book_name',
        'alias_name',
      ])),
      author: cleanSearchAuthor(firstString(m, <String>[
        'author',
        'author_name',
        'authorName',
      ])),
      cover: coverOf(m),
      intro: firstString(m, <String>[
        'abstract',
        'book_abstract_v2',
        'sub_abstract',
        'description',
        'intro',
      ]),
      category: category,
      tags: tags,
      status: status,
      wordCount: word,
      rating: firstString(m, <String>['score', 'rating', 'book_score']),
      heat: firstString(m, <String>[
        'read_count',
        'readCount',
        'read_cnt_text',
        'sub_info',
        'hot_text',
      ]),
      lastChapter: firstString(m, <String>[
        'last_chapter_title',
        'lastChapterTitle',
        'title',
        'item_title',
      ]),
      updateTime: formatTimestamp(ts),
      itemId: firstString(m, <String>[
        'item_id',
        'itemId',
        'last_chapter_item_id',
        'last_read_item_id',
        'vid',
      ]),
      progress: asDouble(m['read_progress'] ?? m['progress']),
      raw: m,
      authorMatched: m['search_author_match'] == true,
    );
  }

  /// 转成现有详情页使用的 [Book]。只有小说 tab/网页书籍详情应调用；
  /// 听书、漫画、短剧只展示元数据，避免伪造阅读器能力。
  Book toBook({String? overrideName, String? overrideIntro}) {
    final id = this.id;
    return Book(
      name: overrideName?.trim().isNotEmpty == true
          ? overrideName!.trim()
          : name,
      author: author,
      coverUrl: cover,
      intro: overrideIntro?.trim().isNotEmpty == true
          ? overrideIntro!.trim()
          : intro,
      kind: category,
      lastChapter: lastChapter,
      updateTime: updateTime,
      status: statusText,
      wordCount: wordCountText,
      rating: rating,
      heat: heat,
      tags: tags.join(','),
      bookUrl: id.isEmpty
          ? kFanqieWebOrigin
          : '$kFanqieWebOrigin/page/$id',
      sourceUrl: kFanqieWebOrigin,
      sourceName: '番茄小说',
      sourceUrl2: kFanqieWebOrigin,
      mediaType: MediaKind.novel,
      source: 'fanqie',
      authorMatched: authorMatched,
      aliases: aliasesFromJson(raw, primary: name),
    );
  }
}

class FanqieSearchPage {
  const FanqieSearchPage({
    required this.items,
    required this.cursor,
    required this.hasMore,
    this.offset = 0,
  });

  final List<FanqieBookItem> items;
  final String cursor;
  final bool hasMore;
  final int offset;

  factory FanqieSearchPage.fromRaw(
    Map<String, dynamic> raw, {
    int tabType = 3,
  }) {
    final rawItems = asList(raw['items']);
    return FanqieSearchPage(
      items: [
        for (final e in rawItems) FanqieBookItem.fromJson(e, tabType: tabType),
      ].where((e) => e.id.isNotEmpty && e.name.isNotEmpty).toList(),
      cursor: firstString(raw, <String>['cursor', 'next_cursor', 'passback']),
      hasMore: raw['hasMore'] == true ||
          raw['has_more'] == true ||
          raw['hasMore'] == 1 ||
          raw['has_more'] == 1,
      offset: asInt(raw['offset']),
    );
  }
}

class FanqieQrSession {
  const FanqieQrSession({
    required this.token,
    required this.qrBase64,
    this.expiresAt,
    this.tip = '请使用番茄小说 App 扫码登录',
  });

  final String token;
  final String qrBase64;
  final DateTime? expiresAt;
  final String tip;
}

class FanqieQrPoll {
  const FanqieQrPoll({
    required this.status,
    this.message = '',
    this.loggedIn = false,
    this.redirectUrl = '',
  });

  /// waiting / scanned / confirming / confirm / expired / cancelled / error
  final String status;
  final String message;
  final bool loggedIn;
  final String redirectUrl;

  bool get isTerminal =>
      status == 'expired' ||
      status == 'cancelled' ||
      status == 'error' ||
      loggedIn;
}

class FanqieReadingProgress {
  const FanqieReadingProgress({
    required this.bookId,
    this.itemId = '',
    this.index = 0,
    this.progress = 0,
    this.timestamp = 0,
    this.raw = const <String, dynamic>{},
  });

  final String bookId;
  final String itemId;
  final int index;
  final double progress;
  final int timestamp;
  final Map<String, dynamic> raw;

  String get progressPercent {
    if (progress <= 0) return '0%';
    final p = progress <= 1 ? progress * 100 : progress;
    return '${p.clamp(0, 100).toStringAsFixed(0)}%';
  }

  factory FanqieReadingProgress.fromJson(Object? value) {
    final m = asMap(value);
    return FanqieReadingProgress(
      bookId: firstString(m, <String>['book_id', 'bookId', 'id']),
      itemId: firstString(m, <String>['item_id', 'itemId']),
      index: asInt(m['index'] ?? m['chapter_index']),
      progress: asDouble(m['read_progress'] ?? m['progress']),
      timestamp: asInt(m['read_timestamp'] ?? m['timestamp']),
      raw: m,
    );
  }
}

class FanqieShelfBook {
  const FanqieShelfBook({
    required this.bookId,
    this.itemId = '',
    this.name = '',
    this.author = '',
    this.cover = '',
    this.currentChapter = '',
    this.chapterOrder = 0,
    this.serialCount = 0,
    this.addedAt = 0,
    this.progress = 0,
    this.raw = const <String, dynamic>{},
  });

  final String bookId;
  final String itemId;
  final String name;
  final String author;
  final String cover;
  final String currentChapter;
  final int chapterOrder;
  final int serialCount;
  final int addedAt;
  final double progress;
  final Map<String, dynamic> raw;

  FanqieShelfBook copyWith({
    String? itemId,
    String? name,
    String? author,
    String? cover,
    String? currentChapter,
    int? chapterOrder,
    int? serialCount,
    int? addedAt,
    double? progress,
  }) {
    return FanqieShelfBook(
      bookId: bookId,
      itemId: itemId ?? this.itemId,
      name: name ?? this.name,
      author: author ?? this.author,
      cover: cover ?? this.cover,
      currentChapter: currentChapter ?? this.currentChapter,
      chapterOrder: chapterOrder ?? this.chapterOrder,
      serialCount: serialCount ?? this.serialCount,
      addedAt: addedAt ?? this.addedAt,
      progress: progress ?? this.progress,
      raw: raw,
    );
  }

  factory FanqieShelfBook.fromShelfEntry(Object? value) {
    final m = asMap(value);
    return FanqieShelfBook(
      bookId: firstString(m, <String>['book_id', 'bookId', 'id']),
      itemId: firstString(m, <String>[
        'item_id',
        'last_read_item_id',
        'last_item_id',
      ]),
      addedAt: asInt(m['add_shelf_time'] ?? m['addShelfTime']),
      raw: m,
    );
  }

  factory FanqieShelfBook.fromDetail(Object? value) {
    final m = asMap(value);
    return FanqieShelfBook(
      bookId: firstString(m, <String>['book_id', 'bookId', 'id']),
      itemId: firstString(m, <String>[
        'item_id',
        'last_chapter_item_id',
        'last_read_item_id',
      ]),
      name: firstString(m, <String>['book_name', 'bookName', 'title']),
      author: firstString(m, <String>['author', 'author_name']),
      cover: coverOf(m),
      currentChapter: firstString(m, <String>[
        'title',
        'last_chapter_title',
        'lastChapterTitle',
        'current_chapter_title',
      ]),
      chapterOrder: asInt(
        m['real_chapter_order'] ?? m['chapter_order'] ?? m['order'],
      ),
      serialCount: asInt(m['serial_count'] ?? m['chapter_count']),
      raw: m,
    );
  }

  Book toBook() {
    return Book(
      name: name.isEmpty ? '未命名书籍' : name,
      author: author,
      coverUrl: cover,
      lastChapter: currentChapter,
      status: serialCount > 0 ? '共 $serialCount 章' : '',
      bookUrl: bookId.isEmpty
          ? kFanqieWebOrigin
          : '$kFanqieWebOrigin/page/$bookId',
      sourceUrl: kFanqieWebOrigin,
      sourceName: '番茄小说',
      sourceUrl2: kFanqieWebOrigin,
      mediaType: MediaKind.novel,
      source: 'fanqie',
    );
  }
}

class FanqieBookmarkSummary {
  const FanqieBookmarkSummary({
    required this.bookId,
    this.bookName = '',
    this.author = '',
    this.underlineCount = 0,
    this.bookmarkCount = 0,
    this.noteCount = 0,
    this.updateTime = 0,
    this.raw = const <String, dynamic>{},
  });

  final String bookId;
  final String bookName;
  final String author;
  final int underlineCount;
  final int bookmarkCount;
  final int noteCount;
  final int updateTime;
  final Map<String, dynamic> raw;

  factory FanqieBookmarkSummary.fromJson(Object? value) {
    final m = asMap(value);
    final book = asMap(m['data']);
    return FanqieBookmarkSummary(
      bookId: firstString(book, <String>['book_id', 'bookId']),
      bookName: firstString(book, <String>[
        'book_name',
        'bookName',
        'original_book_name',
      ]),
      author: firstString(book, <String>['author', 'author_name']),
      underlineCount: asInt(m['underline_num']),
      bookmarkCount: asInt(m['bookmark_num']),
      noteCount: asInt(m['notes_num']),
      updateTime: asInt(m['update_time']),
      raw: m,
    );
  }
}

class FanqieBookmark {
  const FanqieBookmark({
    required this.id,
    required this.bookId,
    this.itemId = '',
    this.chapterTitle = '',
    this.content = '',
    this.linePosition = 0,
    this.modifyTime = 0,
    this.raw = const <String, dynamic>{},
  });

  final String id;
  final String bookId;
  final String itemId;
  final String chapterTitle;
  final String content;
  final int linePosition;
  final int modifyTime;
  final Map<String, dynamic> raw;

  factory FanqieBookmark.fromJson(Object? value) {
    final m = asMap(value);
    final item = asMap(m['item_info']);
    return FanqieBookmark(
      id: firstString(m, <String>['bookmark_id', 'id']),
      bookId: firstString(m, <String>['book_id', 'bookId']),
      itemId: firstString(m, <String>['item_id', 'itemId']),
      chapterTitle: firstString(item, <String>['title', 'chapter_title'])
          .ifEmpty(firstString(m, <String>['chapter_title', 'title'])),
      content: firstString(m, <String>[
        'para_content',
        'content',
        'text',
        'bookmark_content',
      ]),
      linePosition: asInt(m['line_pos'] ?? m['line_position']),
      modifyTime: asInt(m['modify_time'] ?? m['update_time']),
      raw: m,
    );
  }
}

class FanqiePagedList<T> {
  const FanqiePagedList({
    required this.items,
    this.hasMore = false,
    this.nextOffset = 0,
    this.nextId = '0',
  });

  final List<T> items;
  final bool hasMore;
  final int nextOffset;
  final String nextId;
}

typedef FanqieBookmarkPage = FanqiePagedList<FanqieBookmark>;
typedef FanqieBookmarkSummaryPage = FanqiePagedList<FanqieBookmarkSummary>;

/// 番茄书城数据层。账号 Cookie 只保存在应用私有目录，不进入日志或异常消息。
class FanqieStoreApi {
  FanqieStoreApi({
    http.Client? httpClient,
    this.tabSearcher,
    this.accountFile,
  }) : _http = httpClient ?? http.Client();

  final http.Client _http;
  final FanqieTabSearcher? tabSearcher;
  final File? accountFile;

  static const String _aid = '1967';
  static const String _version = '57700';
  static const String _bookmarkVersion = '74132';

  final Map<String, String> _cookies = <String, String>{};
  bool _sessionValidated = false;

  bool get isLoggedIn =>
      _sessionValidated && (_cookies['sessionid']?.isNotEmpty ?? false);

  Map<String, String> get cookieSnapshot => Map<String, String>.unmodifiable(
        _cookies.map((k, v) => MapEntry(k, v)),
      );

  /// 只用于读本地登录态后释放连接（书城选择器刷新状态时使用）。
  void close() => _http.close();

  // ---------------------------------------------------------------------------
  // 公共榜单 / 分类 / 搜索
  // ---------------------------------------------------------------------------

  Future<List<FanqieBookItem>> hotWords() async {
    final root = await _getSdkJson(
      '/api/novel/channel/homepage/search/hot/v1/',
    );
    return _bookList(_requireListData(root));
  }

  Future<List<FanqieBookItem>> suggestions(String keyword) async {
    final q = keyword.trim();
    if (q.isEmpty) return const <FanqieBookItem>[];
    final root = await _getSdkJson(
      '/api/novel/channel/homepage/search/suggest/v1/',
      query: <String, dynamic>{'q': q},
    );
    return _bookList(_requireListData(root));
  }

  /// 返回 male/female/publish/audio 四组分类。缺失组为空列表，不抛异常。
  Future<Map<String, List<FanqieCategory>>> categories() async {
    final root = await _getSdkJson(
      '/api/novel/channel/homepage/new_category/page/data/v1/',
    );
    final data = _requireMapData(root);
    return <String, List<FanqieCategory>>{
      'male': _categories(data['boy_category']),
      'female': _categories(data['girl_category']),
      'publish': _categories(data['publish_category']),
      'audio': _categories(data['audio_category']),
    };
  }

  Future<FanqieCategoryBookPage> categoryBooks(String categoryId) async {
    final id = categoryId.trim();
    if (id.isEmpty) {
      return const FanqieCategoryBookPage(books: <FanqieBookItem>[]);
    }
    final root = await _getSdkJson(
      '/api/novel/channel/homepage/new_category/book_list/v1/',
      query: <String, dynamic>{'category_id': id},
    );
    final data = _requireMapData(root);
    final books = _bookList(data['data']);
    return FanqieCategoryBookPage(
      books: books,
      description: firstString(data, <String>['category_desc', 'desc']),
      hasMore: data['has_more'] == 1 ||
          data['has_more'] == true ||
          data['hasMore'] == 1,
    );
  }

  /// 网页推荐榜。[gender]：0 男频、1 女频。
  Future<List<FanqieBookItem>> rankRecommend(int gender) async {
    final root = await _getWebJson(
      '/api/rank/recommend/list',
      query: <String, dynamic>{'type': gender},
    );
    final data = _requireMapData(root);
    return _bookList(data['list']);
  }

  Future<List<FanqieBookItem>> recentUpdates() async {
    final root = await _getWebJson('/api/rank/recent/update/list');
    final data = _requireMapData(root);
    return _bookList(data['data']);
  }

  Future<FanqieBookItem> bookInfo(String bookId) async {
    final id = bookId.trim();
    if (id.isEmpty) {
      throw const FanqieApiException('缺少书籍 ID');
    }
    final root = await _getWebJson(
      '/api/book/info',
      query: <String, dynamic>{'bookId': id},
      referer: '$kFanqieWebOrigin/',
    );
    final data = _requireMapData(root);
    final info = data['bookId'] != null || data['bookName'] != null
        ? data
        : asMap(data['book_info']);
    final item = FanqieBookItem.fromJson(info);
    if (item.id.isEmpty && item.name.isEmpty) {
      throw const FanqieFormatException('书籍详情缺少 bookId/bookName');
    }
    return item;
  }

  Future<FanqieSearchPage> searchByType(
    String keyword, {
    int tabType = 3,
    int offset = 0,
    String? cursor,
    int count = 20,
  }) async {
    final gateway = tabSearcher;
    if (gateway == null) {
      throw const FanqieApiException('番茄多类型搜索网关未初始化');
    }
    final raw = await gateway(
      keyword,
      tabType: tabType,
      offset: offset,
      cursor: cursor,
      count: count,
    );
    return FanqieSearchPage.fromRaw(raw, tabType: tabType);
  }

  // ---------------------------------------------------------------------------
  // 账号：二维码 / 书架 / 进度 / 划线
  // ---------------------------------------------------------------------------

  Future<bool> restoreSession() async {
    final file = accountFile;
    if (file == null || !await file.exists()) {
      _sessionValidated = false;
      return false;
    }
    try {
      final decoded = jsonDecode(await file.readAsString());
      final cookies = decoded is Map ? decoded['cookies'] : null;
      _cookies
        ..clear()
        ..addAll(stringMap(cookies));
      _sessionValidated = _cookies['sessionid']?.isNotEmpty ?? false;
      return _sessionValidated;
    } catch (_) {
      _sessionValidated = false;
      return false;
    }
  }

  Future<FanqieQrSession> startLogin() async {
    // 先访问登录页，拿到匿名设备/CSRF Cookie。
    await _send(
      Uri.parse(kFanqieLoginPage),
      method: 'GET',
      headers: <String, String>{'Referer': kFanqieLoginPage},
      persistCookies: false,
    );

    final qrUri = Uri.https(
      'fanqienovel.com',
      '/passport/web/get_qrcode/',
      <String, String>{
        'passport_jssdk_version': '3.0.16',
        'passport_jssdk_type': 'normal',
        'aid': '2503',
        'language': 'zh',
        'account_sdk_source': 'web',
        'need_logo': 'true',
        'next': kFanqieLoginPage,
      },
    );
    final root = await _getJson(
      qrUri,
      referer: kFanqieLoginPage,
      persistCookies: false,
      auth: false,
    );
    if ('${root['message'] ?? ''}' != 'success') {
      throw FanqieApiException(
        '番茄登录二维码获取失败：${root['message'] ?? '未知错误'}',
        code: asIntOrNull(root['code']),
      );
    }
    final data = asMap(root['data']);
    final token = firstString(data, <String>['token', 'login_token']);
    final qr = firstString(data, <String>['qrcode', 'qr_code', 'qrcode_url']);
    if (token.isEmpty || qr.isEmpty) {
      throw const FanqieFormatException('登录二维码响应缺少 token/qrcode');
    }
    var tip = '请使用番茄小说 App 扫码登录';
    final copy = data['copywriting'];
    if (copy is String && copy.trim().isNotEmpty) {
      try {
        final copyJson = jsonDecode(copy);
        if (copyJson is Map) {
          tip = firstString(
            copyJson.cast<String, dynamic>(),
            <String>['desc', 'description', 'tip'],
          );
        }
      } catch (_) {
        tip = copy;
      }
    }
    final expire = asIntOrNull(data['expire_time']);
    return FanqieQrSession(
      token: token,
      qrBase64: qr.contains(',') && qr.startsWith('data:')
          ? qr.substring(qr.indexOf(',') + 1)
          : qr,
      expiresAt: expire == null || expire <= 0
          ? null
          : DateTime.fromMillisecondsSinceEpoch(
              expire > 1000000000000 ? expire : expire * 1000,
            ),
      tip: tip.isEmpty ? '请使用番茄小说 App 扫码登录' : tip,
    );
  }

  /// 轮询一次二维码状态。调用方每 3 秒调用即可；内部最多跟随 5 次跳转。
  Future<FanqieQrPoll> pollLogin(String token) async {
    if (token.trim().isEmpty) {
      return const FanqieQrPoll(status: 'error', message: '登录令牌为空');
    }
    var uri = Uri.https(
      'fanqienovel.com',
      '/passport/web/check_qrconnect/',
      <String, String>{
        'passport_jssdk_version': '3.0.16',
        'passport_jssdk_type': 'normal',
        'aid': '2503',
        'language': 'zh',
        'account_sdk_source': 'web',
        'token': token,
        'next': '/',
      },
    );

    try {
      var lastStatus = '';
      var lastMessage = '';
      var redirect = '';
      for (var hop = 0; hop < 5; hop++) {
        final resp = await _send(
          uri,
          method: 'GET',
          headers: <String, String>{'Referer': kFanqieLoginPage},
          followRedirects: false,
          persistCookies: false,
        );

        Map<String, dynamic>? root;
        try {
          final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
          if (decoded is Map) root = decoded.cast<String, dynamic>();
        } catch (_) {
          root = null;
        }
        final data = root == null ? const <String, dynamic>{} : asMap(root['data']);
        lastStatus = firstString(data, <String>['status', 'qr_status'])
            .ifEmpty(firstString(root ?? const <String, dynamic>{}, <String>['status']));
        lastMessage = firstString(
          root ?? const <String, dynamic>{},
          <String>['message'],
        );
        redirect = resp.headers['location']?.trim() ?? '';
        if (redirect.isEmpty) {
          redirect = firstString(
            data,
            <String>['redirect_url', 'redirectUrl'],
          );
        }

        if (_cookies['sessionid']?.isNotEmpty ?? false) {
          _sessionValidated = true;
          // 参考实现要求拿到 sessionid 后再验证阅读进度；验证成功才落盘。
          try {
            await getProgress();
          } catch (_) {
            _sessionValidated = false;
            return FanqieQrPoll(
              status: 'error',
              message: '登录已完成，但阅读进度验证失败，请稍后重试',
            );
          }
          await saveCookies();
          return FanqieQrPoll(
            status: 'confirm',
            message: lastMessage.isEmpty ? '登录成功' : lastMessage,
            loggedIn: true,
          );
        }

        if (redirect.isEmpty) {
          break;
        }
        uri = uri.resolve(redirect);
      }

      final status = lastStatus.toLowerCase();
      if (status == 'confirm' || status == 'confirmed') {
        return FanqieQrPoll(
          status: 'confirm',
          message: lastMessage.isEmpty ? '登录确认中' : lastMessage,
          redirectUrl: redirect,
        );
      }
      if (status == 'scanned' || status == 'waiting' || status == 'new') {
        return FanqieQrPoll(
          status: 'scanned',
          message: lastMessage.isNotEmpty
              ? lastMessage
              : '已扫码，请在手机上确认',
          redirectUrl: redirect,
        );
      }
      return FanqieQrPoll(
        status: status.isEmpty ? 'waiting' : status,
        message: lastMessage.isNotEmpty
            ? lastMessage
            : _loginStatusText(status),
        redirectUrl: redirect,
      );
    } on FanqieAuthException {
      return const FanqieQrPoll(
        status: 'error',
        message: '登录已失效，请重新获取二维码',
      );
    } catch (e) {
      return FanqieQrPoll(status: 'error', message: '登录轮询失败：$e');
    }
  }

  Future<void> saveCookies() async {
    final file = accountFile;
    if (file == null) return;
    await atomicWriteString(
      file,
      jsonEncode(<String, dynamic>{
        'version': 1,
        'savedAt': DateTime.now().millisecondsSinceEpoch,
        'cookies': _cookies,
      }),
    );
  }

  Future<void> logout() async {
    _sessionValidated = false;
    _cookies.clear();
    final file = accountFile;
    if (file != null) {
      try {
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }
  }

  Future<List<FanqieReadingProgress>> getProgress() async {
    final root = await _getAuthedJson(
      '/api/reader/book/progress',
      query: <String, dynamic>{
        'aid': _aid,
        'iid': '0',
        'version_code': _version,
      },
      referer: '$kFanqieWebOrigin/',
    );
    return [
      for (final e in _requireListData(root))
        FanqieReadingProgress.fromJson(e),
    ].where((e) => e.bookId.isNotEmpty).toList();
  }

  Future<List<FanqieShelfBook>> getShelf() async {
    // 路径中的 `v:version` 是番茄网页接口的原始字面量（参考实现同样保留）。
    final root = await _getAuthedJson(
      '/reading/bookapi/bookshelf/info/v:version/',
      query: <String, dynamic>{
        'aid': _aid,
        'iid': '0',
        'version_code': _version,
        'update_version_code': _version,
      },
    );
    final data = _requireMapData(root);
    final rawList = data['book_shelf_info'] ??
        data['bookShelfInfo'] ??
        data['books'] ??
        data['book_list'];
    return [
      for (final e in asList(rawList)) FanqieShelfBook.fromShelfEntry(e),
    ].where((e) => e.bookId.isNotEmpty).toList();
  }

  /// 每批最多 20 本；[items] 可传书架进度中的 itemId。
  Future<List<FanqieShelfBook>> getBookDetails(
    List<FanqieShelfBook> books, {
    List<FanqieReadingProgress>? progress,
  }) async {
    if (books.isEmpty) return const <FanqieShelfBook>[];
    final progressById = <String, FanqieReadingProgress>{
      for (final p in progress ?? const <FanqieReadingProgress>[])
        if (p.bookId.isNotEmpty) p.bookId: p,
    };
    books = [
      for (final b in books)
        b.copyWith(
          itemId: b.itemId.ifEmpty(progressById[b.bookId]?.itemId ?? ''),
          progress: b.progress == 0
              ? (progressById[b.bookId]?.progress ?? 0)
              : b.progress,
        ),
    ];
    final out = <String, FanqieShelfBook>{};
    for (var start = 0; start < books.length; start += 20) {
      final batch = books.sublist(
        start,
        start + 20 > books.length ? books.length : start + 20,
      );
      final body = <String, dynamic>{
        'books': [
          for (final b in batch)
            <String, dynamic>{
              'book_id': b.bookId,
              if (b.itemId.isNotEmpty) 'item_id': b.itemId,
            },
        ],
      };
      final root = await _postAuthedJson(
        '/api/bookshelf/multidetail',
        body: body,
      );
      final data = _requireMapData(root);
      for (final e in asList(data['detail_list'] ?? data['detailList'])) {
        final detail = FanqieShelfBook.fromDetail(e);
        if (detail.bookId.isNotEmpty) out[detail.bookId] = detail;
      }
    }
    return [
      for (final b in books)
        if (out[b.bookId] != null)
          b.copyWith(
            itemId: out[b.bookId]!.itemId.ifEmpty(b.itemId),
            name: out[b.bookId]!.name.ifEmpty(b.name),
            author: out[b.bookId]!.author.ifEmpty(b.author),
            cover: out[b.bookId]!.cover.ifEmpty(b.cover),
            currentChapter:
                out[b.bookId]!.currentChapter.ifEmpty(b.currentChapter),
            chapterOrder: out[b.bookId]!.chapterOrder != 0
                ? out[b.bookId]!.chapterOrder
                : b.chapterOrder,
            serialCount: out[b.bookId]!.serialCount != 0
                ? out[b.bookId]!.serialCount
                : b.serialCount,
          )
        else
          b,
    ];
  }

  Future<FanqieBookmarkSummaryPage> getBookmarkSummaries({
    int offset = 0,
    int limit = 20,
  }) async {
    final root = await _getAuthedJson(
      '/reading/reader/bookmark/personal_list/',
      query: <String, dynamic>{
        'aid': _aid,
        'iid': '0',
        'version_code': _bookmarkVersion,
        'offset': offset,
        'limit': limit,
      },
    );
    final data = _requireMapData(root);
    final items = [
      for (final e in asList(data['personal_bookmark_data']))
        FanqieBookmarkSummary.fromJson(e),
    ].where((e) => e.bookId.isNotEmpty).toList();
    return FanqieBookmarkSummaryPage(
      items: items,
      hasMore: data['has_more'] == true ||
          data['has_more'] == 1 ||
          data['hasMore'] == true,
      nextOffset: asInt(
        data['next_offset'] ?? data['nextOffset'] ?? offset + items.length,
      ),
    );
  }

  Future<FanqieBookmarkPage> getBookmarks(
    String bookId, {
    int offset = 0,
    int limit = 20,
    String nextId = '0',
  }) async {
    if (bookId.trim().isEmpty) {
      throw const FanqieApiException('缺少书籍 ID');
    }
    final root = await _getAuthedJson(
      '/reading/reader/bookmark/list/',
      query: <String, dynamic>{
        'aid': _aid,
        'iid': '0',
        'version_code': _bookmarkVersion,
        'book_id': bookId,
        'limit': limit,
        'offset': offset,
        'next_id': nextId,
      },
    );
    final data = _requireMapData(root);
    final rawBookmarks = asList(data['bookmark_data'] ?? data['bookmarkData']);
    final items = <FanqieBookmark>[];
    for (final e in rawBookmarks) {
      final m = asMap(e);
      // bookmark_form_type=2 才是用户划线；笔记、书签等不混进划线列表。
      final formType = asInt(m['bookmark_form_type'] ?? m['form_type']);
      if (formType != 2) continue;
      final bm = FanqieBookmark.fromJson(m);
      if (bm.content.isNotEmpty || bm.chapterTitle.isNotEmpty) items.add(bm);
    }
    return FanqieBookmarkPage(
      items: items,
      hasMore: data['has_more'] == true ||
          data['has_more'] == 1 ||
          data['hasMore'] == true,
      nextOffset: asInt(
        data['next_offset'] ?? data['nextOffset'] ?? offset + limit,
      ),
      nextId: firstString(data, <String>['next_id', 'nextId', 'next_id_str'])
          .ifEmpty('0'),
    );
  }

  // ---------------------------------------------------------------------------
  // HTTP 基础能力
  // ---------------------------------------------------------------------------

  Future<Map<String, dynamic>> _getSdkJson(
    String path, {
    Map<String, Object?>? query,
  }) async {
    final q = <String, String>{
      'aid': _aid,
      'app_name': 'novelapp',
      'device_platform': 'android',
      'version_code': _version,
      'update_version_code': _version,
      'channel': '0',
      'version_name': '5.7.7',
      ...?query?.map((k, v) => MapEntry(k, '$v')),
    };
    final uri = Uri.https('novel.snssdk.com', path, q);
    return _getJson(uri, referer: kFanqieSdkReferer);
  }

  Future<Map<String, dynamic>> _getWebJson(
    String path, {
    Map<String, Object?>? query,
    String referer = kFanqieWebOrigin,
  }) {
    final uri = Uri.https(
      'fanqienovel.com',
      path,
      query?.map((k, v) => MapEntry(k, '$v')),
    );
    return _getJson(uri, referer: referer);
  }

  Future<Map<String, dynamic>> _getAuthedJson(
    String path, {
    Map<String, Object?>? query,
    String referer = kFanqieWebOrigin,
  }) {
    if (!isLoggedIn) {
      throw const FanqieAuthException('未登录或登录态已失效');
    }
    final uri = Uri.https(
      'fanqienovel.com',
      path,
      query?.map((k, v) => MapEntry(k, '$v')),
    );
    return _getJson(uri, referer: referer, auth: true);
  }

  Future<Map<String, dynamic>> _postAuthedJson(
    String path, {
    required Map<String, dynamic> body,
  }) async {
    if (!isLoggedIn) {
      throw const FanqieAuthException('未登录或登录态已失效');
    }
    final uri = Uri.https('fanqienovel.com', path);
    final resp = await _send(
      uri,
      method: 'POST',
      headers: <String, String>{
        'Referer': kFanqieWebOrigin,
        'Content-Type': 'application/json',
        'Accept': 'application/json, text/plain, */*',
      },
      body: jsonEncode(body),
    );
    try {
      return _decodeSuccess(resp, auth: true);
    } on FanqieAuthException {
      await _invalidateOnAuth();
      rethrow;
    }
  }

  Future<Map<String, dynamic>> _getJson(
    Uri uri, {
    String? referer,
    bool auth = true,
    bool persistCookies = true,
  }) async {
    final resp = await _send(
      uri,
      method: 'GET',
      headers: <String, String>{
        'Referer': referer ?? _defaultReferer(uri),
        'Accept': 'application/json, text/plain, */*',
      },
      persistCookies: persistCookies,
    );
    try {
      return _decodeSuccess(resp, auth: auth);
    } on FanqieAuthException {
      await _invalidateOnAuth();
      rethrow;
    }
  }

  Future<http.Response> _send(
    Uri uri, {
    required String method,
    Map<String, String>? headers,
    Object? body,
    bool followRedirects = true,
    bool persistCookies = true,
  }) async {
    final request = http.Request(method, uri)
      ..followRedirects = followRedirects
      ..headers.addAll(<String, String>{
        'User-Agent': _isSdkHost(uri.host) ? kFanqieAndroidUA : kFanqieWebUA,
        'Accept-Encoding': 'gzip',
        ...?headers,
      });
    if (_cookies.isNotEmpty) {
      request.headers['Cookie'] =
          _cookies.entries.map((e) => '${e.key}=${e.value}').join('; ');
    }
    final csrf = _cookies['passport_csrf_token'];
    if (csrf != null && csrf.isNotEmpty) {
      request.headers['x-tt-passport-csrf-token'] = csrf;
    }
    if (body != null) {
      if (body is String) {
        request.body = body;
      } else {
        request.body = jsonEncode(body);
      }
      request.headers['Content-Type'] ??= 'application/json';
    }

    try {
      final streamed = await _http
          .send(request)
          .timeout(const Duration(seconds: 20));
      final response = await http.Response.fromStream(streamed)
          .timeout(const Duration(seconds: 20));
      _absorbCookies(response, request.url.host);
      if (persistCookies) {
        await saveCookies();
      }
      if (response.statusCode == 401 || response.statusCode == 403) {
        await _invalidateOnAuth();
        throw FanqieAuthException(
          '番茄登录态失效（HTTP ${response.statusCode}）',
          statusCode: response.statusCode,
        );
      }
      return response;
    } on FanqieAuthException {
      rethrow;
    } on http.ClientException catch (e) {
      throw FanqieApiException('网络请求失败：${e.message}');
    } catch (e) {
      if (e is FanqieApiException) rethrow;
      throw FanqieApiException('网络请求失败：$e');
    }
  }

  Future<void> _invalidateOnAuth() async {
    _sessionValidated = false;
    _cookies.remove('sessionid');
    final file = accountFile;
    if (file != null) {
      try {
        if (await file.exists()) {
          await atomicWriteString(
            file,
            jsonEncode(<String, dynamic>{
              'version': 1,
              'cookies': _cookies,
            }),
          );
        }
      } catch (_) {}
    }
  }

  Map<String, dynamic> _decodeSuccess(http.Response resp,
      {required bool auth}) {
    final text = utf8.decode(resp.bodyBytes, allowMalformed: true).trim();
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      if (resp.statusCode >= 400) {
        throw FanqieApiException(
          '番茄接口返回 HTTP ${resp.statusCode}',
          statusCode: resp.statusCode,
        );
      }
      throw const FanqieFormatException('番茄接口返回了非 JSON 内容');
    }
    if (decoded is! Map) {
      throw const FanqieFormatException('番茄接口根节点不是 JSON 对象');
    }
    final root = decoded.cast<String, dynamic>();
    final code = asIntOrNull(root['code']);
    final message = firstString(root, <String>['message', 'msg']);
    final looksAuth = auth &&
        (code == -1 ||
            code == 101108 ||
            _containsAuthText(message));
    if (looksAuth) {
      throw FanqieAuthException(
        message.isEmpty ? '番茄登录态失效' : message,
        code: code,
        statusCode: resp.statusCode,
      );
    }
    if (code != null && code != 0) {
      throw FanqieApiException(
        message.isEmpty ? '番茄接口错误码 $code' : message,
        code: code,
        statusCode: resp.statusCode,
      );
    }
    if (resp.statusCode >= 400) {
      throw FanqieApiException(
        message.isEmpty ? '番茄接口返回 HTTP ${resp.statusCode}' : message,
        code: code,
        statusCode: resp.statusCode,
      );
    }
    return root;
  }

  Map<String, dynamic> _requireMapData(Map<String, dynamic> root) {
    final data = root['data'];
    if (data is Map) return data.cast<String, dynamic>();
    if (data == null) {
      throw const FanqieFormatException('番茄接口缺少 data 对象');
    }
    throw FanqieFormatException(
      '番茄接口 data 类型异常：${data.runtimeType}',
    );
  }

  List<dynamic> _requireListData(Map<String, dynamic> root) {
    final data = root['data'];
    if (data is List) return data;
    if (data is Map && data['data'] is List) {
      return data['data'] as List<dynamic>;
    }
    if (data == null) {
      throw const FanqieFormatException('番茄接口缺少 data 数组');
    }
    throw FanqieFormatException(
      '番茄接口 data 不是数组：${data.runtimeType}',
    );
  }

  List<FanqieBookItem> _bookList(Object? value) {
    final list = asList(value);
    return [
      for (final e in list) FanqieBookItem.fromJson(e),
    ].where((e) => e.id.isNotEmpty && e.name.isNotEmpty).toList();
  }

  List<FanqieCategory> _categories(Object? value) {
    if (value is! List) return const <FanqieCategory>[];
    return [
      for (final e in value) FanqieCategory.fromJson(e),
    ].where((e) => e.id.isNotEmpty && e.name.isNotEmpty).toList();
  }

  void _absorbCookies(http.Response response, String requestHost) {
    final raw = response.headers['set-cookie'];
    if (raw == null || raw.isEmpty) return;
    final parsed = parseSetCookies(raw, requestHost: requestHost);
    _cookies.addAll(parsed);
  }

  static bool _isSdkHost(String host) =>
      host == 'novel.snssdk.com' || host.endsWith('.snssdk.com');

  static String _defaultReferer(Uri uri) =>
      _isSdkHost(uri.host) ? kFanqieSdkReferer : '$kFanqieWebOrigin/';

  static bool _containsAuthText(String text) {
    final lower = text.toLowerCase();
    return lower.contains('login') ||
        lower.contains('session') ||
        text.contains('登录') ||
        text.contains('登陆');
  }

  static String _loginStatusText(String status) {
    switch (status) {
      case 'scanned':
        return '已扫码，请在手机上确认';
      case 'confirming':
      case 'confirmed':
        return '正在确认登录…';
      case 'expired':
        return '二维码已过期，请刷新';
      case 'cancelled':
        return '登录已取消，请重新获取二维码';
      default:
        return '等待扫码…';
    }
  }
}

class FanqieCategoryBookPage {
  const FanqieCategoryBookPage({
    required this.books,
    this.description = '',
    this.hasMore = false,
  });

  final List<FanqieBookItem> books;
  final String description;
  final bool hasMore;
}

/// 解析一个或多个 `Set-Cookie` 响应头。
///
/// 只接受番茄域名；没有 Domain 属性的主机型 Cookie 仅在请求主机属于
/// fanqienovel.com 时保留。Cookie 名/值按账号参考实现限制为字母、数字、
/// 下划线和连字符。
Map<String, String> parseSetCookies(
  String raw, {
  String? requestHost,
}) {
  final result = <String, String>{};
  // Expires 日期里的逗号后面通常是空格，且不是 `name=` 形态；这里按
  // “逗号 + 可选空白 + Cookie 名=”切分多个 Set-Cookie。
  final chunks = raw.split(RegExp(r',\s*(?=[A-Za-z0-9_-]+=)'));
  final host = (requestHost ?? '').toLowerCase();
  for (final chunk in chunks) {
    final parts = chunk.split(';');
    if (parts.isEmpty) continue;
    final first = parts.first.trim();
    final eq = first.indexOf('=');
    if (eq <= 0) continue;
    final name = first.substring(0, eq).trim();
    final value = first.substring(eq + 1).trim();
    if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(name) ||
        !RegExp(r'^[A-Za-z0-9_-]*$').hasMatch(value)) {
      continue;
    }
    var domain = '';
    var expired = false;
    for (final attr in parts.skip(1)) {
      final a = attr.trim();
      final lower = a.toLowerCase();
      if (lower.startsWith('domain=')) {
        domain = a.substring(7).trim().toLowerCase();
        if (domain.startsWith('.')) domain = domain.substring(1);
      } else if (lower == 'max-age=0' || lower.startsWith('expires=')) {
        expired = true;
      }
    }
    final domainOk = domain.isNotEmpty
        ? domain == 'fanqienovel.com' ||
            domain.endsWith('.fanqienovel.com')
        : host == 'fanqienovel.com' || host.endsWith('.fanqienovel.com');
    if (!domainOk) continue;
    if (expired || value.isEmpty) {
      result.remove(name);
    } else {
      result[name] = value;
    }
  }
  return result;
}

// ---------------------------------------------------------------------------
// 容错转换 helpers
// ---------------------------------------------------------------------------

Map<String, dynamic> asMap(Object? value) {
  if (value is Map) return value.cast<String, dynamic>();
  return <String, dynamic>{};
}

List<dynamic> asList(Object? value) {
  if (value is List) return value;
  if (value is Map) {
    for (final key in const <String>[
      'list',
      'data',
      'books',
      'items',
      'detail_list',
      'book_shelf_info',
    ]) {
      final v = value[key];
      if (v is List) return v;
    }
  }
  return const <dynamic>[];
}

List<String> stringList(Object? value) {
  if (value == null) return const <String>[];
  if (value is String) {
    return value
        .split(RegExp(r'[,，、;；]'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
  }
  if (value is List) {
    final out = <String>[];
    for (final e in value) {
      if (e == null) continue;
      if (e is Map) {
        final m = e.cast<String, dynamic>();
        final s = firstString(m, <String>[
          'name',
          'tag_name',
          'category_name',
          'title',
        ]);
        if (s.isNotEmpty) out.add(s);
      } else {
        final s = '$e'.trim();
        if (s.isNotEmpty) out.add(s);
      }
    }
    return out;
  }
  return const <String>[];
}

String firstString(
  Map<String, dynamic> map,
  List<String> keys,
) {
  const nestedNameKeys = <String>[
    'name',
    'author_name',
    'user_name',
    'nickname',
    'title',
    'category_name',
  ];
  for (final key in keys) {
    final v = map[key];
    if (v == null) continue;
    if (v is Map) {
      final nested = firstString(
        v.cast<String, dynamic>(),
        nestedNameKeys,
      );
      if (nested.isNotEmpty) return nested;
      continue;
    }
    if (v is List) {
      final joined = stringList(v).join(' / ');
      if (joined.isNotEmpty) return joined;
      continue;
    }
    final s = '$v'.trim();
    if (s.isNotEmpty && s != 'null') return s;
  }
  return '';
}

int asInt(Object? value, [int fallback = 0]) =>
    int.tryParse('${value ?? ''}'.trim()) ?? fallback;

int? asIntOrNull(Object? value) {
  if (value == null) return null;
  if (value is int) return value;
  return int.tryParse('$value'.trim());
}

double asDouble(Object? value) {
  if (value == null) return 0;
  if (value is double) return value;
  if (value is int) return value.toDouble();
  return double.tryParse('$value'.trim()) ?? 0;
}

Map<String, String> stringMap(Object? value) {
  if (value is! Map) return <String, String>{};
  final out = <String, String>{};
  value.forEach((k, v) {
    if (k is String && v != null) out[k] = '$v';
  });
  return out;
}

String categoryName(Map<String, dynamic> m) {
  final direct = firstString(m, <String>[
    'category',
    'category_name',
    'categoryName',
    'genre',
    'complete_category',
  ]);
  if (direct.isNotEmpty) return direct;
  final categoryV2 = m['category_v2'] ?? m['categoryV2'];
  if (categoryV2 is Map) {
    return firstString(categoryV2.cast<String, dynamic>(), <String>[
      'category_name',
      'name',
      'title',
    ]);
  }
  if (categoryV2 is List) {
    return stringList(categoryV2).join(' / ');
  }
  final tags = stringList(m['tags']);
  return tags.isEmpty ? '' : tags.first;
}

String coverOf(Map<String, dynamic> m) {
  final direct = firstString(m, <String>[
    'thumb_url',
    'expand_thumb_url',
    'thumbUrl',
    'cover',
    'cover_url',
    'audio_thumb_url_hd',
    'audio_thumb_url',
  ]);
  if (direct.isNotEmpty) return direct;
  final uri = firstString(m, <String>[
    'thumb_uri',
    'thumbUri',
    'sourceUri',
    'thumb',
    'cover_uri',
  ]);
  if (uri.isEmpty) return '';
  if (uri.startsWith('http://') || uri.startsWith('https://')) return uri;
  return 'https://p6-novel.byteimg.com/origin/$uri';
}

String formatTimestamp(String raw) {
  final seconds = int.tryParse(raw.trim());
  if (seconds == null || seconds <= 0) return raw.trim();
  final ms = seconds > 1000000000000 ? seconds : seconds * 1000;
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  String two(int v) => v.toString().padLeft(2, '0');
  return '${d.year}-${two(d.month)}-${two(d.day)}';
}

extension on String {
  String ifEmpty(String fallback) => trim().isEmpty ? fallback : this;
}

extension _FirstOrNull<E> on List<E> {
  E? get firstOrNull => isEmpty ? null : first;
}
