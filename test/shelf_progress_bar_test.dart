/// 书架进度条「零控制器」回归（v1.24.4）。
///
/// 起因：`LinearProgressIndicator` 在 `_LinearProgressIndicatorState.initState`
/// 里**无条件**创建 `AnimationController(... vsync: this)` 并向
/// `SchedulerBinding` 注册一个 `Ticker`（Flutter SDK
/// `material/progress_indicator.dart:558-563`）。`value != null` 的确定态只是在
/// `_updateControllerAnimatingStatus()` 里把它 `stop()`，控制器对象、Ticker、
/// vsync 注册/释放一样不少。
///
/// 书架网格一屏 20+ 格，每格封面底部一条进度条，加上「继续阅读」卡 →
/// 一屏二十几个闲置动画控制器，跟着单元格滚动反复 dispose / initState。
/// 书架的比例永远来自已解析数据，没有不确定态，于是换成零 State 的
/// `_FlatProgress`（两个 `ColoredBox` + 一个 `FractionallySizedBox`）。
///
/// 本文件钉三条：
///   1. 书架渲染后**不再出现** `LinearProgressIndicator`（结构回归）；
///   2. 出现的是 `_FlatProgress`，且条高与调用方要求一致（外观没走样）；
///   3. 每条的 `value` 等于对应书的 `chapterIndex / chapterCount`
///      （优化没把「显示对的进度」搞坏）。
///
/// 判别力：把 `_FlatProgress` 换回 `LinearProgressIndicator`，第 1 条立刻红。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/main.dart' as m;
import 'package:moyue_reader/ui/shelf_page.dart';

void main() {
  late AppState state;

  setUpAll(() {
    state = AppState();
    m.app = state;
  });

  setUp(() {
    state.shelf
      ..clear()
      ..addAll(<ShelfItem>[
        ShelfItem(
          book: const Book(
            name: '甲书',
            bookUrl: 'http://s/1',
            sourceUrl: 'http://s',
            sourceName: '源',
          ),
          chapterCount: 100,
          chapterIndex: 10, // 0.10
          updatedAt: 100,
        ),
        ShelfItem(
          book: const Book(
            name: '乙书',
            bookUrl: 'http://s/2',
            sourceUrl: 'http://s',
            sourceName: '源',
          ),
          chapterCount: 200,
          chapterIndex: 20, // 0.10
          updatedAt: 200,
        ),
        ShelfItem(
          book: const Book(
            name: '丙书',
            bookUrl: 'http://s/3',
            sourceUrl: 'http://s',
            sourceName: '源',
          ),
          chapterCount: 40,
          chapterIndex: 30, // 0.75
          updatedAt: 300,
        ),
      ]);
  });

  Future<void> pumpShelf(WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: ShelfPage())),
    );
    await tester.pump();
  }

  // 私有类拿不到类型引用，用运行时类型名匹配；本文件与 shelf_page 同包，
  // `runtimeType.toString()` 就是 `_FlatProgress`。
  final flatProgress =
      find.byWidgetPredicate((w) => w.runtimeType.toString() == '_FlatProgress');

  testWidgets('书架渲染后不再有 LinearProgressIndicator（零闲置控制器）',
      (tester) async {
    await pumpShelf(tester);

    expect(
      find.byType(LinearProgressIndicator),
      findsNothing,
      reason: '书架里每出现一条 LinearProgressIndicator，就多一个无条件创建的 '
          'AnimationController + Ticker。确定态进度条必须走 _FlatProgress。',
    );
    expect(
      flatProgress,
      findsWidgets,
      reason: '换成 _FlatProgress 之后至少应有格子进度条被画出来',
    );
  });

  testWidgets('_FlatProgress 条高与调用方要求一致（外观没走样）', (tester) async {
    await pumpShelf(tester);

    final sizes = tester
        .widgetList(flatProgress)
        .map((w) => tester.getSize(find.byWidget(w)))
        .toList();
    expect(sizes, isNotEmpty);
    for (final s in sizes) {
      // 网格格子那条是 minHeight 2.5；续读卡那条是 4。
      expect(
        s.height == 2.5 || s.height == 4.0,
        isTrue,
        reason: '条高应为 2.5（格子）或 4（续读卡），实际 ${s.height}',
      );
      expect(s.width, greaterThan(0));
    }
  });

  testWidgets('每条 _FlatProgress 的 value 等于书本身的阅读比例', (tester) async {
    await pumpShelf(tester);

    final values = tester
        .widgetList(flatProgress)
        .map((w) => (w as dynamic).value as double)
        .toList();
    expect(values, isNotEmpty);

    // 出现的比例必须是「书单里真实存在的那些比例」的子集，且 0.75 必须出现
    // （丙书 30/40，若被 clamp 或算错就会漏掉）。
    final expected = state.shelf.map((e) => e.progress).toSet();
    for (final v in values) {
      expect(
        expected.any((e) => (e - v).abs() < 1e-6),
        isTrue,
        reason: '进度条 value=$v 不在书单比例 $expected 中 → 显示错了',
      );
    }
    expect(
      values.any((v) => (v - 0.75).abs() < 1e-6),
      isTrue,
      reason: '丙书 30/40 应渲染成 0.75',
    );
  });
}
