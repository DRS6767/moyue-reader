import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/ios27.dart';
import 'package:moyue_reader/ui/glass/glass_surface.dart';
import 'package:moyue_reader/ui/ios27/progressive_blur.dart';

/// 玻璃模糊在**所有状态下**都保留（v1.24.6 定调）。
///
/// 1.24.1 曾以「滚动是光栅化瓶颈」为由，在滚动期 / 切后台时把玻璃降级成纯色。
/// 用户实测后明确纠正：书架卡是**封面图片加载**造成的，不是模糊；滚动时组件
/// 后面（顶部标题带、Dock）突然没了模糊，观感非常割裂。于是整档挂起机制被
/// 删除，本文件锁住「不论滚动 / 切后台，模糊都还在」这一条底线。
///
/// 【与旧文件的区别】旧文件断言「滚动期 / 切后台 → `BackdropFilter` 消失」，
/// 那是被推翻的结论，必须反向：现在断言「一直都在」。squircle 路径缓存与本
/// 主题无关，原样保留。
void main() {
  tearDown(() {
    // 高级材质是全局静态，用例之间必须复位。
    GlassQuality.setAdvanced(false);
  });

  group('GlassQuality：只保 advanced 一档', () {
    test('默认 advanced 为 false', () {
      expect(GlassQuality.advanced, isFalse);
    });

    test('值改变时 revision++，值没变时不涨（避免白重建）', () {
      final before = GlassQuality.revision.value;
      GlassQuality.setAdvanced(false); // 本来就是 false
      expect(GlassQuality.revision.value, before);

      GlassQuality.setAdvanced(true);
      expect(GlassQuality.advanced, isTrue);
      expect(GlassQuality.revision.value, greaterThan(before));
    });
  });

  group('渐进模糊带：滚动中不挂起', () {
    testWidgets('拖动前后都仍有 BackdropFilter（不随滚动消失）',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ProgressiveBlurBand(height: 150, sigma: 10),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(BackdropFilter), findsOneWidget,
          reason: '静止态必须有模糊');

      // 拖动一趟。旧实现会在书架滚动期把全局 `GlassQuality` 拨到挂起；现在
      // 那条通路已删，模糊不应因任何滚动而消失。
      await tester.drag(find.byType(Scaffold), const Offset(0, -80));
      await tester.pump();
      expect(find.byType(BackdropFilter), findsOneWidget,
          reason: '滚动中必须仍有模糊，不能降级成纯色');

      await tester.pumpAndSettle();
      expect(find.byType(BackdropFilter), findsOneWidget,
          reason: '滚停后更是必须有模糊');
    });
  });

  group('玻璃表面：省电档也有模糊 BackdropFilter', () {
    testWidgets('GlassBlur 在 advanced=false 时仍挂 BackdropFilter',
        (tester) async {
      expect(GlassQuality.advanced, isFalse);
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 200,
                height: 200,
                child: Stack(
                  children: [
                    // GlassSurface 靠 Stack 的非定位 child 决定尺寸；这里给一个
                    // 占位 child 撑开 200×200，玻璃层 Positioned.fill 跟随。
                    SizedBox(width: 200, height: 200),
                    Positioned.fill(
                      child: GlassSurface(
                        radius: 24,
                        effects: [GlassBlur(20)],
                        fallbackColor: Color(0x33FFFFFF),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(BackdropFilter), findsWidgets,
          reason: '省电档只跑低 sigma blur，但 BackdropFilter 必须在');

      // 切到高级档也要有模糊（只是滤镜链更复杂）。
      GlassQuality.setAdvanced(true);
      await tester.pumpAndSettle();
      expect(find.byType(BackdropFilter), findsWidgets);
    });
  });

  group('squircle 路径缓存', () {
    test('同一个 rect + 半径返回同一个 Path 实例（不重复采样 pow）', () {
      final border = AppleSquircleBorder(radius: 16.1);
      const rect = Rect.fromLTWH(0, 0, 105, 140);
      final a = border.getOuterPath(rect);
      final b = border.getOuterPath(rect);
      expect(identical(a, b), isTrue, reason: '第二次必须直接命中缓存');
    });

    test('半径不同 / 尺寸不同 → 路径不同实例，且各自正确', () {
      const rect = Rect.fromLTWH(0, 0, 105, 140);
      final small = AppleSquircleBorder(radius: 8).getOuterPath(rect);
      final big = AppleSquircleBorder(radius: 16.1).getOuterPath(rect);
      final other = AppleSquircleBorder(
        radius: 16.1,
      ).getOuterPath(const Rect.fromLTWH(0, 0, 44, 58));
      expect(identical(small, big), isFalse);
      expect(identical(big, other), isFalse);

      // 都落在 rect 内（缓存不能串味，拿到别人的路径会画出错位形状）。
      for (final p in <Path>[small, big, other]) {
        final b = p.getBounds();
        expect(b.left, greaterThanOrEqualTo(rect.left - 0.01));
        expect(b.top, greaterThanOrEqualTo(rect.top - 0.01));
      }
    });

    test('topOnly 与全圆角是两条不同的路径', () {
      const rect = Rect.fromLTWH(0, 0, 105, 140);
      final full = AppleSquircleBorder(radius: 16.1).getOuterPath(rect);
      final top = AppleSquircleBorder(
        radius: 16.1,
        topOnly: true,
      ).getOuterPath(rect);
      expect(identical(full, top), isFalse);
    });
  });
}
