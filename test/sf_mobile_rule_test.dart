/// 用本地抓的真实样本验证菠萝包（SF）规则选择器是否命中。
/// 样本：.probe/sf_toc.html（目录）、.probe/sf_info.html（详情）、.probe/gn/sfacg.html（搜索）
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:moyue_reader/data/legado_rule.dart';

void main() {
  String? sample(String p) {
    final f = File(p);
    return f.existsSync() ? f.readAsStringSync() : null;
  }

  test('SF 搜索页规则能取到书名与书链', () {
    final raw = sample('.probe/gn/sfacg.html');
    if (raw == null) return;
    final doc = html_parser.parse(raw);
    final nodes = LegadoRule.selectNodes('a.orange_link2', doc.body);
    expect(nodes.length, greaterThan(3));
    final links = nodes
        .map((n) => LegadoRule.extract('href', n, 'https://s.sfacg.com'))
        .where((s) => s.contains('/Novel/'))
        .toList();
    expect(links, isNotEmpty);
    for (final l in links.take(3)) {
      final normalized = l.replaceAll(RegExp(r'https://book\.sfacg\.com'), 'https://m.sfacg.com');
      expect(normalized, startsWith('https://m.sfacg.com/Novel/'));
    }
  });

  test('SF 目录规则 .mulu_list a 能取到章节', () {
    final raw = sample('.probe/sf_toc.html');
    if (raw == null) return;
    final doc = html_parser.parse(raw);
    final nodes = LegadoRule.selectNodes('.mulu_list a', doc.body);
    expect(nodes.length, greaterThan(50), reason: '目录章节数应 > 50');
    final href = LegadoRule.extract('href', nodes.first, 'https://m.sfacg.com');
    expect(href, matches(r'/c/\d+/$'), reason: '章节链接应是 /c/<id>/ 形式，实际 $href');
    final name = LegadoRule.extract('text', nodes.first, 'https://m.sfacg.com');
    expect(name, contains('第一章'));
  });

  test('SF 详情规则能取到书名、简介、作者', () {
    final raw = sample('.probe/sf_info.html');
    if (raw == null) return;
    final doc = html_parser.parse(raw);
    String pick(String rule) => LegadoRule.extract(rule, doc.body, 'https://m.sfacg.com');
    expect(pick('.book_newtitle@text'), '天生阴命的我想入邪道');
    expect(pick('.book_bk_qs1@text'), contains('含着金钥匙出生'));
    final author = pick('.book_info3@text').replaceAll(RegExp(r' /.*'), '');
    expect(author, isNotEmpty);
  });
}
