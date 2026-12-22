// 文献页回归：光标变化不清结果、流式阶段不重排、中文目录空态与本地检查隔离。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/theme.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/lit/gutenberg_source.dart';
import 'package:moyue_reader/lit/libgen_source.dart';
import 'package:moyue_reader/lit/lit_models.dart';
import 'package:moyue_reader/lit/lit_repo.dart';
import 'package:moyue_reader/main.dart' as m;
import 'package:moyue_reader/ui/lit_page.dart';
import 'package:moyue_reader/ui/search_disclaimer.dart';

typedef _LitSearchResult = ({List<LitHit> hits, List<String> errors});

class _FakeLitRepo extends LitRepo {
  _FakeLitRepo() : super.forTest();

  Future<List<LitHit>> Function()? browseChineseImpl;
  Future<bool> Function(LitHit hit)? hasFileImpl;
  Completer<_LitSearchResult>? searchCompleter;
  void Function(String source, List<LitHit> hits, List<String> errors)?
  onPartial;

  @override
  Future<List<LitHit>> browseChinese() =>
      browseChineseImpl?.call() ?? Future.value(const <LitHit>[]);

  @override
  Future<bool> hasFile(LitHit hit) =>
      hasFileImpl?.call(hit) ?? Future.value(false);

  @override
  Future<_LitSearchResult> search(
    String query, {
    Set<String>? only,
    int libgenPage = 1,
    void Function(String source, List<LitHit> hits, List<String> errors)?
    onPartial,
    Duration sourceBudget = const Duration(seconds: 30),
  }) {
    this.onPartial = onPartial;
    return searchCompleter?.future ??
        Future<_LitSearchResult>.value((
          hits: const <LitHit>[],
          errors: const <String>[],
        ));
  }
}

LitHit _hit({
  required String source,
  required String id,
  required String title,
  String year = '',
}) => LitHit(
  source: source,
  id: id,
  title: title,
  author: '作者',
  year: year,
  ext: 'epub',
  directUrl: null,
);

Future<void> _pumpLitPage(WidgetTester tester, LitRepo repo) async {
  const size = Size(400, 800);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.build(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(size: size),
        child: child ?? const SizedBox.shrink(),
      ),
      home: LitPage(repo: repo),
    ),
  );
  await tester.pump();
}

Future<void> _openChineseCatalog(WidgetTester tester) async {
  final chips = find.ancestor(
    of: find.text('全部'),
    matching: find.byType(ListView),
  );
  expect(chips, findsOneWidget);
  await tester.drag(chips, const Offset(-1200, 0));
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.text('中文书目'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('中文书目'));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() async {
    m.app = AppState();
    await SearchDisclaimer.instance.markShown();
  });

  testWidgets('中文书目加载后只移动光标不会清空结果', (tester) async {
    final repo = _FakeLitRepo()
      ..browseChineseImpl = (() async => <LitHit>[
        _hit(
          source: GutenbergSource.id,
          id: 'zh-1',
          title: '紅樓夢',
          year: '1791',
        ),
      ]);

    await _pumpLitPage(tester, repo);
    await _openChineseCatalog(tester);
    expect(find.text('紅樓夢'), findsOneWidget);

    final field = tester.widget<TextField>(find.byType(TextField).first);
    field.controller!.selection = const TextSelection.collapsed(offset: 0);
    await tester.pump();

    expect(find.text('紅樓夢'), findsOneWidget);
    expect(find.text('中文书目暂无条目'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('中文目录正常返回空列表时显示普通空态而不是加载失败', (tester) async {
    final repo = _FakeLitRepo()
      ..browseChineseImpl = (() async => const <LitHit>[]);

    await _pumpLitPage(tester, repo);
    await _openChineseCatalog(tester);

    expect(find.text('中文书目暂无条目'), findsOneWidget);
    expect(find.text('中文书目加载失败'), findsNothing);
    expect(find.text('重新加载目录'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('中文目录已取回后本地文件检查失败仍保留书目', (tester) async {
    final repo = _FakeLitRepo()
      ..browseChineseImpl = (() async => <LitHit>[
        _hit(
          source: GutenbergSource.id,
          id: 'zh-2',
          title: '三國志演義',
          year: '1522',
        ),
      ])
      ..hasFileImpl = ((_) async => throw StateError('本地文件暂不可读'));

    await _pumpLitPage(tester, repo);
    await _openChineseCatalog(tester);

    expect(find.text('三國志演義'), findsOneWidget);
    expect(find.text('中文书目加载失败'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('流式阶段保持固定顺序，整轮结束后才应用当前排序', (tester) async {
    final repo = _FakeLitRepo()
      ..searchCompleter = Completer<_LitSearchResult>();
    final libgenHit = _hit(
      source: LibgenSource.id,
      id: 'slow',
      title: '慢源新书',
      year: '2024',
    );
    final gutenbergHit = _hit(
      source: GutenbergSource.id,
      id: 'fast',
      title: '快源旧书',
      year: '1920',
    );

    await _pumpLitPage(tester, repo);
    await tester.enterText(find.byType(TextField).first, '历史');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    expect(repo.onPartial, isNotNull);

    repo.onPartial!(GutenbergSource.id, <LitHit>[gutenbergHit], const []);
    await tester.pumpAndSettle();
    expect(find.text('快源旧书'), findsOneWidget);

    // 固定合并顺序是 Libgen 在古登堡之前；默认时间正序恰好相反。
    final streamingHits = <LitHit>[libgenHit, gutenbergHit];
    repo.onPartial!(LibgenSource.id, streamingHits, const []);
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text('慢源新书')).dy,
      lessThan(tester.getTopLeft(find.text('快源旧书')).dy),
    );

    repo.searchCompleter!.complete((
      hits: streamingHits,
      errors: const <String>[],
    ));
    await tester.pumpAndSettle();

    expect(
      tester.getTopLeft(find.text('快源旧书')).dy,
      lessThan(tester.getTopLeft(find.text('慢源新书')).dy),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('首次点击中文书目也先走统一搜索免责声明', (tester) async {
    addTearDown(() async {
      await SearchDisclaimer.instance.markShown();
    });
    SearchDisclaimer.instance.resetForTest();
    var browseCalls = 0;
    final repo = _FakeLitRepo()
      ..browseChineseImpl = (() async {
        browseCalls++;
        return const <LitHit>[];
      });

    await _pumpLitPage(tester, repo);
    await _openChineseCatalog(tester);

    expect(browseCalls, 0);
    expect(SearchDisclaimer.instance.shown, isTrue);
    expect(find.text('关于搜索结果'), findsOneWidget);
    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();
    expect(find.text('关于搜索结果'), findsNothing);
    expect(browseCalls, 1);
    expect(tester.takeException(), isNull);
  });
}
