/// Dock 宽度由格数撑开（demo 的 `IntrinsicSize.Min`）：定宽 + 居中 + 几何不崩。
///
/// 实际挂载点是 `shell.dart` 的 `Positioned(left:12,right:12,bottom:8)`，里面套了
/// `Center(ConstrainedBox(maxWidth: Layout.dockWidthFor(可用宽, tabs: 4)))`。
/// 这里直接复刻那段结构来验几何，而不是起整个 `ShellPage` —— 壳层要拉背景
/// 快照、注册全局 tab 回调，跑起来慢且在测试环境里没有光栅化。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/layout.dart';
import 'package:moyue_reader/core/theme.dart';
import 'package:moyue_reader/ui/glass/glass_dock.dart';
import 'package:moyue_reader/ui/ios27/icons.dart';

Widget _dockShell(Size size) => MediaQuery(
  data: MediaQueryData(size: size),
  child: MaterialApp(
    home: Scaffold(
      body: Stack(
        children: [
          Positioned(
            left: 12,
            right: 12,
            bottom: 8,
            child: Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: Layout.dockWidthFor(size.width - 24, tabs: 4),
                ),
                child: GlassDock(
                  items: const [
                    GlassDockItem(icon: IosIcons.auto_stories_outlined, label: '书架'),
                    GlassDockItem(icon: IosIcons.search_rounded, label: '找书'),
                    GlassDockItem(icon: IosIcons.grid_view_rounded, label: '漫画'),
                    GlassDockItem(icon: IosIcons.person_outline_rounded, label: '我的'),
                  ],
                  selected: 0,
                  onChanged: (_) {},
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  ),
);

Future<void> _pumpAt(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(_dockShell(size));
  // 抓图（图标层 → ui.Image）排在帧后，等它落地再断言，否则会连带测出
  // 「抓图失败」路径的中间态。
  await tester.pump(const Duration(milliseconds: 32));
}

void main() {
  setUp(() => AppColors.setDark(false));

  testWidgets('手机：宽度由格数撑开（4 × 76 + 8 = 312），不拉满屏宽', (tester) async {
    await _pumpAt(tester, const Size(390, 844));
    final r = tester.getRect(find.byType(GlassDock));
    // demo 的 `width(IntrinsicSize.Min)`：4 格各至少 76 + 两侧各 4 内边距。
    expect(r.width, 4 * Layout.dockTabMinWidth + 8);
    expect(r.width, 312);
    // 屏幕 390，左右各留 (390 - 312) / 2 = 39 —— 不再是「屏宽 − 32」的全宽条。
    expect(r.left, closeTo((390 - 312) / 2, 1e-9));
    expect(r.width, lessThan(390 - 24));
  });

  testWidgets('小屏（320）收紧到可用宽度，不溢出', (tester) async {
    await _pumpAt(tester, const Size(320, 640));
    final r = tester.getRect(find.byType(GlassDock));
    expect(r.width, 320 - 24);
  });

  testWidgets('平板：同样是 312 并水平居中（不随屏宽拉长）', (tester) async {
    await _pumpAt(tester, const Size(1024, 1366));
    final r = tester.getRect(find.byType(GlassDock));
    expect(r.width, 312);
    // (1024 - 312) / 2 = 356
    expect(r.left, 356);
    expect(r.right, 668);
  });

  testWidgets('平板横屏也居中，不贴边', (tester) async {
    await _pumpAt(tester, const Size(1366, 1024));
    final r = tester.getRect(find.byType(GlassDock));
    expect(r.width, 312);
    expect(r.left, (1366 - 312) / 2);
  });

  testWidgets('三种宽度下高度都不变（只收宽，不压扁）', (tester) async {
    for (final s in const <Size>[
      Size(360, 800),
      Size(768, 1024),
      Size(1180, 820),
    ]) {
      await _pumpAt(tester, s);
      final h = tester.getSize(find.byType(GlassDock)).height;
      expect(h, closeTo(DockGlass.barHeight, 1e-9), reason: '$s');
    }
  });

  testWidgets('Dock 收起后不报溢出（312 宽塞 4 格不挤爆）', (tester) async {
    await _pumpAt(tester, const Size(1024, 1366));
    expect(tester.takeException(), isNull);
  });

  testWidgets('每格宽度都是 demo 的 76dp，且远大于 48 的最小点击尺寸', (tester) async {
    for (final s in const <Size>[
      Size(390, 844),
      Size(1024, 1366),
    ]) {
      await _pumpAt(tester, s);
      final w = tester.getSize(find.byType(GlassDock)).width;
      final tab = (w - 8) / 4;
      expect(tab, closeTo(Layout.dockTabMinWidth, 1e-9), reason: '$s');
      expect(tab, greaterThan(48));
    }
  });
}