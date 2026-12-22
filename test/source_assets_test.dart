/// 内置源资产的「出厂质检」。
///
/// 这两个 JSON 是随包发布的，一旦格式写坏（少字段、加密串没解开、
/// 重复条目）用户侧的表象是「书源列表里一堆点不动的东西」，
/// 而静态检查看不出来。这里用最便宜的断言把住底线。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/models.dart';

List<Map<String, dynamic>> _load(String path) {
  final f = File(path);
  expect(f.existsSync(), isTrue, reason: '$path 不存在');
  final raw = f.readAsStringSync();
  expect(raw.trim(), isNotEmpty, reason: '$path 是空的');
  final list = jsonDecode(raw) as List;
  return list.cast<Map<String, dynamic>>();
}

void main() {
  group('assets/sources.json（精选源）', () {
    test('能被 BookSource 解析且关键字段齐全', () {
      final items = _load('assets/sources.json');
      expect(items, isNotEmpty);
      for (final j in items) {
        final s = BookSource.fromJson(j);
        expect(s.name, isNotEmpty);
        expect(s.url, startsWith('http'));
        // 精选源里有几个 `no-search` 组（只能从详情页/书架直接进），
        // 但正文规则必须在，否则打开章节就是空白。
        expect(s.ruleContent['content'], isNotEmpty,
            reason: '${s.name} 缺正文规则');
      }
    });

    test('bookSourceUrl 不重复', () {
      final items = _load('assets/sources.json');
      final urls = items.map((j) => j['bookSourceUrl']).toList();
      expect(urls.toSet().length, urls.length);
    });
  });

  group('assets/sources_extra.json（体检通过的扩展源）', () {
    late List<Map<String, dynamic>> items;
    // 不能在 group 体里直接调 _load：expect 只能在用例内跑
    setUpAll(() => items = _load('assets/sources_extra.json'));

    test('只剩下真能跑通的源：字段齐全', () {
      for (final j in items) {
        final s = BookSource.fromJson(j);
        expect(s.name, isNotEmpty);
        expect(s.url, startsWith('http'), reason: '${s.name} 地址不合法');
        if (s.goSite != 'lnovel') {
          expect(s.canSearch, isTrue, reason: '${s.name} 缺搜索地址');
          expect(s.ruleSearch['bookList'], isNotEmpty,
              reason: '${s.name} 缺搜索列表规则');
        }
        expect(s.ruleToc['chapterList'], isNotEmpty,
            reason: '${s.name} 缺目录规则');
        expect(s.ruleContent['content'], isNotEmpty,
            reason: '${s.name} 缺正文/图片规则');
      }
    });

    test('没有残留的加密规则串（解密失败才会漏下来）', () {
      for (final j in items) {
        final text = jsonEncode(j);
        expect(text.contains(':_H0'), isFalse, reason: '${j['bookSourceName']} 含未解密规则');
        expect(text.contains(':_T0'), isFalse, reason: '${j['bookSourceName']} 含未解密规则');
        expect(text.contains(':_S0'), isFalse, reason: '${j['bookSourceName']} 含未解密规则');
        expect(text.contains('[不可用]'), isFalse,
            reason: '${j['bookSourceName']} 仍是占位标记，应该被删掉');
      }
    });

    test('「需登录」的源必须有可登录的主域名', () {
      // 新约定：需登录的源也可以默认开启——书源行的「需登录」标签本身
      // 就是常驻的登录入口，点进去录账号即可，不再要求用户先关掉再拨开。
      // 真正要守住的是：这个域名能在 WebView 里打开让用户登录。
      for (final j in items) {
        if (j['needsLogin'] == true) {
          final s = BookSource.fromJson(j);
          final u = Uri.tryParse(s.url);
          expect(u != null && u.host.isNotEmpty, isTrue,
              reason: '${s.name} 需登录但没有有效域名');
          expect(u!.scheme, anyOf('http', 'https'),
              reason: '${s.name} 登录页需要 http(s) 域名');
        }
      }
    });

    test('bookSourceUrl 不重复', () {
      final urls = items.map((j) => j['bookSourceUrl']).toList();
      expect(urls.toSet().length, urls.length);
    });
  });

  test('精选源与扩展源之间没有重复条目（精选优先去重）', () {
    final a = _load('assets/sources.json').map((j) => j['bookSourceUrl']).toSet();
    final b = _load('assets/sources_extra.json').map((j) => j['bookSourceUrl']).toSet();
    expect(a.intersection(b), isEmpty);
  });

  test('死源黑名单不与出厂源重叠', () {
    final dead = (jsonDecode(File('assets/dead_sources.json').readAsStringSync()) as List)
        .cast<String>()
        .toSet();
    for (final path in ['assets/sources.json', 'assets/sources_extra.json']) {
      final urls = _load(path).map((j) => j['bookSourceUrl']).toSet();
      expect(urls.intersection(dead), isEmpty, reason: '$path 还留着死源');
    }
  });
}
