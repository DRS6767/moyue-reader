/// 书架「整页渲染缓存」回归（v1.24.3）。
///
/// 起因：书架在 `PageView` 里 keepAlive，而 `AppState` 每 260ms 就可能因为
/// 阅读进度回写 `notifyListeners()` 一次。v1.24.2 只让 `arrangeShelf` 不重排，
/// 但每次通知仍会把**整棵页面 widget 树重建一遍**（标题、分类条、可见格子…），
/// 而这些都发生在书架看不见的时候，纯白做。
///
/// 探针：`ListenableBuilder` 命中缓存时返回**上一帧那棵树的同一实例**，
/// 于是整棵子树零 build。用 `PageChrome` 的 widget 实例是否 `identical`
/// 就能判定这一帧到底重建没重建 —— 新建的 widget 一定不是同一个对象。
///
/// 本文件钉四条：
///   1. 书单与视图都没变的通知 → 同一个 `PageChrome` 实例（零重建）；
///   2. 书单真变了（某本 copyWith 成新对象）→ 必须换新实例，否则显示旧数据；
///   3. 切分类 → 必须换新实例；
///   4. 转屏（MediaQuery 尺寸变化）→ 必须换新实例。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/main.dart' as m;
import 'package:moyue_reader/ui/ios27/page_chrome.dart';
import 'package:moyue_reader/ui/shelf_page.dart';

void main() {
  late AppState state;

  setUpAll(() {
    // `m.app` 是 `late final`，整个 test isolate 只能赋值一次。
    state = AppState();
    m.app = state;
  });

  setUp(() {
    // 每个用例换一份干净书单（复用同一个 AppState，避免重复赋值 late final）。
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
          chapterIndex: 10,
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
          chapterIndex: 20,
          updatedAt: 200,
        ),
      ]);
  });

  Future<void> pumpShelf(WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: ShelfPage())),
    );
    await tester.pump();
  }

  PageChrome chrome(WidgetTester tester) =>
      tester.widget<PageChrome>(find.byType(PageChrome));

  testWidgets('书单与视图都没变的通知 → 页面零重建（同一 PageChrome 实例）',
      (tester) async {
    await pumpShelf(tester);
    final before = chrome(tester);

    // 连推 6 次「什么都没变」的通知（模拟阅读页 260ms 一次的回写）
    for (var i = 0; i < 6; i++) {
      state.flushShelfCheckNotices();
      await tester.pump();
    }
    expect(
      identical(chrome(tester), before),
      isTrue,
      reason: '书单没动、视图没变，整页应命中缓存、返回同一实例；'
          '若这里是新实例，说明缓存没生效，每次通知仍在白建整棵树',
    );
  });

  testWidgets('书单真变了（某本 copyWith）→ 必须重建', (tester) async {
    await pumpShelf(tester);
    final before = chrome(tester);

    // 模拟阅读进度回写：第一本换成新对象（updatedAt / chapterIndex 变）
    state.shelf[0] = state.shelf[0].copyWith(chapterIndex: 55, updatedAt: 999);
    state.flushShelfCheckNotices();
    await tester.pump();

    expect(
      identical(chrome(tester), before),
      isFalse,
      reason: '书单真变了却还返回旧树 → 书架上进度条 / 排序不更新',
    );
  });

  testWidgets('切分类 → 必须重建', (tester) async {
    await pumpShelf(tester);
    final before = chrome(tester);
    // 点「漫画」分类胶囊（没有漫画 → 走空态，但整页必须重建）
    await tester.tap(find.text('漫画').first);
    await tester.pump();
    expect(
      identical(chrome(tester), before),
      isFalse,
      reason: '切分类是视图变化，缓存必须失效',
    );
    expect(find.textContaining('这里还没有书'), findsOneWidget);
  });

  testWidgets('转屏（MediaQuery 尺寸变化）→ 必须重建', (tester) async {
    await pumpShelf(tester);
    final before = chrome(tester);
    tester.view.physicalSize = const Size(1600, 2560);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    state.flushShelfCheckNotices();
    await tester.pump();
    expect(
      identical(chrome(tester), before),
      isFalse,
      reason: '几何变了必须重算网格，不能拿旧尺寸的树',
    );
  });
}
