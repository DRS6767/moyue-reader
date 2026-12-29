/// 2026-12-29 智能体团队交卷源：锁定实网通过规则与二进制索引。
library;
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import '../lib/data/source_bin.dart';
void main() {
  test('内置索引保留7条团队实网验收源，禁用项不误启用', () {
    final decoded = decodeSourcesBin(File('assets/sources_bin.bin').readAsBytesSync());
    expect(decoded, isNotNull);
    const expected = <String, String>{
      'https://xinxs.la': '新小说',
      'https://shuqidao.com': '书旗岛',
      'https://www.xbiquge77.com': '笔趣阁(xbiquge77)',
      'http://www.biqutu.info': '爱笔楼(biqutu)',
      'https://347xs.com': '347xs.com',
      'https://www.pinshuzhai.com': '品书斋 pinshuzhai.com',
      'https://book.sfacg.com': 'SF轻小说',
    };
    final found = decoded!.where((s) => expected.containsKey(s.url)).toList();
    expect(found.length, expected.length, reason: '7条实测源应各保留一条');
    final byUrl = {for (final s in found) s.url: s};
    for (final e in expected.entries) {
      final s = byUrl[e.key];
      expect(s, isNotNull, reason: '内置索引缺少 ${e.key}');
      expect(s!.name, e.value);
      expect(s.enabled, isTrue);
      expect(s.group, contains('实测新增'));
    }
    expect(byUrl['https://book.sfacg.com']!.goSite, 'sfacg');
    expect(byUrl['https://www.xbiquge77.com']!.ruleSearch['bookList'], 'div.so_list div.bookbox');
    expect(byUrl['https://347xs.com']!.ruleToc['chapterList'], 'div.chapter-grid a');
    expect(byUrl['https://www.pinshuzhai.com']!.ruleContent['content'], '#chapter>div:last-child>div:nth-child(2)@html');
    for (final u in ['https://www.zhaobiquge.com','https://m.kudushu.org']) {
      expect(decoded.where((s) => s.url == u && s.enabled).isEmpty, isTrue, reason: '$u 实网未通过，不能启用');
    }
  });
}