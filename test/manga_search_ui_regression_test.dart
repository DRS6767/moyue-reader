// 漫画书城回归：单源范围、无图源提示以及大字体下图源管理弹层。
// 性能卡 A1 另加：多源搜索先回来的先上屏，不必等最慢的源。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/theme.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/source_repo.dart';
import 'package:moyue_reader/main.dart' as m;
import 'package:moyue_reader/manga/manga_models.dart';
import 'package:moyue_reader/manga/manga_repository.dart';
import 'package:moyue_reader/ui/manga/manga_detail_page.dart';
import 'package:moyue_reader/ui/manga/manga_search_page.dart';
import 'package:moyue_reader/ui/search_disclaimer.dart';
import 'package:moyue_reader/ui/widgets.dart';

import 'manga_fake_sources.dart';

/// 输入关键词并提交搜索，等免责声明与骨架出来。
Future<void> _submit(WidgetTester tester, String keyword) async {
  await tester.enterText(find.byType(TextField).first, keyword);
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

Future<void> _pumpPage(
  WidgetTester tester, {
  String? sourceId,
  bool openSourceManager = false,
  double textScale = 1,
}) async {
  const size = Size(360, 800);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.build(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(size: size, textScaler: TextScaler.linear(textScale)),
        child: child ?? const SizedBox.shrink(),
      ),
      home: MangaSearchPage(
        sourceId: sourceId,
        openSourceManager: openSourceManager,
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump();
}

void main() {
  setUpAll(() async {
    m.app = AppState();
    m.sources = SourceRepo();
    m.manga = MangaRepository();
    await SearchDisclaimer.instance.markShown();
  });

  setUp(() {
    final fresh = MangaRepository();
    m.manga.sources
      ..clear()
      ..addAll(fresh.sources);
    m.manga.customRules.clear();
  });

  testWidgets('固定单源页面展示真实图源，管理器中不允许切到别的源', (tester) async {
    await _pumpPage(tester, sourceId: 'qq');
    expect(find.text('单源'), findsOneWidget);
    expect(find.textContaining('腾讯动漫'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.bySemanticsLabel('图源管理'));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(find.text('图源管理'), findsOneWidget);
    expect(find.text('当前页面固定只搜索指定图源，切换默认源不会改变本页范围。'), findsOneWidget);
    expect(find.text('固定单源页面'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('360dp、2 倍字体下图源管理弹层和底部操作无溢出且可滚动到达', (tester) async {
    await _pumpPage(tester, openSourceManager: true, textScale: 2);
    expect(find.text('图源管理'), findsOneWidget);
    expect(tester.takeException(), isNull);

    final importButton = find.text('导入这段 JSON');
    await tester.ensureVisible(importButton);
    await tester.pump();
    expect(importButton, findsOneWidget);
    expect(find.text('图源体检'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('没有可搜索图源时立即提示原因和管理入口，而不是显示没有结果', (tester) async {
    m.manga.sources.clear();
    await _pumpPage(tester);
    await tester.enterText(find.byType(TextField).first, '航海王');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('还没有可用的漫画图源'), findsOneWidget);
    expect(find.textContaining('图源管理'), findsWidgets);
    expect(find.text('没有找到漫画'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('快源 50ms 就出可点击的结果，慢源没回来也不耽误', (tester) async {
    // 标题故意不等于关键词：输入框里也有「航海王」，按文字找卡片会撞上
    final fast = GateSource('fast', hits: [mangaBriefOf('fast', 'a', '航海王 单行本')]);
    final slow = GateSource('slow', hits: [mangaBriefOf('slow', 'z', '航海王 特别篇')]);
    m.manga.sources
      ..clear()
      ..['fast'] = fast
      ..['slow'] = slow;
    await _pumpPage(tester);
    await _submit(tester, '航海王');
    expect(find.textContaining('正在同时查找 2 个图源'), findsOneWidget);

    // 快源回来，慢源一直不动：骨架让位给结果
    fast.gate.complete();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 800));
    expect(find.textContaining('正在同时查找'), findsNothing);
    expect(find.text('航海王 单行本'), findsOneWidget);
    expect(find.text('航海王 特别篇'), findsNothing);
    expect(find.text('已找到 1 部漫画 · 已查 1/2 个图源'), findsOneWidget);
    expect(slow.gate.isCompleted, isFalse);

    // 点进去的就是这一本
    await tester.tap(find.text('航海王 单行本'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    final opened = tester.widget<MangaDetailPage>(find.byType(MangaDetailPage));
    expect(opened.brief.id, 'a');
    expect(opened.brief.sourceId, 'fast');
    expect(slow.gate.isCompleted, isFalse);
    expect(tester.takeException(), isNull);
    Navigator.of(tester.element(find.byType(MangaDetailPage))).pop();
    await tester.pump(const Duration(milliseconds: 600));

    // 慢源这才回来：收尾后的文案与旧版一致
    slow.gate.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));
    expect(find.text('找到 2 部漫画 · 已查 2 个图源'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('改词之后旧轮的迟到结果不再上屏', (tester) async {
    final fast = GateSource('fast', hits: [mangaBriefOf('fast', 'a', '航海王 单行本')]);
    final slow = GateSource('slow', hits: [mangaBriefOf('slow', 'z', '航海王 特别篇')]);
    m.manga.sources
      ..clear()
      ..['fast'] = fast
      ..['slow'] = slow;
    await _pumpPage(tester);
    await _submit(tester, '航海王');
    fast.gate.complete();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 800));
    expect(find.text('航海王 单行本'), findsOneWidget);

    // 换词：旧轮作废
    await tester.enterText(find.byType(TextField).first, '另一部漫画');
    await tester.pump();
    expect(find.text('航海王 单行本'), findsNothing);

    slow.gate.complete();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('航海王 单行本'), findsNothing);
    expect(find.text('航海王 特别篇'), findsNothing);
    expect(find.textContaining('正在同时查找'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('多个图源打乱完成顺序，最终显示顺序与旧版一致', (tester) async {
    MangaBrief batch(String s) => mangaBriefOf(s, 'a', '航海王');
    final sources = [
      GateSource('s0', hits: [batch('s0'), mangaBriefOf('s0', 'b', '航海王 番外')]),
      GateSource('s1', hits: [batch('s1'), mangaBriefOf('s1', 'x', ' unrelated ')]),
      GateSource('s2', hits: [batch('s2'), mangaBriefOf('s2', 'e', '航海')]),
    ];
    m.manga.sources
      ..clear()
      ..addEntries([for (final s in sources) MapEntry(s.id, s)]);
    await _pumpPage(tester);
    await _submit(tester, '航海王');

    // s2 先回、s0 其次、s1 最后
    for (final i in [2, 0, 1]) {
      sources[i].gate.complete();
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.pump(const Duration(milliseconds: 800));
    expect(find.text('找到 5 部漫画 · 已查 3 个图源'), findsOneWidget);

    // 网格里卡片的顺序 = 结果列表的顺序（这些源都没有更新时间，保持相关性序）
    final shown = tester
        .widgetList<EnterIn>(find.byType(EnterIn))
        .map((w) => w.key)
        .toList();
    expect(shown, [
      const ValueKey<String>('s0:a'),
      const ValueKey<String>('s1:a'),
      const ValueKey<String>('s2:a'),
      const ValueKey<String>('s0:b'),
      const ValueKey<String>('s2:e'),
    ]);
    expect(find.text(' unrelated '), findsNothing, reason: '推荐位被标题过滤剔除');
    expect(tester.takeException(), isNull);
  });
}
