import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/reader/page_turn/book_curl_view.dart';

/// C2 遗留项：尺寸 / DPR 变化后旧贴图要显式失效重抓。
///
/// 观测口径（确定性计数，无真机）：
///   · `testCaptureCount`：state 上 `@visibleForTesting` 计数器，成功抓图
///     （含尺寸 / DPR 变化后的重抓）次数；
///   · `builds`：pageBuilder 调用次数（底页组件重建口径）。
/// 尺寸 / DPR 变化只排 post-frame 重抓，不应在固定页、纹理就绪的拖动阶段
/// 重建底页 deck（保持 C2「只 repaint」验收）。

/// 尺寸可互换的宿主：300×460 ⇄ 460×300。
class _ResizeHost extends StatefulWidget {
  const _ResizeHost({required this.builder});

  final Widget Function(BuildContext, int, bool) builder;

  @override
  State<_ResizeHost> createState() => _ResizeHostState();
}

class _ResizeHostState extends State<_ResizeHost> {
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
              pageBuilder: widget.builder,
              onIndexChanged: (_) {},
            ),
          ),
        ),
      ),
    );
  }
}

/// 读 state 上的测试可见抓图计数器（state 类私有，走 dynamic 访问）。
int _captureCount(WidgetTester tester) {
  final dynamic state = tester.state(find.byType(BookCurlView));
  return state.testCaptureCount as int;
}

Future<void> _warmUp(WidgetTester tester, [int frames = 8]) async {
  for (int i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Widget Function(BuildContext, int, bool) _pageBuilder(
        void Function() count) =>
    (BuildContext ctx, int v, bool right) {
      count();
      return ColoredBox(
        color: Colors.amber,
        child: Center(child: Text('p$v-$right')),
      );
    };

void main() {
  testWidgets('尺寸 300×460 → 460×300：旧贴图按新边界重抓，计数增加',
      (WidgetTester tester) async {
    int builds = 0;
    await tester.pumpWidget(_ResizeHost(builder: _pageBuilder(() => builds++)));
    await _warmUp(tester);

    final int before = _captureCount(tester);
    expect(before, greaterThan(0), reason: '首帧应已抓齐贴图');
    builds = 0;

    final _ResizeHostState host =
        tester.state(find.byType(_ResizeHost)) as _ResizeHostState;
    host.swap();
    await tester.pump();
    await _warmUp(tester);

    expect(find.byType(BookCurlView), findsOneWidget);
    expect(_captureCount(tester), greaterThan(before),
        reason: '尺寸变化后旧纵横比贴图应被重抓替换');
  });

  testWidgets('DPR 1.0 → 2.0：旧分辨率贴图重抓', (WidgetTester tester) async {
    int builds = 0;
    await tester.pumpWidget(_ResizeHost(builder: _pageBuilder(() => builds++)));
    await _warmUp(tester);

    final int before = _captureCount(tester);
    expect(before, greaterThan(0));

    tester.view.devicePixelRatio = 2.0;
    await tester.pump();
    await _warmUp(tester);

    expect(find.byType(BookCurlView), findsOneWidget);
    expect(_captureCount(tester), greaterThan(before),
        reason: 'DPR 变化后旧分辨率贴图应被重抓替换');
  });

  testWidgets('尺寸变化后拖动不崩溃，旧贴图延迟释放不抛异常',
      (WidgetTester tester) async {
    int builds = 0;
    await tester.pumpWidget(_ResizeHost(builder: _pageBuilder(() => builds++)));
    await _warmUp(tester);

    final _ResizeHostState host =
        tester.state(find.byType(_ResizeHost)) as _ResizeHostState;
    host.swap();
    await tester.pump();
    await _warmUp(tester);

    final Finder view = find.byType(BookCurlView);
    final TestGesture gesture = await tester.startGesture(
      tester.getTopLeft(view) + const Offset(380, 150),
    );
    for (int i = 0; i < 8; i++) {
      await gesture.moveBy(const Offset(-6, 0));
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();

    expect(view, findsOneWidget);
  });

  testWidgets('连续 竖→横→竖→横 尺寸变化：计数单调、视图稳定不崩溃',
      (WidgetTester tester) async {
    int builds = 0;
    await tester.pumpWidget(_ResizeHost(builder: _pageBuilder(() => builds++)));
    await _warmUp(tester);

    int prev = _captureCount(tester);
    for (int i = 0; i < 3; i++) {
      final _ResizeHostState host =
          tester.state(find.byType(_ResizeHost)) as _ResizeHostState;
      host.swap();
      await tester.pump();
      await _warmUp(tester, 6);
      final int now = _captureCount(tester);
      expect(now, greaterThanOrEqualTo(prev),
          reason: '每次尺寸变化后抓图计数不应回退');
      prev = now;
    }

    expect(find.byType(BookCurlView), findsOneWidget);
  });

  testWidgets('既有验收：纹理就绪后 120 步拖动 builds==0',
      (WidgetTester tester) async {
    int builds = 0;
    await tester.pumpWidget(_ResizeHost(builder: _pageBuilder(() => builds++)));
    await _warmUp(tester);
    builds = 0;

    final Finder view = find.byType(BookCurlView);
    final TestGesture gesture = await tester.startGesture(
      tester.getTopLeft(view) + const Offset(220, 230),
    );
    for (int i = 0; i < 120; i++) {
      await gesture.moveBy(const Offset(-1.0, 0));
      await tester.pump();
    }
    expect(builds, 0, reason: '拖拽 120 步不应重建任何底页组件');
    await gesture.up();
    await tester.pumpAndSettle();
    expect(builds, 0, reason: '松手回弹动画也不应重建底页组件');
  });
}
