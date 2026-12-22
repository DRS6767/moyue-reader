/// AI 助手 · Z-Library EAPI 客户端
///
/// 协议参照开源项目 **`heartleo/zlib`**（Go CLI，MIT）的 EAPI 实现：
///  - 登录：`POST /eapi/user/login`（form: email / password）→ 返回
///    `{success:1, user:{id, remix_userkey}}`，两个值即后续请求的凭证；
///  - 搜索：`POST /eapi/book/search`（form: message / page / limit / extensions[]…），
///    头里必须带 `source: android`，否则服务端直接 `Access denied`；
///  - 详情：`GET /eapi/book/{id}/{hash}`；
///  - 下载：`GET /eapi/book/{id}/{hash}/file` → `{file:{downloadLink}}` 再 GET 直链。
///  - 凭证以**请求头** `remix-userid` / `remix-userkey`（同时附 Cookie）传递。
///
/// 这里只做「最小可用」：登录 / 搜索 / 解析文件直链。不实现书架同步、feed、
/// Kindle 推送等 CLI 的附加能力——那些与阅读器无关。
///
/// 只依赖 dart:io，不引第三方包。协议解析（[parseSearch]、[parseFile]）抽成
/// 静态纯函数，不联网也能单测。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../lit/lit_models.dart';
import '../../lit/lit_net.dart';

class ZlibEapiException implements Exception {
  final String message;
  final int? statusCode;

  /// 服务端判定「凭证失效 / 需要登录」——上层据此提示用户去设置里登录。
  final bool needLogin;
  ZlibEapiException(this.message, {this.statusCode, this.needLogin = false});
  @override
  String toString() => message;
}

final RegExp _kWsRe = RegExp(r'\s+');

class ZlibEapi {
  ZlibEapi({
    this.domain = '',
    this.userId = '',
    this.userKey = '',
    Duration? timeout,
  }) : _timeout = timeout ?? const Duration(seconds: 30);

  /// 用户指定的域名（空 = 用内置表逐个试）
  final String domain;
  final String userId;
  final String userKey;
  final Duration _timeout;

  /// 内置域名表：优先 .gd（heartleo/zlib 的默认域名），再退回常见镜像。
  /// 下载/登录都会按这个顺序探测第一个「能返回 JSON」的域名。
  ///
  /// 这张表是**候选**不是白名单：Z-Library 的域名封锁得厉害，同一时刻
  /// 往往只有一两个能连。多列几个的价值在于「自动」模式可以一路试下去；
  /// 用户在登录框里也能直接挑一个（见 [_ZlibLoginSheet] 的镜像选择），
  /// 不必自己去查今天哪个域名活着。
  static const fallbackHosts = <String>[
    'https://z-lib.gd',
    'https://z-lib.sk',
    'https://zh.z-lib.gs',
    'https://z-lib.gs',
    'https://z-lib.fm',
    'https://z-lib.io',
    'https://z-library.sk',
    'https://zh.z-library.sk',
    'https://1lib.sk',
    'https://z-lib.gl',
    'https://singlelogin.re',
    'https://singlelogin.se',
  ];

  List<String> get _hosts {
    final d = domain.trim();
    if (d.isEmpty) return fallbackHosts;
    final norm = d.endsWith('/') ? d.substring(0, d.length - 1) : d;
    return [norm, ...fallbackHosts.where((h) => h != norm)];
  }

  static const _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  HttpClient _client() => HttpClient()
    ..connectionTimeout = const Duration(seconds: 20)
    ..autoUncompress = true;

  Map<String, String> get _authHeaders => {
    if (userId.trim().isNotEmpty) 'remix-userid': userId.trim(),
    if (userKey.trim().isNotEmpty) 'remix-userkey': userKey.trim(),
  };

  // ---------------- 登录 ----------------

  /// 登录并返回 (userId, userKey, 用到的域名)。失败抛 [ZlibEapiException]。
  static Future<({String userId, String userKey, String domain})> login({
    required String email,
    required String password,
    String preferredDomain = '',
  }) async {
    final probe = ZlibEapi(domain: preferredDomain);
    Object? last;
    for (final host in probe._hosts) {
      try {
        final body = await probe._post(host, '/eapi/user/login', {
          'email': email,
          'password': password,
        }, auth: false);
        final r = parseLogin(body);
        return (userId: r.userId, userKey: r.userKey, domain: host);
      } on ZlibEapiException catch (e) {
        // 服务端明确拒绝了凭证 → 不用再换域名，直接抛给用户
        if (e.statusCode != null && e.statusCode != 0) rethrow;
        last = e;
      } catch (e) {
        last = e;
      }
    }
    throw ZlibEapiException('登录失败：$last');
  }

  /// 解析登录返回。抽成静态以便单测。
  static ({String userId, String userKey}) parseLogin(String body) {
    Map<String, dynamic> j;
    try {
      j = jsonDecode(body) as Map<String, dynamic>;
    } catch (_) {
      throw ZlibEapiException('登录返回不是 JSON（可能被反爬页拦截）');
    }
    final success = (j['success'] as num?)?.toInt() ?? 0;
    if (success != 1) {
      final err = j['error']?.toString() ?? '账号或密码不正确';
      throw ZlibEapiException('登录被拒：$err', statusCode: 401);
    }
    final user = (j['user'] as Map?)?.cast<String, dynamic>();
    final id = user?['id']?.toString() ?? '';
    var key = user?['remix_userkey']?.toString() ?? '';
    if (key.isEmpty) key = user?['remix_user_key']?.toString() ?? '';
    if (id.isEmpty || key.isEmpty) {
      throw ZlibEapiException('登录成功但没拿到凭证（接口结构可能已变）');
    }
    return (userId: id, userKey: key);
  }

  // ---------------- 搜索 ----------------

  /// 搜索。返回 LitHit 列表（source = 'zlib'，id = `id:hash`）。
  Future<List<LitHit>> search(String query, {int limit = 20}) async {
    final q = query.trim();
    if (q.isEmpty) return const [];
    Object? last;
    for (final host in _hosts) {
      try {
        final body = await _post(host, '/eapi/book/search', {
          'message': q,
          'page': '1',
          'limit': '$limit',
        });
        final hits = parseSearch(body, host);
        if (hits.isNotEmpty) return hits;
        last = '没有结果';
      } on ZlibEapiException catch (e) {
        if (e.needLogin) rethrow;
        last = e;
      } catch (e) {
        last = e;
      }
    }
    if (last is ZlibEapiException) throw last;
    throw ZlibEapiException('Z-Library 检索失败（$last）');
  }

  /// 解析搜索返回。抽成静态以便单测。
  static List<LitHit> parseSearch(String body, String host) {
    Map<String, dynamic> j;
    try {
      j = jsonDecode(body) as Map<String, dynamic>;
    } catch (_) {
      throw ZlibEapiException('搜索返回不是 JSON');
    }
    final success = (j['success'] as num?)?.toInt() ?? 0;
    if (success != 1) {
      final err = j['error']?.toString() ?? '搜索被拒';
      final needLogin =
          err.toLowerCase().contains('login') ||
          err.toLowerCase().contains('credential');
      throw ZlibEapiException('Z-Library 搜索失败：$err', needLogin: needLogin);
    }
    final books = j['books'];
    if (books is! List) return const [];
    final out = <LitHit>[];
    for (final raw in books) {
      if (raw is! Map) continue;
      final b = raw.cast<String, dynamic>();
      final id = b['id']?.toString() ?? '';
      final hash = b['hash']?.toString() ?? '';
      final title = (b['title']?.toString() ?? '').trim();
      if (id.isEmpty || hash.isEmpty || title.isEmpty) continue;
      final ext = (b['extension']?.toString() ?? '').toLowerCase();
      final size = (b['filesizeString']?.toString().trim().isNotEmpty ?? false)
          ? b['filesizeString'].toString().trim()
          : _humanSize(b['filesize']);
      out.add(
        LitHit(
          source: 'zlib',
          // 关键：EAPI 引用格式是 `id:hash` —— 下载时必须原样带上
          id: '$id:$hash',
          title: _squash(title),
          author: _squash(b['author']?.toString() ?? ''),
          year: b['year']?.toString() ?? '',
          language: b['language']?.toString() ?? '',
          publisher: b['publisher']?.toString() ?? '',
          pages: _intish(b['pages']),
          summary: (b['description']?.toString() ?? '').trim(),
          ext: ext,
          size: size,
          detailUrl: _abs(host, b['href']?.toString() ?? ''),
        ),
      );
    }
    return out;
  }

  // ---------------- 解析下载直链 ----------------

  /// 由 `id:hash` 解析出真实下载直链。
  ///
  /// 流程（与 heartleo/zlib 一致）：先 GET `/eapi/book/{id}/{hash}/file`，
  /// 服务端返回 `{file:{downloadLink}}`；再把这个链接交给 LitNet.download。
  Future<String> resolveDownloadUrl(String bookRef) async {
    final parts = bookRef.split(':');
    if (parts.length != 2 || parts[0].isEmpty || parts[1].isEmpty) {
      throw ZlibEapiException('Z-Library 结果引用格式不对（应为 id:hash）');
    }
    final id = parts[0];
    final hash = parts[1];
    Object? last;
    for (final host in _hosts) {
      try {
        final body = await _get(
          host,
          '/eapi/book/${Uri.encodeComponent(id)}/${Uri.encodeComponent(hash)}/file',
        );
        final link = parseFile(body);
        if (link.isEmpty) throw ZlibEapiException('服务端没给下载链接');
        return _abs(host, link);
      } on ZlibEapiException catch (e) {
        if (e.needLogin) rethrow;
        last = e;
      } catch (e) {
        last = e;
      }
    }
    if (last is ZlibEapiException) throw last;
    throw ZlibEapiException('获取下载链接失败（$last）');
  }

  /// 解析 file 接口返回，抽出真实链接。抽成静态以便单测。
  static String parseFile(String body) {
    Map<String, dynamic> j;
    try {
      j = jsonDecode(body) as Map<String, dynamic>;
    } catch (_) {
      throw ZlibEapiException('下载链接返回不是 JSON');
    }
    final success = (j['success'] as num?)?.toInt() ?? 0;
    if (success != 1) {
      final err = j['error']?.toString() ?? '被拒';
      final needLogin =
          err.toLowerCase().contains('login') ||
          err.toLowerCase().contains('credential') ||
          err.toLowerCase().contains('limit');
      throw ZlibEapiException('获取下载链接失败：$err', needLogin: needLogin);
    }
    final file = (j['file'] as Map?)?.cast<String, dynamic>();
    final candidates = [
      file?['downloadLink'],
      j['downloadLink'],
      j['url'],
      j['link'],
    ];
    for (final c in candidates) {
      final s = c?.toString().trim() ?? '';
      if (s.isNotEmpty) return s;
    }
    return '';
  }

  /// 给下载器准备一份带凭证的请求头（EAPI 直链也要带 remix 头 + Cookie）。
  Map<String, String> downloadHeaders({String? referer}) {
    final h = <String, String>{'User-Agent': _ua, ..._authHeaders};
    final ck = <String>[];
    if (userId.trim().isNotEmpty) ck.add('remix_userid=${userId.trim()}');
    if (userKey.trim().isNotEmpty) ck.add('remix_userkey=${userKey.trim()}');
    if (ck.isNotEmpty) h['Cookie'] = ck.join('; ');
    if (referer != null && referer.isNotEmpty) h['Referer'] = referer;
    return h;
  }

  // ---------------- HTTP ----------------

  Future<String> _post(
    String host,
    String path,
    Map<String, String> form, {
    bool auth = true,
  }) async {
    final client = _client();
    try {
      final req = await client
          .postUrl(Uri.parse('$host$path'))
          .timeout(_timeout);
      req.headers
        ..set(
          HttpHeaders.contentTypeHeader,
          'application/x-www-form-urlencoded',
        )
        ..set(HttpHeaders.acceptHeader, 'application/json')
        // 搜索接口不带这个头会被判 Access denied
        ..set('source', 'android')
        ..set(HttpHeaders.userAgentHeader, _ua);
      if (auth) _authHeaders.forEach(req.headers.set);
      final body = form.entries
          .map(
            (e) =>
                '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}',
          )
          .join('&');
      req.add(utf8.encode(body));
      final res = await req.close().timeout(_timeout);
      return await _read(res);
    } finally {
      client.close(force: true);
    }
  }

  Future<String> _get(String host, String path) async {
    final client = _client();
    try {
      final req = await client
          .getUrl(Uri.parse('$host$path'))
          .timeout(_timeout);
      req.headers
        ..set(HttpHeaders.acceptHeader, 'application/json')
        ..set('source', 'android')
        ..set(HttpHeaders.userAgentHeader, _ua);
      _authHeaders.forEach(req.headers.set);
      final res = await req.close().timeout(_timeout);
      return await _read(res);
    } finally {
      client.close(force: true);
    }
  }

  Future<String> _read(HttpClientResponse res) async {
    final bytes = await res
        .fold<List<int>>(<int>[], (a, b) => a..addAll(b))
        .timeout(_timeout);
    final text = utf8.decode(bytes, allowMalformed: true);
    // 非 2xx 且不是 EAPI 的 {"success":0,...} 信封 → 当作网络层失败，换域名重试
    if (res.statusCode < 200 || res.statusCode >= 300) {
      if (!text.contains('"success"')) {
        throw ZlibEapiException(
          'HTTP ${res.statusCode}',
          statusCode: res.statusCode,
        );
      }
    }
    return text;
  }

  // ---------------- 小工具 ----------------

  static String _abs(String host, String href) {
    if (href.isEmpty) return '';
    final u = Uri.tryParse(href);
    if (u == null) return href;
    return u.hasScheme ? href : Uri.parse(host).resolveUri(u).toString();
  }

  static String _humanSize(Object? raw) {
    final n = raw is num ? raw.toInt() : int.tryParse('${raw ?? ''}');
    if (n == null || n <= 0) return '';
    if (n > 1 << 20) return '${(n / (1 << 20)).toStringAsFixed(1)} MB';
    return '${(n / 1024).toStringAsFixed(0)} KB';
  }

  static String _intish(Object? v) {
    final s = v?.toString() ?? '';
    return s == '0' ? '' : s;
  }

  static String _squash(String s) => s.replaceAll(_kWsRe, ' ').trim();
}

/// 给上层用：把 [ZlibEapiException] 归一成 lit 层异常，保持下载链路一致。
LitNetException asLitError(Object e) {
  if (e is ZlibEapiException) {
    if (e.needLogin) {
      return LitNetException(
        '${e.message}（Z-Library 下载需要登录：到「AI 助手设置 → Z-Library 账号」里登录后重试）',
      );
    }
    return LitNetException(e.message);
  }
  return LitNetException('$e');
}
