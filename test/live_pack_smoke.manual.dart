/// 整包冒烟：sources_live.json 能不能被 App 的 BookSource 全部读进来，
/// 关键字段有没有缺失、占位符有没有写错。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../lib/data/models.dart';

void main() {
  test('sources_live 整包体检', () {
    final raw = jsonDecode(File('assets/sources_live.json').readAsStringSync())
        as List;
    // ignore: avoid_print
    print('条数 ${raw.length}');
    var err = 0;
    final hosts = <String>{};
    for (final e in raw) {
      final s = BookSource.fromJson(Map<String, dynamic>.from(e as Map));
      if (s.url.isEmpty) {
        // ignore: avoid_print
        print('  ✗ 无 bookSourceUrl: ${s.name}');
        err++;
      }
      if (!hosts.add(s.url.toLowerCase().replaceAll(RegExp(r'/$'), ''))) {
        // ignore: avoid_print
        print('  ✗ 域名重复: ${s.url}');
        err++;
      }
      if (s.type != MediaKind.novel) {
        // ignore: avoid_print
        print('  ✗ 不是小说: ${s.name}');
        err++;
      }
      final su = s.searchUrl;
      final toc = s.ruleToc['chapterList'] ?? '';
      final body = s.ruleContent['content'] ?? '';
      if (!s.canSearch) {
        // ignore: avoid_print
        print('  ✗ 无 searchUrl: $su');
        err++;
      }
      if (toc.isEmpty || body.isEmpty) {
        // ignore: avoid_print
        print('  ✗ 规则不全: ${s.name} toc=$toc body=$body');
        err++;
      }
      // 占位符只认 {{key}} / {{keyGBK}}，别的写法 App 不展开
      for (final bad in ['{utf8}', '{gbk}', '{keyutf8}', '{keygbk}']) {
        if (su.contains(bad)) {
          // ignore: avoid_print
          print('  ✗ 占位符错 $bad: ${s.name} → $su');
          err++;
        }
      }
      // 选择器必须落到链接上：要么末尾是 `a`，要么末尾是 `a.<class>`（如
      // `.catalog-grid a.catalog-chapter` —— 取的是带 class 的链接，完全合法）。
      for (final v in [toc, s.ruleSearch['bookList'] ?? '']) {
        if (v.isEmpty) continue;
        final last = v.trim().split(RegExp(r'\s+')).last;
        final ok = last == 'a' ||
            last.startsWith('a.') ||
            last.startsWith('a#') ||
            last.startsWith('a[') ||
            last.contains('@');
        if (!ok) {
          // ignore: avoid_print
          print('  ✗ 选择器没落到链接: ${s.name} → $v');
          err++;
        }
      }
    }
    // ignore: avoid_print
    print('问题 $err 条');
    expect(err, 0);
  });
}
