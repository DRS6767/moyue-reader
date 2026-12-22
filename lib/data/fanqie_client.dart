/// 番茄小说客户端：把下载器 exe 里的官方接口链路移植成 Dart。
///
/// 关键事实来自 %USERPROFILE%/Downloads/TomatoNovelDownloader.exe（v2.4.15）与
/// 同源开源实现的交叉核对：
///   - 搜索/目录/正文走 api5-normal-sinfonlinec.fqnovel.com 的 reading/* 接口；
///   - 请求要带 X-Argus / X-Ladon / X-Khronos / X-Gorgon / X-Helios / X-Medusa；
///   - 正文内容是 AES-CBC 密文，内容密钥由 /reading/crypt/registerkey 注册；
///   - 匿名设备通过 log.snssdk.com/service/2/device_register/ 获取 install_id。
///
/// 官方签名接口遇到风控会返回 200 + 空 body，因此搜索/目录保留无签名的网页端
/// 回退；正文没有可用的无签名接口，只能走官方签名链路并在失败时抛错。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../core/atomic_io.dart';
import 'fanqie_crypto.dart';
import 'fanqie_sign.dart';
import 'models.dart';
import 'net.dart';

class FanqieEmptyResponse implements Exception {
  const FanqieEmptyResponse();

  @override
  String toString() => '番茄接口返回空响应（通常为风控/限流）';
}

const String kFanqieSourceUrl = 'https://fanqienovel.com';
const String kFanqieSourceName = '番茄小说';

final RegExp _kFqCookieSep = RegExp(r'[;,]');
final RegExp _kFqLineSep = RegExp(r'[\r\n]+');
final RegExp _kFqPageRe = RegExp(r'/page/(\d+)');
final RegExp _kFqReaderPairRe = RegExp(r'/reader/(\d+)/(\d+)');
final RegExp _kFqReaderSingleRe = RegExp(r'/reader/(\d+)');

class FanqieClient {
  FanqieClient({http.Client? httpClient}) : _http = httpClient ?? http.Client();

  static const List<String> _apiOrigins = <String>[
    // openfanqie 实测可用主域名；下载器 exe 里还留有 sinfonlinec 备用域名。
    'https://api5-normal-sinfonlinea.fqnovel.com',
    'https://api5-normal-sinfonlinec.fqnovel.com',
  ];
  static const String _registerOrigin = 'https://log5-applog-lq.fqnovel.com';
  static const String _registerOriginFallback = 'https://log.snssdk.com';
  static const String _aid = '1967';

  final http.Client _http;
  File? _profileFile;
  Map<String, dynamic> _profile = {};
  Future<void>? _registering;
  final Map<int, String> _contentKeys = {};

  /// 最近一次签名的原始请求，供命令行探针/排查使用。
  Map<String, dynamic>? lastSignedRequest;

  /// 最近一次 registerkey 的 data 节点，供命令行探针/排查使用。
  Map<String, dynamic>? lastContentKeyResponse;

  /// 最近一次 reader/full 的 data 节点，供命令行探针/排查使用。
  Map<String, dynamic>? lastReaderFullResponse;

  /// 最近一次 search() 的失败原因，供命令行探针/排查使用；成功时不保证为空。
  final List<String> lastErrors = <String>[];

  Future<void> init(Directory dir) async {
    _profileFile = File('${dir.path}/fanqie_profile.json');
    if (await _profileFile!.exists()) {
      try {
        final decoded = jsonDecode(await _profileFile!.readAsString());
        if (decoded is Map) {
          _profile = decoded.cast<String, dynamic>();
        }
      } catch (_) {
        _profile = {};
      }
    }
    if (_profile.isEmpty) {
      _profile = <String, dynamic>{
        ...FqDevice.newInstallIdentity(),
        'device': FqDevice.resolveDevice(),
        'deviceId': '',
        'installId': '',
        'ttreq': '',
        'storeRegion': '',
        'storeRegionSrc': '',
      };
      await saveProfile();
    } else {
      // 老版本 profile 没落设备指纹，会导致每次签名都换一台「手机」，
      // 签名 GET 可能侥幸通过，但 registerkey 会直接 PARAM_INVALID。
      final dev = _profile['device'];
      _profile['device'] = dev is Map
          ? FqDevice.resolveDevice(dev)
          : FqDevice.resolveDevice();
      await saveProfile();
    }
  }

  Future<void> saveProfile() async {
    final f = _profileFile;
    if (f == null) return;
    // 原子写。原来「先删目标再 rename」在正常路径上就留了一个窗口：删完、
    // rename 之前进程被杀，配置就没了。helper 只在 rename 失败时才降级删。
    await atomicWriteString(f, jsonEncode(_profile));
  }

  bool get _hasGuest {
    final d = '${_profile['deviceId'] ?? ''}';
    final i = '${_profile['installId'] ?? ''}';
    return d.isNotEmpty && d != '0' && i.isNotEmpty && i != '0';
  }

  Map<String, dynamic> get _identity => <String, dynamic>{
    'deviceId': _profile['deviceId'] ?? '',
    'installId': _profile['installId'] ?? '',
    'cdid': _profile['cdid'] ?? '',
    'openudid': _profile['openudid'] ?? '',
    'device': _profile['device'] ?? FqDevice.resolveDevice(),
  };

  String get _cookie {
    final parts = <String>[];
    void add(String k, String v) {
      if (v.isNotEmpty) parts.add('$k=$v');
    }

    add('store-region', '${_profile['storeRegion'] ?? ''}');
    add('store-region-src', '${_profile['storeRegionSrc'] ?? ''}');
    add('install_id', '${_profile['installId'] ?? ''}');
    add('ttreq', '${_profile['ttreq'] ?? ''}');
    return parts.join('; ');
  }

  Map<String, String> _baseHeaders() => <String, String>{
    'User-Agent': FqDevice.userAgent(_identity),
    'x-ss-dp': _aid,
    'lc': '101',
    'Cookie': _cookie,
    'Accept-Encoding': 'gzip',
  };

  Future<void> ensureGuest() async {
    if (_hasGuest) return;
    final running = _registering;
    if (running != null) return running;
    _registering = _register().whenComplete(() => _registering = null);
    return _registering!;
  }

  Future<void> _register() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final body = FqRegister.buildBody(_profile, now);
    final query = FqBytes.encodeQuery(<List<String>>[
      <String>['req_id', '${_profile['reqId'] ?? ''}'],
      <String>['tt_data', 'a'],
    ]);
    final headers = <String, String>{
      'User-Agent': FqDevice.userAgent(_identity),
      'Content-Type': 'application/octet-stream;tt-data=a',
      'log-encode-type': 'gzip',
      'sdk-version': '2',
      'passport-sdk-version': '5051452',
      'x-vc-bdturing-sdk-version': '4.0.3.cn',
      'x-ss-dp': _aid,
      'X-SS-STUB': FqRegister.contentMd5(body),
    };
    Object? last;
    for (final origin in <String>[_registerOrigin, _registerOriginFallback]) {
      try {
        final resp = await _sendBytes(
          '$origin/service/2/device_register/?$query',
          method: 'POST',
          headers: headers,
          body: body,
        );
        final root = _decodeJson(resp.bodyBytes);
        _applyCookies(resp.headers['set-cookie'] ?? '');
        final deviceId = _firstString(root, <String>[
          'device_id_str',
          'device_id',
        ]);
        final installId = _firstString(root, <String>[
          'install_id_str',
          'install_id',
        ]);
        if (deviceId.isEmpty ||
            deviceId == '0' ||
            installId.isEmpty ||
            installId == '0') {
          throw StateError('匿名注册未返回 device_id/install_id');
        }
        _profile['deviceId'] = deviceId;
        _profile['installId'] = installId;
        await saveProfile();
        return;
      } catch (e) {
        last = e;
      }
    }
    throw StateError('番茄设备注册失败: $last');
  }

  void _applyCookies(String raw) {
    for (final part in raw.split(_kFqCookieSep)) {
      final i = part.indexOf('=');
      if (i <= 0) continue;
      final k = part.substring(0, i).trim().toLowerCase();
      final v = part.substring(i + 1).trim();
      switch (k) {
        case 'ttreq':
          _profile['ttreq'] = v;
          break;
        case 'store-region':
          _profile['storeRegion'] = v;
          break;
        case 'store-region-src':
          _profile['storeRegionSrc'] = v;
          break;
      }
    }
  }

  Future<http.Response> _sendBytes(
    String url, {
    required String method,
    required Map<String, String> headers,
    List<int>? body,
  }) async {
    final req = http.Request(method, Uri.parse(url));
    req.headers.addAll(headers);
    if (body != null) req.bodyBytes = body;
    final streamed = await _http.send(req).timeout(const Duration(seconds: 20));
    return await http.Response.fromStream(
      streamed,
    ).timeout(const Duration(seconds: 20));
  }

  Uint8List _decodeBody(List<int> bytes) {
    final b = Uint8List.fromList(bytes);
    if (b.length >= 2 && b[0] == 0x1f && b[1] == 0x8b) {
      try {
        return FqBytes.gzipDecode(b);
      } catch (_) {}
    }
    return b;
  }

  Map<String, dynamic> _decodeJson(List<int> bytes) {
    final t = utf8.decode(_decodeBody(bytes), allowMalformed: true).trim();
    if (t.isEmpty) throw const FanqieEmptyResponse();
    final v = jsonDecode(t);
    if (v is! Map) throw StateError('番茄接口返回格式错误');
    return v.cast<String, dynamic>();
  }

  /// 风控命中时番茄会返回 200 + 空 body。匿名设备换一套身份即可恢复，
  /// 代价只是丢掉本机的内容密钥缓存（下次重新 registerkey）。
  Future<void> rotateDevice() async {
    _contentKeys.clear();
    _profile = <String, dynamic>{
      ...FqDevice.newInstallIdentity(),
      'device': FqDevice.resolveDevice(),
      'deviceId': '',
      'installId': '',
      'ttreq': '',
      'storeRegion': '',
      'storeRegionSrc': '',
    };
    _registering = null;
    await saveProfile();
    await ensureGuest();
  }

  Future<Map<String, dynamic>> _signedJson(
    String path,
    List<List<String>> extraPairs, {
    List<int>? body,
    String Function(FqSignedRequest signed)? buildUrl,
  }) async {
    Future<Map<String, dynamic>> perform() async {
      await ensureGuest();
      final ticket = DateTime.now().millisecondsSinceEpoch;
      final pairs = <List<String>>[
        ...FqDevice.queryPairs(_identity),
        ...extraPairs,
      ];
      FqSignedRequest signed;
      if (body == null) {
        signed = FqSign.get(
          pairs,
          nowMillis: ticket,
          deviceId: '${_profile['deviceId']}',
          versionName: kFanqieVersionName,
        );
      } else {
        signed = FqSign.post(
          path,
          pairs,
          body,
          nowMillis: ticket,
          deviceId: '${_profile['deviceId']}',
          versionName: kFanqieVersionName,
        );
      }
      final headers = <String, String>{
        ..._baseHeaders(),
        ...signed.headers,
        'x-reading-request': FqDevice.readingRequestId(
          ticket,
          DateTime.now().microsecondsSinceEpoch & 0x7fffffff,
        ),
        // JS 客户端会把所有空 header 删掉；尤其 `x-tt-dt: ` 发上去会被网关
        // 判成异常参数，表现为 registerkey 返回 PARAM_INVALID。
      }..removeWhere((_, value) => value.isEmpty);
      Map<String, dynamic>? root;
      Object? lastError;
      var sawEmpty = false;
      for (final origin in _apiOrigins) {
        final url = buildUrl?.call(signed) ?? '$origin$path?${signed.query}';
        lastSignedRequest = <String, dynamic>{
          'url': url,
          'method': body == null ? 'GET' : 'POST',
          'headers': headers,
          'body': body,
        };
        try {
          final resp = await _sendBytes(
            url,
            method: body == null ? 'GET' : 'POST',
            headers: headers,
            body: body,
          );
          if (resp.statusCode < 200 || resp.statusCode >= 300) {
            throw StateError('番茄接口 HTTP ${resp.statusCode}');
          }
          final decoded = _decodeJson(resp.bodyBytes);
          final c = _firstString(decoded, <String>['code']);
          if (c.isNotEmpty && c != '0') {
            throw StateError(
              '番茄接口错误 ${_firstString(decoded, <String>['message', 'msg'])} ($c)',
            );
          }
          root = decoded;
          break;
        } on FanqieEmptyResponse {
          sawEmpty = true;
        } catch (e) {
          lastError = e;
        }
      }
      if (sawEmpty) throw const FanqieEmptyResponse();
      if (root == null) throw StateError('番茄签名接口失败: $lastError');
      final data = root['data'];
      return data is Map ? data.cast<String, dynamic>() : root;
    }

    try {
      return await perform();
    } on FanqieEmptyResponse {
      lastErrors.add('官方接口风控空响应，已更换匿名设备重试');
      await rotateDevice();
      return await perform();
    }
  }

  Future<Map<String, dynamic>> _signedGet(
    String path,
    List<List<String>> pairs,
  ) => _signedJson(path, pairs);

  Future<Map<String, dynamic>> _unsignedJson(
    String url, {
    Map<String, String>? headers,
  }) async {
    final h = <String, String>{
      'User-Agent': FqDevice.userAgent(_identity),
      'Accept': 'application/json, text/plain, */*',
      'Accept-Encoding': 'identity',
      'Referer': kFanqieSourceUrl,
      ...?headers,
    };
    final resp = await _sendBytes(url, method: 'GET', headers: h);
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw StateError('番茄网页接口 HTTP ${resp.statusCode}');
    }
    final root = _decodeJson(resp.bodyBytes);
    final code = _firstString(root, <String>['code']);
    if (code.isNotEmpty && code != '0') {
      throw StateError('番茄网页接口返回错误 $code');
    }
    final data = root['data'];
    return data is Map ? data.cast<String, dynamic>() : root;
  }

  Future<List<Map<String, dynamic>>> search(String keyword) async {
    final q = keyword.trim();
    if (q.isEmpty) return const [];
    lastErrors.clear();
    List<Map<String, dynamic>> books = const [];

    // 1) 下载器同款官方签名接口。
    try {
      final data = await _signedGet(
        '/reading/bookapi/search/tab/v',
        <List<String>>[
          <String>['query', q],
          <String>['offset', '0'],
          <String>['count', '20'],
          <String>['tab_type', '3'],
          <String>['search_source', '1'],
          <String>['tab_name', 'feed'],
          <String>['user_is_login', '0'],
        ],
      );
      books = _collectBooks(data['search_tabs']);
    } catch (e) {
      lastErrors.add('签名搜索失败: $e');
    }

    // 2) 官方端风控时，网页搜索端不需要签名。
    if (books.isEmpty) {
      try {
        final data = await _unsignedJson(
          'https://api-lf.fanqiesdk.com/api/novel/channel/homepage/search/search/v1/'
          '?offset=0&aid=1967&q=${Uri.encodeQueryComponent(q)}',
        );
        books = _collectBooks(data['ret_data']);
      } catch (e) {
        lastErrors.add('网页搜索失败: $e');
      }
    }

    final seen = <String>{};
    return books
        .where((b) {
          final id = _firstString(b, <String>['book_id', 'bookId']);
          if (id.isEmpty || !seen.add(id)) return false;
          return true;
        })
        .toList(growable: false);
  }

  Future<Map<String, dynamic>> catalog(String bookId) async {
    try {
      return await _signedGet(
        '/reading/bookapi/directory/all_items/v',
        <List<String>>[
          <String>['book_id', bookId],
          <String>['need_book_info', '1'],
          <String>['tab_type', '0'],
        ],
      );
    } catch (_) {
      return await _unsignedJson(
        'https://fanqienovel.com/api/reader/directory/detail'
        '?bookId=${Uri.encodeQueryComponent(bookId)}',
      );
    }
  }

  Future<List<String>> chapter(String bookId, String itemId) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        var data = await _readerFull(bookId, itemId);
        lastReaderFullResponse = data;
        var version = _asInt(data['key_version']);
        if (_asInt(data['crypt_status']) == 2) {
          // 服务端明确要求换密钥：必须先 registerkey，再重取正文。
          // 旧实现反过来做，第二次 reader/full 仍返回 content="Invalid"。
          _contentKeys.remove(version);
          await _contentKey(version);
          data = await _readerFull(bookId, itemId);
          lastReaderFullResponse = data;
          version = _asInt(data['key_version']);
        }
        final key = await _contentKey(version);
        final plain = FqBookCrypto.decryptChapterContent(
          _firstString(data, <String>['content']),
          key,
          _asInt(data['compress_status']),
        );
        final paragraphs = FqBookCrypto.markupToText(plain);
        if (paragraphs.isNotEmpty) return paragraphs;
        return plain
            .split(_kFqLineSep)
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList(growable: false);
      } on FormatException catch (e) {
        if (attempt == 1) rethrow;
        // 风控除了 200 + 空 body，还会把 content 换成 "Invalid ..." 文本。
        // 换一套匿名身份重试一次，比把错误原文丢给阅读页有用。
        lastErrors.add('正文数据被风控替换（$e），已更换匿名设备重试');
        await rotateDevice();
      }
    }
    throw StateError('unreachable');
  }

  Future<Map<String, dynamic>> _readerFull(String bookId, String itemId) =>
      _signedGet('/reading/reader/full/v', <List<String>>[
        <String>['book_id', bookId],
        <String>['item_id', itemId],
      ]);

  Future<String> _contentKey(int version) async {
    final cached = _contentKeys[version];
    if (cached != null) return cached;
    await ensureGuest();
    final content = FqRegister.buildKeyContent('${_profile['deviceId']}', '0');

    // 服务端把 keyver 当「客户端当前持有的版本」：先传 0 让它分配当前密钥，
    // 只有 0 被拒才回退到具体版本；另外设备参数已由 _signedJson 统一追加，
    // 这里不能再传一遍，否则 query 重复会触发 PARAM_INVALID。
    Future<String> register(int keyver) async {
      final body = utf8.encode(
        jsonEncode(<String, dynamic>{'content': content, 'keyver': keyver}),
      );
      final data = await _signedJson(
        '/reading/crypt/registerkey',
        const <List<String>>[],
        body: body,
      );
      lastContentKeyResponse = data;
      final key = FqRegister.decryptKey(_firstString(data, <String>['key']));
      if (key.isEmpty) throw StateError('registerkey 未返回 key');
      final actualVersion = _asInt(data['keyver']);
      _contentKeys[version] = key;
      _contentKeys[0] = key;
      if (actualVersion > 0) _contentKeys[actualVersion] = key;
      return key;
    }

    try {
      return await register(0);
    } catch (e) {
      if (version == 0) rethrow;
      return await register(version);
    }
  }

  // ---------------- 解析 ----------------

  List<Map<String, dynamic>> _collectBooks(Object? node) {
    final out = <Map<String, dynamic>>[];
    void walk(Object? v) {
      if (v is List) {
        for (final e in v) {
          walk(e);
        }
        return;
      }
      if (v is! Map) return;
      final m = v.cast<String, dynamic>();
      // 网页回退的 ret_data 直接就是书对象；官方接口的 cell 里则套一层
      // book_data。两种形态都要认，否则「搜得到接口、搜不到书」。
      final id = _firstString(m, <String>['book_id', 'bookId', 'bookID']);
      final title = _firstString(m, <String>['title', 'book_name', 'bookName']);
      if (id.isNotEmpty && title.isNotEmpty) out.add(m);
      for (final key in const <String>['book_data', 'bookData', 'ret_data']) {
        walk(m[key]);
      }
      for (final key in const <String>['cell_data', 'cellData', 'data']) {
        walk(m[key]);
      }
    }

    walk(node);
    return out;
  }

  static String _firstString(Map<String, dynamic> m, List<String> keys) {
    for (final k in keys) {
      final v = m[k];
      if (v == null) continue;
      final s = '$v'.trim();
      if (s.isNotEmpty) return s;
    }
    return '';
  }

  static int _asInt(Object? v) => int.tryParse('${v ?? ''}') ?? 0;
}

const String kFanqieVersionName = '6.1.7.32';

/// 番茄小说书源：把客户端包装成 SourceRepo 能识别的内置源。
class FanqieRepository {
  FanqieRepository(this.client);

  final FanqieClient client;

  static const String sourceUrl = kFanqieSourceUrl;
  static const String sourceName = kFanqieSourceName;

  Future<void> init(Directory dir) => client.init(dir);

  BookSource bookSource() => BookSource(
    name: sourceName,
    url: sourceUrl,
    group: '内置',
    comment: '官方签名接口 + 网页端回退；正文 AES 解密',
    enabled: true,
    searchUrl: '$sourceUrl/search?keyword={{key}}',
    ruleSearch: const <String, String>{
      'bookList': r'$.data.ret_data',
      'name': 'title',
      'bookUrl': 'book_id',
    },
    ruleBookInfo: const <String, String>{
      'name': 'bookName',
      'author': 'author',
    },
    ruleToc: const <String, String>{
      'chapterList': r'$.data.chapterListWithVolume[*][*]',
      'chapterName': 'title',
      'chapterUrl': 'itemId',
    },
    ruleContent: const <String, String>{'content': 'result'},
  );

  Future<List<Book>> search(String keyword) async {
    final raw = await client.search(keyword);
    return [
      for (final b in raw)
        Book(
          name: _string(b, <String>['title', 'book_name', 'bookName']),
          author: _string(b, <String>['author', 'author_name']),
          coverUrl: _string(b, <String>['thumb_url', 'expand_thumb_url']),
          intro: _string(b, <String>['book_abstract_v2', 'abstract']),
          kind: _string(b, <String>['category', 'pure_category_tags']),
          status: _status(_string(b, <String>['creation_status'])),
          wordCount: _string(b, <String>['word_number', 'wordCount']),
          rating: _string(b, <String>['score']),
          heat: _string(b, <String>['read_cnt_text', 'sub_info']),
          tags: _string(b, <String>['tags', 'pure_category_tags']),
          updateTime: _date(_string(b, <String>['last_publish_time'])),
          lastChapter: _string(b, <String>['last_chapter_title']),
          bookUrl: '$sourceUrl/page/${_string(b, <String>['book_id'])}',
          sourceUrl: sourceUrl,
          sourceName: sourceName,
        ),
    ].where((b) => b.name.isNotEmpty && _bookIdOf(b).isNotEmpty).toList();
  }

  /// 官方榜单。榜单页的 `book_list` 未签名、无风控，但站点给书名插了
  /// 自定义字体混淆字符，不能直接展示；逐本开书籍页取 [page] 里的可读信息。
  ///
  /// [boards] 是 `性别_榜型_分类`：1 男频 / 0 女频，1 新书榜 / 2 阅读榜。
  Future<List<Book>> ranking({
    List<String> boards = const ['1_1_261', '1_1_1140', '1_1_1141', '1_1_257'],
    int perBoard = 12,
    int limit = 48,
  }) async {
    final sliced = <Map<String, dynamic>>[];
    final seenIds = <String>{};
    for (final b in boards) {
      try {
        final r = await Net.get(
          'https://fanqienovel.com/rank/$b',
          headers: {
            'User-Agent':
                'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
                'AppleWebKit/537.36 (KHTML, like Gecko) '
                'Chrome/125.0.0.0 Safari/537.36',
            'Referer': 'https://fanqienovel.com/',
          },
          timeout: const Duration(seconds: 15),
        );
        final list = _jsonArrayAt(r.body, '"book_list":[');
        if (list != null) {
          var taken = 0;
          for (final e in list.whereType<Map>()) {
            if (taken >= perBoard) break;
            final m = e.cast<String, dynamic>();
            final id = '${m['bookId'] ?? ''}';
            if (id.isEmpty || !seenIds.add(id)) continue;
            sliced.add(m);
            taken++;
          }
        }
      } catch (_) {}
    }
    final out = <Book>[];
    for (var i = 0; i < sliced.length; i += 6) {
      if (out.length >= limit) break;
      final batch = sliced.sublist(
        i,
        i + 6 > sliced.length ? sliced.length : i + 6,
      );
      final got = await Future.wait(batch.map(_bookFromRank));
      for (final b in got) {
        if (b != null) out.add(b);
      }
    }
    return out.take(limit).toList();
  }

  static final RegExp _privateGlyph = RegExp(r'[\uE000-\uF8FF]');

  Future<Book?> _bookFromRank(Map<String, dynamic> m) async {
    final id = '${m['bookId'] ?? ''}';
    if (id.isEmpty) return null;
    final cover = '${m['thumbUri'] ?? ''}';
    final readCount = int.tryParse('${m['readCount'] ?? 0}') ?? 0;
    final rankPos = int.tryParse('${m['currentPos'] ?? 0}') ?? 0;
    final words = int.tryParse('${m['wordNumber'] ?? 0}') ?? 0;
    final updated = int.tryParse('${m['lastChapterUpdateTime'] ?? 0}') ?? 0;
    try {
      final r = await Net.get(
        'https://fanqienovel.com/page/$id',
        headers: {
          'User-Agent':
              'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
              'AppleWebKit/537.36 (KHTML, like Gecko) '
              'Chrome/125.0.0.0 Safari/537.36',
          'Referer': 'https://fanqienovel.com/rank/',
        },
        timeout: const Duration(seconds: 15),
      );
      final page = _jsonObjectAt(r.body, '"page":{');
      if (page == null) return null;
      final name = '${page['bookName'] ?? ''}'.trim();
      if (name.isEmpty || _privateGlyph.hasMatch(name)) return null;
      final author = '${page['author'] ?? ''}'.trim();
      var kind = '';
      final cats = page['categoryV2'];
      if (cats is String) {
        try {
          final arr = jsonDecode(cats);
          if (arr is List && arr.isNotEmpty && arr.first is Map) {
            kind = '${(arr.first as Map)['Name'] ?? ''}';
          }
        } catch (_) {}
      }
      final heat = readCount > 0
          ? '${(readCount / 10000).toStringAsFixed(1)}万在读'
          : rankPos > 0
          ? '新书榜第$rankPos名'
          : '';
      return Book(
        name: name,
        author: author,
        coverUrl: cover,
        kind: kind,
        lastChapter: '${m['lastChapterTitle'] ?? ''}'.trim(),
        wordCount: words > 0 ? '${(words / 10000).toStringAsFixed(0)}万字' : '',
        heat: heat,
        updateTime: updated > 0
            ? DateTime.fromMillisecondsSinceEpoch(
                updated * 1000,
                isUtc: true,
              ).toLocal().toString().substring(0, 10)
            : '',
        bookUrl: '$sourceUrl/page/$id',
        sourceUrl: sourceUrl,
        sourceName: sourceName,
      );
    } catch (_) {
      return null;
    }
  }

  /// 从 HTML 里截出 `"book_list":[...]` 这段 JSON 数组。
  static List<dynamic>? _jsonArrayAt(String html, String marker) {
    final at = html.indexOf(marker);
    if (at < 0) return null;
    final start = html.indexOf('[', at);
    if (start < 0) return null;
    final chunk = _balanced(html, start, '[', ']');
    if (chunk == null) return null;
    try {
      final v = jsonDecode(chunk);
      return v is List ? v : null;
    } catch (_) {
      return null;
    }
  }

  /// 从 HTML 里截出 `"page":{...}` 这段 JSON 对象。
  static Map<String, dynamic>? _jsonObjectAt(String html, String marker) {
    final at = html.indexOf(marker);
    if (at < 0) return null;
    final start = html.indexOf('{', at);
    if (start < 0) return null;
    final chunk = _balanced(html, start, '{', '}');
    if (chunk == null) return null;
    try {
      final v = jsonDecode(chunk);
      return v is Map ? v.cast<String, dynamic>() : null;
    } catch (_) {
      return null;
    }
  }

  /// 括号配平，跳过字符串里的括号与转义。
  static String? _balanced(String s, int start, String open, String close) {
    var depth = 0;
    var inStr = false;
    var esc = false;
    for (var i = start; i < s.length; i++) {
      final ch = s[i];
      if (inStr) {
        if (esc) {
          esc = false;
        } else if (ch == r'\') {
          esc = true;
        } else if (ch == '"') {
          inStr = false;
        }
        continue;
      }
      if (ch == '"') {
        inStr = true;
      } else if (ch == open) {
        depth++;
      } else if (ch == close) {
        depth--;
        if (depth == 0) return s.substring(start, i + 1);
      }
    }
    return null;
  }

  Future<Book> bookInfo(Book book) async {
    final id = _bookIdOf(book);
    if (id.isEmpty) return book;
    try {
      final data = await client.catalog(id);
      final info = data['book_info'];
      if (info is! Map) return book;
      final m = info.cast<String, dynamic>();
      return book.copyWith(
        name: _string(m, <String>[
          'book_name',
          'title',
          'name',
        ]).ifEmpty(book.name),
        author: _string(m, <String>[
          'author',
          'author_name',
        ]).ifEmpty(book.author),
        coverUrl: _string(m, <String>[
          'thumb_url',
          'expand_thumb_url',
        ]).ifEmpty(book.coverUrl),
        intro: _string(m, <String>[
          'book_abstract_v2',
          'abstract',
        ]).ifEmpty(book.intro),
        kind: _string(m, <String>['category']).ifEmpty(book.kind),
        wordCount: _string(m, <String>['word_number']).ifEmpty(book.wordCount),
        rating: _string(m, <String>['score']).ifEmpty(book.rating),
        heat: _string(m, <String>[
          'read_cnt_text',
          'sub_info',
        ]).ifEmpty(book.heat),
        tags: _string(m, <String>[
          'tags',
          'pure_category_tags',
        ]).ifEmpty(book.tags),
        status: _status(_string(m, <String>['creation_status']))
            .ifEmpty(book.status),
        updateTime: _date(
          _string(m, <String>['last_chapter_update_time', 'last_publish_time']),
        ).ifEmpty(book.updateTime),
        lastChapter: _string(m, <String>[
          'last_chapter_title',
        ]).ifEmpty(book.lastChapter),
      );
    } catch (_) {
      return book;
    }
  }

  Future<List<Chapter>> toc(Book book) async {
    final id = _bookIdOf(book);
    if (id.isEmpty) return const [];
    final data = await client.catalog(id);
    final out = <Chapter>[];
    final seen = <String>{};

    void add(Object? item, [String volume = '']) {
      if (item is! Map) return;
      final m = item.cast<String, dynamic>();
      final itemId = _string(m, <String>['item_id', 'itemId', 'itemID']);
      final name = _string(m, <String>['title', 'chapter_title']);
      if (itemId.isEmpty || name.isEmpty || !seen.add(itemId)) return;
      out.add(
        Chapter(
          name: name,
          url: '$sourceUrl/reader/$itemId?book_id=$id',
          volume: volume,
        ),
      );
    }

    final items = data['item_data_list'];
    if (items is List) {
      for (final e in items) {
        add(
          e,
          _string(
            e is Map ? e.cast<String, dynamic>() : <String, dynamic>{},
            <String>['volume_name'],
          ),
        );
      }
    }
    if (out.isEmpty) {
      final volumes = data['chapterListWithVolume'];
      if (volumes is List) {
        for (final v in volumes) {
          if (v is! List) continue;
          for (final e in v) {
            add(
              e,
              _string(
                e is Map ? e.cast<String, dynamic>() : <String, dynamic>{},
                <String>['volume_name'],
              ),
            );
          }
        }
      }
    }
    return out;
  }

  Future<List<String>> content(Chapter chapter) =>
      client.chapter(_bookIdFromChapter(chapter), _itemIdFromChapter(chapter));

  static String _bookIdOf(Book book) {
    final m = _kFqPageRe.firstMatch(book.bookUrl);
    if (m != null) return m.group(1) ?? '';
    final u = Uri.tryParse(book.bookUrl);
    return u?.queryParameters['book_id'] ?? '';
  }

  static String _bookIdFromChapter(Chapter chapter) {
    final u = Uri.tryParse(chapter.url);
    final q = u?.queryParameters['book_id'];
    if (q != null && q.isNotEmpty) return q;
    final m = _kFqReaderPairRe.firstMatch(chapter.url);
    return m?.group(1) ?? '';
  }

  static String _itemIdFromChapter(Chapter chapter) {
    final u = Uri.tryParse(chapter.url);
    if (u != null) {
      final q = u.queryParameters['item_id'];
      if (q != null && q.isNotEmpty) return q;
      final segs = u.pathSegments;
      final i = segs.indexOf('reader');
      // 当前格式：/reader/<itemId>?book_id=<bookId>
      if (i >= 0 && i + 1 < segs.length && segs[i + 1].isNotEmpty) {
        return segs[i + 1];
      }
    }
    // 兼容旧格式：/reader/<bookId>/<itemId>
    final m = _kFqReaderPairRe.firstMatch(chapter.url);
    if (m != null) return m.group(2) ?? '';
    final single = _kFqReaderSingleRe.firstMatch(chapter.url);
    return single?.group(1) ?? '';
  }

  static String _string(Map<String, dynamic> m, List<String> keys) =>
      FanqieClient._firstString(m, keys);

  static String _status(String creationStatus) {
    if (creationStatus.isEmpty) return '';
    return creationStatus == '0' ? '完结' : '连载中';
  }

  /// 番茄给的是秒级时间戳；详情页只显示日期，转成本地 yyyy-MM-dd。
  /// 其它书源已经是「2026-11-28」这类字符串时原样返回。
  static String _date(String raw) {
    final v = int.tryParse(raw.trim());
    if (v == null || v <= 0) return raw.trim();
    final d = DateTime.fromMillisecondsSinceEpoch(v * 1000);
    final mm = '${d.month}'.padLeft(2, '0');
    final dd = '${d.day}'.padLeft(2, '0');
    return '${d.year}-$mm-$dd';
  }
}

extension _IfEmpty on String {
  String ifEmpty(String fallback) => trim().isEmpty ? fallback : this;
}
