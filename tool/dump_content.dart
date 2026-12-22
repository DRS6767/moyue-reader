// 调试脚本：打印指定源第一章的原始正文 HTML，用于排查断句问题
// 运行: dart run tool/dump_content.dart 香书小说
import 'dart:convert';
import 'dart:io';

import 'package:html/parser.dart' as hp;

import '../lib/data/rule_engine.dart';
import '../lib/data/net.dart';

Future<void> main(List<String> args) async {
  final want = args.isNotEmpty ? args.first : '香书小说';
  final raw = File('assets/sources.json').readAsStringSync();
  final list = (jsonDecode(raw) as List).cast<Map<String, dynamic>>();
  final s = list.firstWhere((e) => e['bookSourceName'] == want);

  final base = s['bookSourceUrl'] as String;
  final su = _splitUrl(s['searchUrl'] as String);
  final body = (su.$2?['body'] as String?)?.replaceAll('{{key}}', '斗破苍穹');
  final r = await Net.get(
    su.$1,
    method: (su.$2?['method'] as String?) ?? 'GET',
    body: body,
    headers: const {'Content-Type': 'application/x-www-form-urlencoded'},
  );
  final doc = hp.parse(r.body);
  final listSel = s['ruleSearch']['bookList'] as String;
  final urlSel = s['ruleSearch']['bookUrl'] as String;
  final rows = RuleEngine.selectList(listSel, doc, base);
  final bookUrl = RuleEngine.extract(urlSel, rows.first, base);
  stdout.writeln('bookUrl=$bookUrl');

  final info = await Net.get(RuleEngine.resolveUrl(base, bookUrl));
  final toc = RuleEngine.selectList(s['ruleToc']['chapterList'] as String, hp.parse(info.body), base);
  final chUrl = RuleEngine.extract(s['ruleToc']['chapterUrl'] as String, toc.first, base);
  stdout.writeln('chapter1=$chUrl');

  final page = await Net.get(RuleEngine.resolveUrl(base, chUrl));
  final chDoc = hp.parse(page.body);
  final contentHtml = RuleEngine.extract(
      s['ruleContent']['content'] as String, chDoc, base);
  final i = contentHtml.indexOf('因为大');
  stdout.writeln('\n--- 原 HTML 片段 ---');
  stdout.writeln(i < 0 ? contentHtml.substring(0, 600) : contentHtml.substring(i - 120, i + 120));
  stdout.writeln('\n--- 分段结果前 6 段 ---');
  final lines = RuleEngine.parseContent(contentHtml, null,
      cleanTxt: s['cleanTxt'] ?? '', cleanTag: s['cleanTag'] ?? '');
  for (final l in lines.take(6)) {
    stdout.writeln('[${l.length}] $l');
  }
}

(String, Map<String, dynamic>?) _splitUrl(String u) {
  final i = u.indexOf(',{');
  if (i < 0) return (u, null);
  return (u.substring(0, i), jsonDecode(u.substring(i + 1)) as Map<String, dynamic>);
}
