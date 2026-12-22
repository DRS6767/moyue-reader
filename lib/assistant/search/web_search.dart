/// AI 助手 · 免费联网搜索（不需要任何 API Key）
///
/// 选型说明：
/// 用户要求「搜索接口用免费的」。现成的搜索 API（Brave / Serper / Tavily /
/// Google CSE）都要注册拿 key，或者按次计费，不符合要求。所以这里直接抓
/// **搜索引擎的 HTML 结果页**——和项目里 `lit/lit_net.dart` 抓文献站是同一
/// 套思路，纯 dart:io，不引第三方 SDK。
///
/// 实测（2026-12-03，境内无代理）：
///  - `cn.bing.com` / `www.bing.com` 的 `/search?q=` 直连 200，`li.b_algo` 结构稳定；
///  - DuckDuckGo HTML 端点（`html.duckduckgo.com`）境内连不上，不作为主源；
///  - 维基 API 也不稳定，不依赖。
///
/// 因此主源是 Bing（先 cn 后 www），解析失败就换主机；两处都拿不到才报错。
/// 解析器单独抽成静态纯函数 [parseBing]，不联网也能单测。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:html/parser.dart' as html;

import '../../data/go_html_native.dart';

final RegExp _kBingWrapRe = RegExp(r'[?&]u=a1([^&]+)');
final RegExp _kWsRe = RegExp(r'\s+');

/// 一条网页搜索结果。
class WebResult {
  final String title;
  final String url;
  final String snippet;

  /// 展示用的站点名（从 url 里取 host，去掉 www.）
  final String site;

  const WebResult({
    required this.title,
    required this.url,
    required this.snippet,
    required this.site,
  });

  Map<String, dynamic> toJson() => {
    'title': title,
    'url': url,
    'snippet': snippet,
    'site': site,
  };

  factory WebResult.fromJson(Map<String, dynamic> j) => WebResult(
    title: j['title']?.toString() ?? '',
    url: j['url']?.toString() ?? '',
    snippet: j['snippet']?.toString() ?? '',
    site: j['site']?.toString() ?? '',
  );
}

class WebSearchException implements Exception {
  final String message;
  WebSearchException(this.message);
  @override
  String toString() => message;
}

/// 搜索能力的抽象接口：让工具层依赖它能被单测注入假实现
/// （真实实现打的是 Bing，单测里不可能联网）。
abstract interface class WebSearchApi {
  Future<List<WebResult>> search(String query, {int limit});
}

class WebSearchService implements WebSearchApi {
  WebSearchService._();
  static final WebSearchService instance = WebSearchService._();

  /// 首选 cn 域名（境内更快），失败退 www。
  static const hosts = <String>['https://cn.bing.com', 'https://www.bing.com'];

  static const _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..autoUncompress = true;

  /// 联网搜索。[limit] 上限 10（Bing 一页默认 10 条）。
  @override
  Future<List<WebResult>> search(String query, {int limit = 8}) async {
    final q = query.trim();
    if (q.isEmpty) return const [];
    final cap = limit.clamp(1, 10);
    Object? last;
    for (final host in hosts) {
      try {
        final uri = Uri.parse('$host/search').replace(
          queryParameters: {'q': q, 'count': '$cap', 'setlang': 'zh-hans'},
        );
        final page = await _get(uri);
        final hits = parseBing(page, limit: cap);
        if (hits.isNotEmpty) return hits;
        last = '页面结构已变，未解析到结果';
      } catch (e) {
        last = e;
      }
    }
    throw WebSearchException('联网搜索失败（$last）');
  }

  Future<String> _get(Uri uri) async {
    final req = await _client.getUrl(uri).timeout(const Duration(seconds: 20));
    req
      ..followRedirects = true
      ..maxRedirects = 5;
    req.headers
      ..set(HttpHeaders.userAgentHeader, _ua)
      ..set(
        HttpHeaders.acceptHeader,
        'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
      )
      ..set(HttpHeaders.acceptLanguageHeader, 'zh-CN,zh;q=0.9,en;q=0.8');
    final res = await req.close().timeout(const Duration(seconds: 20));
    final builder = BytesBuilder(copy: false);
    await res.forEach(builder.add).timeout(const Duration(seconds: 20));
    final bytes = builder.takeBytes();
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw WebSearchException('HTTP ${res.statusCode}');
    }
    return utf8.decode(bytes, allowMalformed: true);
  }

  /// 解析 Bing 结果页。`li.b_algo` 是每条结果的容器。
  ///
  /// 单独抽出来是为了不联网也能测：给定一段 HTML，应稳定得到若干条结果。
  static List<WebResult> parseBing(String source, {int limit = 8}) {
    final out = <WebResult>[];
    final seen = <String>{};
    final native = GoHtmlNative.query(source, const [
      GoQuery.allFirstAttrPriority('li.b_algo', 'h2 a', 'href'),
      GoQuery.allFirstTextPriority('li.b_algo', 'h2 a'),
      GoQuery.allFirstTextPriority('li.b_algo', '.b_caption p|p'),
    ]);
    if (native != null &&
        native.length == 3 &&
        native[0].length == native[1].length &&
        native[0].length == native[2].length) {
      for (var i = 0; i < native[0].length; i++) {
        final url = _unwrapBing(native[0][i]);
        if (url.isEmpty || !url.startsWith('http')) continue;
        final title = _squash(native[1][i]);
        if (title.isEmpty) continue;
        final snippet = _squash(native[2][i]);
        if (!seen.add(url)) continue;
        out.add(
          WebResult(
            title: title,
            url: url,
            snippet: snippet,
            site: _hostOf(url),
          ),
        );
        if (out.length >= limit) break;
      }
      return out;
    }
    final doc = html.parse(source);
    for (final node in doc.querySelectorAll('li.b_algo')) {
      final a = node.querySelector('h2 a');
      final rawHref = a?.attributes['href'] ?? '';
      final url = _unwrapBing(rawHref);
      if (url.isEmpty || !url.startsWith('http')) continue;
      final title = _squash(a?.text ?? '');
      if (title.isEmpty) continue;
      final snippet = _squash(
        node.querySelector('.b_caption p')?.text ??
            node.querySelector('p')?.text ??
            '',
      );
      if (!seen.add(url)) continue;
      out.add(
        WebResult(title: title, url: url, snippet: snippet, site: _hostOf(url)),
      );
      if (out.length >= limit) break;
    }
    return out;
  }

  /// Bing 有时把结果包成 `https://www.bing.com/ck/a?...&u=a1<base64url>`。
  /// `u=a1` 后面是 base64url 编码的真实地址（`a1` 是版本前缀）。
  static String _unwrapBing(String href) {
    if (href.isEmpty) return '';
    if (!href.contains('bing.com/ck/a')) return href;
    final m = _kBingWrapRe.firstMatch(href);
    if (m == null) return href;
    try {
      var b = m.group(1)!;
      // base64url → base64，补 padding
      b = b.replaceAll('-', '+').replaceAll('_', '/');
      while (b.length % 4 != 0) {
        b += '=';
      }
      final decoded = utf8.decode(base64.decode(b), allowMalformed: true);
      return decoded.startsWith('http') ? decoded : href;
    } catch (_) {
      return href;
    }
  }

  static String _hostOf(String url) {
    try {
      final h = Uri.parse(url).host;
      return h.startsWith('www.') ? h.substring(4) : h;
    } catch (_) {
      return '';
    }
  }

  static String _squash(String s) => s.replaceAll(_kWsRe, ' ').trim();
}
