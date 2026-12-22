// 【v1.32.0】动效库自测：错峰入场 / 数字滚动 / 共享元素登记。
//
// 这三样东西都踩过「看起来在动、实际测试全挂」的坑，所以这里专门钉住
// 实现约束本身，而不是只测「有没有 widget」：
//
// * 错峰播完必须拆掉 Opacity / Transform（滚动热路径零开销）
// * 同一页面同一位置只播一次（列表回收格子不重播）
// * 数字滚动静止态必须是普通 Text（find.text 照旧命中）
// * 没点名的路由一律走 Cupertino 侧滑（零风险兜底）

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/motion/apple_motion.dart';
import 'package:moyue_reader/ui/motion/rolling_number.dart';
import 'package:moyue_reader/ui/motion/shared_element.dart';
import 'package:moyue_reader/ui/motion/stagger.dart';

Widget _host(Widget child, {bool reduce = false}) => MaterialApp(
  home: Scaffold(
    body: MediaQuery(
      data: MediaQueryData(disableAnimations: reduce),
      child: Center(child: child),
    ),
  ),
);

/// 只在某个 StaggerItem 内部找 Opacity（外层 MaterialApp 自己也可能带）。
Finder _opacityInsideStagger() => find.descendant(
  of: find.byType(StaggerItem),
  matching: find.byType(Opacity),
);

void main() {
  group('AppleMotion 令牌', () {
    test('错峰延迟封顶在第 9 步', () {
      expect(AppleMotion.staggerDelay(0), Duration.zero);
      expect(AppleMotion.staggerDelay(-5), Duration.zero);
      expect(AppleMotion.staggerDelay(3), AppleMotion.staggerStep * 3);
      expect(AppleMotion.staggerDelay(9), AppleMotion.staggerStep * 9);
      // 长列表的尾巴不再排队：第 40 项和第 9 项同时动。
      expect(AppleMotion.staggerDelay(40), AppleMotion.staggerStep * 9);
    });

    test('时长都在 HIG 说的 250~500ms 之内（页面转场另算）', () {
      for (final d in <Duration>[
        AppleMotion.staggerItem,
        AppleMotion.roll,
        AppleMotion.zoom,
      ]) {
        expect(d.inMilliseconds, greaterThanOrEqualTo(250));
        expect(d.inMilliseconds, lessThanOrEqualTo(500));
      }
      expect(AppleMotion.countUp.inMilliseconds, lessThanOrEqualTo(800));
    });
  });

  group('错峰入场', () {
    testWidgets('入场时带 Opacity，播完把包装层拆掉', (tester) async {
      StaggerRegistry.clear();
      await tester.pumpWidget(
        _host(
          const StaggerHost(
            child: Column(
              children: <Widget>[
                StaggerItem(index: 0, group: 'g', child: Text('a')),
              ],
            ),
          ),
        ),
      );
      expect(_opacityInsideStagger(), findsOneWidget);
      await tester.pumpAndSettle();
      // 播完直接是 child 本身：没有 Opacity / Transform 留在树上。
      expect(_opacityInsideStagger(), findsNothing);
      expect(find.text('a'), findsOneWidget);
    });

    testWidgets('同一 scope 的同一位置只播一次（列表滚回来不重播）', (tester) async {
      StaggerRegistry.clear();
      await tester.pumpWidget(
        _host(
          const StaggerHost(
            child: StaggerItem(
              key: ValueKey<String>('a'),
              index: 0,
              group: 'g',
              child: Text('a'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 换 key = 新的元素实例（等于格子被回收后重建），位置没变 → 不该重播。
      await tester.pumpWidget(
        _host(
          const StaggerHost(
            child: StaggerItem(
              key: ValueKey<String>('b'),
              index: 0,
              group: 'g',
              child: Text('b'),
            ),
          ),
        ),
      );
      expect(_opacityInsideStagger(), findsNothing);

      // 换 group = 另一张表 → 该播。
      await tester.pumpWidget(
        _host(
          const StaggerHost(
            child: StaggerItem(
              key: ValueKey<String>('c'),
              index: 0,
              group: 'other',
              child: Text('c'),
            ),
          ),
        ),
      );
      expect(_opacityInsideStagger(), findsOneWidget);
      await tester.pumpAndSettle();
    });

    testWidgets('track:false 的项不写全局表（不会顶掉别页的同下标）', (tester) async {
      StaggerRegistry.clear();
      await tester.pumpWidget(
        _host(
          const StaggerHost(
            child: StaggerItem(
              key: ValueKey<String>('a'),
              index: 0,
              group: 'g',
              track: false,
              child: Text('a'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // 同一个 scope 里同 group/index 换新实例 → 照样播。
      await tester.pumpWidget(
        _host(
          const StaggerHost(
            child: StaggerItem(
              key: ValueKey<String>('b'),
              index: 0,
              group: 'g',
              track: false,
              child: Text('b'),
            ),
          ),
        ),
      );
      expect(_opacityInsideStagger(), findsOneWidget);
      await tester.pumpAndSettle();
    });

    testWidgets('「减弱动态效果」打开时不位移不淡入', (tester) async {
      StaggerRegistry.clear();
      await tester.pumpWidget(
        _host(
          const StaggerHost(
            child: StaggerItem(index: 0, group: 'g', child: Text('a')),
          ),
          reduce: true,
        ),
      );
      expect(_opacityInsideStagger(), findsNothing);
      expect(find.text('a'), findsOneWidget);
    });

    test('StaggerItem.maybe 只给头 12 项', () {
      expect(
        StaggerItem.maybe(index: 11, child: const Text('x')),
        isA<StaggerItem>(),
      );
      // 第 13 项起原样返回：滚进视口的新行不播。
      expect(StaggerItem.maybe(index: 12, child: const Text('x')), isA<Text>());
    });
  });

  group('数字滚动', () {
    testWidgets('RollingText 只认单个数字段，认不出就原样 Text', (tester) async {
      await tester.pumpWidget(
        _host(
          const Column(
            children: <Widget>[
              RollingText('共 12 章'),
              RollingText('12 / 1198 启用'),
              RollingText('1.31.4'),
              RollingText('12:34'),
              RollingText('007'),
            ],
          ),
        ),
      );
      // 只有「共 12 章」是单个数字段。
      expect(find.byType(RollingNumber), findsOneWidget);
      // 静止态就是普通 Text：find.text 照旧全部命中。
      expect(find.text('共 12 章'), findsOneWidget);
      expect(find.text('12 / 1198 启用'), findsOneWidget);
      expect(find.text('1.31.4'), findsOneWidget);
      expect(find.text('12:34'), findsOneWidget);
      expect(find.text('007'), findsOneWidget);
    });

    testWidgets('值变化时逐位滚，结束后回到普通 Text', (tester) async {
      await tester.pumpWidget(
        _host(const RollingNumber(value: 10, suffix: '%')),
      );
      expect(find.text('10%'), findsOneWidget);

      await tester.pumpWidget(
        _host(const RollingNumber(value: 42, suffix: '%')),
      );
      await tester.pump(const Duration(milliseconds: 120));
      // 滚动中：整串被拆成逐列，旧值与新值都不再是单个 Text。
      expect(find.text('42%'), findsNothing);
      expect(find.text('10%'), findsNothing);

      await tester.pumpAndSettle();
      expect(find.text('42%'), findsOneWidget);
    });

    testWidgets('countUp 首次从 0 数上来', (tester) async {
      await tester.pumpWidget(
        _host(const RollingNumber(value: 100, countUp: true)),
      );
      expect(find.text('0'), findsOneWidget);
      expect(find.text('100'), findsNothing);
      await tester.pumpAndSettle();
      expect(find.text('100'), findsOneWidget);
    });

    testWidgets('「减弱动态效果」打开时直接给终值', (tester) async {
      await tester.pumpWidget(
        _host(const RollingNumber(value: 100, countUp: true), reduce: true),
      );
      expect(find.text('100'), findsOneWidget);
    });

    testWidgets('同一 RollingNumber 连续更新多次不会创建多个单次 Ticker', (tester) async {
      final values = ValueNotifier<int>(1);
      addTearDown(values.dispose);

      await tester.pumpWidget(
        _host(
          ValueListenableBuilder<int>(
            valueListenable: values,
            builder: (_, value, _) => RollingNumber(value: value),
          ),
        ),
      );
      expect(find.text('1'), findsOneWidget);

      // 模拟搜索来源密集返回：上一次滚动尚未结束，数值又连续变化。
      for (final value in <int>[2, 3, 4, 5]) {
        values.value = value;
        await tester.pump(const Duration(milliseconds: 40));
        expect(tester.takeException(), isNull);
      }

      await tester.pumpAndSettle();
      expect(find.text('5'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('共享元素', () {
    test('各入口的 tag 互不撞车（同一 PageView 里三个入口常驻）', () {
      final tags = <String>{
        SharedTag.bookCover('x'),
        SharedTag.shelfCover('x'),
        SharedTag.shelfListCover('x'),
        SharedTag.shelfContinueCover('x'),
        SharedTag.mangaCover('x'),
        SharedTag.shelfCell('x'),
        SharedTag.shelfListCell('x'),
        SharedTag.shelfContinueCell('x'),
      };
      expect(tags.length, 8);
      expect(SharedTag.bookCover('x'), 'book-cover:x');
      expect(SharedTag.shelfCover('x'), 'shelf:book-cover:x');
    });

    testWidgets('SharedOrigin 登记源矩形，点名后只被认领一次', (tester) async {
      SharedOriginRegistry.reset();
      await tester.pumpWidget(
        _host(
          const SharedOrigin(
            tag: 'cell:1',
            radius: 12,
            child: SizedBox(width: 80, height: 120),
          ),
        ),
      );
      final info = SharedOriginRegistry.infoOf('cell:1');
      expect(info, isNotNull);
      expect(info!.radius, 12);
      expect(info.rect.width, closeTo(80, 0.01));
      expect(info.rect.height, closeTo(120, 0.01));

      SharedOrigin.mark('cell:1');
      expect(SharedOriginRegistry.takePending(), 'cell:1');
      // 只认领一次：同一个源不会被第二个路由误配对。
      expect(SharedOriginRegistry.takePending(), isNull);
    });

    testWidgets('没点名的路由走 Cupertino 侧滑（不 zoom）', (tester) async {
      SharedOriginRegistry.reset();
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            pageTransitionsTheme: const PageTransitionsTheme(
              builders: <TargetPlatform, PageTransitionsBuilder>{
                TargetPlatform.android: ApplePageTransitionsBuilder(),
              },
            ),
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) =>
                          const Scaffold(body: Center(child: Text('page2'))),
                    ),
                  ),
                  child: const Text('go'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('go'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      // zoom 才有 ClipPath；没点名就没有。
      expect(find.byType(ClipPath), findsNothing);
      await tester.pumpAndSettle();
      expect(find.text('page2'), findsOneWidget);
    });

    testWidgets('点名的路由走 zoom：页面从源矩形里长出来', (tester) async {
      SharedOriginRegistry.reset();
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            pageTransitionsTheme: const PageTransitionsTheme(
              builders: <TargetPlatform, PageTransitionsBuilder>{
                TargetPlatform.android: ApplePageTransitionsBuilder(),
              },
            ),
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: SharedOrigin(
                  tag: 'cell:1',
                  radius: 10,
                  child: TextButton(
                    onPressed: () {
                      SharedOrigin.mark('cell:1');
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const Scaffold(
                            body: Center(child: Text('page2')),
                          ),
                        ),
                      );
                    },
                    child: const Text('go'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('go'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      // 源矩形裁剪 + 缩放：转场中一定带着 ClipPath。
      expect(find.byType(ClipPath), findsWidgets);
      await tester.pumpAndSettle();
      expect(find.text('page2'), findsOneWidget);
      // 【v1.32.7】落地后仍然带着同一层 ClipPath —— 结构恒定。
      //
      // 以前这里断言 `findsNothing`（落地拆掉包装层，页面寿命里零额外
      // RenderObject）。但「拆掉」是一次结构切换：整棵子树重挂，书架 /
      // 探索页的 State 全丢（玻璃 dock 的抓图、封面的已解码字节都不见），
      // 用户看到的就是「返回那一下闪」。代价换观感，值得。
      expect(
        find.byType(ClipPath),
        findsWidgets,
        reason: '落地后结构不变，否则子树重挂 -> 返回时闪',
      );
    });

    // 【v1.32.6】用户报的：「从书架点进阅读页，dock 栏变矩形闪一下、
    // 书架总页面缩小一下、黑色矩形框架露出来」。
    //
    // 根因是 `_recede` 给被盖住的那一页加了 `Transform.scale(0.95)`：整页
    // （含悬浮 dock）缩进去 5%，四周露出的就是 Navigator 的底色（黑）。
    // 现在底层页面必须**一个像素都不动** —— 用 `getRect()` 量：它走的是
    // `localToGlobal`，会带上祖先的变换，缩放一旦发生这里就会变小。
    testWidgets('zoom 期间被盖住的那一页不缩放（黑框闪动的根因）', (tester) async {
      SharedOriginRegistry.reset();
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            pageTransitionsTheme: const PageTransitionsTheme(
              builders: <TargetPlatform, PageTransitionsBuilder>{
                TargetPlatform.android: ApplePageTransitionsBuilder(),
              },
            ),
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: SharedOrigin(
                  tag: 'cell:1',
                  radius: 10,
                  child: TextButton(
                    onPressed: () {
                      SharedOrigin.mark('cell:1');
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const Scaffold(
                            body: Center(child: Text('page2')),
                          ),
                        ),
                      );
                    },
                    child: const Text('go'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final idle = tester.getRect(find.text('go'));

      await tester.tap(find.text('go'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));

      // 转场进行中：源页的屏幕矩形必须与静止时完全一致。
      // 有 0.95 缩放时这里会小 5%（≈ 十几像素），断言直接抓住。
      expect(
        tester.getRect(find.text('go')),
        idle,
        reason: '被 zoom 页盖住的那一页不该被 Transform 缩放',
      );
      await tester.pumpAndSettle();
    });
  });
}
