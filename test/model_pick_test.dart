/// 模型列表排序 / 批量上限 / 批量档案命名。
///
/// 三条都有「写错了也跑得起来，但用户当下就难受」的特征：付费模型排在最前面
/// （点了 401）、配置列表被几百份档案刷爆、档案名撑满整行看不到渠道。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/config/model_pick.dart';

void main() {
  group('免费档判定', () {
    test('kilo-auto/* 与 :free 后缀算免费档', () {
      expect(isFreeTierModel('kilo-auto/small'), isTrue);
      expect(isFreeTierModel('kilo-auto/free'), isTrue);
      expect(isFreeTierModel('inclusionai/ling-3.2-flash:free'), isTrue);
    });

    test('大小写不敏感', () {
      expect(isFreeTierModel('KILO-AUTO/SMALL'), isTrue);
      expect(isFreeTierModel('Foo:Free'), isTrue);
    });

    test('普通付费模型不算', () {
      expect(isFreeTierModel('gpt-4o'), isFalse);
      expect(isFreeTierModel('anthropic/claude-3.5-sonnet'), isFalse);
      // 「:freebie」不是免费档后缀，不能被当成免费
      expect(isFreeTierModel('x:freebie'), isFalse);
      // 只有中间带 :free 也不算（后缀才认）
      expect(isFreeTierModel('a:free/b'), isFalse);
    });
  });

  group('展示顺序', () {
    test('免费档提前，其余保持原顺序', () {
      final out = orderModelsForPick([
        'alpha',
        'kilo-auto/small',
        'beta',
        'x:free',
      ]);
      expect(out, ['kilo-auto/small', 'x:free', 'alpha', 'beta']);
    });

    test('去重（同一名字只留一行）', () {
      final out = orderModelsForPick(['a', 'a', 'b', 'a']);
      expect(out, ['a', 'b']);
    });

    test('空白项丢掉，两端空白去掉', () {
      final out = orderModelsForPick(['  gpt-4o  ', '', '   ', 'b']);
      expect(out, ['gpt-4o', 'b']);
    });

    test('全是免费档时顺序不乱', () {
      final out = orderModelsForPick(['z:free', 'kilo-auto/a', 'a:free']);
      expect(out, ['z:free', 'kilo-auto/a', 'a:free']);
    });

    test('空输入返回空表', () {
      expect(orderModelsForPick(const []), isEmpty);
    });
  });

  group('批量档案命名', () {
    test('渠道名 + 模型名', () {
      expect(modelProfileName('Kilo', 'kilo-auto/small'), 'Kilo · kilo-auto/small');
    });

    test('渠道名为空时只留模型名', () {
      expect(modelProfileName('   ', 'gpt-4o'), 'gpt-4o');
    });

    test('超长模型名截断到 32 字，仍能看出渠道', () {
      final long = 'a' * 60;
      final name = modelProfileName('我的网关', long);
      expect(name, '我的网关 · ${'a' * 32}…');
      expect(name.length, lessThan(60));
    });

    test('刚好 32 字不截断', () {
      final exact = 'b' * 32;
      expect(modelProfileName('X', exact), 'X · $exact');
    });
  });

  test('批量上限是 20', () {
    // 461 个模型能「全选」的话配置列表就废了
    expect(kMaxModelBatch, 20);
  });
}
