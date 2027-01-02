/// 交互契约回归：提交票据（TaskGate）、不伪造完成的时间进度（TaskProgress）、
/// 可打断且不误触的共享开关/滑杆。
///
/// 对应 2027-01-02 交互排查清单里的高优先级风险：
///   * 列表滚动 / 指针取消 / 横向拖回原位都不能翻转 GlassToggle；
///   * 禁用态既不提交也不发触感；
///   * 滑杆拖动中连续上报、松手只提交一次 onChangeEnd；
///   * TaskGate 的旧票据（含 finally）不能解锁后来发起的新请求；
///   * TaskProgress 成功前永远到不了 100%，复用同一 State 开启新任务时计时归零。
library;

import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/haptics.dart';
import 'package:moyue_reader/data/offline.dart';
import 'package:moyue_reader/ui/glass/glass_components.dart';
import 'package:moyue_reader/ui/ios27/spring_slider.dart';
import 'package:moyue_reader/ui/ios27/task_progress.dart';

class _ToggleHost extends StatefulWidget {
  const _ToggleHost({super.key, this.reduced = false});

  final bool reduced;

  @override
  State<_ToggleHost> createState() => _ToggleHostState();
}

class _ToggleHostState extends State<_ToggleHost> {
  final List<bool> commits = <bool>[];
  bool value = false;

  @override
  Widget build(BuildContext context) => MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: widget.reduced),
          child: child!,
        ),
        home: Scaffold(
          body: ListView(
            children: <Widget>[
              const SizedBox(height: 80),
              Center(
                child: GlassToggle(
                  key: const ValueKey<String>('toggle'),
                  value: value,
                  onChanged: (v) {
                    commits.add(v);
                    setState(() => value = v);
                  },
                ),
              ),
              const SizedBox(height: 1200, child: ColoredBox(color: Colors.transparent)),
            ],
          ),
        ),
      );
}

class _SliderHost extends StatefulWidget {
  const _SliderHost({super.key});

  @override
  State<_SliderHost> createState() => _SliderHostState();
}

class _SliderHostState extends State<_SliderHost> {
  final List<double> changes = <double>[];
  final List<double> ends = <double>[];
  double value = 5;

  @override
  Widget build(BuildContext context) => MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 320,
              child: SpringSlider(
                value: value,
                min: 0,
                max: 10,
                divisions: 10,
                onChanged: (v) {
                  changes.add(v);
                  setState(() => value = v);
                },
                onChangeEnd: ends.add,
              ),
            ),
          ),
        ),
      );
}

class _ProgressHost extends StatefulWidget {
  const _ProgressHost({super.key});

  @override
  State<_ProgressHost> createState() => _ProgressHostState();
}

class _ProgressHostState extends State<_ProgressHost> {
  bool done = false;

  @override
  Widget build(BuildContext context) => MaterialApp(
        home: Scaffold(
          body: Column(
            children: <Widget>[
              // 故意不带 key：两轮任务复用同一个 State，验证计时与动画重启。
              TaskProgress(
                label: '同步书源',
                budget: const Duration(seconds: 10),
                success: done,
              ),
              // 用 GestureDetector 而非 Material 按钮：测试并发跑多个文件时
              // 某些 flutter_tester 用 SkSL 后端，Material 的 ink_sparkle 着色器
              // 只有 Vulkan 阶段数据，会误报与本组件无关的异常。
              GestureDetector(
                key: const ValueKey<String>('toggleDone'),
                behavior: HitTestBehavior.opaque,
                onTap: () => setState(() => done = !done),
                child: const SizedBox(
                  width: 72,
                  height: 48,
                  child: Text('toggle'),
                ),
              ),
            ],
          ),
        ),
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('moyue/native');
  late List<String> hapticCalls;

  setUp(() {
    hapticCalls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      hapticCalls.add(call.method);
      // 模拟系统触感可用（true = 原生已振动）。
      return true;
    });
    AppHaptics.resetForTesting(enable: true);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    AppHaptics.resetForTesting(enable: true);
  });

  group('TaskGate', () {
    test('同一时刻只有一个票据，完成或取消后旧票据无权解锁新请求', () {
      final gate = TaskGate();
      expect(gate.busy, isFalse);
      final a = gate.begin();
      expect(a, isNotNull);
      expect(gate.busy, isTrue);
      expect(gate.begin(), isNull, reason: '忙碌时不能再发新票据');

      gate.cancel();
      expect(gate.busy, isFalse);
      final b = gate.begin();
      expect(gate.busy, isTrue);

      // A 的迟到回调与 finally 都不能把 B 的票据清掉。
      expect(gate.finish(a!), isFalse);
      expect(gate.owns(a), isFalse);
      expect(gate.owns(b!), isTrue);
      expect(gate.busy, isTrue);
      expect(gate.finish(b), isTrue);
      expect(gate.busy, isFalse);
    });
  });

  group('estimatedFraction / TaskProgress', () {
    test('时间估计单调递增、慢于预算仍在运行，且永不自行到 100%', () {
      final a = estimatedFraction(Duration.zero, const Duration(seconds: 10));
      final b = estimatedFraction(const Duration(seconds: 5), const Duration(seconds: 10));
      final c = estimatedFraction(const Duration(seconds: 30), const Duration(seconds: 10));
      final d = estimatedFraction(const Duration(minutes: 30), const Duration(seconds: 10));
      expect(a, greaterThan(0));
      expect(b, greaterThan(a));
      expect(c, greaterThan(b));
      expect(d, greaterThan(c));
      expect(d, lessThan(1.0), reason: '没有真实成功信号时不能画满');

      // 1 倍预算时仍应明显未完成（给慢段留余量）。
      final atBudget = estimatedFraction(const Duration(seconds: 10), const Duration(seconds: 10));
      expect(atBudget, inInclusiveRange(0.5, 0.75));
      expect(atBudget, lessThan(1.0));
    });

    testWidgets('慢任务显示仍在处理、成功后才到 100%，新任务复用 State 计时归零', (tester) async {
      await tester.pumpWidget(const _ProgressHost(key: ValueKey<String>('progressHost')));
      expect(find.text('同步书源 · 0 秒'), findsOneWidget);
      double barValue() =>
          tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value!;
      expect(barValue(), lessThan(1.0));

      // 比预算慢 3 倍依然显示正在运行，不出现完成。
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(find.textContaining('同步书源 · 30 秒，仍在处理'), findsOneWidget);
      expect(find.text('已完成'), findsNothing);
      expect(barValue(), lessThan(1.0));

      // 真实成功：收至 100%，显示完成。
      await tester.tap(find.byKey(const ValueKey<String>('toggleDone')));
      await tester.pumpAndSettle();
      expect(find.text('已完成'), findsOneWidget);
      expect(barValue(), 1.0);

      // 第二轮复用同一 State（无 key）：计时必须从 0 重新开始并继续走。
      await tester.tap(find.byKey(const ValueKey<String>('toggleDone')));
      await tester.pump();
      expect(find.text('同步书源 · 0 秒'), findsOneWidget);
      expect(find.text('已完成'), findsNothing);
      await tester.pump(const Duration(milliseconds: 300));
      expect(barValue(), lessThan(1.0), reason: '新任务不能沿用上一轮的 100% 进度条');
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('同步书源 · 2 秒'), findsOneWidget);
      expect(barValue(), lessThan(1.0));

      // 卸载后计时器应停止，不出现 dispose 后 setState。
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 2));
      expect(tester.takeException(), isNull);
    });
  });

  group('GlassToggle', () {
    testWidgets('点击只提交一次并触发一次触感；语义带开关角色', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(const _ToggleHost(key: ValueKey<String>('toggleHost')));
      final key = const ValueKey<String>('toggle');
      final node = tester.getSemantics(find.byKey(key));
      expect(node.flagsCollection.isToggled, Tristate.isFalse);
      expect(node.flagsCollection.isEnabled, Tristate.isTrue);
      expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);

      await tester.tap(find.byKey(key));
      await tester.pumpAndSettle();
      final state = tester.state<_ToggleHostState>(find.byType(_ToggleHost));
      expect(state.commits, <bool>[true]);
      expect(state.value, isTrue);
      expect(tester.widget<GlassToggle>(find.byKey(key)).value, isTrue);
      expect(hapticCalls, <String>['haptic']);

      final node2 = tester.getSemantics(find.byKey(key));
      expect(node2.flagsCollection.isToggled, Tristate.isTrue);
      handle.dispose();
    });

    testWidgets('从开关上纵向滚动不会误切换，也不震', (tester) async {
      await tester.pumpWidget(const _ToggleHost(key: ValueKey<String>('toggleHost')));
      final state = tester.state<_ToggleHostState>(find.byType(_ToggleHost));
      await tester.drag(find.byKey(const ValueKey<String>('toggle')), const Offset(0, -120));
      await tester.pumpAndSettle();
      expect(state.commits, isEmpty);
      expect(state.value, isFalse);
      expect(hapticCalls, isEmpty);
    });

    testWidgets('横向拖过半松手提交一次，拖动途中不提前提交', (tester) async {
      await tester.pumpWidget(const _ToggleHost(key: ValueKey<String>('toggleHost')));
      final state = tester.state<_ToggleHostState>(find.byType(_ToggleHost));
      final center = tester.getCenter(find.byKey(const ValueKey<String>('toggle')));
      final gesture = await tester.startGesture(center);
      await gesture.moveBy(const Offset(12, 0));
      await tester.pump();
      await gesture.moveBy(const Offset(20, 0));
      await tester.pump();
      expect(state.commits, isEmpty, reason: '松手前不得提前翻转');
      await gesture.up();
      await tester.pumpAndSettle();
      expect(state.commits, <bool>[true]);
      expect(state.value, isTrue);
      expect(hapticCalls.length, 1);
    });

    testWidgets('拖到一半再拖回原位视为未改变', (tester) async {
      await tester.pumpWidget(const _ToggleHost(key: ValueKey<String>('toggleHost')));
      final state = tester.state<_ToggleHostState>(find.byType(_ToggleHost));
      final center = tester.getCenter(find.byKey(const ValueKey<String>('toggle')));
      final gesture = await tester.startGesture(center);
      await gesture.moveBy(const Offset(8, 0));
      await tester.pump();
      await gesture.moveBy(const Offset(-8, 0));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(state.commits, isEmpty);
      expect(state.value, isFalse);
      expect(hapticCalls, isEmpty);
    });

    testWidgets('拖动被指针取消时回弹且不提交、不震动', (tester) async {
      await tester.pumpWidget(const _ToggleHost(key: ValueKey<String>('toggleHost')));
      final state = tester.state<_ToggleHostState>(find.byType(_ToggleHost));
      final center = tester.getCenter(find.byKey(const ValueKey<String>('toggle')));
      final gesture = await tester.startGesture(center);
      await gesture.moveBy(const Offset(24, 0));
      await tester.pump();
      await gesture.cancel();
      await tester.pumpAndSettle();
      expect(state.commits, isEmpty);
      expect(state.value, isFalse);
      expect(hapticCalls, isEmpty);
    });

    testWidgets('禁用时不提交、不发触感', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Center(
            child: GlassToggle(
              key: const ValueKey<String>('disabled'),
              value: false,
              onChanged: null,
            ),
          ),
        ),
      ));
      await tester.tap(find.byKey(const ValueKey<String>('disabled')));
      await tester.pumpAndSettle();
      await tester.drag(find.byKey(const ValueKey<String>('disabled')), const Offset(40, 0));
      await tester.pumpAndSettle();
      expect(tester.widget<GlassToggle>(find.byKey(const ValueKey<String>('disabled'))).value,
          isFalse);
      expect(hapticCalls, isEmpty);
    });

    testWidgets('减少动态效果时仍能正常提交，不残留动画', (tester) async {
      await tester.pumpWidget(const _ToggleHost(reduced: true));
      await tester.tap(find.byKey(const ValueKey<String>('toggle')));
      await tester.pumpAndSettle();
      final state = tester.state<_ToggleHostState>(find.byType(_ToggleHost));
      expect(state.commits, <bool>[true]);
      expect(state.value, isTrue);
      expect(tester.takeException(), isNull);
    });
  });

  group('OfflineProgress 收尾口径', () {
    OfflineProgress p({
      required int chapter,
      required int chapters,
      required String phase,
      bool finished = false,
      String? error,
      int done = 0,
      int total = 0,
    }) => OfflineProgress(
      title: '测试书',
      chapter: chapter,
      chapters: chapters,
      doneInChapter: done,
      totalInChapter: total,
      phase: phase,
      finished: finished,
      error: error,
    );

    test('真正完成时即使没有章内分段也收至 100%，不再停在 (N-1)/N', () {
      expect(p(chapter: 700, chapters: 700, phase: '完成', finished: true).ratio, 1.0);
      expect(p(chapter: 1, chapters: 1, phase: '完成', finished: true).ratio, 1.0);
    });

    test('取消与失败不冒充完成；未完成时也不超过 1', () {
      final cancelled = p(chapter: 700, chapters: 700, phase: '已取消', finished: true);
      final failed = p(chapter: 3, chapters: 4, phase: '失败', finished: true, error: '网络错误');
      expect(cancelled.ratio, lessThan(1.0));
      expect(failed.ratio, lessThan(1.0));
      expect(p(chapter: 1, chapters: 1, phase: '缓存音频', done: 99, total: 10).ratio, 1.0);
    });
  });

  group('SpringSlider', () {
    testWidgets('拖动中连续更新、松手只调用一次 onChangeEnd', (tester) async {
      await tester.pumpWidget(const _SliderHost(key: ValueKey<String>('sliderHost')));
      final state = tester.state<_SliderHostState>(find.byType(_SliderHost));
      final rect = tester.getRect(find.byType(Slider));
      final gesture = await tester.startGesture(rect.center);
      for (var i = 0; i < 4; i++) {
        await gesture.moveBy(const Offset(12, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(state.changes.length, greaterThan(1), reason: '拖动过程中必须持续上报');
      expect(state.ends, isEmpty);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(state.ends.length, 1);
      expect(state.ends.single, state.value);
      // 松手后滑杆最终停在合法刻度上。
      expect((state.value * 10 - (state.value * 10).round()).abs(), lessThan(1e-6));
    });

    testWidgets('禁用时既不能拖也不提交', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 320,
              child: SpringSlider(value: 0.4, onChanged: null),
            ),
          ),
        ),
      ));
      await tester.drag(find.byType(Slider), const Offset(80, 0));
      await tester.pumpAndSettle();
      expect(tester.widget<SpringSlider>(find.byType(SpringSlider)).value, 0.4);
      expect(tester.takeException(), isNull);
    });
  });
}
