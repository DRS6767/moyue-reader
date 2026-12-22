/// A1：综合找书页「漫画」分段的流式展示。
///
/// 漫画书城页是独立入口，这里是第二个入口：两个页面都必须在第一条结果
/// 回来时就把它亮出来，而不是等最慢的图源。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/theme.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/source_repo.dart';
import 'package:moyue_reader/main.dart' as m;
import 'package:moyue_reader/manga/manga_repository.dart';
import 'package:moyue_reader/ui/search_page.dart';
import 'package:moyue_reader/ui/search_disclaimer.dart';

import 'manga_fake_sources.dart';

void main() {
  setUpAll(() async {
    m.app = AppState();
    m.sources = SourceRepo();
    m.manga = MangaRepository();
    await SearchDisclaimer.instance.markShown();
  });

  /// 综合页默认是小说分段，先切到「漫画」。
  Future<void> openComic(WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(theme: AppTheme.build(), home: const SearchPage()),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('漫画'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('快源 50ms 就出结果，慢源没回来也不耽误；收尾文案与旧版一致', (tester) async {
    final fast = GateSource('fast', hits: [mangaBriefOf('fast', 'a', '航海王 单行本')]);
    final slow = GateSource('slow', hits: [mangaBriefOf('slow', 'z', '航海王 特别篇')]);
    m.manga.sources
      ..clear()
      ..['fast'] = fast
      ..['slow'] = slow;
    await openComic(tester);

    await tester.enterText(find.byType(TextField).first, '航海王');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.textContaining('正在同时查找 2 个图源'), findsOneWidget);

    fast.gate.complete();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 800));
    expect(find.textContaining('正在同时查找'), findsNothing);
    expect(find.text('航海王 单行本'), findsOneWidget);
    expect(find.text('已找到 1 部漫画 · 已查 1/2 个图源'), findsOneWidget);
    expect(slow.gate.isCompleted, isFalse);

    slow.gate.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));
    expect(find.text('找到 2 部漫画 · 已查 2 个图源'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('清空输入后旧轮的迟到结果不再上屏', (tester) async {
    final fast = GateSource('fast', hits: [mangaBriefOf('fast', 'a', '航海王 单行本')]);
    final slow = GateSource('slow', hits: [mangaBriefOf('slow', 'z', '航海王 特别篇')]);
    m.manga.sources
      ..clear()
      ..['fast'] = fast
      ..['slow'] = slow;
    await openComic(tester);

    await tester.enterText(find.byType(TextField).first, '航海王');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    fast.gate.complete();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 800));
    expect(find.text('航海王 单行本'), findsOneWidget);

    // 退格删空 = 改词：旧轮作废
    await tester.enterText(find.byType(TextField).first, '');
    await tester.pump();
    expect(find.text('航海王 单行本'), findsNothing);

    slow.gate.complete();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('航海王 特别篇'), findsNothing);
    expect(find.textContaining('正在同时查找'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
