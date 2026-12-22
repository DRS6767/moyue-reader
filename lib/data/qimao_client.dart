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

const String kQimaoSourceUrl = 'https://www.qimao.com';
const String kQimaoSourceName = '七猫免费小说';

final RegExp _kQmTagRe = RegExp(r'<[^>]{1,40}>');
final RegExp _kQmBookPathRe = RegExp(r'/book/(\d+)');
final RegExp _kQmChapterPathRe = RegExp(r'/chapter/(\d+)/(\d+)');
final RegExp _kQmTagSepRe = RegExp(r'[,，]');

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

  Future<Map<String, dynamic>> search(String keyword) =>
      _get('$_apiBc/search/v1/words', <String, String>{
        'extend': '',
        'tab': '0',
        'gender': '0',
        'refresh_state': '8',
        'page': '1',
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
    final code = root['code'];
    if (code != null && code != 0 && code != '0') {
      throw Exception('七猫接口错误 ${root['code']}: ${root['message'] ?? ''}');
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

  Future<List<Book>> search(String keyword) async {
    final data = await client.search(keyword);
    final raw = data['books'];
    if (raw is! List) return const [];
    final out = <Book>[];
    for (final e in raw) {
      if (e is! Map) continue;
      final m = e.cast<String, dynamic>();
      final id = _str(m['id']);
      final name = _str(m['original_title']);
      if (id.isEmpty || name.isEmpty) continue;
      final tags = _tagText(m);
      out.add(
        Book(
          name: name,
          author: _str(m['original_author']),
          coverUrl: _str(m['image_link']),
          intro: _str(m['intro']),
          kind: _str(m['category2_name']).ifEmpty(tags.split(',').first),
          lastChapter: _str(m['latest_chapter_title']),
          updateTime: formatTime(m['update_time']),
          status: _status(m['is_over']),
          wordCount: _str(m['words_num']),
          rating: _str(m['score']),
          tags: tags,
          bookUrl: '$sourceUrl/book/$id/',
          sourceUrl: sourceUrl,
          sourceName: sourceName,
        ),
      );
    }
    return out;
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
