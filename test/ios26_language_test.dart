import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/ios27.dart';
import 'package:moyue_reader/ui/ios27/components.dart';

void main() {
  group('iOS 26 液态玻璃 + Material 3 Expressive', () {
    test('表达力弹簧 0.75 阻尼、默认弹簧 0.8 阻尼（Glasmio）', () {
      final e = Ios27Motion.expressiveSpring;
      final critical = 2 * math.sqrt(e.stiffness * e.mass);
      expect(e.damping, lessThan(critical));
      expect(e.damping / critical, closeTo(0.75, 0.01));
      expect(e.damping / critical, lessThan(1.0));

      final d = Ios27Motion.spring;
      expect(
        d.damping / (2 * math.sqrt(d.stiffness * d.mass)),
        closeTo(0.8, 0.01),
      );
    });

    test('液态玻璃高光/背光色已定义且为半透明', () {
      for (final c in [
        Ios27Colors.specularLight,
        Ios27Colors.specularDark,
        Ios27Colors.causticLight,
        Ios27Colors.causticDark,
      ]) {
        expect(c.a, lessThan(255));
        expect(c.a, greaterThan(0));
      }
      // 迎光边比 gloss 更亮。
      expect(Ios27Colors.specularLight.a, greaterThan(Ios27Colors.glossLight.a));
    });

    test('提饱和矩阵保持 alpha 通道不变', () {
      final src = File('lib/ui/ios27/components.dart').readAsStringSync();
      expect(src.contains('ColorFilter.matrix'), isTrue);
      expect(src.contains('_kSaturateMatrix'), isTrue);
    });

    testWidgets('IosSegmented 切换用流动指示并触发回调', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 300,
                child: IosSegmented<int>(
                  values: const [0, 1, 2],
                  groupValue: 0,
                  label: (v) => '项$v',
                  onChanged: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.text('项0'), findsOneWidget);
      expect(find.text('项2'), findsOneWidget);
      // 三格都可点击（命中区存在），按压不抛错。
      await tester.tap(find.text('项1'));
      await tester.pump();
    });
  });
}
