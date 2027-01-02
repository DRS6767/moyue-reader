// 书架「移出 → 撤销」的界面闭环（不是只有确认弹窗，也不是只有状态层单测）：
//  1. 长按书格 → 移出书架（不弹确认，直接移走）→ 底部出现「撤销」条 →
//     点撤销 → 书回到原来的位置、原有进度还在。
//  2. 移出之后，书架工具栏出现「最近删除」入口 → 面板里列出被删的条目 →
//     点一下恢复；面板空了会自己更新成「没有可恢复的内容」。
//  3. 多选批量移出：确认弹层点「移除 N 本」→ 同样有撤销，恢复后相对顺序不变。
//
// 注意：widget 测试里的 AppState 是纯内存实例（没调 init，`_dir == null`），
// `save()` 此时不会 notifyListeners；生产环境（有目录）由 save() 通知界面。
// 所以这里在每次改完状态后补一次 `flushShelfCheckNotices()`（等价于生产那次通知）。

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/bus.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/main.dart' as m;
import 'package:moyue_reader/ui/shelf_page.dart';

ShelfItem _item(String name, int index, {int total = 100}) => ShelfItem(
      book: Book(
        name: name,
        author: '作者',
        bookUrl: '/b/$name',
        sourceUrl: 'https://s.example',
        sourceName: '源',
      ),
      chapterCount: total,
      chapterIndex: index,
      updatedAt: 100 + index,
    );

void main() {
  late AppState state;
  setUpAll(() {
    state = AppState();
    m.app = state;
  });

  setUp(() async {
    // 上一个用例可能留下「最近删除」：先全撤掉，再摆出干净的三本。
    while (state.recentDeletes.isNotEmpty) {
      await state.undoDelete();
    }
    state.shelf
      ..clear()
      ..addAll([_item('甲书', 10), _item('乙书', 20), _item('丙书', 30)]);
  });

  Future<void> settle(WidgetTester tester) async {
    state.flushShelfCheckNotices();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> pumpShelf(WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        scaffoldMessengerKey: rootMessengerKey,
        home: const Scaffold(body: ShelfPage()),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('长按 → 移出书架 → 撤销：书回到原位，进度还在', (tester) async {
    await pumpShelf(tester);
    expect(find.text('甲书'), findsWidgets);

    await tester.longPress(find.text('乙书').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('移出书架'), findsOneWidget);

    await tester.tap(find.text('移出书架'));
    await tester.pump();
    await settle(tester);

    expect(state.shelf.map((e) => e.book.name), ['甲书', '丙书']);
    expect(find.text('已将《乙书》移出书架'), findsOneWidget);
    expect(find.widgetWithText(SnackBarAction, '撤销'), findsOneWidget);

    await tester.tap(find.text('撤销'));
    await tester.pump();
    await settle(tester);

    expect(state.shelf.map((e) => e.book.name), ['甲书', '乙书', '丙书']);
    final back = state.shelf[1];
    expect(back.chapterIndex, 20, reason: '撤销恢复的必须是原进度');
    expect(find.textContaining('已恢复'), findsOneWidget);
    expect(state.recentDeletes, isEmpty);
  });

  testWidgets('移出后工具栏出现「最近删除」，面板里点一下即可恢复', (tester) async {
    await pumpShelf(tester);
    expect(find.text('最近删除'), findsNothing, reason: '没有删除记录时不占位置');

    await tester.longPress(find.text('甲书').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('移出书架'));
    await tester.pump();
    await settle(tester);

    expect(state.shelf.map((e) => e.book.name), ['乙书', '丙书']);
    expect(find.text('最近删除'), findsOneWidget);

    await tester.tap(find.text('最近删除'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('书架 · 《甲书》'), findsOneWidget);

    await tester.tap(find.textContaining('书架 · 《甲书》'));
    await tester.pump();
    await settle(tester);

    // 面板里那条没了 → 显示空态；书回来了且在原来的位次
    expect(state.shelf.map((e) => e.book.name), ['甲书', '乙书', '丙书']);
    expect(state.shelf.first.chapterIndex, 10);
    expect(find.text('没有可恢复的内容'), findsOneWidget);

    await tester.tap(find.text('关闭'));
    await tester.pump();
    await settle(tester);
    expect(state.shelf.first.book.name, '甲书');
    // 记录已消费 → 工具栏的「最近删除」入口跟着消失
    expect(find.text('最近删除'), findsNothing);
  });

  testWidgets('多选批量移出（确认层）→ 撤销：三本原样回来', (tester) async {
    await pumpShelf(tester);
    expect(find.text('甲书'), findsWidgets);

    await tester.tap(find.text('多选'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('完成'), findsOneWidget, reason: '点「多选」进入勾选模式');
    // 选 甲书、丙书（用 .last：页面顶部可能还有一张「最近在读」卡也写着书名）
    await tester.tap(find.text('甲书').last);
    await tester.pump();
    await tester.tap(find.text('丙书').last);
    await tester.pump();
    expect(find.textContaining('已选 2 本'), findsOneWidget);

    await tester.tap(find.text('移除'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('把选中的 2 本从书架移除？'), findsOneWidget);

    await tester.tap(find.text('移除 2 本'));
    await tester.pump();
    await settle(tester);
    expect(state.shelf.map((e) => e.book.name), ['乙书']);
    expect(find.text('已将 2 本移出书架'), findsOneWidget);

    await tester.tap(find.text('撤销'));
    await tester.pump();
    await settle(tester);
    expect(state.shelf.map((e) => e.book.name), ['甲书', '乙书', '丙书']);
    expect(state.recentDeletes, isEmpty);
  });
}
