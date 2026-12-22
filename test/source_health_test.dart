/// 书源健康分：决定搜索先打哪些源。
///
/// 2460 个源里死源与慢源占多数，分数算反了用户感知就是「搜半天没结果」，
/// 所以把边界钉住。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/source_repo.dart';

void main() {
  test('没跑过的源是中性 0 分', () {
    expect(SourceRepo.scoreFrom(ok: 0, fail: 0, ms: 0), 0);
  });

  test('全成功且快 → 明显正分', () {
    final s = SourceRepo.scoreFrom(ok: 10, fail: 0, ms: 10 * 800);
    expect(s, greaterThan(20), reason: '成功率高 + 平均 0.8s，应当排前面');
  });

  test('全挂 → 明显负分', () {
    final s = SourceRepo.scoreFrom(ok: 0, fail: 5, ms: 0);
    expect(s, lessThan(-30));
  });

  test('半挂且慢 < 偶尔挂但快', () {
    final halfSlow = SourceRepo.scoreFrom(ok: 5, fail: 5, ms: 5 * 6000);
    final fast = SourceRepo.scoreFrom(ok: 9, fail: 1, ms: 9 * 700);
    expect(fast, greaterThan(halfSlow));
  });

  test('成功率相同时，快的分更高', () {
    final slow = SourceRepo.scoreFrom(ok: 10, fail: 0, ms: 10 * 9000);
    final quick = SourceRepo.scoreFrom(ok: 10, fail: 0, ms: 10 * 400);
    expect(quick, greaterThan(slow));
  });

  test('平均耗时超过 15 秒不再继续扣（防止一次超时把源永久钉死）', () {
    final a = SourceRepo.scoreFrom(ok: 4, fail: 0, ms: 4 * 15000);
    final b = SourceRepo.scoreFrom(ok: 4, fail: 0, ms: 4 * 60000);
    expect(a, b);
  });

  test('分数下界够低、上界够高：负分能沉底，正分能上来', () {
    final worst = SourceRepo.scoreFrom(ok: 0, fail: 100, ms: 0);
    final best = SourceRepo.scoreFrom(ok: 100, fail: 0, ms: 100 * 100);
    expect(worst, lessThanOrEqualTo(-40));
    expect(best, greaterThan(30));
    expect(best - worst, greaterThan(60), reason: '排序得拉得开');
  });
  _deadSourceTests();
}

void _deadSourceTests() {
  group('死源熔断（v1.26.89）', () {
    final now = DateTime(2026, 12, 6, 12);

    test('0 胜 + 失败 26 次、1 小时前还挂 → 熔断', () {
      expect(
        SourceRepo.shouldBreakDead(
          ok: 0,
          fail: 26,
          lastFailAtMs: now.subtract(const Duration(hours: 1)).millisecondsSinceEpoch,
          now: now,
        ),
        isTrue,
      );
    });

    test('成功过一次就不再算死源', () {
      expect(
        SourceRepo.shouldBreakDead(
          ok: 1,
          fail: 30,
          lastFailAtMs: now.subtract(const Duration(minutes: 5)).millisecondsSinceEpoch,
          now: now,
        ),
        isFalse,
      );
    });

    test('失败次数不够 / 熔断期过了 → 放行', () {
      expect(
        SourceRepo.shouldBreakDead(ok: 0, fail: 5, lastFailAtMs: now.millisecondsSinceEpoch, now: now),
        isFalse,
      );
      expect(
        SourceRepo.shouldBreakDead(
          ok: 0,
          fail: 30,
          lastFailAtMs: now.subtract(const Duration(hours: 7)).millisecondsSinceEpoch,
          now: now,
        ),
        isFalse,
        reason: '6 小时后给它一次机会',
      );
    });

    test('全挂的分夹在下界 -40，不会算出 -64', () {
      expect(SourceRepo.scoreFrom(ok: 0, fail: 26, ms: 0), -40);
      expect(SourceRepo.scoreFrom(ok: 0, fail: 300, ms: 0), -40);
    });
  });
}
