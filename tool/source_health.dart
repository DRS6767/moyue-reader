// 书源体检：拿真实请求跑一遍「搜索 → 目录 → 正文/图片」，把结果回填到源文件。
//
// 运行（项目根目录）:
//   dart run tool/source_health.dart --in assets/sources_extra.json \
//        --out assets/sources_extra.json --report tool/health_report.json \
//        --kind novel --limit 0 --concurrency 6
//
// 判定：
//   ok    搜索有结果 + 能取到目录（小说还要能取到正文 / 漫画要能取到图片）
//   login 源没坏，但站点要求登录（401/403 或正文区是「请登录查看」）
//   weak  只能搜索，目录或正文拿不到（规则部分失配）
//   empty 请求成功但没有搜索结果（站点改版 / 关键词没命中）
//   dead  超时、HTTP 错误、DNS 失败
//
// 只有 ok 的源会把 enabled 置为 true，其余保持关闭，原因写进 bookSourceComment；
// login 的源额外写 `needsLogin: true`，App 里启用它时引导站内登录。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;

import '../lib/data/legado_rule.dart';
import '../lib/data/models.dart';
import '../lib/data/net.dart';
import '../lib/data/rule_engine.dart';

Future<void> main(List<String> args) async {
  final opts = _parseArgs(args);
  final inPath = opts['in'] ?? 'assets/sources_extra.json';
  final outPath = opts['out'] ?? inPath;
  final reportPath = opts['report'] ?? 'tool/health_report.json';
  final kind = opts['kind'] ?? 'all';
  final limit = int.tryParse(opts['limit'] ?? '0') ?? 0;
  final concurrency = int.tryParse(opts['concurrency'] ?? '10') ?? 10;

  final raw = File(inPath).readAsStringSync();
  final items = (jsonDecode(raw) as List).cast<Map<String, dynamic>>();

  final targets = items.where((j) {
    // 规则是加密串 / 脚本的源在导入阶段就标了 [不可用]，
    // 它们必然跑不通，跳过可省掉几十分钟的无谓超时。
    if ((j['bookSourceComment'] as String? ?? '').startsWith('[不可用]')) {
      return false;
    }
    final type = j['mediaType'] == 'comic' ? 1 : (j['bookSourceType'] as int? ?? 0);
    if (kind == 'novel' && type != 0) return false;
    if (kind == 'comic' && type != 1 && type != 2) return false;
    return (j['searchUrl'] as String? ?? '').trim().isNotEmpty;
  }).toList();
  final picked = limit > 0 && targets.length > limit
      ? targets.sublist(0, limit)
      : targets;

  stdout.writeln('probe ${picked.length} sources, concurrency=$concurrency');

  final results = <String, _Probe>{};
  var running = 0;
  var index = 0;
  final done = Completer<void>();
  var finished = 0;

  void pump() {
    while (running < concurrency && index < picked.length) {
      final j = picked[index++];
      final src = BookSource.fromJson(j);
      running++;
      _probe(src)
          // 硬超时兜底：DNS 黑洞、巨型页面上的正则回溯都可能让单个源卡几分钟，
          // 不设上限时整个体检会看起来「卡死」（实测 8 并发跑 27 分钟没结果）。
          .timeout(const Duration(seconds: 45), onTimeout: () {
            return _Probe('dead', 45000, note: '体检超时');
          })
          .then((r) {
            results[src.url] = r;
          })
          .catchError((e) {
            results[src.url] = _Probe.dead('$e');
          })
          .whenComplete(() {
            running--;
            finished++;
            if (finished % 10 == 0) {
              stdout.writeln('  ...$finished/${picked.length}');
            }
            if (finished == picked.length) {
              done.complete();
            } else {
              pump();
            }
          });
    }
    if (picked.isEmpty) done.complete();
  }

  pump();
  await done.future;

  // 回填结果
  final stat = <String, int>{};
  for (final j in items) {
    final url = j['bookSourceUrl'] as String? ?? '';
    final r = results[url];
    if (r == null) continue;
    stat[r.state] = (stat[r.state] ?? 0) + 1;
    j['enabled'] = r.state == 'ok';
    // `login` 的源没坏，只是要登录。标记出来，App 里启用它时弹站内登录页；
    // 默认仍然关着，避免用户一打开书城全是「请登录」。
    if (r.state == 'login') {
      j['needsLogin'] = true;
    } else {
      j.remove('needsLogin');
    }
    final note = r.note.isEmpty ? '' : ' | 体检: ${r.note}';
    final base = (j['bookSourceComment'] as String? ?? '')
        .replaceAll(RegExp(r' \| 体检: .*$'), '');
    j['bookSourceComment'] = '${_short(base, 200)}$note';
    if (r.state == 'ok') j['healthMs'] = r.ms;
  }

  File(outPath).writeAsStringSync(
    const JsonEncoder.withIndent(null).convert(items),
  );
  File(reportPath).writeAsStringSync(
    const JsonEncoder.withIndent('  ').convert({
      'time': DateTime.now().toIso8601String(),
      'total': picked.length,
      'stat': stat,
      'detail': {
        for (final e in results.entries)
          e.key: {
            'state': e.value.state,
            'ms': e.value.ms,
            'books': e.value.books,
            'toc': e.value.toc,
            'pages': e.value.pages,
            'note': e.value.note,
          },
      },
    }),
  );

  final ok = stat['ok'] ?? 0;
  stdout.writeln('\nresult: ok=$ok login=${stat['login'] ?? 0} '
      'weak=${stat['weak'] ?? 0} empty=${stat['empty'] ?? 0} '
      'dead=${stat['dead'] ?? 0}');
  stdout.writeln('written $outPath');
}

String _short(String s, int n) => s.length <= n ? s : '${s.substring(0, n - 1)}…';

Map<String, String> _parseArgs(List<String> a) {
  final m = <String, String>{};
  for (var i = 0; i < a.length; i++) {
    if (a[i].startsWith('--') && i + 1 < a.length) {
      m[a[i].substring(2)] = a[i + 1];
      i++;
    }
  }
  return m;
}

class _Probe {
  _Probe(this.state, this.ms, {this.books = 0, this.toc = 0, this.pages = 0, this.note = ''});
  final String state;
  final int ms;
  final int books;
  final int toc;
  final int pages;
  final String note;

  factory _Probe.dead(String note) => _Probe('dead', 0, note: _short(note, 80));
}

Future<_Probe> _probe(BookSource src) async {
  final sw = Stopwatch()..start();
  try {
    // 一个关键词搜不到不代表源坏了（垂直站关键词命中率差异很大），
    // 换第二个词再试一次，两次都空才判定 empty。
    final kws = src.type == MediaKind.comic
        ? const ['海贼', '斗罗']
        : const ['斗破', '凡人修仙'];

    _Hit? hit;
    var lastNote = '搜索无结果';
    for (final kw in kws) {
      final r = await _searchOnce(src, kw);
      if (r.error != null) {
        // 401/403 单独算一类：源没坏，只是要登录。这类保留给用户
        // 启用时在站内登录（和文库书城同一套 WebView 方案）。
        if (r.needsLogin) {
          return _Probe('login', sw.elapsedMilliseconds, note: r.error!);
        }
        return _Probe('dead', sw.elapsedMilliseconds, note: r.error!);
      }
      if (r.bookUrl.isNotEmpty) {
        hit = _Hit(r.name, r.bookUrl, r.rows);
        break;
      }
      lastNote = r.note ?? '搜索无结果';
    }
    if (hit == null) {
      return _Probe('empty', sw.elapsedMilliseconds, note: lastNote);
    }

    final bookUrl = hit.bookUrl;
    final tocRule = src.ruleToc['chapterList'] ?? '';
    final contentRule = src.ruleContent['content'] ?? '';

    // 目录
    final infoRes = await _get(bookUrl, src, tocRule);
    if (infoRes.status == 401 || infoRes.status == 403) {
      return _Probe(
        _isChallenge(infoRes.body) ? 'dead' : 'login',
        sw.elapsedMilliseconds,
        books: hit.rows,
        note: 'HTTP ${infoRes.status}',
      );
    }
    final infoDoc = html_parser.parse(infoRes.body);
    final tocNodes = LegadoRule.selectNodes(tocRule, infoDoc, bookUrl);
    if (tocNodes.isEmpty) {
      return _Probe(
        _looksLikeLogin(infoRes.body) ? 'login' : 'weak',
        sw.elapsedMilliseconds,
        books: hit.rows,
        note: '目录为空: ${hit.name}',
      );
    }

    // 第一章
    var chUrl = '';
    for (final n in tocNodes) {
      final h = LegadoRule.extract(
        src.ruleToc['chapterUrl'] ?? 'href',
        n,
        bookUrl,
      );
      if (h.trim().isEmpty) continue;
      chUrl = RuleEngine.resolveUrl(bookUrl, h);
      break;
    }
    if (chUrl.isEmpty) {
      return _Probe('weak', sw.elapsedMilliseconds,
          books: hit.rows, toc: tocNodes.length, note: '章节链接为空');
    }

    final chRes = await _get(chUrl, src, contentRule);
    if (chRes.status == 401 || chRes.status == 403) {
      return _Probe(
        _isChallenge(chRes.body) ? 'dead' : 'login',
        sw.elapsedMilliseconds,
        books: hit.rows,
        toc: tocNodes.length,
        note: 'HTTP ${chRes.status}',
      );
    }
    final chDoc = html_parser.parse(chRes.body);
    final rawContent = LegadoRule.extract(contentRule, chDoc, chUrl);
    if (rawContent.trim().isEmpty) {
      return _Probe(
        _looksLikeLogin(chRes.body) ? 'login' : 'weak',
        sw.elapsedMilliseconds,
        books: hit.rows,
        toc: tocNodes.length,
        note: '正文/图片规则无输出',
      );
    }

    if (src.type == MediaKind.comic) {
      final imgs = _imgCount(contentRule, chDoc, rawContent, chUrl);
      if (imgs == 0) {
        return _Probe(
          _looksLikeLogin(chRes.body) ? 'login' : 'weak',
          sw.elapsedMilliseconds,
          books: hit.rows,
          toc: tocNodes.length,
          note: '提取不到图片地址',
        );
      }
      return _Probe('ok', sw.elapsedMilliseconds,
          books: hit.rows, toc: tocNodes.length, pages: imgs);
    }

    final paras = RuleEngine.parseContent(
      rawContent,
      chDoc,
      cleanTxt: src.cleanTxt,
      cleanTag: src.cleanTag,
    );
    final chars = paras.join().length;
    if (chars < 200) {
      return _Probe('weak', sw.elapsedMilliseconds,
          books: hit.rows,
          toc: tocNodes.length,
          note: '正文过短($chars 字)');
    }
    return _Probe('ok', sw.elapsedMilliseconds,
        books: hit.rows, toc: tocNodes.length, pages: chars);
  } catch (e) {
    sw.stop();
    final s = '$e';
    final note = s.contains('SocketException')
        ? '连不上'
        : s.contains('Timeout') || s.contains('timeout')
            ? '超时'
            : s.split('\n').first;
    return _Probe('dead', sw.elapsedMilliseconds, note: _short(note, 80));
  }
}

class _Hit {
  _Hit(this.name, this.bookUrl, this.rows);
  final String name;
  final String bookUrl;
  final int rows;
}

class _SearchOnce {
  _SearchOnce({
    this.name = '',
    this.bookUrl = '',
    this.rows = 0,
    this.note,
    this.error,
    this.needsLogin = false,
  });
  final String name;
  final String bookUrl;
  final int rows;
  final String? note;
  final String? error;
  final bool needsLogin;
}

/// 搜一次：返回第一本可用书。网络层错误放 error，规则层空放 note。
Future<_SearchOnce> _searchOnce(BookSource src, String keyword) async {
  final req = _searchUrl(src, keyword);
  if (req == null) return _SearchOnce(error: '搜索地址为空');
  if (req.webView) return _SearchOnce(error: '需要网页渲染（webView 规则）');

  final res = await Net.get(
    req.url,
    method: req.method,
    body: req.body,
    referer: src.url,
    headers: req.headers.isEmpty ? null : req.headers,
    timeout: const Duration(seconds: 6),
  );
  if (res.status == 401 || res.status == 403) {
    // 403 有两种：真·要登录，和 Cloudflare 人机校验。后者登录也解决不了，
    // 按 dead 处理；只有前者才保留给「启用时引导登录」。
    if (_isChallenge(res.body)) {
      return _SearchOnce(error: 'Cloudflare 拦截');
    }
    return _SearchOnce(error: 'HTTP ${res.status}', needsLogin: true);
  }
  if (res.status >= 400) {
    return _SearchOnce(error: 'HTTP ${res.status}');
  }
  final doc = html_parser.parse(res.body);
  final nodes = LegadoRule.selectNodes(
    src.ruleSearch['bookList'] ?? '',
    doc,
    src.url,
  );
  if (nodes.isEmpty) return _SearchOnce(note: '搜索无结果($keyword)');

  for (final n in nodes) {
    final nm = LegadoRule.extract(src.ruleSearch['name'] ?? '', n, src.url);
    final u = LegadoRule.extract(src.ruleSearch['bookUrl'] ?? '', n, src.url);
    if (nm.isEmpty || u.trim().isEmpty) continue;
    return _SearchOnce(
      name: nm,
      bookUrl: RuleEngine.resolveUrl(src.url, u),
      rows: nodes.length,
    );
  }
  return _SearchOnce(rows: nodes.length, note: '列表命中但取不到书名/链接');
}

class _Req {
  _Req(this.url, this.method, this.body, this.headers, this.webView);
  final String url;
  final String method;
  final String? body;
  final Map<String, String> headers;

  /// 规则带 `"webView": true`：要靠真实浏览器渲染（多半是 JS 站点），
  /// 纯 HTTP 抓取永远拿不到结果，和「坏了」等价。
  final bool webView;
}

_Req? _searchUrl(BookSource src, String keyword) {
  var s = src.searchUrl.trim();
  if (s.isEmpty) return null;
  var method = 'GET';
  String? body;
  var webView = false;
  final headers = <String, String>{};
  // `url,{json}` 后缀，JSON 可能被格式化过（`, \n {`），不能只认紧挨着的 `,{`
  final braceMatch = RegExp(r',\s*\{').firstMatch(s);
  if (braceMatch != null && braceMatch.start > 0) {
    try {
      final opt = jsonDecode(s.substring(braceMatch.start + 1)) as Map;
      method = (opt['method'] as String? ?? 'GET').toUpperCase();
      body = opt['body'] as String?;
      webView = opt['webView'] == true;
      final h = opt['headers'];
      // 异次元/多数的搜索请求头写在 searchUrl 的 JSON 后缀里
      if (h is Map) {
        h.forEach((k, v) {
          final key = '$k'.trim();
          final val = '$v'.trim();
          if (key.isNotEmpty && val.isNotEmpty) headers[key] = val;
        });
      }
    } catch (_) {}
    s = s.substring(0, braceMatch.start);
  }
  // 少数源把请求头写进 bookList 规则的 `@Header:{...}` 尾缀
  headers.addAll(LegadoRule.headersOf(
    src.ruleSearch['bookList'] ?? '',
    baseUrl: src.url,
  ));

  var url = RuleEngine.resolveUrl(src.url, s);
  // 与 App 内 SourceRepo 走同一个模板展开，避免「体检能过、实际搜不到」
  url = LegadoRule.fillTemplate(url, key: keyword, baseUrl: src.url);
  if (body != null) {
    body = LegadoRule.fillTemplate(body, key: keyword, baseUrl: src.url);
  }
  return _Req(url, method, body, headers, webView);
}

/// 体检也要带上规则里声明的请求头，否则防盗链 / 要 Referer 的源会被误判成 dead。
Future<FetchResult> _get(
  String url,
  BookSource src,
  String rule, {
  Duration timeout = const Duration(seconds: 6),
}) {
  final h = LegadoRule.headersOf(rule, baseUrl: src.url);
  return Net.get(
    url,
    referer: src.url,
    headers: h.isEmpty ? null : h,
    timeout: timeout,
  );
}

/// 站点要求登录的特征。只认中文文案——`login` 这类词在导航里到处都是，
/// 拿它判断会把正常站点全判成需登录。
final RegExp _loginHint = RegExp(
  r'请先?登录|登录后(?:才能)?(?:查看|阅读|可见)|未登录|登录已失效|'
  r'会员专享|VIP专享|开通会员|购买后(?:查看|阅读)',
);

bool _looksLikeLogin(String body) => _loginHint.hasMatch(body);

/// Cloudflare / 人机校验页的特征。
bool _isChallenge(String body) {
  final s = body.length > 4096 ? body.substring(0, 4096) : body;
  return s.contains('cf-browser-verification') ||
      s.contains('cf-chl') ||
      s.contains('Just a moment') ||
      s.contains('Attention Required') ||
      s.contains('challenge-platform');
}

int _imgCount(String rule, Document doc, String raw, String baseUrl) {
  final seen = <String>{};
  final lastSeg = rule.trim().split('@').last.trim().toLowerCase();
  const imgAttrs = {
    'data-src',
    'data-original',
    'data-lazy-src',
    'data-echo',
    'data-url',
    'src',
    'content',
  };
  if (imgAttrs.contains(lastSeg)) {
    for (final n in LegadoRule.selectNodes(rule, doc)) {
      for (final a in imgAttrs) {
        final v = n.attributes[a];
        if (v != null && v.trim().isNotEmpty) {
          seen.add(v.trim());
          break;
        }
      }
    }
  }
  if (seen.isEmpty) {
    for (final m in RegExp(r'<img\b[^>]*>', caseSensitive: false).allMatches(raw)) {
      final a = RegExp(
        r'''(?:data-src|data-original|src)\s*=\s*["']([^"']+)["']''',
        caseSensitive: false,
      ).firstMatch(m.group(0)!);
      if (a != null) seen.add(a.group(1)!);
    }
  }
  // 只算能拼成绝对地址的，避免 `javascript:;`、`#` 这类占位符把死源算成 ok
  return seen
      .map((u) => RuleEngine.resolveUrl(baseUrl, u))
      .where((u) => u.startsWith('http'))
      .toSet()
      .length;
}
