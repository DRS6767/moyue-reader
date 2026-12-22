/// AI 助手 · Anna's Archive 适配器
///
/// 只封装公开检索页 `/search?q=`。结果条目链接形如 `/md5/{32位}`。
/// 解析不到返回空，由上层给可读错误。不托管任何账号、不实现付费/赞助绕过。
///
/// 【镜像表：为什么只剩三个，且只有 `.gl` 能回话】
/// 2026-12 实测（境内无代理直连）：
///   · `annas-archive.org` → 000（注册商已下线域名）
///   · `annas-archive.se`  → 000（不再解析）
///   · `annas-archive.li`  → 000（永久删除）
///   · `annas-archive.gd` / `.pk` → 000（本轮不可达，保留作候选：镜像常轮换）
///   · `annas-archive.gl`  → **302**，`Location: /search?q=…&check=1`，
///     并下发 `__ddg1_/__ddg8_/__ddg9_/__ddg10_` 一组 Cookie。
/// 跟着那 302 带 Cookie 再请求，拿到的是 **DDoS-Guard 的 JS 挑战页**（403，
/// `<title>DDoS-Guard</title>` + `/.well-known/ddos-guard/js-challenge/*.js`）。
/// 那个挑战要用真的浏览器执行 JS 才算得过，`HttpClient` 永远过不去。
///
/// 【所以这里的两级通道】
///   1. **纯 HTTP**（[LitNet.getRetry]）：快，能命中就用它；镜像没设质询时它是对的。
///   2. **浏览器通道**（[GoWebChannel]）：复用常驻的透明 WebView，让真实浏览器
///      自己解 DDoS-Guard，再从同源页面 `fetch()` 把 HTML 拿回来。
/// 只靠第 1 级会 100% 失败（403 挑战页），只靠第 2 级则每次搜索都要拉一次
/// WebView 页面、慢且吃内存 —— 所以先试快的，被拦了才升级。
library;

import 'package:html/parser.dart' as html;

import '../../data/go_html_native.dart';
import '../../data/go_web_channel.dart';
import '../../lit/lit_models.dart';
import '../../lit/lit_net.dart';

/// 结果解析热路径的静态正则（每条结果都会匹配）。
final RegExp _kMd5Re = RegExp(r'/md5/([a-f0-9]{32})');
final RegExp _kExtRe = RegExp(
  r'\b(pdf|epub|mobi|azw3|djvu|txt|fb2|cbz|cbr)\b',
  caseSensitive: false,
);
final RegExp _kWsRe = RegExp(r'\s+');

class AnnaSource {
  static const id = 'anna';
  static const name = "Anna's Archive";

  /// 顺序 = 试探顺序。`.gl` 是当前唯一实测会回话的，放第一个。
  static const hosts = <String>[
    'https://annas-archive.gl',
    'https://annas-archive.gd',
    'https://annas-archive.pk',
  ];

  Future<List<LitHit>> search(String query) async {
    final q = query.trim();
    if (q.isEmpty) return const [];
    Object? last;
    for (final host in hosts) {
      final uri = Uri.parse('$host/search').replace(queryParameters: {'q': q});
      try {
        // ① 先走纯 HTTP
        final res = await LitNet.getRetry(uri, tries: 1);
        if (res.ok && !_isChallenge(res.text)) {
          final hits = _parse(res.text, host);
          if (hits.isNotEmpty) return hits;
          last = '页面结构已变，未解析到结果';
        } else {
          last = 'HTTP ${res.status}';
          // ② 被 DDoS-Guard / Cloudflare 拦了 → 升级到浏览器通道
          final viaBrowser = await _searchViaBrowser(uri, host, q);
          if (viaBrowser.isNotEmpty) return viaBrowser;
        }
      } catch (e) {
        last = e;
        // 网络层直接失败（000 / 超时 / 连接重置）也试一次浏览器：它走的是
        // 系统 WebView 的网络栈，路径和 `HttpClient` 不一定相同。
        final viaBrowser = await _searchViaBrowser(uri, host, q);
        if (viaBrowser.isNotEmpty) return viaBrowser;
      }
    }
    throw LitNetException("Anna's Archive 检索失败（$last）");
  }

  /// 用常驻 WebView 打一次检索页。拿不到就返回空（不抛，交给上层换镜像）。
  Future<List<LitHit>> _searchViaBrowser(Uri uri, String host, String q) async {
    final reply = await GoWebChannel.instance.fetch(
      uri.toString(),
      '$host/',
      timeout: const Duration(seconds: 25),
    );
    if (reply == null || reply.status < 200 || reply.status >= 300) {
      return const [];
    }
    final body = reply.text;
    if (_isChallenge(body)) return const [];
    return _parse(body, host);
  }

  /// 这是不是一张「先过一下浏览器检查」的拦截页，而不是真内容。
  ///
  /// 命中即说明该镜像当前对我们设了质询，纯 HTTP 这一路不可能拿到结果。
  ///
  /// 只看特征词、不只看长度：挑战页实测 902 字节，但**空页 / 502 错误页也短**
  /// —— 只用长度判断会把「镜像挂了」误报成「被质询」，用户拿到的建议就错了。
  static bool _isChallenge(String body) {
    if (body.contains('<title>DDoS-Guard</title>') ||
        body.contains('check.ddos-guard.net') ||
        body.contains('ddos-guard/js-challenge') ||
        body.contains('__ddg')) {
      return true;
    }
    if (body.contains('Just a moment') ||
        body.contains('Checking your browser') ||
        body.contains('cf-browser-verification') ||
        body.contains('Attention Required')) {
      return true;
    }
    return false;
  }

  /// 对外暴露的「是否是拦截页」判断。给单测和上层文案复用：
  /// 「搜索到 0 条」和「被站点拦了」必须对用户说成两件事。
  static bool isBlockedPage(String body) => _isChallenge(body);

  /// 对外暴露的结果页解析（纯函数，可离线断言）。
  static List<LitHit> parseResults(String source, String host) =>
      _parse(source, host);

  static List<LitHit> _parse(String source, String host) {
    final nr = GoHtmlNative.query(source, const [
      GoQuery.allAttr('a[href*="/md5/"]', 'href'),
      GoQuery.allFirstTextSelf('a[href*="/md5/"]', 'h3'),
      GoQuery.allText('a[href*="/md5/"]'),
    ]);
    if (nr != null &&
        nr.length == 3 &&
        nr[0].length == nr[1].length &&
        nr[0].length == nr[2].length) {
      final out = <LitHit>[];
      for (var i = 0; i < nr[0].length; i++) {
        final href = nr[0][i];
        final m = _kMd5Re.firstMatch(href);
        if (m == null) continue;
        final md5 = m.group(1)!;
        if (out.any((h) => h.id == md5)) continue;
        final title = _squash(nr[1][i]);
        if (title.isEmpty) continue;
        final ext = _kExtRe.firstMatch(nr[2][i])?.group(1)?.toLowerCase() ?? '';
        out.add(
          LitHit(
            source: id,
            id: md5,
            title: title,
            ext: ext,
            detailUrl: href.startsWith('http') ? href : '$host$href',
          ),
        );
        if (out.length >= 25) break;
      }
      return out;
    }
    final doc = html.parse(source);
    final out = <LitHit>[];
    // 每条结果是一个指向 /md5/xxx 的链接块，内含书名与作者/格式信息
    for (final a in doc.querySelectorAll('a[href*="/md5/"]')) {
      final href = a.attributes['href'] ?? '';
      final m = _kMd5Re.firstMatch(href);
      if (m == null) continue;
      final md5 = m.group(1)!;
      // 避免同一本书多个链接重复
      if (out.any((h) => h.id == md5)) continue;
      // 标题通常在链接内的 h3 或者文本首行
      final titleEl = a.querySelector('h3') ?? a;
      final title = _squash(titleEl.text);
      if (title.isEmpty) continue;
      final ext =
          _kExtRe.firstMatch(a.text)?.group(1)?.toLowerCase() ?? '';
      out.add(
        LitHit(
          source: id,
          id: md5,
          title: title,
          ext: ext,
          detailUrl: href.startsWith('http') ? href : '$host$href',
        ),
      );
      if (out.length >= 25) break;
    }
    return out;
  }

  /// 抓一个详情页的 HTML（下载前找直链用）。纯 HTTP 被拦时走浏览器。
  ///
  /// 抽成静态便于上层复用：`BookSearchService` 解析 Anna 的下载链接时要用同一套
  /// 通道，否则「搜索能出结果、点下载却 403」这种割裂会一直存在。
  static Future<String?> fetchDetailHtml(String url, String host) async {
    try {
      final res = await LitNet.getRetry(
        Uri.parse(url),
        tries: 1,
        timeout: const Duration(seconds: 20),
      );
      if (res.ok && !_isChallenge(res.text)) return res.text;
    } catch (_) {}
    final reply = await GoWebChannel.instance.fetch(
      url,
      '$host/',
      timeout: const Duration(seconds: 25),
    );
    if (reply == null || reply.status < 200 || reply.status >= 300) return null;
    final body = reply.text;
    return _isChallenge(body) ? null : body;
  }

  static String _squash(String s) => s.replaceAll(_kWsRe, ' ').trim();
}
