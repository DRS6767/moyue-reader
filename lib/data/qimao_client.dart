/// 七猫免费小说书源：移植自 shing-yu/7mao-novel-downloader v3 的公开接口。
///
/// 链路（已用 `tool/qimao_probe.dart` 实测）：
///   - 搜索 `api-bc.wtzw.com/search/v1/words`
///   - 详情 `api-bc.wtzw.com/api/v4/book/detail`
///   - 目录 `api-ks.wtzw.com/api/v1/chapter/chapter-list`
///   - 正文 `api-ks.wtzw.com/api/v1/chapter/content`
///
/// 请求头与 query 都要 `sign = md5(按键名排序的 k=v 拼接 + 盐)`；
/// 正文是 `base64(iv16 + AES-128-CBC 密文)`，解密后是带 `<br>` 的段落文本。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:http/http.dart' as http;

import 'api_content_native.dart';
import 'fanqie_crypto.dart' show FqBytes;
import 'models.dart';
import 'search_compat.dart';

const String kQimaoSourceUrl = 'https://www.qimao.com';
const String kQimaoSourceName = '七猫免费小说';

final RegExp _kQmTagRe = RegExp(r'<[^>]{1,40}>');
final RegExp _kQmBookPathRe = RegExp(r'/book/(\d+)');
final RegExp _kQmChapterPathRe = RegExp(r'/chapter/(\d+)/(\d+)');
final RegExp _kQmTagSepRe = RegExp(r'[,，]');

/// 七猫业务错误（HTTP 200 也可能在 `errors` 里返回 code/title）。
class QimaoApiException implements Exception {
  const QimaoApiException(this.code, this.title);

  final String code;
  final String title;

  /// 匿名搜索翻页超过约 10 页时服务端返回 `44010102 参数错误`。
  bool get isParamError => code == '44010102';

  @override
  String toString() => '七猫接口错误 $code: $title';
}

/// 把搜索接口带高亮标签 / HTML 实体的 `title` 清成纯文本。
String cleanQimaoTitle(String raw) => cleanSearchText(raw);

/// 七猫 VIP / 付费章节提示：明确告知，不做解密或绕过。
class QimaoChapterLockedException implements Exception {
  const QimaoChapterLockedException([
    this.message = '该章为 VIP / 付费章节，当前版本不提供解锁或绕过，请支持正版阅读。',
  ]);

  final String message;

  @override
  String toString() => message;
}

/// 七猫游客态会话：仅用于匿名游客身份，不代表真实账号登录。
///
/// 接口返回的 JWT 为游客 token；报告与 2026-12-28 实网均确认它不能直接
/// 换取云端书架/进度等业务数据，因此不接入账号体系，也不持久化保存。
class QimaoTouristSession {
  const QimaoTouristSession({required this.uid, required this.token});

  final String uid;
  final String token;

  /// 后续请求若使用该游客态，`Authorization` 放裸 JWT（不带 `Bearer `）。
  Map<String, String> get authHeaders => <String, String>{
    'Authorization': token,
  };
}

/// 七猫网页目录里的一章（含 `is_vip` 标记）。
class QimaoWebChapter {
  const QimaoWebChapter({
    required this.id,
    required this.title,
    this.isVip = false,
    this.sort = 0,
  });

  final String id;
  final String title;
  final bool isVip;
  final int sort;
}

/// 七猫网页详情简介 + 首章试读。
class QimaoBookIntro {
  const QimaoBookIntro({
    required this.intro,
    required this.firstChapterTitle,
    required this.firstChapterParagraphs,
    this.continueReadUrl = '',
  });

  final String intro;
  final String firstChapterTitle;
  final List<String> firstChapterParagraphs;
  final String continueReadUrl;

  bool get hasPreview => firstChapterParagraphs.isNotEmpty;
}

/// 把七猫网页正文 HTML 转成段落列表：保留分段、去标签与实体。
List<String> cleanQimaoHtmlParagraphs(String html) {
  final raw = html.trim();
  if (raw.isEmpty) return const [];
  if (!raw.contains('<')) {
    return raw
        .split(RegExp(r'\r?\n'))
        .map(cleanSearchText)
        .where((e) => e.isNotEmpty)
        .toList();
  }
  final withBreaks = raw
      .replaceAll(
        RegExp(r'</(?:p|div|h[1-6]|li)\s*>', caseSensitive: false),
        '\n',
      )
      .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n');
  final lines = withBreaks
      .split('\n')
      .map(cleanSearchText)
      .where((e) => e.isNotEmpty)
      .toList();
  if (lines.isNotEmpty) return lines;
  final plain = cleanSearchText(raw);
  return plain.isEmpty ? const [] : <String>[plain];
}

class QimaoClient {
  QimaoClient({http.Client? httpClient}) : _http = httpClient ?? http.Client();

  static const String _signKey = 'd3dGiJc651gSQ8w1';
  static const String _aesKeyHex = '32343263636238323330643730396531';
  static final Uint8List _qmKey = _hexBytes(_aesKeyHex);
  static const String _appVersion = '73720';
  static const String _apiBc = 'https://api-bc.wtzw.com';
  static const String _apiKs = 'https://api-ks.wtzw.com';
  static const String _webBase = 'https://www.qimao.com';
  static const String _webUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
  static const String _touristUrl =
      'https://xiaoshuo.wtzw.com/api/v1/login/tourist';

  final http.Client _http;

  /// 最近一次请求的 URL/状态，供命令行探针排查。
  String lastUrl = '';
  int lastStatus = 0;

  /// 按页搜索（[tab] 0 小说 / 1 听书 / 2 话题）。
  ///
  /// 服务端分页用 `page`，每页约 10~12 条；第 1 页末尾常混一条无 id 的
  /// 广告/推荐卡（`books` 里的 null 槽位），由调用方过滤。
  Future<Map<String, dynamic>> search(
    String keyword, {
    int page = 1,
    String tab = '0',
    String gender = '0',
  }) => _get('$_apiBc/search/v1/words', <String, String>{
    'extend': '',
    'tab': tab,
    'gender': gender,
    'refresh_state': '8',
    'page': '${page < 1 ? 1 : page}',
    'wd': keyword,
    'is_short_story_user': '0',
  }, '00000000');

  Future<Map<String, dynamic>> detail(String bookId) => _get(
    '$_apiBc/api/v4/book/detail',
    <String, String>{'id': bookId, 'imei_ip': '2937357107', 'teeny_mode': '0'},
    bookId,
  );

  Future<Map<String, dynamic>> toc(String bookId) => _get(
    '$_apiKs/api/v1/chapter/chapter-list',
    <String, String>{'chapter_ver': '0', 'id': bookId},
    bookId,
  );

  Future<Map<String, dynamic>> chapterContent(
    String bookId,
    String chapterId,
  ) => _get('$_apiKs/api/v1/chapter/content', <String, String>{
    'id': bookId,
    'chapterId': chapterId,
  }, bookId);

  // ---------------- 书城公开只读接口（匿名签名可用，2026-12-27 实测） ----------------

  static const String _imeiIp = '2937357107';

  /// 搜索热词（`data.list[] = {id, title, type, type_location}`）。
  Future<Map<String, dynamic>> hotWords() => _get(
    '$_apiBc/api/v1/search/hot-word',
    <String, String>{'wd': ''},
    '00000000',
  );

  /// 榜单（`rank_type` 为空时只取榜单类型列表与首榜书籍）。
  ///
  /// [genderTab] 1 男频 / 2 女频 / 3 出版。匿名实测每榜最多 50 本，
  /// `page=2` 与第 1 页重复，因此客户端只取第 1 页。
  Future<Map<String, dynamic>> leaderBoard({
    required String rankType,
    int genderTab = 1,
    String categoryId = '0',
    String categoryType = '0',
  }) => _get('$_apiBc/api/v1/leader-board', <String, String>{
    'rank_type': rankType,
    'category_id': categoryId,
    'category_type': categoryType,
    'tab_type': '$genderTab',
    'imei_ip': _imeiIp,
    'book_privacy': '1',
    'read_preference': '0',
  }, '00000000');

  /// 分类树（`data.category_list[] = {title, list: [{category_id, category_type, title, ...}]}`）。
  Future<Map<String, dynamic>> categoryIndex({int genderTab = 1}) =>
      _get('$_apiBc/api/v5/category/index', <String, String>{
        'gender': '0',
        'category_id': '0',
        'tab_type': '$genderTab',
        'cache_ver': '',
      }, '00000000');

  /// 分类下的书籍（每页 10 本，翻页有效；`meta.total_pages=1000` 是占位值）。
  Future<Map<String, dynamic>> categoryBooks({
    required int genderTab,
    required String categoryId,
    String categoryType = '2',
    int page = 1,
  }) => _get('$_apiBc/api/v5/category/get-list', <String, String>{
    'gender': '$genderTab',
    'need_filters': '0',
    'page': '${page < 1 ? 1 : page}',
    'need_category': '0',
    'words': '-99',
    'sort': '0',
    'over': '-99',
    'imei_ip': _imeiIp,
    'book_privacy': '1',
    'read_preference': '0',
    'book_preference': '1',
    'from': '4',
    'category_id': categoryId,
    'category_type': categoryType,
  }, '00000000');

  // ---------------- 网页端公开只读接口（免签、免登录；2026-12-28 实测） ----------------
  //
  // 只解析公开页面/接口返回的字段；VIP 章只标记与提示，不解密、不绕过。

  /// 网页端搜索：`/api/search/result?keyword=&page=`，每页 15 本。
  Future<Map<String, dynamic>> webSearch(
    String keyword, {
    int page = 1,
  }) => _webGetJson('/api/search/result', <String, String>{
    'keyword': keyword,
    'page': '${page < 1 ? 1 : page}',
  });

  /// 网页端一级分类（`data.category`，含「全部」与 children）与筛选项。
  Future<Map<String, dynamic>> webClassifyOptions() =>
      _webGetJson('/api/classify/select-option', const <String, String>{});

  /// 网页端 HTML 分类页（`/shuku/a-{cat}-{sub}-a-a-a-a-{sort}-{page}/`）。
  Future<String> webClassifyHtml({
    required String categoryId,
    String subId = 'a',
    int page = 1,
    String sort = 'click',
  }) {
    final cat = categoryId.trim().isEmpty ? 'a' : categoryId.trim();
    final sub = subId.trim().isEmpty ? 'a' : subId.trim();
    final p = page < 1 ? 1 : page;
    final s = sort.trim().isEmpty ? 'click' : sort.trim();
    return _webGetText('/shuku/a-$cat-$sub-a-a-a-a-$s-$p/');
  }

  /// 网页端书籍主信息（评分、分类、字数、最新章、目录数等）。
  Future<Map<String, dynamic>> webBookMainInfo(String bookId) =>
      _webGetJson('/api/book-detail/main-info', <String, String>{
        'book_id': bookId,
      });

  /// 网页端简介 + 首章预览（`first_chapter_content` 为 HTML）。
  Future<Map<String, dynamic>> webBookIntro(String bookId) =>
      _webGetJson('/api/book-detail/intro', <String, String>{
        'book_id': bookId,
      });

  /// 网页端相关推荐（`data.list`）。
  Future<Map<String, dynamic>> webBookRecommend(String bookId) =>
      _webGetJson('/api/book-detail/recommend', <String, String>{
        'book_id': bookId,
      });

  /// 网页端完整目录，含 `is_vip` 标记；作为 App 目录的 VIP 标记来源与兜底。
  Future<List<QimaoWebChapter>> webChapterList(String bookId) async {
    final data = await _webGetJson(
      '/qimaoapi/api/book/chapter-list',
      <String, String>{'book_id': bookId},
    );
    final raw = data['chapters'];
    if (raw is! List) return const <QimaoWebChapter>[];
    final out = <QimaoWebChapter>[];
    for (final e in raw.whereType<Map>()) {
      final m = e.cast<String, dynamic>();
      final id = '${m['id'] ?? ''}'.trim();
      final title = '${m['title'] ?? ''}'.trim();
      if (id.isEmpty || title.isEmpty) continue;
      final vip = '${m['is_vip'] ?? ''}'.trim() == '1';
      final sort = int.tryParse('${m['chapter_sort'] ?? ''}') ??
          int.tryParse('${m['index'] ?? ''}') ??
          0;
      out.add(QimaoWebChapter(id: id, title: title, isVip: vip, sort: sort));
    }
    return out;
  }

  /// 网页阅读页免费章正文：解析 `window.__NUXT__` 的 `chapterData`。
  ///
  /// 免费章是 `\u003Cp\u003E...` 转义的 HTML 段落；VIP 章该字段为加密串
  /// （不含 HTML 标签）——只抛 [QimaoChapterLockedException]，绝不解密。
  Future<List<String>> webChapterContent(
    String bookId,
    String chapterId,
  ) async {
    final html = await _webGetText('/shuku/$bookId-$chapterId/');
    final m = RegExp(
      r'''chapterData\s*:\s*"((?:\\.|[^"\\])*)"''',
    ).firstMatch(html);
    if (m == null) {
      throw Exception('七猫网页正文未找到');
    }
    String raw;
    try {
      raw = jsonDecode('"${m.group(1)}"') as String;
    } catch (_) {
      raw = m.group(1) ?? '';
    }
    final text = raw.trim();
    if (text.isEmpty) return const <String>[];
    // 没有 HTML 标签且是长 base64 串 → 加密/受限正文（VIP），不尝试解码。
    if (!text.contains('<') &&
        text.length > 40 &&
        RegExp(r'^[A-Za-z0-9+/=\s]+$').hasMatch(text)) {
      throw const QimaoChapterLockedException();
    }
    return cleanQimaoHtmlParagraphs(text);
  }

  /// 游客态登录（**不是**真实账号登录）：免签拿临时 JWT。
  ///
  /// 只作为公开能力保留；游客 token 不能换取云端书架/进度等业务数据，
  /// 因此不接入账号 UI、不持久化。绝不实现手机号登录签名绕过或 hook。
  Future<QimaoTouristSession?> touristLogin() async {
    final uri = Uri.parse(_touristUrl);
    lastUrl = uri.toString();
    final res = await _http
        .post(
          uri,
          headers: const <String, String>{
            'User-Agent':
                'QimaoNovel/7.57 (Linux; U; Android 13; zh-CN; Pixel 6 '
                'Build/TQ3A.230805.001) okhttp/3.12.0',
            'channel': 'a1',
            'app-version': '75700',
            'application-id': 'com.kmxs.reader',
            'platform': 'android',
            'reg': 'cn',
            'is-white': '0',
            'net-env': '1',
            'Content-Type': 'application/json',
          },
          body: '{}',
        )
        .timeout(const Duration(seconds: 16));
    lastStatus = res.statusCode;
    if (res.statusCode >= 400) {
      throw Exception('七猫游客登录 HTTP ${res.statusCode}');
    }
    final decoded = jsonDecode(utf8.decode(res.bodyBytes));
    if (decoded is! Map) throw Exception('七猫游客登录返回格式异常');
    final root = decoded.cast<String, dynamic>();
    final errors = root['errors'];
    if (errors is Map && errors.isNotEmpty) {
      final err = errors.cast<String, dynamic>();
      throw QimaoApiException(
        '${err['code'] ?? ''}',
        '${err['title'] ?? err['details'] ?? ''}',
      );
    }
    final data = root['data'];
    if (data is! Map) return null;
    final dm = data.cast<String, dynamic>();
    final token = '${dm['token'] ?? ''}'.trim();
    if (token.isEmpty) return null;
    return QimaoTouristSession(
      uid: '${dm['id'] ?? ''}'.trim(),
      token: token,
    );
  }

  Future<Map<String, dynamic>> _webGetJson(
    String path,
    Map<String, String> query,
  ) async {
    final text = await _webGetText(path, query: query, acceptJson: true);
    if (text.trim().isEmpty) return <String, dynamic>{};
    final decoded = jsonDecode(text);
    if (decoded is! Map) throw Exception('七猫网页返回格式异常');
    final root = decoded.cast<String, dynamic>();
    final errors = root['errors'];
    if (errors is Map && errors.isNotEmpty) {
      final err = errors.cast<String, dynamic>();
      throw QimaoApiException(
        '${err['code'] ?? ''}',
        '${err['title'] ?? err['details'] ?? ''}',
      );
    }
    final data = root['data'];
    return data is Map ? data.cast<String, dynamic>() : <String, dynamic>{};
  }

  Future<String> _webGetText(
    String path, {
    Map<String, String>? query,
    bool acceptJson = false,
  }) async {
    var uri = Uri.parse('$_webBase$path');
    if (query != null && query.isNotEmpty) {
      uri = uri.replace(queryParameters: query);
    }
    lastUrl = uri.toString();
    final res = await _http
        .get(
          uri,
          headers: <String, String>{
            'User-Agent': _webUserAgent,
            'Accept': acceptJson
                ? 'application/json, text/plain, */*'
                : 'text/html,application/xhtml+xml,*/*',
            'Referer': 'https://www.qimao.com/',
          },
        )
        .timeout(const Duration(seconds: 16));
    lastStatus = res.statusCode;
    if (res.statusCode >= 400) {
      throw Exception('七猫网页 HTTP ${res.statusCode}');
    }
    return utf8.decode(res.bodyBytes, allowMalformed: true);
  }

  /// 七猫正文：base64 → 前 16 字节 IV + AES-128-CBC 密文。
  List<String> decryptContent(String raw) {
    if (raw.trim().isEmpty) return const [];
    // Rust 原生优先：base64 → AES-128-CBC → 文本清洗 → 分段一次完成；
    // 失败（非法密文/旧 so/非 Android）回落下面 Dart 原路径并保留原异常。
    final fast = nativeQmDecrypt(raw, _qmKey);
    if (fast != null) {
      if (fast.isEmpty) return const [];
      return fast.split('\n');
    }
    final bytes = base64Decode(raw);
    if (bytes.length <= 16 || (bytes.length - 16) % 16 != 0) {
      throw const FormatException('七猫正文密文长度不合法');
    }
    final plain = FqBytes.aesCbcDecrypt(
      Uint8List.sublistView(bytes, 16),
      _qmKey,
      Uint8List.sublistView(bytes, 0, 16),
    );
    var text = utf8
        .decode(plain, allowMalformed: true)
        .replaceAll('\r\n', '\n')
        .replaceAll('<br>', '\n')
        .replaceAll('<br/>', '\n')
        .replaceAll('<br />', '\n')
        .replaceAll('&nbsp;', ' ');
    // 少数章节会带简单 HTML，去掉标签避免正文里出现尖括号。
    text = text.replaceAll(_kQmTagRe, '');
    return text
        .split('\n')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
  }

  Future<Map<String, dynamic>> _get(
    String url,
    Map<String, String> params,
    String bookId,
  ) async {
    final signed = _signParams(params);
    final headers = _headers(bookId);
    final uri = Uri.parse(url).replace(queryParameters: signed);
    lastUrl = uri.toString();
    final res = await _http
        .get(uri, headers: headers)
        .timeout(const Duration(seconds: 16));
    lastStatus = res.statusCode;
    if (res.statusCode >= 400) {
      throw Exception('七猫 HTTP ${res.statusCode}');
    }
    final decoded = jsonDecode(utf8.decode(res.bodyBytes));
    if (decoded is! Map) throw Exception('七猫返回格式异常');
    final root = decoded.cast<String, dynamic>();
    final errors = root['errors'];
    if (errors is Map && errors.isNotEmpty) {
      final err = errors.cast<String, dynamic>();
      throw QimaoApiException(
        '${err['code'] ?? ''}',
        '${err['title'] ?? err['details'] ?? ''}',
      );
    }
    final code = root['code'];
    if (code != null && code != 0 && code != '0') {
      throw QimaoApiException(
        '$code',
        '${root['message'] ?? root['msg'] ?? ''}',
      );
    }
    final data = root['data'];
    return data is Map ? data.cast<String, dynamic>() : <String, dynamic>{};
  }

  static Map<String, String> _signParams(Map<String, String> params) {
    final keys = params.keys.toList()..sort();
    final raw = keys.map((k) => '$k=${params[k]}').join() + _signKey;
    return <String, String>{
      ...params,
      'sign': crypto.md5.convert(utf8.encode(raw)).toString(),
    };
  }

  static Map<String, String> _headers(String bookId) {
    final headers = <String, String>{
      'AUTHORIZATION': '',
      'app-version': _appVersion,
      'application-id': 'com.****.reader',
      'channel': 'unknown',
      'net-env': '1',
      'platform': 'android',
      'qm-params': '',
      'reg': '0',
    };
    final keys = headers.keys.toList()..sort();
    final raw = keys.map((k) => '$k=${headers[k]}').join() + _signKey;
    headers['sign'] = crypto.md5.convert(utf8.encode(raw)).toString();
    headers['User-Agent'] = 'okhttp/3.12.0';
    return headers;
  }

  static Uint8List _hexBytes(String hex) => Uint8List.fromList(<int>[
    for (var i = 0; i + 1 < hex.length; i += 2)
      int.parse(hex.substring(i, i + 2), radix: 16),
  ]);
}

/// 七猫书源：包装成 SourceRepo 能识别的内置源。
class QimaoRepository {
  QimaoRepository(this.client);

  final QimaoClient client;

  static const String sourceUrl = kQimaoSourceUrl;
  static const String sourceName = kQimaoSourceName;

  BookSource bookSource() => BookSource(
    name: sourceName,
    url: sourceUrl,
    group: '内置',
    comment: '公开 App 接口；签名 + 正文 AES 解密，免登录',
    enabled: true,
    searchUrl: '$sourceUrl/search?keyword={{key}}',
    ruleSearch: const <String, String>{
      'bookList': r'$.data.books',
      'name': 'original_title',
      'bookUrl': 'id',
    },
    ruleBookInfo: const <String, String>{'name': 'title', 'author': 'author'},
    ruleToc: const <String, String>{
      'chapterList': r'$.data.chapter_lists',
      'chapterName': 'title',
      'chapterUrl': 'id',
    },
    ruleContent: const <String, String>{'content': 'content'},
  );

  /// 搜索翻页上限：App 每页约 10 本（4 页 ≈ 40 本），网页每页 15 本
  /// （3 页 ≈ 45 本），两路并发合并去重，覆盖更深的长尾结果。
  static const int searchPages = 4;
  static const int webSearchPages = 3;

  Future<List<Book>> search(String keyword) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return const [];
    final idBook = await _lookupBookById(kw);
    Object? firstError;
    final appFuture = Future.wait<Map<String, dynamic>?>(
      <Future<Map<String, dynamic>?>>[
        for (var page = 1; page <= searchPages; page++)
          client.search(kw, page: page).catchError((Object e) {
            if (page == 1) firstError = e;
            return <String, dynamic>{};
          }).then<Map<String, dynamic>?>((d) => d.isEmpty ? null : d),
      ],
    );
    final webFuture = Future.wait<Map<String, dynamic>?>(
      <Future<Map<String, dynamic>?>>[
        for (var page = 1; page <= webSearchPages; page++)
          client.webSearch(kw, page: page).catchError((Object _) {
            return <String, dynamic>{};
          }).then<Map<String, dynamic>?>((d) => d.isEmpty ? null : d),
      ],
    );
    final appPages = await appFuture;
    final webPages = await webFuture;

    final raw = <Map<String, dynamic>>[];
    var appOkPages = 0;
    for (final data in appPages) {
      if (data == null) continue;
      appOkPages++;
      final books = data['books'];
      if (books is! List) continue;
      for (final e in books) {
        if (e is! Map) continue;
        final m = e.cast<String, dynamic>();
        // 广告 / 推荐 / 听书卡片（听书用 album_id）不进入小说结果。
        final id = _str(m['id']);
        if (id.isEmpty) continue;
        if (_str(m['is_audio']) == '1' || _str(m['data_type']) == 'album') {
          continue;
        }
        raw.add(m);
      }
      // 第 1 页失败但后几页成功时继续合并；全部失败才把错误抛回源层。
    }

    var webOkPages = 0;
    for (final data in webPages) {
      if (data == null) continue;
      webOkPages++;
      final list = data['search_list'];
      if (list is! List) continue;
      for (final e in list) {
        if (e is! Map) continue;
        final m = _normalizeWebSearchItem(e.cast<String, dynamic>());
        if (_str(m['id']).isEmpty) continue;
        raw.add(m);
      }
    }
    if (appOkPages == 0 && webOkPages == 0 && firstError != null) {
      throw firstError!;
    }

    // 去重：同一本书在相邻页或 App/网页两路间可能重复（以先出现的 App 为准）。
    final seen = <String>{};
    final dedup = <Map<String, dynamic>>[];
    for (final m in raw) {
      if (seen.add(_str(m['id']))) dedup.add(m);
    }

    // 精确书名/别名 > 作者精确 > 前缀 > 包含 > 其他；同档保持服务端相关性顺序。
    int bucket(Map<String, dynamic> m) {
      final name = _str(m['original_title'])
          .ifEmpty(cleanQimaoTitle(_str(m['title'])));
      final author = _str(m['original_author'])
          .ifEmpty(cleanSearchAuthor(_str(m['author'])));
      return searchMatchRank(
        kw,
        title: name,
        author: author,
        aliases: _aliasesOf(m, name),
      );
    }

    final indexed = dedup.asMap().entries.toList();
    indexed.sort((a, b) {
      final c = bucket(a.value).compareTo(bucket(b.value));
      return c != 0 ? c : a.key.compareTo(b.key);
    });

    final out = <Book>[];
    final directId = idBook == null ? '' : bookIdOf(idBook);
    if (idBook != null) out.add(idBook);
    for (final e in indexed) {
      if (directId.isNotEmpty && _str(e.value['id']) == directId) continue;
      final b = _bookFromSearchItem(e.value);
      if (b != null) out.add(b);
    }
    // 统一收口：清高亮/实体、别名精确命中时展示原名、作者名匹配标注、去重。
    return prepareSearchBooks(out, kw);
  }

  /// 网页搜索条目结构归一化为 App 搜索字段（`book_id`→`id` 等）。
  static Map<String, dynamic> _normalizeWebSearchItem(Map<String, dynamic> m) {
    final id = _str(m['book_id']).ifEmpty(_str(m['id']));
    final overTxt = _str(m['is_over_txt']);
    final isOver = overTxt.contains('完结')
        ? '1'
        : (overTxt.isNotEmpty ? '0' : '');
    return <String, dynamic>{
      ...m,
      'id': id,
      'original_title': _str(m['title']),
      'original_author': _str(m['author']),
      'is_over': isOver,
      'update_time': _str(m['update_time']),
      'words_num': _str(m['words_num']),
    };
  }

  /// 纯数字书号直查详情：不改名/被搜索排序压下去时也能找到。
  Future<Book?> _lookupBookById(String keyword) async {
    if (!RegExp(r'^\d{3,12}$').hasMatch(keyword)) return null;
    try {
      final data = await client.detail(keyword);
      final raw = data['book'];
      if (raw is! Map) return null;
      final m = raw.cast<String, dynamic>();
      // 详情字段名与搜索不同（title/author，无 original_*），统一成搜索结构。
      final normalized = <String, dynamic>{
        ...m,
        'original_title': _str(m['title']),
        'original_author': _str(m['author']),
        'id': _str(m['id']).ifEmpty(keyword),
      };
      return _bookFromSearchItem(normalized);
    } catch (_) {
      return null;
    }
  }

  Book? _bookFromSearchItem(Map<String, dynamic> m) {
    final id = _str(m['id']);
    final name = cleanSearchText(
      _str(m['original_title'])
          .ifEmpty(cleanQimaoTitle(_str(m['title']))),
    );
    if (id.isEmpty || name.isEmpty) return null;
    final author = cleanSearchAuthor(
      _str(m['original_author']).ifEmpty(_str(m['author'])),
    );
    final tags = _tagText(m);
    return Book(
      name: name,
      aliases: _aliasesOf(m, name),
      author: author,
      coverUrl: _str(m['image_link']),
      intro: _str(m['intro']),
      kind: _str(
        m['category2_name'],
      ).ifEmpty(_str(m['category2'])).ifEmpty(tags.split(',').first),
      lastChapter: _str(m['latest_chapter_title']),
      updateTime: formatTime(m['update_time']),
      status: _status(m['is_over']),
      wordCount: _str(m['words_num']),
      rating: _str(m['score']),
      tags: tags,
      bookUrl: '$sourceUrl/book/$id/',
      sourceUrl: sourceUrl,
      sourceName: sourceName,
    );
  }

  static List<String> _aliasesOf(Map<String, dynamic> m, String primary) {
    return <String>[
      ...aliasesFromJson(m, primary: primary),
      ...extractAliasesFromText(primary),
      ...extractAliasesFromText(_str(m['intro'])),
    ];
  }

  Future<Book> bookInfo(Book book) async {
    final id = bookIdOf(book);
    if (id.isEmpty) return book;
    Future<Map<String, dynamic>?> safe(
      Future<Map<String, dynamic>> f,
    ) async {
      try {
        return await f;
      } catch (_) {
        return null;
      }
    }

    // App 详情 + 网页主信息 + 网页简介并发；任一路失败仍可用其它路补齐。
    final results = await Future.wait<Map<String, dynamic>?>(<
      Future<Map<String, dynamic>?>
    >[
      safe(client.detail(id)),
      safe(client.webBookMainInfo(id)),
      safe(client.webBookIntro(id)),
    ]);
    final appRaw = results[0]?['book'];
    final app = appRaw is Map
        ? appRaw.cast<String, dynamic>()
        : <String, dynamic>{};
    final webRaw = results[1]?['book_detail'];
    final web = webRaw is Map
        ? webRaw.cast<String, dynamic>()
        : <String, dynamic>{};
    final introText = _str(results[2]?['intro']);
    final tags = _tagText(app);
    return book.copyWith(
      name: _str(app['title']).ifEmpty(_str(web['title'])).ifEmpty(book.name),
      author: _str(app['author'])
          .ifEmpty(_str(web['author']))
          .ifEmpty(book.author),
      coverUrl: _str(app['image_link'])
          .ifEmpty(_str(web['image_link']))
          .ifEmpty(book.coverUrl),
      intro: _str(app['intro'])
          .ifEmpty(introText)
          .ifEmpty(_str(web['intro']))
          .ifEmpty(book.intro),
      kind: _str(app['category2_name'])
          .ifEmpty(_str(app['category1_name']))
          .ifEmpty(_str(web['category_2_name']))
          .ifEmpty(_str(web['category_1_name']))
          .ifEmpty(book.kind),
      lastChapter: _str(app['latest_chapter_title'])
          .ifEmpty(_str(web['latest_chapter_title']))
          .ifEmpty(book.lastChapter),
      updateTime: formatTime(app['update_time'])
          .ifEmpty(formatTime(web['update_time']))
          .ifEmpty(book.updateTime),
      status: _status(app['is_over'])
          .ifEmpty(_status(web['is_over']))
          .ifEmpty(book.status),
      wordCount: _str(app['words_num'])
          .ifEmpty(_webWordCount(web))
          .ifEmpty(book.wordCount),
      rating: _str(app['score'])
          .ifEmpty(_str(web['score']))
          .ifEmpty(book.rating),
      heat: _str(app['read_cnt_text'])
          .ifEmpty(_str(app['read_count']))
          .ifEmpty(book.heat),
      tags: tags.ifEmpty(_tagText(web)).ifEmpty(book.tags),
    );
  }

  /// 网页端简介 + 首章试读（失败返回 null，不阻塞详情页）。
  Future<QimaoBookIntro?> intro(String bookId) async {
    if (bookId.trim().isEmpty) return null;
    try {
      final data = await client.webBookIntro(bookId.trim());
      final paragraphs = cleanQimaoHtmlParagraphs(
        _str(data['first_chapter_content']),
      );
      final intro = cleanSearchText(_str(data['intro']));
      final title = cleanSearchText(_str(data['first_chapter_title']));
      if (intro.isEmpty && paragraphs.isEmpty) return null;
      return QimaoBookIntro(
        intro: intro,
        firstChapterTitle: title,
        firstChapterParagraphs: paragraphs,
        continueReadUrl: _str(data['continue_read_url']),
      );
    } catch (_) {
      return null;
    }
  }

  /// 网页端相关推荐：按 `book_read_url` 解析书号，映射成统一 [Book]。
  Future<List<Book>> recommend(String bookId) async {
    final id = bookId.trim();
    if (id.isEmpty) return const <Book>[];
    try {
      final data = await client.webBookRecommend(id);
      final list = data['list'];
      if (list is! List) return const <Book>[];
      final out = <Book>[];
      final seen = <String>{};
      for (final e in list.whereType<Map>()) {
        final m = e.cast<String, dynamic>();
        final url = _str(m['book_read_url']);
        final bid =
            RegExp(r'/shuku/(\d+)').firstMatch(url)?.group(1) ??
            RegExp(r'/book/(\d+)').firstMatch(url)?.group(1) ??
            '';
        final name = cleanSearchText(_str(m['title']));
        if (bid.isEmpty || name.isEmpty || bid == id) continue;
        if (!seen.add(bid)) continue;
        out.add(
          Book(
            name: name,
            author: cleanSearchAuthor(_str(m['author'])),
            coverUrl: _str(m['image_link']),
            intro: _str(m['short_comment']),
            bookUrl: '$sourceUrl/book/$bid/',
            sourceUrl: sourceUrl,
            sourceName: sourceName,
          ),
        );
      }
      return out;
    } catch (_) {
      return const <Book>[];
    }
  }

  Future<List<Chapter>> toc(Book book) async {
    final id = bookIdOf(book);
    if (id.isEmpty) return const [];
    Object? appError;
    Future<Map<String, dynamic>?> appFuture = () async {
      try {
        return await client.toc(id);
      } catch (e) {
        appError = e;
        return null;
      }
    }();
    Future<List<QimaoWebChapter>> webFuture = () async {
      try {
        return await client.webChapterList(id);
      } catch (_) {
        return const <QimaoWebChapter>[];
      }
    }();
    final data = await appFuture;
    final web = await webFuture;
    final vipById = <String, bool>{
      for (final c in web) c.id: c.isVip,
    };

    final raw = data?['chapter_lists'];
    final chapters = <Chapter>[];
    if (raw is List) {
      for (final e in raw) {
        if (e is! Map) continue;
        final m = e.cast<String, dynamic>();
        final cid = _str(m['id']);
        final name = _str(m['title']);
        if (cid.isEmpty || name.isEmpty) continue;
        final vip = _isVipValue(m['is_vip']) || (vipById[cid] ?? false);
        chapters.add(
          Chapter(
            name: name,
            url: '$sourceUrl/chapter/$id/$cid',
            isVip: vip,
          ),
        );
      }
      // 接口顺序已经基本正确，但部分书带 chapter_sort，稳一手。
      if (raw.any((e) => e is Map && e['chapter_sort'] != null)) {
        final order = <String, int>{};
        for (final e in raw) {
          if (e is! Map) continue;
          order[_str(e['id'])] = _int(e['chapter_sort']);
        }
        chapters.sort((a, b) {
          final ai = order[_chapterIdOf(a)] ?? 0;
          final bi = order[_chapterIdOf(b)] ?? 0;
          return ai.compareTo(bi);
        });
      }
    }
    if (chapters.isNotEmpty) return chapters;
    if (web.isNotEmpty) {
      final sorted = List<QimaoWebChapter>.from(web);
      if (sorted.any((c) => c.sort > 0)) {
        sorted.sort((a, b) => a.sort.compareTo(b.sort));
      }
      return <Chapter>[
        for (final c in sorted)
          Chapter(
            name: c.title,
            url: '$sourceUrl/chapter/$id/${c.id}',
            isVip: c.isVip,
          ),
      ];
    }
    if (appError != null) throw appError!;
    return const [];
  }

  Future<List<String>> content(Chapter chapter) async {
    // 目录/网页已标记 VIP 的章节：直接优雅提示，不发正文请求、不尝试解密。
    if (chapter.isVip) {
      throw const QimaoChapterLockedException();
    }
    final ids = chapterIdsOf(chapter);
    if (ids.$1.isEmpty || ids.$2.isEmpty) return const [];
    try {
      final data = await client.chapterContent(ids.$1, ids.$2);
      return client.decryptContent(_str(data['content']));
    } on QimaoChapterLockedException {
      rethrow;
    } catch (appError) {
      // App 正文失败时，回退网页阅读页的免费章正文（NUXT chapterData）。
      try {
        final web = await client.webChapterContent(ids.$1, ids.$2);
        if (web.isNotEmpty) return web;
      } on QimaoChapterLockedException {
        rethrow;
      } catch (_) {
        // 网页也失败则保留 App 原错误，避免掩盖主链路。
      }
      rethrow;
    }
  }

  static String bookIdOf(Book book) {
    final m = _kQmBookPathRe.firstMatch(book.bookUrl);
    return m?.group(1) ?? '';
  }

  static (String, String) chapterIdsOf(Chapter chapter) {
    final m = _kQmChapterPathRe.firstMatch(chapter.url);
    if (m != null) return (m.group(1) ?? '', m.group(2) ?? '');
    final u = Uri.tryParse(chapter.url);
    return (
      u?.queryParameters['bookId'] ?? '',
      u?.queryParameters['chapterId'] ?? '',
    );
  }

  static String _chapterIdOf(Chapter chapter) => chapterIdsOf(chapter).$2;

  static String _tagText(Map<String, dynamic> m) {
    final list = m['book_tag_list'];
    final tags = <String>[];
    if (list is List) {
      for (final e in list) {
        if (e is Map) {
          final t = _str(e['title']);
          if (t.isNotEmpty) tags.add(t);
        } else {
          final t = _str(e);
          if (t.isNotEmpty) tags.add(t);
        }
      }
    }
    for (final key in const ['tags', 'ptags', 'tag']) {
      final v = m[key];
      if (v is String && v.trim().isNotEmpty) {
        tags.addAll(v.split(_kQmTagSepRe));
      } else if (v is List) {
        tags.addAll(v.map(_str).where((e) => e.isNotEmpty));
      }
    }
    for (final key in const [
      'category1_name',
      'category2_name',
      'category_1_name',
      'category_2_name',
    ]) {
      final t = _str(m[key]);
      if (t.isNotEmpty) tags.add(t);
    }
    final seen = <String>{};
    return tags
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty && seen.add(e))
        .take(8)
        .join(',');
  }

  static String formatTime(Object? raw) {
    final v = _str(raw);
    if (v.isEmpty) return '';
    final n = int.tryParse(v);
    if (n == null || n <= 0) {
      // 网页接口直接给 `yyyy-MM-dd HH:mm:ss`，统一只展示日期部分。
      final m = RegExp(r'^(\d{4}-\d{2}-\d{2})').firstMatch(v);
      return m?.group(1) ?? v;
    }
    final d = DateTime.fromMillisecondsSinceEpoch(n * 1000);
    final mm = '${d.month}'.padLeft(2, '0');
    final dd = '${d.day}'.padLeft(2, '0');
    return '${d.year}-$mm-$dd';
  }

  static String _status(Object? raw) {
    final v = _str(raw).toLowerCase();
    if (v.isEmpty) return '';
    if (v == '1' || v == 'true' || v == '完结') return '完结';
    return '连载中';
  }

  static bool _isVipValue(Object? raw) {
    final v = _str(raw).toLowerCase();
    return v == '1' || v == 'true';
  }

  static String _webWordCount(Map<String, dynamic> web) {
    final raw = _str(web['words_num']);
    if (raw.isEmpty) return '';
    // 网页主信息与 App 字段单位不同：纯数字按「万字」展示。
    if (RegExp(r'^\d+(?:\.\d+)?$').hasMatch(raw)) return '$raw万字';
    return raw;
  }

  static String _str(Object? v) => v == null ? '' : '$v'.trim();

  static int _int(Object? v) => int.tryParse(_str(v)) ?? 0;
}

extension _IfEmptyQimao on String {
  String ifEmpty(String fallback) => trim().isEmpty ? fallback : this;
}
