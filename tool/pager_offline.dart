// 离线验证正文规则：读 tool/fixdump/<host>.html，用 App 的规则引擎取正文
// 运行: dart run tool/pager_offline.dart <host> [rule]
import 'dart:convert';
import 'dart:io';

import '../lib/data/rule_eval.dart';

Future<void> main(List<String> args) async {
  final host = args.isNotEmpty ? args.first : 'www.biqu5200.com';
  final cands =
      jsonDecode(File('tool/batch1_candidates.json').readAsStringSync())
          as Map<String, dynamic>;
  final src = cands[host] as Map<String, dynamic>;
  final ruleContent = Map<String, dynamic>.from(src['ruleContent'] as Map);
  var rule = args.length > 1 ? args[1] : (ruleContent['content'] as String);
  final file = File('tool/fixdump/$host.html');
  final raw = file.readAsStringSync();
  final doc = RuleDoc(raw: raw, baseUrl: src['bookSourceUrl'] as String);
  final out = await RuleEval.strOfDoc(rule, doc);
  stdout.writeln('rule: $rule');
  stdout.writeln('raw html len: ${out.length}');
  // 粗略算文字
  final text = out
      .replaceAll(RegExp(r'<script[\s\S]*?</script>'), '')
      .replaceAll(RegExp(r'<[^>]+>'), '\n');
  final lines = text
      .split('\n')
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty && e != '&nbsp;')
      .toList();
  stdout.writeln('lines: ${lines.length}');
  stdout.writeln('chars: ${lines.fold<int>(0, (a, b) => a + b.length)}');
  for (final l in lines.take(6)) {
    stdout.writeln('  | ${l.length > 60 ? l.substring(0, 60) : l}');
  }
}