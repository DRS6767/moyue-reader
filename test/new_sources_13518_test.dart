/// 1.35.19 目标书锁定：内置索引保留 ≥50 条《转生冰山大小姐也不要被她们贴》书源，
/// 覆盖就爱读桌面/移动站群、看小说网、熊猫200与 SF 官方入口，防止重建索引或后续瘦身时丢失。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../lib/data/go_site_adapters.dart';
import '../lib/data/source_bin.dart';

void main() {
  test('内置索引保留 ≥50 条《转生冰山大小姐》书源且全部默认启用', () {
    final decoded = decodeSourcesBin(
      File('assets/sources_bin.bin').readAsBytesSync(),
    );
    expect(decoded, isNotNull);
    const expected = <String, String>{
      'https://kanxiaoshuo.org': '看小说网',
      'https://www.kanxiaoshuo.org': '看小说网|www',
      'https://www.2dxs.net': '就爱读|www.2dxs.net',
      'https://www.92dxs.net': '就爱读|www.92dxs.net',
      'https://www.92dxs.org': '就爱读|www.92dxs.org',
      'https://www.95dxs.com': '就爱读|www.95dxs.com',
      'https://www.95kxs.net': '就爱读|www.95kxs.net',
      'https://www.98dxs.com': '就爱读|www.98dxs.com',
      'https://www.98dxs.net': '就爱读|www.98dxs.net',
      'https://www.jakxs.net': '就爱读|www.jakxs.net',
      'https://www.xm252.com': '熊猫200(xm252)',
      'https://www.xm200.com': '熊猫200(xm200)',
      'https://m.95kxs.net': '就爱读|m.95kxs.net',
      'https://m.j2dxs.com': '就爱读|m.j2dxs.com',
      'https://m.w2dxs.com': '就爱读|m.w2dxs.com',
      'https://www.sfacg.com': 'SF轻小说|www.sfacg.com',
      'https://m.sfacg.com': 'SF轻小说|m.sfacg.com',
    };
    final found = decoded!.where((s) => expected.containsKey(s.url)).toList();
    expect(found.length, expected.length, reason: '关键代表书源应各保留一条');
    for (final e in expected.entries) {
      final s = decoded.firstWhere((x) => x.url == e.key);
      expect(s.name, e.value);
      expect(s.group, '转生冰山大小姐·20261229');
      expect(s.enabled, isTrue, reason: '${e.key} 应默认启用');
      expect(s.canSearch, isTrue, reason: '${e.key} 必须可搜索');
      expect(s.searchUrl, contains('{{key}}'));
      for (final f in ['chapterList', 'chapterName', 'chapterUrl']) {
        expect(s.ruleToc[f]?.trim(), isNotEmpty, reason: '${e.key} ruleToc.$f');
      }
      expect(
        s.ruleContent['content']?.trim(),
        isNotEmpty,
        reason: '${e.key} 正文规则',
      );
    }
    final kan = decoded.firstWhere((s) => s.url == 'https://kanxiaoshuo.org');
    expect(kan.searchUrl, 'https://kanxiaoshuo.org/search?keywords={{key}}');
    expect(kan.ruleToc['chapterList'], 'id.chapter-ul@tag.li');

    final target = decoded.where((s) => s.group == '转生冰山大小姐·20261229').toList();
    expect(
      target.length,
      greaterThanOrEqualTo(50),
      reason: '至少 50 个书源能同时搜到目标书（当前 ${target.length}）',
    );
    expect(target.every((s) => s.enabled && s.canSearch), isTrue);
    final mobile = target.where((s) => s.goSite == 'jadxs').toList();
    expect(mobile.length, greaterThanOrEqualTo(15));
    expect(
      mobile.every(GoSiteAdapters.supports),
      isTrue,
      reason: '就爱读移动镜像必须走 jadxs 原生适配，才能拿到全量目录',
    );
    final sf = target.where((s) => s.goSite == 'sfacg').toList();
    expect(sf, isNotEmpty);
    expect(
      sf.every((s) => s.ruleContent['content']?.isNotEmpty ?? false),
      isTrue,
    );
    expect(
      decoded.where((s) => s.url == 'https://s.sfacg.com'),
      isNotEmpty,
      reason: 's.sfacg.com 来自其他资产包，保留后总计可搜索源更多',
    );
  });

  test('内置索引保留 6 条刺猬猫/补漏团队源且默认启用', () {
    final decoded = decodeSourcesBin(
      File('assets/sources_bin.bin').readAsBytesSync(),
    );
    expect(decoded, isNotNull);
    const expected = <String>[
      'http://www.95dushu.info',
      'http://www.99wx.info',
      'http://wap.mayitxt.info',
      'https://www.biquluo.la',
      'http://www.wx52.info',
      'https://www.dafengdagengren.com',
    ];
    for (final u in expected) {
      final list = decoded!.where((s) => s.url == u).toList();
      expect(list.length, 1, reason: '$u 应各保留一条');
      expect(list.first.enabled, isTrue, reason: '$u 应默认启用');
      expect(list.first.canSearch, isTrue, reason: '$u 必须可搜索');
    }
  });

  test('未入包的单书站不入索引', () {
    final decoded = decodeSourcesBin(
      File('assets/sources_bin.bin').readAsBytesSync(),
    )!;
    for (final u in [
      'https://www.machinery8.com',
      'https://www.doupo360.com',
      'https://www.heyishengxiaomo.com',
    ]) {
      expect(decoded.where((s) => s.url == u), isEmpty, reason: '$u 为单书站，不入包');
    }
  });
}
