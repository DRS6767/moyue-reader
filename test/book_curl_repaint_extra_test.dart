import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/reader/page_turn/book_curl_view.dart';

/// C2 仿真翻页回归：除「拖拽只重画不复建底页」（见 book_curl_repaint_test.dart）
/// 之外的场景——跨页成功与翻回、半途取消回弹、尺寸变化、双页、深色主题 /
/// 内容版本延后刷新、图片页 / 纯色页不崩溃。
///
/// 计数口径写死：
///   · `builds` = pageBuilder 被调用次数（底页组件重建口径）；
///   · `callbacks` = onIndexChanged 落页回调的 view 序号列表；
///   · 拖拽 / 回弹阶段 `builds` 必须为 0；跨页落页只允许结构刷新一次。

class _Host extends StatefulWidget {
  const _Host({
    required this.pageCount,
    required this.builder,
    this.controller,
    this.dual = false,
    this.paperColor = Colors.white,
    this.contentRevision,
    this.callbacks = const <int>[],
  });

  final int pageCount;
  final Widget Function(BuildContext, int, bool) builder;
  final BookCurlController? controller;
  final bool dual;
  final Color paperColor;
  final Object? contentRevision;
  final List<int> callbacks;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  late int _index = 1;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 300,
            height: 460,
            child: BookCurlView(
              pageCount: widget.pageCount,
              index: _index,
              dual: widget.dual,
              paperColor: widget.paperColor,
              contentRevision: widget.contentRevision,
              controller: widget.controller,
              pageBuilder: (BuildContext ctx, int v, bool right) =>
                  widget.builder(ctx, v, right),
              onIndexChanged: (int i) {
                setState(() => _index = i);
                widget.callbacks.add(i);
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// 预热：等首帧贴图抓齐（参考 book_curl_repaint_test.dart 的 8 帧）。
Future<void> _warmUp(WidgetTester tester, [int frames = 8]) async {
  for (int i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Future<ui.Image> _solidImage(int w, int h, Color color) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    Paint()..color = color,
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(w, h);
  picture.dispose();
  return image;
}

void main() {
  testWidgets('跨页成功落页后翻回：回调序号正确，不串页', (tester) async {
    final List<int> callbacks = <int>[];
    final BookCurlController controller = BookCurlController();
    int builds = 0;

    await tester.pumpWidget(_Host(
      pageCount: 5,
      controller: controller,
      callbacks: callbacks,
      builder: (BuildContext ctx, int v, bool right) {
        builds++;
        return ColoredBox(
          color: Colors.amber,
          child: Center(child: Text('p$v-$right')),
        );
      },
    ));
    await _warmUp(tester);
    builds = 0;

    // 翻到下一页（view 1 → 2）。
    controller.turn(1);
    await tester.pumpAndSettle();
    expect(callbacks, <int>[2], reason: '落页后应回调一次新 view 2');

    // 翻回上一页（view 2 → 1）。
    controller.turn(-1);
    await tester.pumpAndSettle();
    expect(callbacks, <int>[2, 1], reason: '翻回应回调 view 1');
    expect(builds, greaterThan(0), reason: '落页结构刷新允许重建底页');
  });

  testWidgets('拖动半途取消回弹：不落页、不回调、不重建底页', (tester) async {
    final List<int> callbacks = <int>[];
    int builds = 0;

    await tester.pumpWidget(_Host(
      pageCount: 5,
      callbacks: callbacks,
      builder: (BuildContext ctx, int v, bool right) {
        builds++;
        return ColoredBox(
          color: Colors.amber,
          child: Center(child: Text('p$v-$right')),
        );
      },
    ));
    await _warmUp(tester);
    builds = 0;

    final Finder view = find.byType(BookCurlView);
    final Offset topLeft = tester.getTopLeft(view);
    final TestGesture gesture =
        await tester.startGesture(topLeft + const Offset(220, 230));
    for (int i = 0; i < 6; i++) {
      await gesture.moveBy(const Offset(-4, 0));
      await tester.pump();
    }
    // onPanCancel：半途取消，引擎回弹到原页。
    await gesture.cancel();
    await tester.pumpAndSettle();

    expect(callbacks, isEmpty, reason: '取消回弹不应触发落页回调');
    expect(builds, 0, reason: '取消回弹不应重建任何底页组件');
  });

  testWidgets('横竖屏尺寸变化：不崩溃、视图仍在', (tester) async {
    int builds = 0;
    late StatefulWidget host;
    host = _SizeHost(
      builder: (BuildContext ctx, int v, bool right) {
        builds++;
        return ColoredBox(
          color: Colors.amber,
          child: Center(child: Text('p$v-$right')),
        );
      },
    );

    await tester.pumpWidget(host);
    await _warmUp(tester);
    expect(find.byType(BookCurlView), findsOneWidget);

    // 切成横屏（宽高互换），宿主状态重建后再抓图。
    final _SizeHostState state =
        tester.state(find.byType(_SizeHost)) as _SizeHostState;
    state.swap();
    await tester.pump();
    await _warmUp(tester);
    expect(find.byType(BookCurlView), findsOneWidget);
    expect(builds, greaterThan(0));
  });

  testWidgets('双页模式：左右半页都能构建，控制器翻页可落页翻回', (tester) async {
    final List<int> callbacks = <int>[];
    final BookCurlController controller = BookCurlController();
    int rightHalves = 0;
    int leftHalves = 0;

    await tester.pumpWidget(_Host(
      pageCount: 5,
      dual: true,
      controller: controller,
      callbacks: callbacks,
      builder: (BuildContext ctx, int v, bool right) {
        if (right) {
          rightHalves++;
        } else {
          leftHalves++;
        }
        return ColoredBox(
          color: Colors.amber,
          child: Center(child: Text('p$v-$right')),
        );
      },
    ));
    await _warmUp(tester);
    expect(leftHalves, greaterThan(0), reason: '左半页必须被构建');
    expect(rightHalves, greaterThan(0), reason: '右半页必须被构建');

    controller.turn(1);
    await tester.pumpAndSettle();
    expect(callbacks, <int>[2], reason: '双页落页回调 view 2');
    controller.turn(-1);
    await tester.pumpAndSettle();
    expect(callbacks, <int>[2, 1], reason: '双页翻回回调 view 1');
  });

  testWidgets('深色主题 / 内容版本切换：重抓贴图，不丢页、不串回调', (tester) async {
    final ValueNotifier<int> rev = ValueNotifier<int>(0);
    final List<int> callbacks = <int>[];
    final GlobalKey boundaryKey = GlobalKey();

    await tester.pumpWidget(MaterialApp(
      home: Material(
        child: Center(
          child: RepaintBoundary(
            key: boundaryKey,
            child: SizedBox(
              width: 300,
              height: 460,
              child: AnimatedBuilder(
                animation: rev,
                builder: (BuildContext context, Widget? _) => _Host(
                  pageCount: 3,
                  callbacks: callbacks,
                  contentRevision: rev.value,
                  paperColor: rev.value == 0 ? Colors.white : const Color(0xFF121212),
                  builder: (BuildContext ctx, int v, bool right) => ColoredBox(
                    color: v == 1
                        ? (rev.value == 0 ? Colors.red : const Color(0xFF1B1B1B))
                        : Colors.white,
                    child: Center(
                      child: Text(
                        'p$v-r${rev.value}',
                        style: const TextStyle(color: Colors.black),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ));
    await _warmUp(tester);

    Future<List<int>> cornerPixel() async {
      final RenderRepaintBoundary boundary = boundaryKey.currentContext!
          .findRenderObject() as RenderRepaintBoundary;
      final ui.Image img = await boundary.toImage(pixelRatio: 1);
      final ByteData? data =
          await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      img.dispose();
      final int off = (20 * 300 + 20) * 4;
      return <int>[
        data!.getUint8(off),
        data.getUint8(off + 1),
        data.getUint8(off + 2),
      ];
    }

    List<int> before = (await tester.runAsync(cornerPixel)) ?? <int>[];
    expect(before, <int>[244, 67, 54], reason: '初始应为红色浅页');

    rev.value = 1;
    await tester.pump();
    await _warmUp(tester);
    final List<int> after =
        (await tester.runAsync(cornerPixel)) ?? <int>[];
    expect(after, <int>[27, 27, 27], reason: '内容版本切换后应重抓成深色页');
    expect(callbacks, isEmpty, reason: '主题 / 高亮变化不应触发落页回调');
  });

  testWidgets('拖拽中内容版本变化：延后到松手后刷新，不丢帧不串页', (tester) async {
    final ValueNotifier<int> rev = ValueNotifier<int>(0);
    final List<int> callbacks = <int>[];
    final GlobalKey boundaryKey = GlobalKey();

    await tester.pumpWidget(MaterialApp(
      home: Material(
        child: Center(
          child: RepaintBoundary(
            key: boundaryKey,
            child: SizedBox(
              width: 300,
              height: 460,
              child: AnimatedBuilder(
                animation: rev,
                builder: (BuildContext context, Widget? _) => _Host(
                  pageCount: 3,
                  callbacks: callbacks,
                  contentRevision: rev.value,
                  builder: (BuildContext ctx, int v, bool right) => ColoredBox(
                    color: v == 1
                        ? (rev.value == 0 ? Colors.red : const Color(0xFF1B1B1B))
                        : Colors.white,
                    child: Center(
                      child: Text(
                        'p$v-r${rev.value}',
                        style: const TextStyle(color: Colors.black),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ));
    await _warmUp(tester);

    final Finder view = find.byType(BookCurlView);
    final Offset topLeft = tester.getTopLeft(view);
    final TestGesture gesture =
        await tester.startGesture(topLeft + const Offset(220, 230));
    for (int i = 0; i < 6; i++) {
      await gesture.moveBy(const Offset(-4, 0));
      await tester.pump();
    }
    // 拖拽中途推进高亮 / 划线版本：引擎仍忙，挂起延后刷新。
    rev.value = 1;
    await tester.pump();
    for (int i = 0; i < 4; i++) {
      await gesture.moveBy(const Offset(-4, 0));
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();

    Future<List<int>> cornerPixel() async {
      final RenderRepaintBoundary boundary = boundaryKey.currentContext!
          .findRenderObject() as RenderRepaintBoundary;
      final ui.Image img = await boundary.toImage(pixelRatio: 1);
      final ByteData? data =
          await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      img.dispose();
      final int off = (20 * 300 + 20) * 4;
      return <int>[
        data!.getUint8(off),
        data.getUint8(off + 1),
        data.getUint8(off + 2),
      ];
    }

    final List<int> after =
        (await tester.runAsync(cornerPixel)) ?? <int>[];
    expect(after, <int>[27, 27, 27], reason: '松手后应按新版本重抓成深色页');
    expect(callbacks, isEmpty, reason: '延后刷新不应触发落页回调');
  });

  testWidgets('图片页 / 纯色页：抓贴图与重绘不崩溃', (tester) async {
    final ui.Image image = (await tester.runAsync(
        () => _solidImage(16, 16, const Color(0xFF34C759))))!;
    int builds = 0;

    await tester.pumpWidget(_Host(
      pageCount: 5,
      builder: (BuildContext ctx, int v, bool right) {
        builds++;
        if (v.isEven) {
          return RawImage(image: image, fit: BoxFit.cover);
        }
        return ColoredBox(
          color: Colors.blue,
          child: Center(child: Text('p$v-$right')),
        );
      },
    ));
    await _warmUp(tester);
    expect(find.byType(BookCurlView), findsOneWidget);
    expect(builds, greaterThan(0));

    image.dispose();
  });
}

/// 尺寸变化用宿主：300×460 ⇄ 460×300 互换。
class _SizeHost extends StatefulWidget {
  const _SizeHost({required this.builder});

  final Widget Function(BuildContext, int, bool) builder;

  @override
  State<_SizeHost> createState() => _SizeHostState();
}

class _SizeHostState extends State<_SizeHost> {
  bool _landscape = false;

  void swap() => setState(() => _landscape = !_landscape);

  @override
  Widget build(BuildContext context) {
    final Size size = _landscape
        ? const Size(460, 300)
        : const Size(300, 460);
    return MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: size.width,
            height: size.height,
            child: BookCurlView(
              pageCount: 5,
              index: 1,
              dual: false,
              paperColor: Colors.white,
              pageBuilder: (BuildContext ctx, int v, bool right) =>
                  widget.builder(ctx, v, right),
              onIndexChanged: (_) {},
            ),
          ),
        ),
      ),
    );
  }
}
