/// 回归：被 Dock / 输入区 / 顶部渐进模糊挡住的封面 Hero，要先完整脱出遮挡
/// 再飞往详情页；返回时路径完全反向（先飞到遮挡外的绕行点，再钻回遮挡后面）。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/motion/hero_occlusion.dart';
import 'package:moyue_reader/ui/widgets.dart'
    show heroCoverRectTween, heroFlightCover;

void main() {
  setUp(HeroFlightOcclusion.resetForTest);
  tearDown(HeroFlightOcclusion.resetForTest);

  test('顶部渐进模糊带内的封面先向下完整脱出，并留出间距', () {
    const rect = Rect.fromLTWH(40, 80, 96, 128);
    final d = heroFlightClearDelta(
      rect: rect,
      occluders: const <Rect>[],
      frostBandHeight: 150,
      screen: const Size(400, 800),
    );
    expect(d.dx, 0);
    expect(d.dy, 150 + kHeroFlightClearGap - 80);
    expect(rect.shift(d).top, 150 + kHeroFlightClearGap);
    expect(
      rect.shift(d).overlaps(const Rect.fromLTRB(0, 0, 400, 150)),
      isFalse,
    );
  });

  test('Dock / 底部输入区后面的封面先向上完整脱出', () {
    const rect = Rect.fromLTWH(140, 680, 96, 128);
    const dock = Rect.fromLTRB(40, 760, 360, 792);
    final d = heroFlightClearDelta(
      rect: rect,
      occluders: const <Rect>[dock],
      screen: const Size(400, 800),
    );
    expect(d.dx, 0);
    expect(d.dy, 760 - kHeroFlightClearGap - (680 + 128));
    final moved = rect.shift(d);
    expect(moved.bottom, 760 - kHeroFlightClearGap);
    expect(moved.overlaps(dock), isFalse);
  });

  test('没被挡住的封面返回零偏移，不绕行', () {
    const rect = Rect.fromLTWH(40, 260, 96, 128);
    final d = heroFlightClearDelta(
      rect: rect,
      occluders: const <Rect>[Rect.fromLTRB(40, 760, 360, 792)],
      frostBandHeight: 150,
      screen: const Size(400, 800),
    );
    expect(d, Offset.zero);
  });

  test('居中浮层挡在封面中间时选择仍在屏幕内的最小位移方向', () {
    const rect = Rect.fromLTWH(140, 340, 96, 128);
    const dialog = Rect.fromLTRB(80, 380, 320, 460);
    final d = heroFlightClearDelta(
      rect: rect,
      occluders: const <Rect>[dialog],
      screen: const Size(400, 800),
    );
    expect(d, isNot(Offset.zero));
    final moved = rect.shift(d);
    expect(moved.overlaps(dialog), isFalse);
    expect(moved.left, greaterThanOrEqualTo(0));
    expect(moved.top, greaterThanOrEqualTo(0));
    expect(moved.right, lessThanOrEqualTo(400));
    expect(moved.bottom, lessThanOrEqualTo(800));
  });

  test('HeroCoverRectTween：脱出段位置先动、尺寸不变；最后精确落到终点', () {
    const begin = Rect.fromLTWH(100, 100, 96, 128);
    const end = Rect.fromLTWH(250, 200, 92, 128);
    HeroFlightOcclusion.setDetour(
      'book-cover:1',
      const HeroFlightDetour(beginDelta: Offset(0, 80)),
    );
    final tween = HeroCoverRectTween(
      tag: 'book-cover:1',
      begin: begin,
      end: end,
    );
    final t0 = tween.lerp(0)!;
    final t1 = tween.lerp(1)!;
    expect(t0.left, closeTo(begin.left, 0.001));
    expect(t0.top, closeTo(begin.top, 0.001));
    expect(t0.width, closeTo(begin.width, 0.001));
    expect(t1.left, closeTo(end.left, 0.001));
    expect(t1.top, closeTo(end.top, 0.001));
    expect(t1.width, closeTo(end.width, 0.001));
    expect(t1.height, closeTo(end.height, 0.001));

    // 脱出阶段还没到绕行点：X 不动、宽度保持源尺寸，只向上/下脱出。
    final early = tween.lerp(0.15)!;
    expect(early.left, closeTo(100, 0.01));
    expect(early.width, closeTo(96, 0.01));
    expect(early.top, greaterThan(100));
    expect(early.top, lessThanOrEqualTo(180));

    // 主航程：X 已开始向详情页移动，宽度在源/目标之间过渡。
    final mid = tween.lerp(0.7)!;
    expect(mid.left, greaterThan(100));
    expect(mid.left, lessThan(250));
  });

  test('顶部渐进模糊两端都脱出：先横飞再竖直升，返回严格镜像', () {
    const shelf = Rect.fromLTWH(200, 82, 96, 128);
    const detail = Rect.fromLTWH(20, 82, 92, 128);
    // 书架带高 164、详情页带高 112，都留 6dp 呼吸间距。
    const db = Offset(0, 164 + kHeroFlightClearGap - 82);
    const de = Offset(0, 112 + kHeroFlightClearGap - 82);
    HeroFlightOcclusion.setDetour(
      'frost-push',
      const HeroFlightDetour(
        beginDelta: db,
        endDelta: de,
        beginFrostCleared: true,
        endFrostCleared: true,
      ),
    );
    final push = HeroCoverRectTween(
      tag: 'frost-push',
      begin: shelf,
      end: detail,
    );
    final samples = <Rect>[for (var i = 0; i <= 100; i++) push.lerp(i / 100)!];
    // 从书架横飞到详情页 x 的这段主航程必须一直保持在模糊带下方，
    // 不能斜着提前抬回书架顶部模糊带。
    final crossing = samples.where((r) => r.left > 40 && r.left < 180).toList();
    expect(crossing, isNotEmpty);
    for (final r in crossing) {
      expect(r.top, closeTo(170, 0.01), reason: '横飞时又抬进模糊带：$r');
    }
    expect(samples.first.top, closeTo(82, 0.01));
    expect(samples.last.top, closeTo(82, 0.01));
    expect(samples.last.left, closeTo(20, 0.01));

    HeroFlightOcclusion.setDetour(
      'frost-pop',
      const HeroFlightDetour(
        beginDelta: de,
        endDelta: db,
        beginFrostCleared: true,
        endFrostCleared: true,
      ),
    );
    final pop = HeroCoverRectTween(tag: 'frost-pop', begin: detail, end: shelf);
    for (var i = 0; i <= 100; i++) {
      final t = i / 100;
      final a = push.lerp(1 - t)!;
      final b = pop.lerp(t)!;
      expect(b.left, closeTo(a.left, 0.01), reason: 't=$t left');
      expect(b.top, closeTo(a.top, 0.01), reason: 't=$t top');
      expect(b.width, closeTo(a.width, 0.01), reason: 't=$t width');
      expect(b.height, closeTo(a.height, 0.01), reason: 't=$t height');
    }
  });

  test('HeroCoverRectTween：返回与去程逐帧严格镜像（同一路径反向）', () {
    const shelf = Rect.fromLTWH(100, 680, 96, 128);
    const detail = Rect.fromLTWH(32, 150, 92, 128);
    const delta = Offset(0, -80);
    HeroFlightOcclusion.setDetour(
      'push-cover',
      const HeroFlightDetour(beginDelta: delta),
    );
    final push = HeroCoverRectTween(
      tag: 'push-cover',
      begin: shelf,
      end: detail,
    );
    HeroFlightOcclusion.setDetour(
      'pop-cover',
      const HeroFlightDetour(endDelta: delta),
    );
    final pop = HeroCoverRectTween(tag: 'pop-cover', begin: detail, end: shelf);
    for (final t in <double>[0.0, 0.1, 0.25, 0.5, 0.75, 0.9, 1.0]) {
      final a = push.lerp(1 - t)!;
      final b = pop.lerp(t)!;
      expect(b.left, closeTo(a.left, 0.01), reason: 't=$t left');
      expect(b.top, closeTo(a.top, 0.01), reason: 't=$t top');
      expect(b.width, closeTo(a.width, 0.01), reason: 't=$t width');
      expect(b.height, closeTo(a.height, 0.01), reason: 't=$t height');
    }
  });

  testWidgets(
    'HeroOcclusionScope + HeroFrostGeometry 都能被 prepareCoverFlight 量到',
    (tester) async {
      final key = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(size: Size(400, 800)),
            child: HeroOcclusionScope(
              resolver: () => const <Rect>[Rect.fromLTRB(40, 760, 360, 792)],
              child: HeroFrostGeometry(
                bandHeight: 140,
                child: Stack(
                  children: [
                    Positioned(
                      left: 20,
                      top: 80,
                      child: Hero(
                        tag: 'scope-test',
                        child: SizedBox(key: key, width: 96, height: 128),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      final heroCtx = tester.element(find.byType(Hero));
      HeroFlightOcclusion.prepareCoverFlight(
        tag: 'scope-test',
        flightContext: heroCtx,
        fromHeroContext: heroCtx,
        toHeroContext: heroCtx,
      );
      final detour = HeroFlightOcclusion.detourFor('scope-test');
      expect(detour, isNotNull);
      // 两个端点都在顶部模糊带里：都先向下脱出。
      expect(
        detour!.beginDelta.dy,
        closeTo(140 + kHeroFlightClearGap - 80, 0.01),
      );
      expect(detour.endDelta.dy, closeTo(140 + kHeroFlightClearGap - 80, 0.01));
    },
  );

  testWidgets('真实路由推入/返回：Dock 后的封面先向上脱出再横飞，返回最后再钻回', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final nav = GlobalKey<NavigatorState>();
    const tag = 'dock-flight-test';
    Widget cover({
      required double left,
      required double top,
      required double w,
      required double h,
    }) {
      return Positioned(
        left: left,
        top: top,
        child: Hero(
          tag: tag,
          flightShuttleBuilder: heroFlightCover,
          createRectTween: heroCoverRectTween(tag),
          child: SizedBox(
            width: w,
            height: h,
            child: const ColoredBox(color: Colors.red),
          ),
        ),
      );
    }

    Widget detailPage() => HeroFrostGeometry(
      bandHeight: 120,
      child: Stack(children: [cover(left: 20, top: 180, w: 92, h: 128)]),
    );

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        home: HeroOcclusionScope(
          resolver: () => const <Rect>[Rect.fromLTRB(100, 760, 300, 792)],
          child: HeroFrostGeometry(
            bandHeight: 120,
            child: Stack(children: [cover(left: 152, top: 700, w: 96, h: 128)]),
          ),
        ),
      ),
    );

    Rect? flightRect() {
      final f = find.byType(HeroFlightOcclusionClip);
      if (f.evaluate().isEmpty) return null;
      final ro = tester.renderObject<RenderBox>(f.first);
      if (!ro.attached || !ro.hasSize) return null;
      return ro.localToGlobal(Offset.zero) & ro.size;
    }

    Future<List<Rect>> sample(
      int steps, {
      Duration step = const Duration(milliseconds: 16),
    }) async {
      final out = <Rect>[];
      for (var i = 0; i < steps; i++) {
        await tester.pump(step);
        final r = flightRect();
        if (r != null) out.add(r);
      }
      return out;
    }

    nav.currentState!.push(
      PageRouteBuilder<void>(
        transitionDuration: const Duration(milliseconds: 400),
        reverseTransitionDuration: const Duration(milliseconds: 400),
        pageBuilder: (_, _, _) => detailPage(),
        transitionsBuilder: (_, animation, _, child) => SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(1, 0),
            end: Offset.zero,
          ).animate(animation),
          child: child,
        ),
      ),
    );
    await tester.pump();
    final pushSamples = await sample(26);
    expect(pushSamples, isNotEmpty);
    // 先垂直向上脱出 Dock：横向开始移动之前，底边必须已经完全在 Dock
    // 上沿之外；存在一帧仍贴近源 X 且已上移。
    final firstSide = pushSamples.indexWhere((r) => (r.left - 152).abs() > 1);
    expect(firstSide, greaterThan(0));
    final beforeSide = pushSamples.sublist(0, firstSide);
    expect(beforeSide.any((r) => r.top < 660), isTrue);
    final sideways = pushSamples[firstSide];
    expect(
      sideways.bottom,
      lessThanOrEqualTo(760.0 + 0.5),
      reason: '开始横飞时还没完全脱出 Dock：$sideways',
    );
    // 再横飞向详情页（最终到达 x=20 附近）。
    expect(pushSamples.any((r) => r.left < 100), isTrue);
    await tester.pumpAndSettle();
    expect(flightRect(), isNull);

    nav.currentState!.pop();
    await tester.pump();
    final popSamples = await sample(26);
    expect(popSamples, isNotEmpty);
    // 返回：先飞回 Dock 外上方的绕行点，再保持 X 基本不变向下钻回 Dock 后面。
    final tail = popSamples.where((r) => (r.left - 152).abs() < 1.5).toList();
    expect(
      tail.length,
      greaterThanOrEqualTo(2),
      reason: '返回末段应垂直钻回：$popSamples',
    );
    expect(tail.last.bottom, greaterThan(760));
    expect(tail.first.top, lessThan(tail.last.top));
    await tester.pumpAndSettle();
    expect(flightRect(), isNull);
  });

  testWidgets('转场视差下按路由内坐标量遮挡：推入仍钻回模糊带，返回仍脱出 Dock', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final nav = GlobalKey<NavigatorState>();
    final dockKey = GlobalKey();
    const tag = 'route-space-flight';
    Widget cover(double left, double top, double w, double h) => Positioned(
      left: left,
      top: top,
      child: Hero(
        tag: tag,
        flightShuttleBuilder: heroFlightCover,
        createRectTween: heroCoverRectTween(tag),
        child: SizedBox(
          width: w,
          height: h,
          child: const ColoredBox(color: Colors.red),
        ),
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        home: Builder(
          builder: (context) {
            final secondary = ModalRoute.of(context)!.secondaryAnimation!;
            return SlideTransition(
              position: Tween<Offset>(
                begin: Offset.zero,
                end: const Offset(-1 / 3, 0),
              ).animate(secondary),
              child: HeroOcclusionScope(
                resolver: () {
                  final ro = dockKey.currentContext?.findRenderObject();
                  if (ro is! RenderBox || !ro.attached || !ro.hasSize) {
                    return const <Rect>[];
                  }
                  return <Rect>[ro.localToGlobal(Offset.zero) & ro.size];
                },
                child: HeroFrostGeometry(
                  bandHeight: 140,
                  child: Stack(
                    children: [
                      cover(60, 700, 96, 128),
                      Positioned(
                        left: 40,
                        top: 760,
                        child: SizedBox(key: dockKey, width: 320, height: 32),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );

    nav.currentState!.push(
      PageRouteBuilder<void>(
        transitionDuration: const Duration(milliseconds: 400),
        reverseTransitionDuration: const Duration(milliseconds: 400),
        pageBuilder: (_, _, _) => HeroFrostGeometry(
          bandHeight: 120,
          child: Stack(children: [cover(20, 82, 92, 128)]),
        ),
        transitionsBuilder: (_, animation, _, child) => SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(1, 0),
            end: Offset.zero,
          ).animate(animation),
          child: child,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    final pushDetour = HeroFlightOcclusion.detourFor(tag);
    expect(pushDetour, isNotNull);
    expect(
      pushDetour!.beginDelta.dy,
      closeTo(760 - kHeroFlightClearGap - 828, 0.01),
    );
    expect(
      pushDetour.endDelta.dy,
      closeTo(120 + kHeroFlightClearGap - 82, 0.01),
      reason: '详情页滑入时仍在屏幕右侧，必须按详情页自身路由坐标量封面',
    );
    await tester.pumpAndSettle();
    expect(find.byType(HeroFlightOcclusionClip), findsNothing);

    nav.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    final popDetour = HeroFlightOcclusion.detourFor(tag);
    expect(popDetour, isNotNull);
    expect(popDetour!.beginDelta.dy, closeTo(44, 0.01));
    expect(
      popDetour.endDelta.dy,
      closeTo(760 - kHeroFlightClearGap - 828, 0.01),
      reason: '返回时书架被视差推到左侧 -1/3 屏宽，仍要按书架路由坐标量 Dock',
    );
    await tester.pumpAndSettle();
    expect(find.byType(HeroFlightOcclusionClip), findsNothing);
  });

  testWidgets('aboveFlight 的 Dock 作用域在飞行期间抬升、结束后复位', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final nav = GlobalKey<NavigatorState>();
    const tag = 'raised-flight-test';
    Widget cover(double left, double top, double w, double h) => Positioned(
      left: left,
      top: top,
      child: Hero(
        tag: tag,
        flightShuttleBuilder: heroFlightCover,
        createRectTween: heroCoverRectTween(tag),
        child: SizedBox(
          width: w,
          height: h,
          child: const ColoredBox(color: Colors.red),
        ),
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        home: HeroOcclusionScope(
          resolver: () => const <Rect>[Rect.fromLTRB(40, 760, 360, 792)],
          aboveFlight: true,
          child: Stack(children: [cover(140, 700, 96, 128)]),
        ),
      ),
    );
    expect(HeroFlightOcclusion.raisedFlightCount.value, 0);

    nav.currentState!.push(
      PageRouteBuilder<void>(
        transitionDuration: const Duration(milliseconds: 300),
        reverseTransitionDuration: const Duration(milliseconds: 300),
        pageBuilder: (_, _, _) => Stack(children: [cover(20, 180, 92, 128)]),
        transitionsBuilder: (_, animation, _, child) => SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(1, 0),
            end: Offset.zero,
          ).animate(animation),
          child: child,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(HeroFlightOcclusion.raisedFlightCount.value, greaterThan(0));
    expect(HeroFlightOcclusion.revealRight(), isNotNull);

    await tester.pumpAndSettle();
    expect(HeroFlightOcclusion.raisedFlightCount.value, 0);
  });

  test('所有挂 heroFlightCover 的 Hero 都同时挂了 heroCoverRectTween', () {
    final files = <String>[
      'lib/assistant/ui/widgets/assistant_widgets.dart',
      'lib/ui/author_page.dart',
      'lib/ui/browse_books_page.dart',
      'lib/ui/book_recommend_strip.dart',
      'lib/ui/collections_page.dart',
      'lib/ui/detail_page.dart',
      'lib/ui/manga/manga_detail_page.dart',
      'lib/ui/manga/manga_search_page.dart',
      'lib/ui/recommend_page.dart',
      'lib/ui/search_page.dart',
      'lib/ui/shelf_page.dart',
      'lib/ui/widgets.dart',
    ];
    for (final path in files) {
      final src = File(path).readAsStringSync();
      expect(
        src.contains('heroCoverRectTween'),
        isTrue,
        reason: '$path 有封面 Hero 却没挂 heroCoverRectTween',
      );
    }
    // BookRow 的列表行封面也必须走同一套飞行器/绕行补间，不能退回默认 Hero。
    final widgets = File('lib/ui/widgets.dart').readAsStringSync();
    expect(widgets, contains('flightShuttleBuilder: heroFlightCover'));
    expect(widgets, contains('createRectTween: heroCoverRectTween(heroTag!)'));
    // Shell Dock 和聊天输入区都登记了页面级遮挡作用域。
    expect(
      File('lib/ui/shell.dart').readAsStringSync(),
      contains('HeroOcclusionScope('),
    );
    expect(
      File('lib/assistant/ui/chat_page.dart').readAsStringSync(),
      contains('HeroOcclusionScope('),
    );
  });
}
