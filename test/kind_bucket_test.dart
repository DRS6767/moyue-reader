/// 分类字段清洗（reading_stats.byKind）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/tools/kind_bucket.dart';

void main() {
  group('normalizeKind', () {
    test('只取第一个分隔符之前的主类型', () {
      expect(normalizeKind('玄幻 · 东方玄幻 · 爽文'), '玄幻');
      expect(normalizeKind('穿越漫画 · 赵玖 · 穿越南宋 · 岳飞'), '穿越漫画');
    });

    test('整条是「书名 · 作者 · 简介」→ 未分类', () {
      expect(
        normalizeKind(
          '我人类的身份 · 被恶灵老婆曝光了 · 我人类的身份 · 被恶灵老婆曝光了漫画',
        ),
        '未分类',
        reason: '第一个分隔符前就 6 个字，但后面明显是书名重复，长度超限 → 归未分类',
      );
    });

    test('带冒号/书名号的不是分类', () {
      expect(normalizeKind('简介：一个少年'), '未分类');
      expect(normalizeKind('《三体》'), '三体');
    });

    test('等于书名或作者 → 未分类', () {
      expect(normalizeKind('三体', title: '三体'), '未分类');
      expect(normalizeKind('刘慈欣', author: '刘慈欣'), '未分类');
    });

    test('空值 → 未分类', () {
      expect(normalizeKind(''), '未分类');
      expect(normalizeKind('   '), '未分类');
    });

    test('正常的短标签原样保留', () {
      for (final k in ['玄幻', '都市', '科幻', '轻小说', '漫画']) {
        expect(normalizeKind(k), k);
      }
    });
  });

  group('bucketKinds', () {
    test('超过上限时按数量取前 N，其余并成「其他」', () {
      final raw = [
        for (var i = 0; i < 12; i++) ...[for (var j = 0; j <= i; j++) '类$i'],
      ];
      final b = bucketKinds(raw, maxKinds: 3);
      expect(b.length, 4);
      expect(b['类11'], 12);
      expect(b['其他']! > 0, isTrue, reason: '长尾并进「其他」');
      expect(b.values.reduce((a, c) => a + c), raw.length, reason: '总数不能丢');
    });

    test('没超过上限时原样计数', () {
      final b = bucketKinds(['玄幻', '玄幻', '都市']);
      expect(b, {'玄幻': 2, '都市': 1});
    });
  });
}
