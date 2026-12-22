import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/ios27.dart';
import 'package:moyue_reader/core/theme.dart';
import 'package:moyue_reader/ui/ios27/icons.dart';
import 'package:moyue_reader/ui/motion/shared_element.dart';

void main() {
  group('iOS 27 设计令牌', () {
    test('全局字体统一 HarmonyOS Sans', () {
      expect(Ios27Type.family, 'HarmonyOS Sans SC');
      expect(T.display.fontFamily, Ios27Type.family);
      expect(T.body.fontFamily, Ios27Type.family);
      expect(T.caption.fontFamily, Ios27Type.family);
    });

    test('大标题 34/41 正字距，正文 17/22 负字距', () {
      expect(T.display.fontSize, 34);
      expect(T.display.fontWeight, FontWeight.w700);
      expect(T.display.letterSpacing, 0.4);
      expect(T.body.fontSize, 17);
      expect(T.body.letterSpacing, -0.43);
      expect(T.caption.fontSize, 13);
      expect(T.caption.letterSpacing, lessThan(0));
    });

    test('强调色是 Glasmio / iOS 系统蓝', () {
      expect(Ios27Colors.light['accent'], const Color(0xFF0088FF));
      expect(Ios27Colors.dark['accent'], const Color(0xFF0091FF));
      for (final palette in [Ios27Colors.light, Ios27Colors.dark]) {
        final hsl = HSLColor.fromColor(palette['accent']!);
        expect(hsl.hue, inInclusiveRange(195, 220));
        expect(hsl.saturation, greaterThan(0.9));
      }
    });

    test('底色是 Glasmio 分组灰，平铺不渐变', () {
      expect(Ios27Colors.light['bg'], const Color(0xFFF2F2F7));
      expect(Ios27Colors.light['bgEnd'], Ios27Colors.light['bg']);
      expect(Ios27Colors.dark['bg'], const Color(0xFF000000));
      expect(Ios27Radii.lg, 26);
      expect(Ios27Radii.xl, 32);
      expect(Ios27Radii.dock, 32); // 64dp 胶囊
    });

    test('圆角强制 Apple squircle：n=5 超椭圆 + 固定系统档位', () {
      expect(AppleSquircle.exponent, 5.0);
      expect(AppleSquircle.cornerRatio, 0.2237);
      expect(AppleSquircle.radiusFor(30), closeTo(6.711, 0.001));
      expect(Ios27Radii.xs, AppleSquircle.icon);
      expect(Ios27Radii.sm, AppleSquircle.chip);
      expect(Ios27Radii.md, AppleSquircle.cell);
      expect(Ios27Radii.lg, AppleSquircle.card);
      expect(Ios27Radii.xl, AppleSquircle.sheet);
      expect(Ios27Radii.shape(20), isA<AppleSquircleBorder>());
      expect(
        (Ios27Radii.shape(20) as AppleSquircleBorder).exponent,
        AppleSquircle.exponent,
      );
      expect(Ios27Radii.shape(28, topOnly: true), isA<AppleSquircleBorder>());
      expect(Ios27Radii.clipper(20), isA<CustomClipper<Path>>());
    });

    test('squircle 角部比圆弧更方（不是普通圆形圆角）', () {
      final shape = Ios27Radii.shape(AppleSquircle.radiusFor(100));
      final path = shape.getOuterPath(const Rect.fromLTWH(0, 0, 100, 100));
      // 100x100、r=22.37：圆弧在 45° 只到 (93.4, 6.6)，超椭圆到 (97.1, 2.9)
      expect(path.contains(const Offset(95, 5)), isTrue);
      expect(path.contains(const Offset(50, 50)), isTrue);
      expect(path.contains(const Offset(-2, 50)), isFalse);
    });

    test('遮罩低透明度、阴影极软（Glasmio 4 / 8 / 1.2%）', () {
      expect(Ios27Colors.scrim.alpha, lessThan(64));
      final soft = Ios27Shadow.soft(false);
      expect(soft.blurRadius, 4);
      expect(soft.offset.dy, 8);
      expect(soft.color.alpha, lessThanOrEqualTo(4));
    });

    test('默认弹簧 0.8 阻尼（Glasmio response 0.30s）', () {
      final s = Ios27Motion.spring;
      expect(s.mass, 1);
      expect(
        s.damping / (2 * math.sqrt(s.stiffness * s.mass)),
        closeTo(0.8, 0.01),
      );
      expect(s.stiffness, closeTo(438.65, 0.01));
    });
  });

  group('主题接线', () {
    test('ThemeData 把字体 / 形状 / 动效 / 无波纹全局接上', () {
      AppColors.setDark(false);
      final theme = AppTheme.build();
      expect(theme.textTheme.bodyMedium!.fontFamily, Ios27Type.family);
      expect(theme.splashFactory, same(NoSplash.splashFactory));
      expect(theme.dialogTheme.shape, isA<AppleSquircleBorder>());
      expect(theme.bottomSheetTheme.modalBarrierColor, const Color(0x35000000));
      // 【v1.32.0】转场构造器换成了 ApplePageTransitionsBuilder：没被
      // SharedOrigin.mark() 点名的路由原样委托 CupertinoPageTransitionsBuilder，
      // 观感与之前完全一致；只有点名的走 iOS 18 导航缩放。
      expect(
        theme.pageTransitionsTheme.builders[TargetPlatform.android],
        isA<ApplePageTransitionsBuilder>(),
      );
      expect(
        theme.filledButtonTheme.style!.shape!.resolve({}),
        isA<StadiumBorder>(),
      );
      expect(
        theme.switchTheme.trackOutlineColor!.resolve({}),
        Colors.transparent,
      );
    });

    test('暗色模式切到黑蓝底 + 低饱和强调色', () {
      AppColors.setDark(true);
      expect(AppTheme.build().brightness, Brightness.dark);
      expect(AppColors.bg, Ios27Colors.dark['bg']);
      AppColors.setDark(false);
      expect(AppTheme.build().brightness, Brightness.light);
      expect(AppColors.bg, Ios27Colors.light['bg']);
    });
  });

  group('图标层', () {
    test('图标常量全部映射到 SF Symbol 风格细线字体', () {
      final src = File('lib/ui/ios27/icons.dart').readAsStringSync();
      // 只禁止真正引用 Material 的 `Icons.`；`cupertino.CupertinoIcons.` 不算。
      expect(RegExp(r'(?<![A-Za-z0-9_])Icons\.').hasMatch(src), isFalse);
      expect(src.contains('cupertino.CupertinoIcons.'), isTrue);
      expect(IosIcons.search_rounded.fontFamily, 'CupertinoIcons');
      expect(IosIcons.auto_stories_outlined.fontFamily, 'CupertinoIcons');
    });

    test('页面里不再有任意数值圆角（全部走 Apple 档位）', () {
      final bad = <String>[];
      for (final entity in Directory(
        'lib/ui',
      ).listSync(recursive: true).whereType<File>()) {
        final path = entity.path.replaceAll(r'\', '/');
        if (!path.endsWith('.dart')) continue;
        // `lib/ui/android/` 是原生 Material 组件（用户要求搜索栏用系统样式），
        // 圆角按 Material 规范取「高度的一半」，不受 Apple 档位约束。
        if (path.contains('/ui/android/')) continue;
        if (RegExp(r'BorderRadius\.circular\([0-9.]+\)')
            .hasMatch(entity.readAsStringSync())) {
          bad.add(path);
        }
      }
      expect(bad, isEmpty);
    });

    test('业务代码里不再有 Material Icons 引用', () {
      final bad = <String>[];
      for (final entity in Directory(
        'lib',
      ).listSync(recursive: true).whereType<File>()) {
        final path = entity.path.replaceAll(r'\', '/');
        if (!path.endsWith('.dart') || path.contains('/ios27/')) continue;
        // 原生 Android 组件必须用 Material 字形，豁免于本规则。
        if (path.contains('/ui/android/')) continue;
        // 底部 dock 的四个图标**按 1.23.20 官方包原样保留**（Material 的
        // 线框 / 实心对），这是产品口径，不是漏改的 Cupertino 映射。
        if (path.endsWith('/ui/shell.dart')) continue;
        if (RegExp(r'\bIcons\.').hasMatch(entity.readAsStringSync())) {
          bad.add(path);
        }
      }
      expect(bad, isEmpty);
    });
  });
}
