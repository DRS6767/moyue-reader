import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/theme.dart';
import 'package:moyue_reader/ui/glass/glass_dock.dart';
import 'package:moyue_reader/ui/glass/glass_surface.dart';
import 'package:moyue_reader/ui/glass/lens.dart';

void main() {
  setUp(() {
    AppColors.setDark(false);
    // 折射只在「高级材质」开启时才真的开。
    GlassQuality.setAdvanced(true);
  });
  tearDown(() => GlassQuality.setAdvanced(false));

  test('折射数学：SDF 内外符号与中心零位移', () {
    expect(LensMath.sdRoundedRect(0, 0, 100, 40, 20), lessThan(0));
    expect(LensMath.sdRoundedRect(0, 60, 100, 40, 20), greaterThan(0));

    final center = LensMath.displacement(
      x: 0,
      y: 0,
      halfWidth: 100,
      halfHeight: 40,
      radius: 20,
      refractionHeight: 24,
      refractionAmount: 24,
    );
    expect(center, Offset.zero);
  });

  test('折射数学：近边缘采样向玻璃内部收缩', () {
    final edge = LensMath.displacement(
      x: 0,
      y: -40 + 3,
      halfWidth: 100,
      halfHeight: 40,
      radius: 20,
      refractionHeight: 24,
      refractionAmount: 24,
    );
    expect(edge.dy, greaterThan(0));
    expect(edge.dy, lessThanOrEqualTo(24.1));

    final left = LensMath.displacement(
      x: -100 + 3,
      y: 0,
      halfWidth: 100,
      halfHeight: 40,
      radius: 20,
      refractionHeight: 24,
      refractionAmount: 24,
    );
    expect(left.dx, greaterThan(0));

    final inner = LensMath.displacement(
      x: 0,
      y: -28,
      halfWidth: 100,
      halfHeight: 40,
      radius: 20,
      refractionHeight: 6,
      refractionAmount: 24,
    );
    expect(inner, Offset.zero);
  });

  test('circleMap 单调且端点为 0 / 1', () {
    expect(LensMath.circleMap(0), 0);
    expect(LensMath.circleMap(1), closeTo(1, 1e-9));
    var prev = -1.0;
    for (var i = 0; i <= 10; i++) {
      final v = LensMath.circleMap(i / 10);
      expect(v, greaterThan(prev));
      prev = v;
    }
  });

  test('色散强度在四角为极值、边中为零', () {
    double at(double x, double y) => LensMath.dispersionIntensity(
      x: x,
      y: y,
      halfWidth: 100,
      halfHeight: 50,
    );
    expect(at(0, 50), 0);
    expect(at(100, 0), 0);
    expect(at(100, 50).abs(), greaterThan(at(50, 25).abs()));
    expect(at(100, 50) * at(-100, 50), lessThan(0));
  });

  test('高光沿轮廓法线方向最强、切向归零', () {
    double at(double angle) => LensMath.highlightIntensity(
      x: 60,
      y: -60,
      halfWidth: 100,
      halfHeight: 100,
      radius: 32,
      angleRadians: angle,
      falloff: 1,
    );
    const normal = -0.7853981633974483;
    expect(at(normal), greaterThan(0.99));
    expect(at(normal + 1.5707963267948966), lessThan(1e-9));
  });

  // ── 几何：v1.23.98 起逐项照 demo（64 / 56 / 4 / grow16 / 78÷56）───────

  test('胶囊几何与 demo 完全一致：64 / 56 / 4 / grow 16', () {
    // 用户原话：「把 demo 的 dock 大小 / 形变 / 位置当作范本」。
    // demo = `MiuixLiquidBottomBar`：外胶囊 height(64.dp)、内层 height(56.dp)、
    // padding(4.dp)、按压缩放 lerp(1, 1 + 16.dp/width, press)。
    expect(DockGlass.barHeight, 64);
    expect(DockGlass.innerHeight, 56);
    expect(DockGlass.pad, 4);
    expect(DockGlass.growPx, 16);
    // 滑块本体与格子等宽等高（demo `width(tabWidthDp)` / `height(56.dp)`）。
    expect(DockGlass.lensScale, 1);
    expect(DockGlass.lensHeight, DockGlass.innerHeight);
    expect(DockGlass.lensRadius, DockGlass.lensHeight / 2);
    expect(DockGlass.lensHeight, lessThan(DockGlass.barHeight));
    // v1.33.6 起，水滴改回 demo `DampedDragAnimation` 的**整块缩放**：
    // `pressedScale = 78f / 56f = 1.39286`（从 APK classes5.dex 0x009312 读出）。
    expect(DockGlass.pressedScale, closeTo(78 / 56, 1e-9));
  });

  test('水滴按下放到最大：78dp 高，上下各溢出 7dp（超过 dock 栏）', () {
    // demo `pressedScale = 78/56`：56 × 1.39286 ≈ 78dp。
    final dropH = DockGlass.lensHeight * DockGlass.pressedScale;
    expect(dropH, closeTo(78, 0.01));
    final overflow = (dropH - DockGlass.barHeight) / 2;
    expect(overflow, closeTo(7, 0.01));
    // 栏边在下滴半高处（32dp），页面层内部放大 1/(1-depth) 后落到 32.65dp。
    final barEdge =
        DockGlass.barHeight / 2 / (1 - DockLensPainter.pageDepthFor(1));
    final sliver = dropH / 2 - barEdge;
    expect(sliver, closeTo(6.35, 0.01));
    // 边带内的采样会被向内拉回栏内 → 交界线必须落在边带外才看得见。
    expect(sliver, greaterThan(DockLensPainter.pageBandFor(1)));
  });

  test('滑块光学参数 v1.26.33 整体 ×1.1：11 / 15.4 / 0.1837 / 色散 0.55，位移向内', () {
    // demo 选择器：`lens(refractionHeight = 10.dp × p,
    //                    refractionAmount = 14.dp × p,
    //                    depthEffect = true,
    //                    chromaticAberration = 0.5f)`。
    // 【v1.26.33】用户「折射度和水滴折射值强十分之一」→ 三档与色散全 ×1.1。
    expect(DockLensPainter.bandFor(1), 11);
    expect(DockLensPainter.bandFor(0.5), 5.5);
    // 抓图方案：采样源是透明底图标，位移向内（-15.4）把笔画往滴心吸，
    // 中心空白处由底下真图标透出来补上 —— 这就是「图标向上下两边折」。
    expect(DockLensPainter.amountFor(1), closeTo(-15.4, 1e-9));
    expect(DockLensPainter.depthFor(1), closeTo(0.1837, 1e-9));
    // 内部放大 1/(1-0.1837) ≈ 1.225，原 demo 是 lerp(1, 1.2)，这里跟着折射 +10%。
    expect(1 / (1 - DockLensPainter.depthFor(1)), closeTo(1.225, 1e-2));
    expect(DockLensPainter.chromaticFor(1), 0.55);
    expect(DockLensPainter.chromaticFor(0), 0);
    expect(DockLensPainter.drawsAt(0.02), isFalse);
    expect(DockLensPainter.drawsAt(0.03), isTrue);
  });

  test('挖洞与水膜共用同一套几何：中心按 grow 折回抓图坐标', () {
    // 抓图是放大前的；屏幕中心要除以 grow 才落到图里的像素上。
    expect(
      DockLensPainter.shotCenterFor(
        screenCenter: const Offset(200, 32),
        dockCenter: const Offset(180, 32),
        grow: 2,
      ),
      const Offset(190, 32),
    );
    // warp = 自身拉伸 ÷ grow。
    final w = DockLensPainter.warpFor(scaleX: 1.2, scaleY: 0.9, grow: 1.2);
    expect(w.dx, closeTo(1, 1e-9));
    expect(w.dy, closeTo(0.75, 1e-9));
  });

  test('按下放大：1 + growPx/dock 宽度 × press（demo 的 growPx = 16）', () {
    expect(DockGlass.growFor(360, 16, 0), 1);
    expect(DockGlass.growFor(360, 16, 1), closeTo(1 + 16 / 360, 1e-9));
    expect(DockGlass.growPx, 16);
    expect(
      DockGlass.growFor(360, 16, 0.5),
      inExclusiveRange(1, DockGlass.growFor(360, 16, 1)),
    );
    // 宽度为 0 时不能除零。
    expect(DockGlass.growFor(0, 15.2, 1), 1);
  });

  test('滑块表面色：静息 10% → 按住 3%（浅色转白、深色转黑）', () {
    final idle = DockGlass.fill(false, 0);
    final pressed = DockGlass.fill(false, 1);
    expect(idle.a, closeTo(0.10, 1e-6));
    expect(pressed.a, closeTo(0.03, 1e-6));
    // 浅色静息用黑、按住提亮成白。
    expect(idle.r, closeTo(0, 1e-6));
    expect(pressed.r, closeTo(1, 1e-6));
    // 深色静息用白、按住压成黑。
    final darkIdle = DockGlass.fill(true, 0);
    final darkPressed = DockGlass.fill(true, 1);
    expect(darkIdle.r, closeTo(1, 1e-6));
    expect(darkPressed.r, closeTo(0, 1e-6));
  });

  testWidgets('Dock 渲染 4 项、可点击切换、选择器落在选中格', (tester) async {
    var index = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 360,
              child: StatefulBuilder(
                builder: (context, setState) => GlassDock(
                  items: const [
                    GlassDockItem(icon: Icons.book_outlined, label: '书架'),
                    GlassDockItem(icon: Icons.search, label: '找书'),
                    GlassDockItem(icon: Icons.grid_view, label: '漫画'),
                    GlassDockItem(icon: Icons.person_outline, label: '我的'),
                  ],
                  selected: index,
                  onChanged: (i) => setState(() => index = i),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 60));

    expect(find.byIcon(Icons.book_outlined), findsOneWidget);
    expect(find.byIcon(Icons.search), findsOneWidget);
    expect(find.byIcon(Icons.grid_view), findsOneWidget);
    expect(find.byIcon(Icons.person_outline), findsOneWidget);
    expect(find.text('书架'), findsOneWidget);
    expect(find.text('我的'), findsOneWidget);

    // 高度 = demo 的 64dp。
    expect(tester.getSize(find.byType(GlassDock)).height, 64);

    await tester.tap(find.byIcon(Icons.grid_view));
    await tester.pump(const Duration(milliseconds: 500));
    expect(index, 2);

    await tester.tap(find.byIcon(Icons.person_outline));
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 700));
    expect(index, 3);

    // 360 宽、两侧各 4 → 每格 88，左边 = 4 + 88*3，胶囊宽 88 × lensScale，
    // 中心 312。
    //
    // 这一版的选择器是 `Transform.translate` + `Align(centerLeft)` +
    // `SizedBox(88 × 1)`：lensScale = 1（demo 的滑块与格子等宽），
    // 所以位移就是格子左边缘，加半个格子宽才是中心。
    final t = tester.widget<Transform>(
      find.byKey(const ValueKey('dock-selector')),
    );
    final dx = t.transform.getTranslation().x;
    final lensW = 88 * DockGlass.lensScale;
    expect(dx, closeTo(4 + 88 * 3 - (lensW - 88) / 2, 1.5));
    expect(dx + lensW / 2, closeTo(312, 1.5));
  });

  testWidgets('层序：图标在水滴之下，水滴才折射得到图标', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 360,
              child: GlassDock(
                items: const [
                  GlassDockItem(icon: Icons.book_outlined, label: '书架'),
                  GlassDockItem(icon: Icons.search, label: '找书'),
                  GlassDockItem(icon: Icons.grid_view, label: '漫画'),
                  GlassDockItem(icon: Icons.person_outline, label: '我的'),
                ],
                selected: 0,
                onChanged: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 60));

    final stack = tester.widget<Stack>(
      find.byKey(const ValueKey('dock-stack')),
    );
    final icons = stack.children.indexWhere(
      (c) => c.key == const ValueKey('dock-icons'),
    );
    final lens = stack.children.indexWhere(
      (c) => c.key == const ValueKey('dock-lens'),
    );
    expect(icons, greaterThanOrEqualTo(0));
    expect(lens, greaterThan(icons));

    // 容器玻璃必须自带 RepaintBoundary：否则旁边每帧变化的高光会让
    // BackdropFilter 每帧重采一次背景。
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('dock-stack')),
        matching: find.byType(RepaintBoundary),
      ),
      findsWidgets,
    );

    // 只有容器是 GlassSurface；选择器是自绘水膜（CustomPaint），不是玻璃层。
    expect(find.byType(GlassSurface), findsOneWidget);

    // 容器玻璃必须挂着折射缩放监听（v1.23.100：按压放大时折射跟着放大）。
    // 容器那棵 widget 树是缓存着建的，只有靠这个 ValueListenable 才能让它
    // 在 grow 变化时重算滤镜链；漏了就是「玻璃变大、边带还是 24dp」。
    final surface = tester.widget<GlassSurface>(find.byType(GlassSurface));
    expect(surface.lensScale, isNotNull);
    // 【v1.26.33】demo 的 lens(24.dp) 整体 ×1.1 → 26.4（用户要求折射强十分之一）。
    expect(
      surface.refractionHeight,
      closeTo(26.4, 1e-9),
      reason: 'demo 的 lens(24.dp) × 1.1',
    );
  });

  testWidgets('页面横滑：pageProgress 1:1 驱动水滴位置', (tester) async {
    final pos = ValueNotifier<double>(0);
    addTearDown(pos.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 360,
              child: GlassDock(
                items: const [
                  GlassDockItem(icon: Icons.book_outlined, label: '书架'),
                  GlassDockItem(icon: Icons.explore_outlined, label: '探索'),
                  GlassDockItem(icon: Icons.search_outlined, label: '搜索'),
                  GlassDockItem(icon: Icons.settings_outlined, label: '设置'),
                ],
                selected: 0,
                onChanged: (_) {},
                pageProgress: pos,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 60));

    double dx() => tester
        .widget<Transform>(find.byKey(const ValueKey('dock-selector')))
        .transform
        .getTranslation()
        .x;

    final base = dx();
    // 页面滑到「一格半」：水滴应停在一格半，不是整格。
    pos.value = 1.5;
    await tester.pump();
    expect(dx(), closeTo(base + 88 * 1.5, 1.5));

    pos.value = 3;
    await tester.pump();
    expect(dx(), closeTo(base + 88 * 3, 1.5));
  });
}
