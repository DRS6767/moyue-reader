import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/theme.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/main.dart' as m;
import 'package:moyue_reader/shelf/shelf_view.dart';
import 'package:moyue_reader/ui/shelf_page.dart';

ShelfItem _book(int id, {int page = 0, int fresh = 0, bool comic = false}) =>
    ShelfItem(
      book: Book(
        name: '书$id',
        bookUrl: 'local://$id',
        sourceUrl: 'local',
        sourceName: '本地',
        mediaType: comic ? MediaKind.comic : MediaKind.novel,
      ),
      chapterCount: 20,
      pageIndex: page,
      freshAt: fresh,
      updatedAt: id,
      addedAt: id,
    );

void main() {
  final state = AppState();
  setUpAll(() => m.app = state);
  setUp(() {
    state.shelf
      ..clear()
      ..addAll([
        _book(1, page: 3),
        _book(2, fresh: 25, comic: true).copyWith(chapterIndex: 10),
        _book(3),
        _book(4),
      ]);
  });

  test('在读和未开读区分新入架、旧版无加入时间和第一章的阅读进度', () {
    final books = [
      ...state.shelf,
      _book(5).copyWith(addedAt: 0),
      _book(6).copyWith(scrollOffset: 15),
    ];
    List<String> titles(ReadingQueue queue) =>
        queue.select(books).map((e) => e.book.name).toList();
    expect(titles(ReadingQueue.recent), ['书6', '书5', '书2', '书1']);
    expect(titles(ReadingQueue.waiting), ['书4', '书3']);
    expect(titles(ReadingQueue.fresh), ['书2']);
    expect(books.first.book.name, '书1');
    books[1] = books[1].copyWith(chapterIndex: 19);
    expect(titles(ReadingQueue.fresh), isEmpty);
  });

  for (final dark in [false, true]) {
    testWidgets('手机阅读清单跨分类、三栏切换、刷新和返回，深色 $dark', (tester) async {
      tester.view.physicalSize = const Size(780, 1688);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      AppColors.setDark(dark);
      addTearDown(() => AppColors.setDark(false));
      state.shelfListMode = dark;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.build(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(dark ? 1.35 : 1)),
            child: child!,
          ),
          home: const Scaffold(body: ShelfPage()),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(String label) async {
        await tester.tap(find.text(label).hitTestable().first);
        await tester.pumpAndSettle();
      }

      expect(find.text('继续阅读'), findsOneWidget);
      await tap('阅读清单');
      expect(find.text('共 2 本'), findsOneWidget);
      await tap('有更新');
      expect(find.text('共 1 本'), findsOneWidget);
      await tap('检查更新');
      expect(find.text('本地书籍无需检查更新'), findsOneWidget);
      state.shelf[1] = state.shelf[1].copyWith(chapterIndex: 19);
      state.flushShelfCheckNotices();
      await tester.pumpAndSettle();
      expect(find.text('暂时没有新章节'), findsOneWidget);
      await tap('未开读');
      expect(find.text('共 2 本'), findsOneWidget);
      await tap('最近在读');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('阅读清单'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
