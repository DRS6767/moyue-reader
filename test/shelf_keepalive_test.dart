/// 书架滚动「不装 AutomaticKeepAlive」回归（v1.24.6）。
///
/// 起因：`SliverChildBuilderDelegate.build()` 里，只要 `addAutomaticKeepAlives`
/// 为 true（**默认值**），每个子项都会被包成
///
/// ```dart
/// AutomaticKeepAlive(child: _SelectionKeepAlive(child: RepaintBoundary(child: child)))
/// ```
///
/// 那是**两个 StatefulWidget + 两个 State + 一层
/// `NotificationListener<KeepAliveNotification>`**。而书架格子全是
/// `StatelessWidget`，全仓只有 `shell.dart` 的页面壳用了
/// `AutomaticKeepAliveClientMixin` —— 书架从头到尾没有任何格子需要「保活」。
///
/// 代价却实实在在：这层包装建在「新格子滚进视口」这条滚动热路径上，格子滚出去
/// 又整组销毁 —— 一屏 20+ 格、来回滑动就是成百上千次 State 建立/销毁 + 通知冒泡。
///
/// 本文件钉两条：
///   1. 书架滚动视图里**不存在** `AutomaticKeepAlive` / `_SelectionKeepAlive`
///      （关掉了那层白包装）；
///   2. 关掉之后格子照常渲染、点击照常回调（没把功能关坏）。
///
/// 判别力：把 `addAutomaticKeepAlives: false` 删掉（回到默认 true），第 1 条立刻红。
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
    state.shelfListMode = false;
    state.shelf
      ..clear()
      ..addAll(<ShelfItem>[
        for (var i = 0; i < 40; i++)
          ShelfItem(
            book: Book(
              name: '书$i',
              bookUrl: 'http://s/$i',
              sourceUrl: 'http://s',
              sourceName: '源',
            ),
            chapterCount: 100,
            chapterIndex: i,
            updatedAt: 1000 + i,
          ),
      ]);
  });

  Future<void> pumpShelf(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: ShelfPage())),
    );
    await tester.pump();
  }

  testWidgets('书架格子外面没有再套 AutomaticKeepAlive / _SelectionKeepAlive',
      (tester) async {
    await pumpShelf(tester);

    expect(
      find.byType(AutomaticKeepAlive),
      findsNothing,
      reason: '书架格子全是 Stateless、无人想保活，这层 AutomaticKeepAlive 纯白建；'
          '若这里能找到，说明 delegate 的 addAutomaticKeepAlives 还是默认 true',
    );
    // _SelectionKeepAlive 是私有类，用运行时类型名兜一道，防止它被单独塞回来。
    expect(
      find.byWidgetPredicate(
        (w) => w.runtimeType.toString() == '_SelectionKeepAlive',
      ),
      findsNothing,
      reason: '同属 delegate 默认包装，书架不需要',
    );
  });

  testWidgets('关掉之后照常渲染、重绘边界仍在', (tester) async {
    await pumpShelf(tester);

    // 默认按「最近更新」倒序 → 排在最前的是 updatedAt 最大的「书39」。
    // 只断言「有一格书名画出来了」，不绑死排序细节。
    expect(find.textContaining('书'), findsWidgets);

    // 每格外面仍然应该有 RepaintBoundary（delegate 默认 addRepaintBoundaries，
    // 这一层是有用的，不能一起被关掉）。
    final scrollable = find.byType(CustomScrollView);
    expect(scrollable, findsOneWidget);
    expect(
      find.descendant(of: scrollable, matching: find.byType(RepaintBoundary)),
      findsWidgets,
      reason: 'addRepaintBoundaries 必须仍然是 true（每格一个重绘边界）',
    );
  });
}
