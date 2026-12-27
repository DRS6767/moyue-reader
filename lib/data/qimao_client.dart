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

class QimaoClient {
  QimaoClient({http.Client? httpClient}) : _http = httpClient ?? http.Client();

  static const String _signKey = 'd3dGiJc651gSQ8w1';
  static const String _aesKeyHex = '32343263636238323330643730396531';
  static final Uint8List _qmKey = _hexBytes(_aesKeyHex);
  static const String _appVersion = '73720';
  static const String _apiBc = 'https://api-bc.wtzw.com';
  static const String _apiKs = 'https://api-ks.wtzw.com';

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

  /// 搜索翻页上限：每页约 10 本，4 页 ≈ 40 本，足够覆盖热门关键词的
  /// 长尾（只取第 1 页 11 本时，App 搜得到但排在第 2 页之后的书会漏掉）。
  static const int searchPages = 4;

  Future<List<Book>> search(String keyword) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return const [];
    final idBook = await _lookupBookById(kw);
    Object? firstError;
    final pages = await Future.wait<Map<String, dynamic>?>(<Future<Map<String, dynamic>?>>[
      for (var page = 1; page <= searchPages; page++)
        client.search(kw, page: page).catchError((Object e) {
          if (page == 1) firstError = e;
          return <String, dynamic>{};
        }).then<Map<String, dynamic>?>((d) => d.isEmpty ? null : d),
    ]);
    final raw = <Map<String, dynamic>>[];
    var okPages = 0;
    for (var i = 0; i < pages.length; i++) {
      final data = pages[i];
      if (data == null) continue;
      okPages++;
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
    if (okPages == 0 && firstError != null) {
      throw firstError!;
    }

    // 去重：同一本书在相邻页可能重复出现（实测 page1 末尾与 page2 首条重叠）。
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
    try {
      final data = await client.detail(id);
      final raw = data['book'];
      if (raw is! Map) return book;
      final m = raw.cast<String, dynamic>();
      final tags = _tagText(m);
      return book.copyWith(
        name: _str(m['title']).ifEmpty(book.name),
        author: _str(m['author']).ifEmpty(book.author),
        coverUrl: _str(m['image_link']).ifEmpty(book.coverUrl),
        intro: _str(m['intro']).ifEmpty(book.intro),
        kind: _str(m['category2_name'])
            .ifEmpty(_str(m['category1_name']))
            .ifEmpty(book.kind),
        lastChapter: _str(m['latest_chapter_title']).ifEmpty(book.lastChapter),
        updateTime: formatTime(m['update_time']).ifEmpty(book.updateTime),
        status: _status(m['is_over']).ifEmpty(book.status),
        wordCount: _str(m['words_num']).ifEmpty(book.wordCount),
        rating: _str(m['score']).ifEmpty(book.rating),
        heat: _str(m['read_cnt_text'])
            .ifEmpty(_str(m['read_count']))
            .ifEmpty(book.heat),
        tags: tags.ifEmpty(book.tags),
      );
    } catch (_) {
      return book;
    }
  }

  Future<List<Chapter>> toc(Book book) async {
    final id = bookIdOf(book);
    if (id.isEmpty) return const [];
    final data = await client.toc(id);
    final raw = data['chapter_lists'];
    if (raw is! List) return const [];
    final chapters = <Chapter>[];
    for (final e in raw) {
      if (e is! Map) continue;
      final m = e.cast<String, dynamic>();
      final cid = _str(m['id']);
      final name = _str(m['title']);
      if (cid.isEmpty || name.isEmpty) continue;
      chapters.add(Chapter(name: name, url: '$sourceUrl/chapter/$id/$cid'));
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
    return chapters;
  }

  Future<List<String>> content(Chapter chapter) async {
    final ids = chapterIdsOf(chapter);
    if (ids.$1.isEmpty || ids.$2.isEmpty) return const [];
    final data = await client.chapterContent(ids.$1, ids.$2);
    return client.decryptContent(_str(data['content']));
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
    for (final key in const ['category1_name', 'category2_name']) {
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
    final n = int.tryParse(v);
    if (n == null || n <= 0) return v;
    final d = DateTime.fromMillisecondsSinceEpoch(n * 1000);
    final mm = '${d.month}'.padLeft(2, '0');
    final dd = '${d.day}'.padLeft(2, '0');
    return '${d.year}-$mm-$dd';
  }

  static String _status(Object? raw) {
    final v = _str(raw).toLowerCase();
    if (v.isEmpty) return '';
    return v == '1' || v == 'true' || v == '完结' ? '完结' : '连载中';
  }

  static String _str(Object? v) => v == null ? '' : '$v'.trim();

  static int _int(Object? v) => int.tryParse(_str(v)) ?? 0;
}

extension _IfEmptyQimao on String {
  String ifEmpty(String fallback) => trim().isEmpty ? fallback : this;
}
