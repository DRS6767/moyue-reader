/// 分级触感反馈（轻 / 中 / 重）与设计令牌的回归测试（v1.34）。
///
/// 钉住：
///   · HapticLevel 三档与中文名；
///   · HapticGate 45ms 节流；
///   · AppHaptics → `moyue/native` 的 `haptic` 通道分发（含总开关静默、preview 免节流）；
///   · 主按钮 / 胶囊 / 长按的档位接线（中 / 轻 / 重）；
///   · ReaderSettings.hapticFeedback 默认开、可序列化；
///   · Ios27Sizes 与 AppColors 语义状态色（浅 / 暗切换）。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/haptics.dart';
import 'package:moyue_reader/core/ios27.dart';
import 'package:moyue_reader/core/theme.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/ui/ios27/components.dart';
import 'package:moyue_reader/ui/widgets.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('moyue/native');
  late List<MethodCall> calls;

  setUp(() {
    calls = <MethodCall>[];
    AppColors.setDark(false);
    AppHaptics.resetForTesting();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return true;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    AppHaptics.resetForTesting();
    AppColors.setDark(false);
  });

  Future<void> flush() =>
      Future<void>.delayed(const Duration(milliseconds: 20));

  group('HapticLevel', () {
    test('分类完整：轻点 / 轻 / 选择 / 中 / 落定 / 确认 / 重 / 长按 / 成功 / 提醒 / 错误', () {
      expect(HapticLevel.values, [
        HapticLevel.tick,
        HapticLevel.light,
        HapticLevel.selection,
        HapticLevel.medium,
        HapticLevel.dock,
        HapticLevel.confirm,
        HapticLevel.heavy,
        HapticLevel.longPress,
        HapticLevel.success,
        HapticLevel.warning,
        HapticLevel.error,
      ]);
      expect(HapticLevel.tick.label, '轻点');
      expect(HapticLevel.light.label, '轻');
      expect(HapticLevel.selection.label, '选择');
      expect(HapticLevel.medium.label, '中');
      expect(HapticLevel.dock.label, '落定');
      expect(HapticLevel.confirm.label, '确认');
      expect(HapticLevel.heavy.label, '重');
      expect(HapticLevel.longPress.label, '长按');
      expect(HapticLevel.success.label, '成功');
      expect(HapticLevel.warning.label, '提醒');
      expect(HapticLevel.error.label, '错误');
    });

    test('每类都有独立波形：段/幅配对合法、有主触与停顿余韵', () {
      final signatures = <String>{};
      for (final level in HapticLevel.values) {
        final r = level.recipe;
        expect(
          r.timings.length,
          r.amplitudes.length,
          reason: '${level.name} timings/amplitudes 长度必须一致',
        );
        expect(r.timings.length, greaterThanOrEqualTo(2));
        expect(
          r.timings.length.isEven,
          isTrue,
          reason: '${level.name} 波形必须完整落在 vibrate 段上',
        );
        expect(r.timings.first, 0, reason: '${level.name} 起始延时应为 0');
        expect(r.amplitudes.first, 0, reason: '${level.name} 起始延时振幅应为 0');
        for (var i = 1; i < r.timings.length; i++) {
          expect(r.timings[i], greaterThan(0));
          if (i.isOdd) {
            expect(
              r.amplitudes[i],
              greaterThan(0),
              reason: '${level.name} 第 $i 段应为振动脉冲',
            );
          } else {
            expect(r.amplitudes[i], 0, reason: '${level.name} 第 $i 段应为停顿');
          }
        }
        expect(
          r.amplitudes.every((a) => a >= 0 && a <= 255),
          isTrue,
          reason: '${level.name} 振幅超出 0..255',
        );
        final sig = '${r.timings.join(',')}|${r.amplitudes.join(',')}';
        expect(signatures.add(sig), isTrue, reason: '${level.name} 与已有分类波形重复');
      }
    });
  });

  group('HapticGate 节流', () {
    test('45ms 内只放行一次，到点后再次放行', () {
      final gate = HapticGate(minInterval: const Duration(milliseconds: 45));
      expect(gate.accept(0), isTrue);
      expect(gate.accept(10000), isFalse); // +10ms：仍在窗口内
      expect(gate.accept(44999), isFalse); // +44.999ms：差一点
      expect(gate.accept(45000), isTrue); // 满 45ms：放行
      expect(gate.accept(46000), isFalse); // 紧跟的一次被吞
    });

    test('reset 后立即可用', () {
      final gate = HapticGate();
      expect(gate.accept(0), isTrue);
      expect(gate.accept(1000), isFalse);
      gate.reset();
      expect(gate.accept(1000), isTrue);
    });
  });

  group('AppHaptics → 原生通道', () {
    test('enabled 时 medium 档发 haptic/medium + 波形', () async {
      AppHaptics.medium();
      await flush();
      expect(calls, hasLength(1));
      expect(calls.single.method, 'haptic');
      final a = Map<String, dynamic>.from(calls.single.arguments as Map);
      expect(a['level'], 'medium');
      expect(a['timings'], HapticLevel.medium.recipe.timings);
      expect(a['amplitudes'], HapticLevel.medium.recipe.amplitudes);
    });

    test('语义分类各发对应 level 与波形', () async {
      for (final level in [
        HapticLevel.tick,
        HapticLevel.selection,
        HapticLevel.confirm,
        HapticLevel.longPress,
        HapticLevel.success,
        HapticLevel.warning,
        HapticLevel.error,
      ]) {
        AppHaptics.resetForTesting();
        AppHaptics.preview(level);
        await flush();
        final a = Map<String, dynamic>.from(calls.last.arguments as Map);
        expect(a['level'], level.name);
        expect(a['timings'], level.recipe.timings);
        expect(a['amplitudes'], level.recipe.amplitudes);
      }
    });

    test('light / heavy 分别发对应 level', () async {
      AppHaptics.light();
      await flush();
      AppHaptics.resetForTesting();
      AppHaptics.heavy();
      await flush();
      expect(calls.map((c) => (c.arguments as Map)['level']), [
        'light',
        'heavy',
      ]);
    });

    test('总开关关闭时不产生任何通道调用', () async {
      AppHaptics.resetForTesting(enable: false);
      AppHaptics.medium();
      AppHaptics.heavy();
      AppHaptics.preview(HapticLevel.light);
      await flush();
      expect(calls, isEmpty);
    });

    test('节流窗口内第二次 play 被吞掉', () async {
      AppHaptics.medium();
      AppHaptics.heavy();
      await flush();
      expect(calls, hasLength(1));
      expect((calls.single.arguments as Map)['level'], 'medium');
    });

    test('preview 不走节流，连续两次都发', () async {
      AppHaptics.preview(HapticLevel.light);
      AppHaptics.preview(HapticLevel.medium);
      await flush();
      expect(calls, hasLength(2));
    });
  });

  group('ReaderSettings.hapticFeedback', () {
    test('默认开', () {
      expect(ReaderSettings.fromJson({}).hapticFeedback, isTrue);
      expect(ReaderSettings().hapticFeedback, isTrue);
    });

    test('关掉后能落盘并原样读回', () {
      final s = ReaderSettings(hapticFeedback: false);
      expect(s.toJson()['hapticFeedback'], isFalse);
      final back = ReaderSettings.fromJson(s.toJson());
      expect(back.hapticFeedback, isFalse);
    });

    test('copyWith 不动其它字段', () {
      final s = ReaderSettings(fontSize: 22, hapticFeedback: false);
      final same = s.copyWith(hapticFeedback: true);
      expect(same.hapticFeedback, isTrue);
      expect(same.fontSize, 22);
    });
  });

  group('设计令牌', () {
    test('Ios27Sizes 控制尺寸阶梯', () {
      expect(Ios27Sizes.button, 44);
      expect(Ios27Sizes.buttonDense, 36);
      expect(Ios27Sizes.capsule, 34);
      expect(Ios27Sizes.headerAction, 44);
      expect(Ios27Sizes.searchBar, 48);
      expect(Ios27Sizes.segmented, 32);
      expect(Ios27Sizes.dock, 64);
      expect(Ios27Sizes.dockInner, 56);
      expect(Ios27Sizes.iconSm, 15);
      expect(Ios27Sizes.iconMd, 17);
      expect(Ios27Sizes.iconLg, 20);
      expect(Ios27Sizes.iconDock, 24);
      expect(Ios27Sizes.touchTarget, 44);
    });

    test('AppColors 语义状态色随浅 / 暗切换', () {
      AppColors.setDark(false);
      expect(AppColors.success, Ios27Colors.successLight);
      expect(AppColors.warning, Ios27Colors.warningLight);
      expect(AppColors.info, Ios27Colors.infoLight);

      AppColors.setDark(true);
      expect(AppColors.success, Ios27Colors.successDark);
      expect(AppColors.warning, Ios27Colors.warningDark);
      expect(AppColors.info, Ios27Colors.infoDark);

      AppColors.setDark(false);
    });
  });

  group('组件触感接线', () {
    Future<void> pump(WidgetTester tester, Widget child) async {
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: child)));
    }

    testWidgets('PrimaryButton → 中档', (tester) async {
      var tapped = 0;
      await pump(tester, PrimaryButton(label: '开始阅读', onTap: () => tapped++));
      await tester.tap(find.text('开始阅读'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tapped, 1);
      expect(calls.single.method, 'haptic');
      expect((calls.single.arguments as Map)['level'], 'medium');
    });

    testWidgets('GhostButton → 轻档', (tester) async {
      await pump(tester, GhostButton(label: '取消', onTap: () {}));
      await tester.tap(find.text('取消'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect((calls.single.arguments as Map)['level'], 'light');
    });

    testWidgets('IosPill → 轻档', (tester) async {
      await pump(tester, IosPill(label: '全部', onTap: () {}));
      await tester.tap(find.text('全部'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect((calls.single.arguments as Map)['level'], 'light');
    });

    testWidgets('IosPressable 长按 → longPress 分类', (tester) async {
      await pump(
        tester,
        IosPressable(
          onLongPress: () {},
          child: const SizedBox(width: 80, height: 40),
        ),
      );
      AppHaptics.resetForTesting();
      await tester.longPress(find.byType(IosPressable));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect((calls.single.arguments as Map)['level'], 'longPress');
    });

    testWidgets('IosPressable 指定 haptic 后点按触发对应档位', (tester) async {
      await pump(
        tester,
        IosPressable(
          onTap: () {},
          haptic: HapticLevel.medium,
          child: const SizedBox(width: 80, height: 40),
        ),
      );
      await tester.tap(find.byType(IosPressable));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect((calls.single.arguments as Map)['level'], 'medium');
    });

    testWidgets('IosPressable 未指定 haptic 时点按不震动', (tester) async {
      await pump(
        tester,
        IosPressable(
          onTap: () {},
          child: const SizedBox(width: 80, height: 40),
        ),
      );
      await tester.tap(find.byType(IosPressable));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(calls, isEmpty);
    });
  });
}
