// 端到端验证脚本：用 App 内同一套规则引擎抓真实页面
// 运行: dart run tool/verify_rules.dart [关键词]
import 'dart:convert';
import 'dart:io';

import 'package:fast_gbk/fast_gbk.dart';
import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;

import '../lib/data/rule_engine.dart';

Future<void> main(List<String> args) async {
  final kw = args.isNotEmpty ? args.first : '斗破';
  final raw = File('assets/sources.json').readAsStringSync();
  final list = (jsonDecode(raw) as List).cast<Map<String, dynamic>>();
  final targets = list
      .where((e) => e['enabled'] == true && (e['searchUrl'] as String).isNotEmpty)
      .toList();

  stdout.writeln('验证 ${targets.length} 个启用源，关键词「$kw」\n');
  var pass = 0;

  for (final s in targets) {
    final name = s['bookSourceName'] as String;
    final base = s['bookSourceUrl'] as String;
    try {
      final r = await _run(s, base, kw);
      if (r == null) {
        stdout.writeln('✗ $name  搜索无结果');
        continue;
      }
      final ok = r.toc > 0 && r.content > 0;
      if (ok) pass++;
        stdout.writeln('${ok ? "✓" : "△"} $name  (结果 ${r.rows} 行)');
      stdout.writeln('   书籍: ${r.book}');
      stdout.writeln('   目录: ${r.toc} 章   正文: ${r.content} 段');
      if (r.preview.isNotEmpty) {
        stdout.writeln('   正文预览: ${r.preview}');
      }
      if (!ok) stdout.writeln('   ⚠ 目录或正文提取失败');
    } catch (e) {
      stdout.writeln('✗ $name  ${e.toString().split('\n').first}');
    }
  }
  stdout.writeln('\n四个环节全通: $pass/${targets.length}');
}

class _R {
  final String book;
  final int toc;
  final int content;
  final String preview;
  final int rows;
  _R(this.book, this.toc, this.content, this.preview, this.rows);
}

Future<_R?> _run(Map<String, dynamic> s, String base, String kw) async {
  final su = s['searchUrl'] as String;
  var url = su;
  var method = 'GET';
  String? body;
  final brace = su.indexOf(',{');
  if (brace > 0) {
    url = su.substring(0, brace);
    final opt = jsonDecode(su.substring(brace + 1)) as Map;
    method = (opt['method'] as String? ?? 'GET').toUpperCase();
    body = opt['body'] as String?;
  }
  final k = Uri.encodeQueryComponent(kw);
  url = url.replaceAll('{{key}}', k);
  body = body?.replaceAll('{{key}}', k);

  final searchDoc =
      html_parser.parse(await _fetch(url, method: method, body: body, referer: base));
  final rs = (s['ruleSearch'] as Map).cast<String, dynamic>();
  final nodes =
      RuleEngine.selectList(rs['bookList'] as String? ?? '', searchDoc, base);
  if (nodes.isEmpty) return null;

  Element? first;
  var bookName = '';
  for (final n in nodes) {
    final nm = RuleEngine.extract(rs['name'] as String? ?? '', n, base);
    if (nm.isNotEmpty) {
      first = n;
      bookName = nm;
      break;
    }
  }
  if (first == null) return null;
  final bookUrl = RuleEngine.resolveUrl(
      base, RuleEngine.extract(rs['bookUrl'] as String? ?? '', first, base));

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
    if (id.isNotEmpty || !tocUrl.contains('%s')) {
      tocTarget = RuleEngine.resolveUrl(bookUrl, tocUrl.replaceAll('%s', id));
    }
  }

  final infoDoc = html_parser.parse(await _fetch(bookUrl, referer: base));
  final tocDoc = tocTarget == bookUrl
      ? infoDoc
      : html_parser.parse(await _fetch(tocTarget, referer: bookUrl));
  final ri = (s['ruleBookInfo'] as Map).cast<String, dynamic>();
  RuleEngine.extract(ri['intro'] as String? ?? '', infoDoc, bookUrl);

  final rt = (s['ruleToc'] as Map).cast<String, dynamic>();
  final tocNodes = RuleEngine.selectList(
      rt['chapterList'] as String? ?? '', tocDoc, tocTarget);
  if (tocNodes.isEmpty) return _R(bookName, 0, 0, '', nodes.length);

  final chName = RuleEngine.extract(
      rt['chapterName'] as String? ?? 'text', tocNodes.first, tocTarget);
  final chHref = RuleEngine.extract(
      rt['chapterUrl'] as String? ?? 'href', tocNodes.first, tocTarget);
  final chUrl = RuleEngine.resolveUrl(tocTarget, chHref);

  final chDoc = html_parser.parse(await _fetch(chUrl, referer: bookUrl));
  final rc = (s['ruleContent'] as Map).cast<String, dynamic>();
  final rawContent =
      RuleEngine.extract(rc['content'] as String? ?? '', chDoc, chUrl);
  final paras = RuleEngine.parseContent(rawContent, chDoc,
      cleanTxt: s['cleanTxt'] as String? ?? '',
      cleanTag: s['cleanTag'] as String? ?? '');

  final joined = paras.join(' ').replaceAll(RegExp(r'\s+'), ' ');
  return _R(
    '$bookName → $chName',
    tocNodes.length,
    paras.length,
    joined.length > 50 ? '${joined.substring(0, 50)}…' : joined,
    nodes.length,
  );
}

Future<String> _fetch(String url,
    {String method = 'GET', String? body, String? referer}) async {
  final client = HttpClient();
  try {
    final req = await client.openUrl(method, Uri.parse(url));
    req.headers.set('User-Agent',
        'Mozilla/5.0 (Linux; Android 14; Pixel 7) AppleWebKit/537.36 Chrome/124.0 Mobile Safari/537.36');
    req.headers.set('Accept-Language', 'zh-CN,zh;q=0.9');
    if (referer != null) req.headers.set('Referer', referer);
    if (method == 'POST' && body != null) {
      req.headers.contentType =
          ContentType('application', 'x-www-form-urlencoded');
      req.add(utf8.encode(body));
    }
    final resp = await req.close().timeout(const Duration(seconds: 18));
    final bytes = await resp.fold<List<int>>(<int>[], (a, b) => a..addAll(b));
    return _decode(bytes, resp.headers.contentType?.charset);
  } finally {
    client.close();
  }
}

String _decode(List<int> bytes, String? charset) {
  var enc = charset?.toLowerCase();
  if (enc == null || enc.isEmpty) {
    final head =
        latin1.decode(bytes.length > 2048 ? bytes.sublist(0, 2048) : bytes);
    final m = RegExp(r'''charset\s*=\s*["']?([\w-]+)''', caseSensitive: false)
        .firstMatch(head);
    enc = m?.group(1)?.toLowerCase() ?? 'utf-8';
  }
  if (enc == 'gb2312' || enc == 'gbk' || enc == 'gb18030') {
    try {
      return gbk.decode(bytes);
    } catch (_) {
      return utf8.decode(bytes, allowMalformed: true);
    }
  }
  return utf8.decode(bytes, allowMalformed: true);
}
