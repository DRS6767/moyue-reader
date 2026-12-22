/// 书源包的形状体检：瘦身脚本（tool/slim_sources.py）剃字段之后，
/// 必须保证「模型还能认识每一条」—— 少一个 `searchUrl`，用户那边就是「搜不到」。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../lib/data/models.dart';

void main() {
  final files = ['assets/sources_pack.json', 'assets/sources_extra.json', 'assets/sources.json'];

  for (final path in files) {
    test('$path 每一条都能被 BookSource 认出来', () {
      final raw = File(path).readAsStringSync();
      final list = jsonDecode(raw) as List;
      expect(list, isNotEmpty);

      var usable = 0;
      for (final j in list) {
        final src = BookSource.fromJson(j as Map<String, dynamic>);
        expect(src.url, isNotEmpty, reason: '缺 bookSourceUrl：$j');
        expect(src.name, isNotEmpty, reason: '缺 bookSourceName：$j');
        // 可搜的两条路：通用 CSS 规则（searchUrl），或者内置的整站适配器
        // （goSite —— 它自己拼搜索地址，不需要 searchUrl）。
        if (src.searchUrl.trim().isNotEmpty || src.goSite.trim().isNotEmpty) {
          usable++;
        }
      }
      expect(usable, list.length, reason: '有源缺 searchUrl，用户点搜索会静默空结果');
    });
  }

  test('书源包没有残留的「应用不读」字段（explore / header）', () {
    final list = jsonDecode(File('assets/sources_pack.json').readAsStringSync()) as List;
    var dead = 0;
    for (final j in list) {
      final m = j as Map<String, dynamic>;
      for (final k in const ['exploreUrl', 'ruleExplore', 'header']) {
        if (m.containsKey(k)) dead++;
      }
    }
    expect(dead, 0, reason: '这些字段 BookSource 不读，白占体积');
  });
}
