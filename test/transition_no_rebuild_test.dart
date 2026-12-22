/// 回归：转场期间**结构恒定**，下层页与目标页的 State 一次都不重建。
///
/// 事故形态（用户报的三条，都是同一个根因）：
///   * 从阅读页返回书架，dock 栏闪一下；
///   * 详情页返回探索，整页闪一下；
///   * 详情页返回探索，书籍封面闪一下。
///
/// 根因在 `ApplePageTransitionsBuilder` 原来按 `animation.status` /
/// `secondaryAnimation` 切三条不同结构的包装层（zoom / recede / 委托
/// Cupertino）。包装层一换，Flutter 就把整棵子树拆掉重挂：
///   * dock 的图标抓图（`_icons`，玻璃透镜的采样源）丢了 → 那一帧水膜空掉；
///   * 书架 / 探索页里 `Cover` 的 `_bytes` 丢了 → 重新排队、重新解码；
///   * Hero pop 时目标侧子树本来就会被摘掉，落地再建一次 → 封面再闪一次。
///
/// 本文件钉三件事：
///   1. push / pop 全程，下层路由的 State 只 init 一次；
///   2. zoom 路由落地（animation 跑完）后**结构不变**，`ClipPath` 仍在；
///   3. `Cover` 已经画过的图不再排队，重建时同帧上屏。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/cover_store.dart';
import 'package:moyue_reader/ui/cover_flow_gate.dart';
import 'package:moyue_reader/ui/motion/shared_element.dart';
import 'package:moyue_reader/ui/widgets.dart';

/// 数 initState 次数：次数 > 1 = State 被重建过（整棵子树重挂）。
class _InitCounter extends StatefulWidget {
  const _InitCounter({required this.label, required this.onInit});

  final String label;
  final VoidCallback onInit;

  @override
  State<_InitCounter> createState() => _InitCounterState();
}

class _InitCounterState extends State<_InitCounter> {
  @override
  void initState() {
    super.initState();
    widget.onInit();
  }

  @override
  Widget build(BuildContext context) => Text('probe-${widget.label}');
}

Widget _app(Widget home) => MaterialApp(
  theme: ThemeData(
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: <TargetPlatform, PageTransitionsBuilder>{
        TargetPlatform.android: ApplePageTransitionsBuilder(),
      },
    ),
  ),
  home: home,
);

/// 逐帧推进整段转场（不用 pumpAndSettle：要在**中途**取样）。
Future<void> _advance(WidgetTester tester, int ms) async {
  const step = 16;
  var left = ms;
  while (left > 0) {
    await tester.pump(Duration(milliseconds: left >= step ? step : left));
    left -= step;
  }
}

void main() {
  setUp(() => SharedOriginRegistry.reset());

  group('结构恒定：转场不重挂子树', () {
    testWidgets('普通 push / pop：下层 State 只 init 一次', (tester) async {
      var inits = 0;
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _InitCounter(label: 'home', onInit: () => inits++),
                    TextButton(
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) =>
                              const Scaffold(body: Center(child: Text('p2'))),
                        ),
                      ),
                      child: const Text('go'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(inits, 1);

      await tester.tap(find.text('go'));
      await _advance(tester, 400);
      expect(inits, 1, reason: 'push 期间下层 State 不能重建');

      Navigator.of(tester.element(find.text('p2'))).pop();
      await _advance(tester, 400);
      expect(inits, 1, reason: 'pop 期间下层 State 不能重建');
      await tester.pumpAndSettle();
      expect(inits, 1, reason: 'pop 收尾后下层 State 仍然只有一个实例');
    });

    testWidgets('zoom 路由：目标页 State 只 init 一次，落地后结构不变', (tester) async {
      var inits = 0;
      await tester.pumpWidget(
        _app(
          Builder(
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
                          builder: (_) => Scaffold(
                            body: Center(
                              child: _InitCounter(
                                label: 'zoom',
                                onInit: () => inits++,
                              ),
                            ),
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

      await tester.tap(find.text('go'));
      await _advance(tester, 120);
      // 转场中：有 zoom 包装层（ClipPath）。
      expect(find.byType(ClipPath), findsWidgets);

      await _advance(tester, 500);
      // 落地后**仍然**带着同一层 ClipPath —— 结构恒定，没有拆掉重挂。
      expect(
        find.byType(ClipPath),
        findsWidgets,
        reason: '落地后不许换结构（换结构会让子树重挂、State 丢失）',
      );
      expect(inits, 1, reason: 'zoom 目标页 State 只能 init 一次');
    });

    testWidgets('zoom 路由 pop 后：下层 State 不重建', (tester) async {
      var inits = 0;
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: SharedOrigin(
                  tag: 'cell:2',
                  radius: 10,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _InitCounter(label: 'home', onInit: () => inits++),
                      TextButton(
                        onPressed: () {
                          SharedOrigin.mark('cell:2');
                          Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) =>
                                  const Scaffold(body: Center(child: Text('z'))),
                            ),
                          );
                        },
                        child: const Text('go'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(inits, 1);

      await tester.tap(find.text('go'));
      await _advance(tester, 600);
      expect(inits, 1);

      Navigator.of(tester.element(find.text('z'))).pop();
      await _advance(tester, 600);
      expect(inits, 1, reason: 'zoom pop 期间下层 State 不能重建');
      await tester.pumpAndSettle();
      expect(inits, 1);
    });
  });

  group('封面：画过一次就不再排队', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('cover_repaint_test_');
      await CoverStore.instance.init(dir);
      Cover.resetPaintedOnce();
      imageCache.clear();
      CoverFlowGate.reset();
    });

    tearDown(() async {
      Cover.evictAll();
      Cover.resetPaintedOnce();
      CoverFlowGate.reset();
      try {
        if (await dir.exists()) await dir.delete(recursive: true);
      } catch (_) {}
    });

    String diskName(String url) =>
        sha1.convert(utf8.encode(url)).toString().substring(0, 32);

    final tinyPng = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGA'
      'hKmMIQAAAABJRU5ErkJggg==',
    );

    Future<void> seed(WidgetTester tester, String url) async {
      await tester.runAsync(() async {
        await File('${dir.path}/${diskName(url)}').writeAsBytes(tinyPng);
        await CoverStore.instance.load(url);
      });
    }

    Widget host(Widget child) =>
        MaterialApp(home: Scaffold(body: Center(child: child)));

    testWidgets('首次出图后，重建同一个 url 同帧上屏（不等队列）', (tester) async {
      const url = 'https://example.com/repaint.jpg';
      await seed(tester, url);

      await tester.pumpWidget(
        host(const Cover(url: url, title: '书', width: 62, height: 86)),
      );
      // 首次：要过闸门，先 pump 几帧让它落到图上。
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(find.byType(Image), findsOneWidget);

      // 模拟「Hero 落地 / 格子重建」：换 key = 全新 State。
      // 队列里现在塞几张别的票，模拟「前面还有几十张在排」。
      for (var i = 0; i < 10; i++) {
        CoverFlowGate.join(order: i);
      }

      await tester.pumpWidget(
        host(
          const Cover(
            key: ValueKey<String>('rebuilt'),
            url: url,
            title: '书',
            width: 62,
            height: 86,
          ),
        ),
      );
      // 只推一帧：不能再等队列（否则这里会是灰底占位）。
      await tester.pump();

      expect(
        find.byType(Image),
        findsOneWidget,
        reason: '已画过的封面必须同帧上屏，不许重新排队',
      );

      // 收尾：把队列里那几张假票作废（否则 `overdueMs` 定时器会留到测试结束，
      // 被 flutter_test 判成「A Timer is still pending」）。
      CoverFlowGate.reset();
      await tester.pump();
    });
  });
}