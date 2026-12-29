/// 实测入库的付费新书源：防止 JSON 合并、二进制重建或后续瘦身时静默丢失规则。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../lib/data/source_bin.dart';

void main() {
  test('内置索引保留实测付费新书源，旧梦书中文已升级且不重复', () {
    final decoded = decodeSourcesBin(File('assets/sources_bin.bin').readAsBytesSync());
    expect(decoded, isNotNull);
    final expected = <String, String>{
      'http://www.77shuku.info': '77书库',
      'http://www.4020xs.com': '4020小说网',
      'http://www.rulianshi.cc': '如炼小说网',
      'https://www.xbiqusa.net': '选笔阁',
      'http://www.mcxs.la': '梦书中文',
      'http://wujiwx.info': '无界文学网',
      'http://www.xuanshu.info': '选书网',
      'http://www.pksge.la': '飘天文学',
      'http://www.shuhuanghuang.org': '书荒荒小说网',
      'http://www.gdbzkz.la': '书海阁',
      'http://www.wenxuesk.la': '无限小说网',
      'http://www.qiushu.info': '求书网',
      'http://www.xbotaodz.info': '快眼看书',
      'http://www.janpn.org': '键盘小说网',
    };
    final found = decoded!.where((s) => expected.containsKey(s.url)).toList();
    expect(found.length, expected.length, reason: '实测源应各保留一条，不能因重名/去重丢失');
    final byUrl = {for (final s in found) s.url: s};
    for (final e in expected.entries) {
      final s = byUrl[e.key];
      expect(s, isNotNull, reason: '内置索引缺少 ${e.key}');
      expect(s!.name, e.value);
      expect(s.enabled, isTrue, reason: '${e.key} 应默认启用');
      expect(s.canSearch, isTrue, reason: '${e.key} 必须有搜索地址');
      expect(s.searchUrl, contains('{{key}}'));
      // 搜索/详情有站点字段空缺时由通用解析兜底；资产测试锁定关键字段不为空、其余槽位仍在。
      for (final field in ['bookList', 'name', 'bookUrl']) {
        expect(s.ruleSearch[field]?.trim(), isNotEmpty, reason: '${e.key} ruleSearch.$field');
      }
      for (final field in ['author', 'coverUrl', 'intro']) {
        expect(s.ruleSearch.containsKey(field), isTrue, reason: '${e.key} ruleSearch.$field 槽位');
      }
      for (final field in ['name', 'author']) {
        expect(s.ruleBookInfo[field]?.trim(), isNotEmpty, reason: '${e.key} ruleBookInfo.$field');
      }
      for (final field in ['coverUrl', 'intro']) {
        expect(s.ruleBookInfo.containsKey(field), isTrue, reason: '${e.key} ruleBookInfo.$field 槽位');
      }
      for (final field in ['chapterList', 'chapterName', 'chapterUrl']) {
        expect(s.ruleToc[field]?.trim(), isNotEmpty, reason: '${e.key} ruleToc.$field');
      }
      expect(s.ruleContent['content'], contains('@html'), reason: '${e.key} 应保留 HTML 供分段解析');
      expect(s.comment, contains('2026-12-28'), reason: '${e.key} 应记录实网验收日期');
    }
    final mcxs = byUrl['http://www.mcxs.la']!;
    expect(mcxs.group, 'core');
    expect(mcxs.searchUrl, 'http://www.mcxs.la/search.html?name={{key}}');
    expect(mcxs.searchUrl, isNot(contains('POST')));
    expect(mcxs.ruleContent['content'], isNot('#content@html'));
    expect(mcxs.ruleToc['chapterList'], '#list dl dd:nth-child(n+15)');
    expect(mcxs.goSite, isEmpty, reason: '验证的是规则本身，不能误走站点专用适配器');
  });
}