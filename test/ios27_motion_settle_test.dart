/// 弹簧收尾口径（`Ios27Motion.settle`）回归（v1.36）。
///
/// 主人的要求：默认不回弹、松手用临界阻尼弹簧接住手指速度。
/// 这里直接驱动一个 [AnimationController]，钉住四件事：
///   1. 系统「减少动态效果」时一步到位、不起动画；
///   2. 已经到位时不再抖动；
///   3. 零初速从 0 → 1：单调逼近、全程不过冲、最终吸附到目标并停表；
///   4. 朝目标的初速再大也会被钳在 ω×距离 以内，不会冲过目标。
library;

import 'dart:math' as math;

import 'package:flutter/animation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/ios27.dart';

void main() {
  testWidgets('减少动态效果：直接落到目标，不起动画', (tester) async {
    final c = AnimationController(vsync: tester, value: 0);
    addTearDown(c.dispose);

    Ios27Motion.settle(c, 1, reduced: true, velocity: 3);

    expect(c.value, 1);
    expect(c.isAnimating, isFalse);
  });

  testWidgets('已经在目标位置：不做多余动画', (tester) async {
    final c = AnimationController(vsync: tester, value: 0.5);
    addTearDown(c.dispose);

    Ios27Motion.settle(c, 0.5, reduced: false, velocity: 10);

    expect(c.value, 0.5);
    expect(c.isAnimating, isFalse);
  });

  testWidgets('零初速 0 → 1：单调逼近、全程不过冲、最后停表在 1', (tester) async {
    final c = AnimationController(vsync: tester, value: 0);
    addTearDown(c.dispose);

    Ios27Motion.settle(c, 1, reduced: false, velocity: 0);
    expect(c.isAnimating, isTrue);

    var previous = c.value;
    var peak = c.value;
    for (var i = 0; i < 150 && c.isAnimating; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(
        c.value,
        greaterThanOrEqualTo(previous - 1e-9),
        reason: '临界阻尼 + 零初速应单调上升，不该回落',
      );
      expect(c.value, lessThanOrEqualTo(1 + 1e-9), reason: '默认不回弹（不过冲）');
      previous = c.value;
      peak = math.max(peak, c.value);
    }

    expect(peak, lessThanOrEqualTo(1 + 1e-9));
    expect(c.value, closeTo(1, 0.002), reason: '2.4 秒内应吸附到目标');
    expect(c.isAnimating, isFalse);
  });

  testWidgets('朝目标的大初速被钳在临界以内：仍然不过冲', (tester) async {
    final c = AnimationController(vsync: tester, value: 0);
    addTearDown(c.dispose);

    // ω = √(k/m) = 25 rad/s，距离 0.3 → 临界初速上限 7.5。
    // 给一个远超上限、会冲过目标的松手速度 40。
    c.value = 0.7;
    Ios27Motion.settle(c, 1, reduced: false, velocity: 40);
    expect(c.isAnimating, isTrue);

    var peak = c.value;
    for (var i = 0; i < 150 && c.isAnimating; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      peak = math.max(peak, c.value);
      expect(
        c.value,
        lessThanOrEqualTo(1 + 1e-9),
        reason: '钳住速度后，临界阻尼弹簧不应越过终点',
      );
    }
    expect(peak, lessThanOrEqualTo(1 + 1e-9));
    expect(c.value, closeTo(1, 0.002));
    expect(c.isAnimating, isFalse);
  });

  testWidgets('回退方向（1 → 0）同样不过冲', (tester) async {
    final c = AnimationController(vsync: tester, value: 1);
    addTearDown(c.dispose);

    Ios27Motion.settle(c, 0, reduced: false, velocity: -40);
    var valley = c.value;
    for (var i = 0; i < 150 && c.isAnimating; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      valley = math.min(valley, c.value);
      expect(c.value, greaterThanOrEqualTo(-1e-9), reason: '反向也不该越过 0');
    }
    expect(valley, greaterThanOrEqualTo(-1e-9));
    expect(c.value, closeTo(0, 0.002));
    expect(c.isAnimating, isFalse);
  });
}
