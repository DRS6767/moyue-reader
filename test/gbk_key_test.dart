/// GBK 站点的搜索关键词：必须按 GBK 百分号转义，发 UTF-8 它认不出来。
///
/// 杰奇系（`search.php?searchkey=`）最典型：发 `%E6%81%B6...` 返回空结果页，
/// 发 `%B6%F1...` 才命中。以前只有 `{{key}}`（UTF-8），这类站一律「搜不到」。
library;

import 'package:flutter_test/flutter_test.dart';

import '../lib/data/legado_rule.dart';

void main() {
  test('{{keyGBK}} 按 GBK 编码', () {
    final out = LegadoRule.fillTemplate(
      'https://a.com/search.php?searchkey={{keyGBK}}',
      key: '恶役少爷',
    );
    expect(out, 'https://a.com/search.php?searchkey=%B6%F1%D2%DB%C9%D9%D2%AF');
  });

  test('{{key}} 仍是 UTF-8（不改变既有源的行为）', () {
    final out = LegadoRule.fillTemplate(
      'https://a.com/s?q={{key}}',
      key: '恶役',
    );
    expect(out, 'https://a.com/s?q=%E6%81%B6%E5%BD%B9');
  });

  test('两个占位符同时出现，各编码各的', () {
    final out = LegadoRule.fillTemplate(
      'https://a.com/s?u={{key}}&g={{keyGBK}}',
      key: '恶役',
    );
    expect(out, contains('%E6%81%B6%E5%BD%B9'));
    expect(out, contains('%B6%F1%D2%DB'));
  });

  test('生僻字符编不进 GBK 时退回 UTF-8，不抛异常', () {
    final out = LegadoRule.fillTemplate(
      'https://a.com/s?k={{keyGBK}}',
      key: '😀',
    );
    expect(out, startsWith('https://a.com/s?k='));
    expect(out.length, greaterThan('https://a.com/s?k='.length));
  });
}
