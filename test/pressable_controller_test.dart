/// `IosPressable` 弹簧控制器「按下才建」回归（v1.24.5）。
///
/// 起因：`_IosPressableState` 原来是
/// `late final AnimationController _scale = AnimationController.unbounded(vsync: this, value: 1.0)`。
/// `AnimationController` 在构造时就会 `vsync.createTicker(_tick)` ——
/// `SingleTickerProviderStateMixin` 无条件建一个 `Ticker`，并常驻一个
/// `AnimatedBuilder` 监听。而 `Pressable` 全应用用了 122 处，书架**每一格**
/// 都包一层：一屏 20+ 格，滚动时格子被回收、新格子 `initState` —— 每格都要
/// 白建一个控制器 + Ticker + AnimatedBuilder，滚走再白销毁。
///
/// 改成「第一次真的按下才建控制器；没按过时 build 连 `AnimatedBuilder` 都不挂」。
///
/// 本文件钉三条：
///   1. 一堆格子只 build 不按 → `AnimatedBuilder` **一个都没有**（无控制器/监听）；
///   2. 按下某一格 → 恰好出现 1 个 `AnimatedBuilder`，且 `Transform.scale` 缩小；
///      松手 → 弹簧回到 1.0；
///   3. `onTap` 照旧触发（懒建不破坏点击）。
///
/// 判别力：把 `build` 改回「无条件挂 `AnimatedBuilder`」，第 1 条立刻红。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/ios27/components.dart';
import 'package:moyue_reader/ui/widgets.dart';

void main() {
  Widget host(int n, {VoidCallback? onTap}) => MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [
              for (var i = 0; i < n; i++)
                Pressable(
                  key: ValueKey<int>(i),
                  onTap: onTap ?? () {},
                  child: SizedBox(height: 20, child: Text('row $i')),
                ),
            ],
          ),
        ),
      );

  testWidgets('只 build 不按 → 一个 AnimatedBuilder 都没有（零控制器/Ticker）',
      (tester) async {
    await tester.pumpWidget(host(24));
    await tester.pump();

    // 只看 Pressable 内部的 AnimatedBuilder（MaterialApp/Scrollbar 自己也带）。
    final inner = find.descendant(
      of: find.byType(IosPressable),
      matching: find.byType(AnimatedBuilder),
    );
    expect(
      inner,
      findsNothing,
      reason: '24 个 Pressable 只摆着不按，不该建出任何弹簧控制器；'
          '若这里有 24 个 AnimatedBuilder，说明控制器还是无条件创建的',
    );
  });

  testWidgets('按下才建：出现 1 个 AnimatedBuilder，松手弹簧回 1.0', (tester) async {
    await tester.pumpWidget(host(24));
    await tester.pump();

    final target = find.byKey(const ValueKey<int>(3));
    final g = await tester.startGesture(tester.getCenter(target));
    // ListView 里 pointer-down 要先过手势竞技场（和竖向拖动竞争），
    // TapGestureRecognizer 过了 kPressTimeout 才会真正回调 onTapDown。
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 60));

    final inner = find.descendant(
      of: find.byType(IosPressable),
      matching: find.byType(AnimatedBuilder),
    );
    expect(
      inner,
      findsOneWidget,
      reason: '按下那一格之后，只有它该有控制器；其他 23 格仍然没有',
    );

    double scaleOf() {
      final t = tester.widget<Transform>(
        find.descendant(
          of: find.descendant(
            of: find.byType(IosPressable),
            matching: find.byType(AnimatedBuilder),
          ),
          matching: find.byType(Transform),
        ),
      );
      // Transform.scale 生成的矩阵，取 x 轴缩放分量。
      return t.transform.entry(0, 0);
    }

    expect(scaleOf(), lessThan(1.0), reason: '按下应缩小到 pressedScale(<1)');

    await g.up();
    await tester.pumpAndSettle();
    expect(
      scaleOf(),
      closeTo(1.0, 1e-3),
      reason: '松手后弹簧应回到 1.0',
    );
  });

  testWidgets('懒建不影响 onTap', (tester) async {
    var taps = 0;
    await tester.pumpWidget(host(6, onTap: () => taps++));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<int>(2)));
    await tester.pumpAndSettle();
    expect(taps, 1);
  });
}
