import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/motion/hero_occlusion.dart';

void main() {
  setUp(HeroFlightOcclusion.resetForTest);
  tearDown(HeroFlightOcclusion.resetForTest);

  test('HeroFlightOcclusion 按最长前缀匹配并支持注销', () {
    HeroFlightOcclusion.registerPrefix(
      'ai-novel-',
      () => const <Rect>[Rect.fromLTRB(0, 0, 100, 20)],
    );
    HeroFlightOcclusion.registerPrefix(
      'ai-novel-s1',
      () => const <Rect>[Rect.fromLTRB(0, 100, 100, 140)],
    );

    expect(HeroFlightOcclusion.hasPrefixFor('book-cover:1'), isFalse);
    expect(HeroFlightOcclusion.occludersFor('book-cover:1'), isEmpty);

    const tag = 'ai-novel-s1:cover:k1';
    expect(HeroFlightOcclusion.hasPrefixFor(tag), isTrue);
    expect(HeroFlightOcclusion.occludersFor(tag).single.top, 100);

    // 更短前缀仍匹配其它会话。
    expect(
      HeroFlightOcclusion.occludersFor('ai-novel-s2:cover:k2').single.top,
      0,
    );

    HeroFlightOcclusion.unregisterPrefix('ai-novel-s1');
    expect(HeroFlightOcclusion.occludersFor(tag).single.top, 0);

    HeroFlightOcclusion.unregisterPrefix('ai-novel-');
    expect(HeroFlightOcclusion.hasPrefixFor(tag), isFalse);
  });

  test('损坏的遮挡读取器不会让飞行崩溃', () {
    HeroFlightOcclusion.registerPrefix('ai-manga-', () {
      throw StateError('render object gone');
    });
    expect(HeroFlightOcclusion.hasPrefixFor('ai-manga-x:cover:1'), isTrue);
    expect(HeroFlightOcclusion.occludersFor('ai-manga-x:cover:1'), isEmpty);
  });

  test('heroFlightClipPath 挖掉顶部和底部组件矩形', () {
    const bounds = Rect.fromLTWH(0, 0, 100, 200);
    final path = heroFlightClipPath(
      bounds: bounds,
      origin: Offset.zero,
      occluders: const <Rect>[
        Rect.fromLTRB(0, 0, 100, 50),
        Rect.fromLTRB(0, 150, 100, 200),
      ],
      visibleRight: 100,
    );
    expect(path, isNotNull);
    // 中间露出来的部分保留。
    expect(path!.contains(const Offset(50, 100)), isTrue);
    // 顶部组件 / 底部输入框区域被挖掉。
    expect(path.contains(const Offset(50, 10)), isFalse);
    expect(path.contains(const Offset(50, 190)), isFalse);
  });

  test('heroFlightClipPath 只在聊天页仍可见的横向范围遮挡', () {
    const bounds = Rect.fromLTWH(0, 0, 100, 200);
    // 详情页已从右侧盖到 x=40：右侧 40..100 属于详情页，不该被聊天页
    // 底部输入框的矩形裁掉；左侧 0..40 仍在聊天页上，要裁。
    final path = heroFlightClipPath(
      bounds: bounds,
      origin: Offset.zero,
      occluders: const <Rect>[Rect.fromLTRB(0, 150, 100, 200)],
      visibleRight: 40,
    );
    expect(path, isNotNull);
    expect(path!.contains(const Offset(20, 175)), isFalse);
    expect(path.contains(const Offset(70, 175)), isTrue);
    expect(path.contains(const Offset(20, 100)), isTrue);
  });

  test('heroFlightClipPath 按飞行层在屏幕上的位置换算局部坐标', () {
    // 飞行层左上角在屏幕 (10, 20)，尺寸 100x100；屏幕上的底部遮挡从 y=70
    // 开始，换算到局部是 y=50..100。
    final path = heroFlightClipPath(
      bounds: const Rect.fromLTWH(0, 0, 100, 100),
      origin: const Offset(10, 20),
      occluders: const <Rect>[Rect.fromLTRB(0, 70, 400, 400)],
      visibleRight: 400,
    );
    expect(path, isNotNull);
    expect(path!.contains(const Offset(50, 40)), isTrue);
    expect(path.contains(const Offset(50, 70)), isFalse);
  });

  test('heroFlightClipPath 完全被组件遮住时返回空路径而不是 null', () {
    // 封面整张都在底部输入框后面：不能返回 null（那等于不裁剪、整张画出来，
    // 封面会在组件上方突然闪现）；必须返回空路径，让飞行层这一帧不画。
    final path = heroFlightClipPath(
      bounds: const Rect.fromLTWH(0, 0, 100, 100),
      origin: const Offset(20, 700),
      occluders: const <Rect>[Rect.fromLTRB(0, 690, 400, 820)],
      visibleRight: 400,
    );
    expect(path, isNotNull);
    expect(path!.getBounds().isEmpty, isTrue);
  });

  test('heroFlightClipPath 边界情况返回 null 不裁剪', () {
    const bounds = Rect.fromLTWH(0, 0, 100, 100);
    expect(
      heroFlightClipPath(
        bounds: bounds,
        origin: Offset.zero,
        occluders: const <Rect>[Rect.fromLTRB(0, 50, 100, 100)],
        visibleRight: 0,
      ),
      isNull,
    );
    expect(
      heroFlightClipPath(
        bounds: bounds,
        origin: Offset.zero,
        occluders: const <Rect>[],
        visibleRight: 100,
      ),
      isNull,
    );
    expect(
      heroFlightClipPath(
        bounds: bounds,
        origin: Offset.zero,
        occluders: const <Rect>[Rect.fromLTRB(300, 300, 400, 400)],
        visibleRight: 100,
      ),
      isNull,
    );
  });

  testWidgets('applyHeroFlightOcclusion 只包裹登记过的 tag 前缀', (tester) async {
    const child = SizedBox(key: ValueKey<String>('flight-child'));
    late Widget plain;
    late Widget wrapped;

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            plain = applyHeroFlightOcclusion(
              flightContext: context,
              flightDirection: HeroFlightDirection.push,
              fromHeroContext: context,
              toHeroContext: context,
              tag: 'book-cover:1',
              child: child,
            );
            HeroFlightOcclusion.registerPrefix(
              'ai-novel-',
              () => const <Rect>[Rect.fromLTRB(0, 0, 10, 10)],
            );
            wrapped = applyHeroFlightOcclusion(
              flightContext: context,
              flightDirection: HeroFlightDirection.push,
              fromHeroContext: context,
              toHeroContext: context,
              tag: 'ai-novel-s:cover:k',
              child: child,
            );
            return const SizedBox();
          },
        ),
      ),
    );

    expect(plain, same(child));
    expect(wrapped, isA<HeroFlightOcclusionClip>());
    expect((wrapped as HeroFlightOcclusionClip).tag, 'ai-novel-s:cover:k');
  });

  testWidgets('整张封面被组件挡住时飞行层这一帧什么都不画', (tester) async {
    HeroFlightOcclusion.registerPrefix(
      'ai-novel-',
      () => const <Rect>[Rect.fromLTRB(0, 0, 1000, 1000)],
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: HeroFlightOcclusionClip(
          tag: 'ai-novel-s:cover:k',
          visibleChatRight: () => 1000,
          child: const ColoredBox(
            color: Color(0xFF00FF00),
            child: SizedBox(width: 100, height: 100),
          ),
        ),
      ),
    );
    final ro = tester.renderObject(find.byType(HeroFlightOcclusionClip));
    // 子节点 ColoredBox 会 drawRect；整张被遮住时这一帧不应出现任何 drawRect。
    expect(ro, isNot(paints..rect()));
  });

  test('AI 对话卡片、详情页和封面飞行层接线完整', () {
    String read(String relative) =>
        File(relative).readAsStringSync();

    final chat = read('lib/assistant/ui/chat_page.dart');
    expect(chat, contains('import \'../../ui/motion/hero_occlusion.dart\';'));
    expect('_ensureHeroOcclusion(heroPrefix)'.allMatches(chat).length, 2);
    expect(chat, contains("'ai-novel-\$sessionId'"));
    expect(chat, contains("'ai-manga-\$sessionId'"));
    expect(chat, contains('_openNovelCard(c, s.id)'));
    expect(chat, contains('_openMangaCard(c, s.id)'));
    // 顶部遮挡已改为 HeroFrostGeometry + 同款渐进模糊着色器，不再整条硬裁。
    expect(chat, contains('_heroScreenW = MediaQuery.sizeOf(context).width'));
    expect(chat, contains('key: _heroSteerKey'));
    expect(chat, contains('key: _heroTipKey'));
    expect(chat, contains('key: _heroComposerKey'));
    expect(chat, contains('HeroFlightOcclusion.registerPrefix'));
    expect(chat, contains('HeroFlightOcclusion.unregisterPrefix'));

    final pageChrome = read('lib/ui/ios27/page_chrome.dart');
    expect(pageChrome, contains('HeroFrostGeometry('));
    final occlusion = read('lib/ui/motion/hero_occlusion.dart');
    expect(occlusion, contains('buildProgressiveBlurFilter('));
    expect(occlusion, contains('BackdropFilterLayer'));

    final widgets = read('lib/ui/widgets.dart');
    expect(widgets, contains('applyHeroFlightOcclusion('));

    final assistant = read('lib/assistant/ui/widgets/assistant_widgets.dart');
    expect(assistant, contains('flightShuttleBuilder: heroFlightCover'));

    final detail = read('lib/ui/detail_page.dart');
    expect(detail, contains('flightShuttleBuilder: heroFlightCover'));
    final manga = read('lib/ui/manga/manga_detail_page.dart');
    expect(manga, contains('flightShuttleBuilder: heroFlightCover'));
  });

  testWidgets('HeroFrostGeometry 可被 Hero 上下文读取，并按推入/返回映射左右带高', (
    tester,
  ) async {
    late Widget pushWrapped;
    late Widget popWrapped;
    await tester.pumpWidget(
      MaterialApp(
        home: HeroFrostGeometry(
          bandHeight: 120,
          sigma: 10,
          child: Builder(
            builder: (fromCtx) => HeroFrostGeometry(
              bandHeight: 80,
              sigma: 10,
              child: Builder(
                builder: (toCtx) {
                  expect(
                    HeroFrostGeometry.maybeOf(fromCtx)?.bandHeight,
                    120,
                  );
                  expect(HeroFrostGeometry.maybeOf(toCtx)?.bandHeight, 80);
                  pushWrapped = applyHeroFlightOcclusion(
                    flightContext: fromCtx,
                    flightDirection: HeroFlightDirection.push,
                    fromHeroContext: fromCtx,
                    toHeroContext: toCtx,
                    tag: 'book-cover:1',
                    child: const SizedBox(width: 10, height: 10),
                  );
                  popWrapped = applyHeroFlightOcclusion(
                    flightContext: fromCtx,
                    flightDirection: HeroFlightDirection.pop,
                    fromHeroContext: fromCtx,
                    toHeroContext: toCtx,
                    tag: 'book-cover:1',
                    child: const SizedBox(width: 10, height: 10),
                  );
                  return const SizedBox();
                },
              ),
            ),
          ),
        ),
      ),
    );

    final push = pushWrapped as HeroFlightOcclusionClip;
    expect(push.leftFrostBandHeight, 120);
    expect(push.rightFrostBandHeight, 80);
    expect(push.leftFrostSigma, 10);
    expect(push.dpr, greaterThan(0));

    final pop = popWrapped as HeroFlightOcclusionClip;
    expect(pop.leftFrostBandHeight, 80);
    expect(pop.rightFrostBandHeight, 120);
  });
}