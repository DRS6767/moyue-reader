// 实网重测（稳定版）：用 App 真正使用的 LegadoRule 引擎 + 分页拼装 + cleanTag/cleanTxt。
// 网络 proxy→direct 回退；POST 显式 contentLength。
// 运行: dart run tool/verify_live_pool.dart <kw> <host1> <host2> ...
import 'dart:convert';
import 'dart:io';
import 'package:fast_gbk/fast_gbk.dart';
import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;
import '../lib/data/legado_rule.dart';
import '../lib/data/rule_engine.dart';

String hostOf(String u) {
  try {
    return Uri.parse(u.contains('://') ? u : 'http://$u').host.toLowerCase();
  } catch (_) {
    return u.toLowerCase();
  }
}

Future<void> main(List<String> args) async {
  final kw = args.isNotEmpty ? args.first : '宿命之环';
  final hosts = args.length > 1 ? args.sublist(1) : <String>[];
  final raw = File('tool/pool_to_verify.json').readAsStringSync();
  final list = (jsonDecode(raw) as List).cast<Map<String, dynamic>>();
  final byHost = <String, Map<String, dynamic>>{};
  for (final s in list) {
    byHost[hostOf(s['bookSourceUrl'] as String? ?? '')] = s;
  }
  for (final h in hosts) {
    final s = byHost[h];
    if (s == null) {
      stdout.writeln(jsonEncode({'host': h, 'stage': 'NOT_FOUND'}));
      continue;
    }
    try {
      stdout.writeln(jsonEncode(await run(s, kw)));
    } catch (e) {
      stdout.writeln(jsonEncode({'host': h, 'stage': 'error', 'error': e.toString().split('\n').first}));
    }
  }
}

Future<Map<String, dynamic>> run(Map<String, dynamic> s, String kw) async {
  final base = s['bookSourceUrl'] as String? ?? '';
  final su = (s['searchUrl'] as String? ?? '').trim();
  if (su.isEmpty) return {'host': hostOf(base), 'stage': 'no_searchUrl'};
  var url = su;
  var method = 'GET';
  String? body;
  final brace = su.indexOf(',{');
  if (brace > 0) {
    url = su.substring(0, brace);
    try {
      final opt = jsonDecode(su.substring(brace + 1)) as Map;
      method = (opt['method'] as String? ?? 'GET').toUpperCase();
      body = opt['body'] as String?;
    } catch (_) {}
  }
  url = LegadoRule.fillTemplate(url, key: kw, baseUrl: base);
  body = body == null ? null : LegadoRule.fillTemplate(body, key: kw, baseUrl: base);
  url = RuleEngine.resolveUrl(base, url);

  final searchDoc = html_parser.parse(await fetch(url, method: method, body: body, referer: base));
  final rs = (s['ruleSearch'] as Map?)?.cast<String, dynamic>() ?? {};
  final nodes = LegadoRule.selectNodes(rs['bookList'] as String? ?? '', searchDoc, base);
  if (nodes.isEmpty) return {'host': hostOf(base), 'stage': 'search-empty'};
  Element? first;
  var bookName = '';
  for (final n in nodes) {
    final nm = LegadoRule.extract(rs['name'] as String? ?? '', n, base);
    if (nm.trim().isNotEmpty) {
      first = n;
      bookName = nm.trim();
      break;
    }
  }
  if (first == null) return {'host': hostOf(base), 'stage': 'search-no-name'};
  final bookUrl = RuleEngine.resolveUrl(base, LegadoRule.extract(rs['bookUrl'] as String? ?? '', first, base));

  var tocTarget = bookUrl;
  final tocUrl = (s['tocUrl'] as String? ?? '').trim();
  if (tocUrl.isNotEmpty) {
    var id = '';
    final pat = (s['tocIdPattern'] as String? ?? '').trim();
    if (pat.isNotEmpty) {
      try {
        id = RegExp(pat).firstMatch(bookUrl)?.group(1) ?? '';
      } catch (_) {}
    }
    tocTarget = RuleEngine.resolveUrl(bookUrl, tocUrl.replaceAll('%s', id));
  }
  final tocDoc = tocTarget == bookUrl
      ? html_parser.parse(await fetch(bookUrl, referer: base))
      : html_parser.parse(await fetch(tocTarget, referer: bookUrl));
  final rt = (s['ruleToc'] as Map?)?.cast<String, dynamic>() ?? {};
  final tocNodes = LegadoRule.selectNodes(rt['chapterList'] as String? ?? '', tocDoc, tocTarget);
  if (tocNodes.isEmpty) return {'host': hostOf(base), 'stage': 'toc-empty', 'book': bookName, 'toc': 0};

  final tryCount = tocNodes.length >= 2 ? 2 : tocNodes.length;
  var bestChars = 0;
  var bestSample = '';
  var bestChapter = '';
  for (var i = 0; i < tryCount; i++) {
    final href = LegadoRule.extract(rt['chapterUrl'] as String? ?? 'href', tocNodes[i], tocTarget);
    final cname = LegadoRule.extract(rt['chapterName'] as String? ?? 'text', tocNodes[i], tocTarget);
    final u = RuleEngine.resolveUrl(tocTarget, href);
    if (u.isEmpty) continue;
    List<String> paras;
    try {
      final chDoc = html_parser.parse(await fetch(u, referer: bookUrl));
      final rc = (s['ruleContent'] as Map?)?.cast<String, dynamic>() ?? {};
      final rawContent = LegadoRule.extract(rc['content'] as String? ?? '', chDoc, u);
      paras = RuleEngine.parseContent(rawContent, chDoc,
          cleanTxt: s['cleanTxt'] as String? ?? '', cleanTag: s['cleanTag'] as String? ?? '');
    } catch (_) {
      continue;
    }
    final joined = paras.join(' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (joined.length > bestChars) {
      bestChars = joined.length;
      bestSample = joined.length > 60 ? joined.substring(0, 60) : joined;
      bestChapter = cname;
    }
    if (bestChars >= 120) break;
  }
  return {'host': hostOf(base), 'stage': 'ok', 'book': bookName, 'chapter': bestChapter, 'toc': tocNodes.length, 'chars': bestChars, 'sample': bestSample};
}

Future<String> fetch(String url, {String method = 'GET', String? body, String? referer}) async {
  Object? e1;
  for (final useProxy in [true, false]) {
    try {
      return await _f(url, method: method, body: body, referer: referer, useProxy: useProxy);
    } catch (e) {
      e1 = e;
    }
  }
  throw e1 ?? Exception('fetch failed');
}

Future<String> _f(String url, {required String method, String? body, String? referer, required bool useProxy}) async {
  final c = HttpClient();
  if (useProxy) {
    final px = Platform.environment['HTTPS_PROXY'] ?? Platform.environment['HTTP_PROXY'];
    if (px != null && px.isNotEmpty) {
      try {
        final p = Uri.parse(px);
        c.findProxy = (u) => 'PROXY ${p.host}:${p.port}';
      } catch (_) {}
    }
  }
  try {
    final r = await c.openUrl(method, Uri.parse(url));
    r.headers.set('User-Agent', 'Mozilla/5.0 (Linux; Android 14; Pixel 7) AppleWebKit/537.36 Chrome/124.0 Mobile Safari/537.36');
    r.headers.set('Accept-Language', 'zh-CN,zh;q=0.9');
    if (referer != null && referer.isNotEmpty) r.headers.set('Referer', referer);
    if (method == 'POST' && body != null) {
      final bytes = utf8.encode(body);
      r.headers.contentType = ContentType('application', 'x-www-form-urlencoded');
      r.contentLength = bytes.length;
      r.add(bytes);
    }
    final resp = await r.close().timeout(const Duration(seconds: 10));
    final bs = await resp.fold<List<int>>(<int>[], (a, x) => a..addAll(x));
    if (resp.statusCode >= 400) throw HttpException('status ${resp.statusCode}');
    return decode(bs, resp.headers.contentType?.charset);
  } finally {
    c.close();
  }
}

String decode(List<int> b, String? cs) {
  var e = cs?.toLowerCase();
  if (e == null || e.isEmpty) {
    final hd = latin1.decode(b.length > 2048 ? b.sublist(0, 2048) : b);
    final m = RegExp("charset\\s*=\\s*[\"']?([\\w-]+)", caseSensitive: false).firstMatch(hd);
    e = m?.group(1)?.toLowerCase() ?? 'utf-8';
  }
  if (e == 'gbk' || e == 'gb2312' || e == 'gb18030') {
    try {
      return gbk.decode(b);
    } catch (_) {
      return utf8.decode(b, allowMalformed: true);
    }
  }
  return utf8.decode(b, allowMalformed: true);
}
