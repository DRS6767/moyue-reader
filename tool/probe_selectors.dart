// 在本地 HTML 上验证选择器是否命中（排查封面/简介回退规则）
// 运行: dart run tool/probe_selectors.dart /tmp/b.html
import 'dart:io';

import 'package:html/parser.dart' as hp;

import '../lib/data/rule_engine.dart';

void main(List<String> args) {
  final path = args.isNotEmpty ? args.first : '/tmp/b.html';
  final doc = hp.parse(File(path).readAsStringSync());
  const sels = [
    '#fmimg img@src',
    '#maininfo img@src',
    '.book-img img@src',
    'meta[property="og:image"]@content',
    '#intro@text',
    '#intro@html',
  ];
  for (final s in sels) {
    String v;
    try {
      v = RuleEngine.extract(s, doc, 'http://www.ibiqugu.net/7/7877/');
    } catch (e) {
      v = 'EXCEPTION $e';
    }
    final short = v.length > 90 ? '${v.substring(0, 90)}…' : v;
    stdout.writeln('${s.padRight(36)} => ${short.replaceAll('\n', ' ')}');
  }
}
