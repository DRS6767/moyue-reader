/// 写作模块 · 界面冒烟测试（不碰 AI 网络，只验证三页能渲染、章节能进、段落能选）。
///
/// 注意：`testWidgets` 里跑真 `dart:io` 必须包 `tester.runAsync`，
/// 否则真实异步事件在 fake async 区里永远不完成，测试会卡死。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/writing/store.dart';
import 'package:moyue_reader/writing/writing_page.dart';

void main() {
  late Directory dir;
  late WritingStore store;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('writing_ui_test');
    store = WritingStore(root: dir);
    await store.loadAll();
  });

  tearDown(() {
    try {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<void> pumpPage(WidgetTester tester, Widget page) async {
    await tester.pumpWidget(MaterialApp(home: page));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  testWidgets('作品列表：空态给「新建作品」入口', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1400));
    await pumpPage(tester, WritingPage(store: store));
    expect(find.text('写作'), findsOneWidget);
    expect(find.text('新作品'), findsOneWidget);
    expect(find.text('还没有作品'), findsOneWidget);
  });

  testWidgets('作品列表：有作品时显示书名与「N 章 / 规划 M 章」', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1400));
    await tester.runAsync(
      () => store.createWork(
        title: '长夜行者',
        genre: '都市异能',
        plannedChapterCount: 5,
      ),
    );
    await pumpPage(tester, WritingPage(store: store));
    expect(find.text('长夜行者'), findsOneWidget);
    expect(find.textContaining('0 章 / 规划 5 章'), findsOneWidget);
  });

  testWidgets('章节页：列出章节、章名与字数', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1400));
    late String workId;
    await tester.runAsync(() async {
      final w = await store.createWork(title: '长夜行者', plannedChapterCount: 5);
      workId = w.id;
      final c1 = await store.createChapter(w.id, '第 1 章 落雪');
      await store.createChapter(w.id, '第 2 章 归人');
      await store.updateChapter(store.chapter(w.id, c1.id)!..body = '一二三');
    });

    await pumpPage(tester, WritingWorkPage(workId: workId, store: store));
    expect(find.text('长夜行者'), findsOneWidget);
    expect(find.text('第 1 章 落雪'), findsOneWidget);
    expect(find.text('第 2 章 归人'), findsOneWidget);
    expect(find.textContaining('3 字'), findsOneWidget);
    expect(find.textContaining('2 章 / 规划 5 章'), findsOneWidget);
  });

  testWidgets('正文页：按段落渲染成块、点一段弹出 AI 改写面板', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1400));
    late String workId;
    late String chapterId;
    await tester.runAsync(() async {
      final w = await store.createWork(title: '长夜行者');
      workId = w.id;
      final c = await store.createChapter(w.id, '第 1 章');
      chapterId = c.id;
      await store.updateChapter(
        store.chapter(w.id, c.id)!..body = '第一段。\n\n第二段。\n\n第三段。',
      );
    });

    await pumpPage(
      tester,
      WritingChapterPage(workId: workId, chapterId: chapterId, store: store),
    );
    expect(find.text('第一段。'), findsOneWidget);
    expect(find.text('第二段。'), findsOneWidget);
    expect(find.text('第三段。'), findsOneWidget);
    expect(find.textContaining('3 段'), findsOneWidget);

    // 点第二段 → 底部弹出改写面板
    await tester.tap(find.text('第二段。'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('让 AI 改写第 2 段'), findsOneWidget);
    expect(find.text('第二段。'), findsNWidgets(2));
  });
}
