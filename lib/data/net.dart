/// 网络层：抓取网页字节并正确解码（中文站多为 GBK/GB18030）
library;

import 'dart:convert';
import 'dart:io' show HandshakeException, TlsException;
import 'dart:typed_data';

import 'package:fast_gbk/fast_gbk.dart';
import 'package:http/http.dart' as http;

import 'source_cookies.dart';
import 'textdecode_native.dart' as textdecode_native;

final RegExp _kHeaderCharsetRe = RegExp(
  r'''charset\s*=\s*["']?([\w-]+)''',
  caseSensitive: false,
);
final RegExp _kMetaCharsetRe = RegExp(
  r'''charset\s*=\s*["']?([\w-]+)''',
  caseSensitive: false,
);

const String kUserAgent =
    'Mozilla/5.0 (Linux; Android 14; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36';

class FetchResult {
  final String body;
  final String finalUrl;
  final int status;

  /// 响应头（小写键）。搜索 POST 302 时需要取 Location 手动跟一次 GET ——
  /// Dart 的 http 客户端对 POST 302 不自动改写为 GET，不跟就只拿到空 body。
  final Map<String, String> headers;
  FetchResult(this.body, this.finalUrl, this.status, [this.headers = const {}]);
}

class Net {
  static final http.Client _client = http.Client();

  /// 抓取并解码。headers 可覆盖 Cookie 等。
  static Future<FetchResult> get(
    String url, {
    String? method,
    String? body,
    Map<String, String>? headers,
    String? referer,
    bool cookies = true,
    Duration timeout = const Duration(seconds: 20),
    String? charset,
  }) async {
    final uri = Uri.parse(url);
    final h = <String, String>{
      'User-Agent': kUserAgent,
      'Accept':
          'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
      'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.6',
    };
    if (referer != null) h['Referer'] = referer;
    if (headers != null) h.addAll(headers);
    // 站内登录态：该 host 存过 Cookie 就自动带上（调用方显式给了 Cookie 就不覆盖）。
    // go-novel-dl 的站点适配器里只有少数站点（wenku8/esjzone/qqreader 等）用 Cookie，
    // 其余站点的搜索页带上登录 Cookie 反而会返回风控页 → 整源搜不到。
    // 所以 go 源适配器统一传 cookies:false，由适配器自己决定哪一步该带。
    if (cookies) _attachCookies(url, h);

    final isPost = (method ?? 'GET').toUpperCase() == 'POST';
    late http.Response resp;
    if (isPost) {
      h.putIfAbsent(
        'Content-Type',
        () => 'application/x-www-form-urlencoded; charset=UTF-8',
      );
      resp = await _client
          .post(uri, headers: h, body: body ?? '')
          .timeout(timeout);
    } else {
      resp = await _getWithSchemeFallback(uri, h, timeout, cookies);
    }

    _captureCookies(url, resp.headers);
    final bytes = resp.bodyBytes;
    final text = _decode(bytes, resp.headers, explicitCharset: charset);
    return FetchResult(
      text,
      resp.request?.url.toString() ?? url,
      resp.statusCode,
      resp.headers,
    );
  }

  /// 【v1.26.99】HTTPS 打不通就退回 HTTP。
  ///
  /// 盗版小说站里有大量只开 80、不开 443 的老站（绝对原因是租的便宜虚拟主机）。
  /// 这类站用 `https://` 去请求时，443 端口直接 `ConnectionRefused`，Dart 抛的是
  /// `ClientException: Connection closed before full header was received` —— 这
  /// 句**看起来像「站点已死」**，实网验收里因此把 36 个活站判死（其中 27 个
  /// python 侧一次就打 200）。真因是协议不对，不是站不在。
  ///
  /// 判据收得很紧，只在「协议层失败」时才换协议：
  ///   · 只有 `https` 开头才尝试回退（http 没有更低一级可退）；
  ///   · 只有连接/握手类异常才回退，**HTTP 状态码错误不回退**（404/403 是
  ///     服务器真的这么答，换 http 也一样，回退只会多打一次）；
  ///   · 回退成功一次后把 host 记进 [_httpOnlyHosts]，同一次运行里后续请求
  ///     直接用 http，不再每次都先撞一次 443（目录几千章会打几千次）。
  static final Set<String> _httpOnlyHosts = <String>{};

  /// 该 host 已被证实只支持 HTTP（诊断/测试用）。
  static bool isHttpOnly(String host) =>
      _httpOnlyHosts.contains(host.toLowerCase());

  /// 仅供测试重置。
  static void resetSchemeMemory() => _httpOnlyHosts.clear();

  static Future<http.Response> _getWithSchemeFallback(
    Uri uri,
    Map<String, String> headers,
    Duration timeout,
    bool cookies,
  ) async {
    if (uri.scheme != 'https') {
      return _client.get(uri, headers: headers).timeout(timeout);
    }
    final host = uri.host.toLowerCase();
    // 已知只支持 http 的站：直接走 http，不先撞一次 443。
    if (_httpOnlyHosts.contains(host)) {
      final plain = uri.replace(scheme: 'http');
      final h2 = Map<String, String>.from(headers);
      if (cookies) {
        h2.remove('Cookie');
        _attachCookies(plain.toString(), h2);
      }
      return _client.get(plain, headers: h2).timeout(timeout);
    }
    try {
      return await _client.get(uri, headers: headers).timeout(timeout);
    } on http.ClientException catch (e) {
      if (!_isProtocolFailure(e)) rethrow;
      return _retryAsHttp(uri, headers, timeout, cookies);
    } on HandshakeException {
      return _retryAsHttp(uri, headers, timeout, cookies);
    } on TlsException {
      return _retryAsHttp(uri, headers, timeout, cookies);
    }
  }

  static Future<http.Response> _retryAsHttp(
    Uri uri,
    Map<String, String> headers,
    Duration timeout,
    bool cookies,
  ) async {
    final plain = uri.replace(scheme: 'http');
    final h2 = Map<String, String>.from(headers);
    // Cookie 是按 host 存的，host 没变，但显式传过的 Cookie 可能是 https 域
    // 专属的；这里保留原样（换协议不改 host），只是重挂一次站内 Cookie。
    if (cookies && !h2.containsKey('Cookie') && !h2.containsKey('cookie')) {
      _attachCookies(plain.toString(), h2);
    }
    final resp = await _client.get(plain, headers: h2).timeout(timeout);
    // 只有真的拿到像样的响应才记住这个 host，避免把「偶发握手失败」永久
    // 钉成 http-only（那会让之后所有请求都放弃 https，安全性反而下降）。
    if (resp.statusCode >= 200 && resp.statusCode < 400) {
      _httpOnlyHosts.add(uri.host.toLowerCase());
    }
    return resp;
  }

  /// 「协议层失败」与「服务器答了个错」要分开：后者换协议没有意义。
  ///
  /// Dart 的 `http` 包把 SocketException / HandshakeException 都包进
  /// ClientException，只能看 message 判。
  static bool _isProtocolFailure(http.ClientException e) {
    final m = e.message.toLowerCase();
    return m.contains('connection closed') ||
        m.contains('connection refused') ||
        m.contains('connection reset') ||
        m.contains('connection terminated') ||
        m.contains('handshake') ||
        m.contains('failed host lookup') == false &&
            (m.contains('socket') || m.contains('timed out'));
  }

  /// 表単 POST：go 原项目的 postFormHTML 用同一套 form 编码与默认头。
  static Future<FetchResult> postForm(
    String url,
    Map<String, String> form, {
    String? referer,
    String ua = kUserAgent,
    Map<String, String>? headers,
    bool cookies = false,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final uri = Uri.parse(url);
    final h = <String, String>{
      'User-Agent': ua,
      'Accept':
          'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
      'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
      'Cache-Control': 'no-cache',
      'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8',
      'Origin': '${uri.scheme}://${uri.host}',
    };
    if (referer != null) h['Referer'] = referer;
    if (headers != null) h.addAll(headers);
    if (cookies) _attachCookies(url, h);
    final body = form.entries
        .map(
          (e) =>
              '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}',
        )
        .join('&');
    final resp = await _client
        .post(uri, headers: h, body: body)
        .timeout(timeout);
    _captureCookies(url, resp.headers);
    return FetchResult(
      _decode(resp.bodyBytes, resp.headers),
      resp.request?.url.toString() ?? url,
      resp.statusCode,
      resp.headers,
    );
  }

  static Future<Uint8List?> fetchBytes(
    String url, {
    String? referer,
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    try {
      final h = <String, String>{'User-Agent': kUserAgent};
      if (referer != null) h['Referer'] = referer;
      // 图源给的头优先级最高（可覆盖 UA，也可整体不设 Referer）
      if (headers != null) h.addAll(headers);
      // 图片同样可能要登录态（私密图床按 Cookie 鉴权）
      _attachCookie(url, h);
      final r = await _client.get(Uri.parse(url), headers: h).timeout(timeout);
      if (r.statusCode >= 400) return null;
      return r.bodyBytes;
    } catch (_) {
      return null;
    }
  }

  /// 站点在响应里设的会话 Cookie（刺猬猫 / 起点等正文接口依赖它）。
  /// 只在 cookies:true 的请求上写回，搜索页传 cookies:false，不会被登录态或
  /// 会话态污染。按 host 精确隔离，不做跨站后缀匹配。
  static final Map<String, Map<String, String>> _siteCookies = {};

  static String _hostOf(String url) =>
      Uri.tryParse(url)?.host.toLowerCase() ?? '';

  static final RegExp _kCookieSplitRe = RegExp(r',(?=\s*[^;,=\s]+=)');

  static void _captureCookies(String url, Map<String, String> headers) {
    final raw = headers['set-cookie'];
    if (raw == null || raw.isEmpty) return;
    final host = _hostOf(url);
    if (host.isEmpty) return;
    final jar = _siteCookies.putIfAbsent(host, () => <String, String>{});
    // Expires 里也有逗号，只拆「逗号后紧跟 name=」的位置。
    for (final part in raw.split(_kCookieSplitRe)) {
      final first = part.split(';').first.trim();
      final eq = first.indexOf('=');
      if (eq <= 0) continue;
      final name = first.substring(0, eq).trim();
      final value = first.substring(eq + 1).trim();
      if (name.isEmpty) continue;
      if (value.isEmpty || value.toLowerCase() == 'deleted') {
        jar.remove(name);
      } else {
        jar[name] = value;
      }
    }
  }

  static void _attachCookies(String url, Map<String, String> h) {
    if (h.containsKey('Cookie') || h.containsKey('cookie')) return;
    final parts = <String>[];
    final seen = <String>{};
    for (final raw in <String>[
      SourceCookies.headerFor(url),
      (_siteCookies[_hostOf(url)] ?? const <String, String>{}).entries
          .map((e) => '${e.key}=${e.value}')
          .join('; '),
    ]) {
      for (final part in raw.split(';')) {
        final t = part.trim();
        if (t.isEmpty) continue;
        final name = t.split('=').first.trim();
        if (name.isEmpty || !seen.add(name)) continue;
        parts.add(t);
      }
    }
    if (parts.isNotEmpty) h['Cookie'] = parts.join('; ');
  }

  static void _attachCookie(String url, Map<String, String> h) {
    if (h.containsKey('Cookie') || h.containsKey('cookie')) return;
    final ck = SourceCookies.headerFor(url);
    if (ck.isNotEmpty) h['Cookie'] = ck;
  }

  static String _decode(
    List<int> bytes,
    Map<String, String> headers, {
    String? explicitCharset,
  }) {
    if (bytes.isEmpty) return '';
    final out = _decodeRaw(bytes, headers, explicitCharset);
    // UTF-8 BOM 解码后会留成 U+FEFF；搜索标题/作者里带着它既难匹配也难展示。
    return out.startsWith('\uFEFF') ? out.substring(1) : out;
  }

  static String _decodeRaw(
    List<int> bytes,
    Map<String, String> headers,
    String? explicitCharset,
  ) {
    String? enc = explicitCharset?.trim().isNotEmpty == true
        ? explicitCharset!.trim().toLowerCase()
        : null;
    final ct = (headers['content-type'] ?? '').toLowerCase();
    if (enc == null) {
      final m = _kHeaderCharsetRe.firstMatch(ct);
      if (m != null) enc = m.group(1);
    }

    if (enc == null) {
      // 从 HTML meta 里嗅探（只读前 3KB，不复制整页字节）
      final List<int> headBytes;
      if (bytes.length > 3072) {
        headBytes = bytes is Uint8List
            ? Uint8List.sublistView(bytes, 0, 3072)
            : bytes.sublist(0, 3072);
      } else {
        headBytes = bytes;
      }
      final head = latin1.decode(headBytes);
      final m2 = _kMetaCharsetRe.firstMatch(head);
      if (m2 != null) enc = m2.group(1);
    }

    enc = (enc ?? 'utf-8').toLowerCase();
    if (enc == 'gb2312' || enc == 'gbk' || enc == 'gb18030') {
      // 中文站主路径：Rust 单次解码（严格 GBK，失败回落 UTF-8 lossy）。
      final native = textdecode_native.nativeDecodeWebText(bytes, 0);
      if (native != null) return native;
      try {
        return gbk.decode(bytes);
      } catch (_) {
        return utf8.decode(bytes, allowMalformed: true);
      }
    }
    if (enc == 'utf-8' || enc == 'utf8') {
      final s = utf8.decode(bytes, allowMalformed: true);
      // 若 UTF-8 解出大量替换字符，回退 GBK
      if (_replacementRatio(s) > 0.02) {
        final nativeGbk = textdecode_native.nativeDecodeWebText(bytes, 1);
        if (nativeGbk != null) return nativeGbk;
        try {
          return gbk.decode(bytes);
        } catch (_) {}
      }
      return s;
    }
    try {
      return utf8.decode(bytes, allowMalformed: true);
    } catch (_) {
      return latin1.decode(bytes);
    }
  }

  static double _replacementRatio(String s) {
    if (s.isEmpty) return 0;
    var n = 0;
    var idx = s.indexOf('\uFFFD');
    if (idx < 0) return 0;
    while (idx >= 0) {
      n++;
      idx = s.indexOf('\uFFFD', idx + 1);
    }
    return n / s.length;
  }
}
