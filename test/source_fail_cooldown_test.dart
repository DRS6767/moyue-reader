import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/source_repo.dart';

/// 书源连续失败之后的「先不打它」判定。
///
/// 以前计数到 3 就在整个会话里拉黑，既没有冷却也没有复位入口：地铁里搜一次
/// 把几个源打成暂停，出站之后怎么搜都少那几个源，只能重启应用。
/// 现在只是冷却 [SourceRepo.failCooldown]，到点自动复活。
void main() {
  final t0 = DateTime(2026, 11, 30, 21);

  test('不到 3 次失败不暂停', () {
    expect(
      SourceRepo.pauseAfterFailures(fails: 2, lastFailAt: t0, now: t0),
      isFalse,
    );
  });

  test('3 次失败且刚失败过 → 暂停', () {
    expect(
      SourceRepo.pauseAfterFailures(
        fails: 3,
        lastFailAt: t0,
        now: t0.add(const Duration(seconds: 10)),
      ),
      isTrue,
    );
  });

  test('冷却时间一到就复活', () {
    expect(
      SourceRepo.pauseAfterFailures(
        fails: 3,
        lastFailAt: t0,
        now: t0.add(SourceRepo.failCooldown),
      ),
      isFalse,
    );
    expect(
      SourceRepo.pauseAfterFailures(
        fails: 9,
        lastFailAt: t0,
        now: t0.add(SourceRepo.failCooldown + const Duration(minutes: 5)),
      ),
      isFalse,
    );
  });

  test('只有计数、没有时间戳（旧版本升级上来）直接放行', () {
    expect(
      SourceRepo.pauseAfterFailures(fails: 7, lastFailAt: null, now: t0),
      isFalse,
    );
  });

  test('冷却窗口可以按调用点缩放', () {
    expect(
      SourceRepo.pauseAfterFailures(
        fails: 3,
        lastFailAt: t0,
        now: t0.add(const Duration(seconds: 5)),
        cooldown: const Duration(seconds: 3),
      ),
      isFalse,
    );
  });
}
