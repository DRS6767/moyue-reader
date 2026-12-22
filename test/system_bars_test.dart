/// 顶部状态栏图标规则（v1.26.5）。
///
/// 用户口径：**不要黑底/白底，在模糊的基础上加文字** ——
/// 浅页 → 黑色文字图标；深页 → 白色文字图标。阅读正文区同样遵守。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/theme.dart';
import 'package:moyue_reader/ui/ios27/system_bar_strip.dart';

void main() {
  group('SystemBars 透明底 + 按页面底色反相图标', () {
    test('浅色页面 → 透明底 + 黑色图标', () {
      final s = SystemBars.barFor(darkPage: false);
      expect(s.statusBarColor, Colors.transparent, reason: '不再铺黑底');
      expect(s.statusBarIconBrightness, Brightness.dark);
      expect(s.statusBarBrightness, Brightness.light);
    });

    test('深色页面 → 透明底 + 白色图标', () {
      final s = SystemBars.barFor(darkPage: true);
      expect(s.statusBarColor, Colors.transparent, reason: '不再铺白底');
      expect(s.statusBarIconBrightness, Brightness.light);
      expect(s.statusBarBrightness, Brightness.dark);
    });

    test('两档都不铺实心底色，且底部导航栏同样透明', () {
      for (final dark in <bool>[false, true]) {
        final s = SystemBars.barFor(darkPage: dark);
        expect(s.statusBarColor, Colors.transparent);
        expect(s.systemNavigationBarColor, Colors.transparent);
        expect(s.systemNavigationBarDividerColor, Colors.transparent);
      }
    });

    test('图标亮度与页面明暗严格相反', () {
      expect(SystemBars.iconBrightnessFor(darkPage: false), Brightness.dark);
      expect(SystemBars.iconBrightnessFor(darkPage: true), Brightness.light);
      // 与 barFor 保持一致，避免自绘文字和系统图标不同色。
      expect(
        SystemBars.iconBrightnessFor(darkPage: false),
        SystemBars.barFor(darkPage: false).statusBarIconBrightness,
      );
      expect(
        SystemBars.iconBrightnessFor(darkPage: true),
        SystemBars.barFor(darkPage: true).statusBarIconBrightness,
      );
    });

    // 阅读器四套纸张主题：前两套浅（亮度 >0.8）、后两套深（亮度 <0.1）。
    test('阅读四套纸张主题的明暗判定正确', () {
      const themes = <Color>[
        Color(0xFFF7F8FB), // 浅灰
        Color(0xFFF3F0E9), // 米白
        Color(0xFF15181F), // 黑蓝
        Color(0xFF0B0D12), // 纯黑
      ];
      expect(SystemBars.isDarkColor(themes[0]), isFalse);
      expect(SystemBars.isDarkColor(themes[1]), isFalse);
      expect(SystemBars.isDarkColor(themes[2]), isTrue);
      expect(SystemBars.isDarkColor(themes[3]), isTrue);
    });

    test('isDarkColor 用相对亮度，不是简单比色值', () {
      // 中灰应判深（亮度约 0.21 < 0.5）
      expect(SystemBars.isDarkColor(const Color(0xFF808080)), isTrue);
      // 极浅灰应判浅
      expect(SystemBars.isDarkColor(const Color(0xFFFAFAFA)), isFalse);
    });
  });

  group('pageTopColor 信号', () {
    test('默认为 null（走全局色板）', () {
      // 其他用例可能改过；这里只验证可读可写与复位语义。
      pageTopColor.value = null;
      expect(pageTopColor.value, isNull);
    });

    test('可上报页面底色，读取一致', () {
      const bg = Color(0xFF15181F);
      pageTopColor.value = bg;
      expect(pageTopColor.value, bg);
      pageTopColor.value = null;
    });
  });

  group('SystemBarStrip 不画任何底色（端到端）', () {
    setUp(() => pageTopColor.value = null);
    tearDown(() => pageTopColor.value = null);

    // 模拟有状态栏的设备：给足顶部 padding。
    Widget host() => MaterialApp(
      home: MediaQuery(
        data: const MediaQueryData(padding: EdgeInsets.only(top: 28)),
        child: const Stack(children: [SystemBarStrip()]),
      ),
    );

    testWidgets('浅色页 / 深色页都不出现实心条', (tester) async {
      pageTopColor.value = const Color(0xFFF7F8FB);
      await tester.pumpWidget(host());
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(SystemBarStrip),
          matching: find.byType(ColoredBox),
        ),
        findsNothing,
        reason: '用户明确要求去掉黑底/白底，只在模糊上叠文字',
      );

      pageTopColor.value = const Color(0xFF15181F);
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(SystemBarStrip),
          matching: find.byType(ColoredBox),
        ),
        findsNothing,
      );
    });

    testWidgets('组件不占布局高度（不挡页面）', (tester) async {
      pageTopColor.value = const Color(0xFFF7F8FB);
      await tester.pumpWidget(host());
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.byType(SystemBarStrip)),
        Size.zero,
        reason: '透明状态栏下它只是下发图标明暗，不该占像素',
      );
    });
  });
}