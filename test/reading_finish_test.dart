import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/app_history.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/chapter_images.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/main.dart' as m;
import 'package:moyue_reader/ui/bookmarks_page.dart';
import 'package:moyue_reader/ui/history_page.dart';
import 'package:moyue_reader/ui/ios27/components.dart';
import 'package:moyue_reader/ui/ios27/icons.dart';
import 'package:moyue_reader/ui/reader_page.dart';

const book = Book(
  name: '测试书',
  bookUrl: 'one',
  sourceUrl: 'source',
  sourceName: '本地',
);
const bm = Bookmark(
  bookId: 'source|one',
  bookName: '测试书',
  sourceName: '本地',
  chapterIndex: 2,
  chapterName: '第三章',
  pageIndex: 7,
  createdAt: 123,
);
const mark = UnderlineMark(
  bookId: 'source|one',
  bookName: '测试书',
  chapterIndex: 2,
  chapterName: '第三章',
  lineIndex: 9,
  text: '这是一段划线',
  createdAt: 456,
  note: '原来的想法',
);

class _ColdShelf extends AppState {
  Completer<ShelfItem>? pending;
  int requests = 0;

  @override
  Future<ShelfItem> ensureToc(ShelfItem item) {
    requests++;
    return (pending ??= Completer<ShelfItem>()).future;
  }
}

class _Observer extends NavigatorObserver {
  final pushed = <MaterialPageRoute<void>>[];

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute != null && route is MaterialPageRoute<void>) {
      pushed.add(route);
    }
  }
}

Future<void> showPage(
  WidgetTester tester,
  Widget child, {
  double scale = 1,
  NavigatorObserver? observer,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(320, 600);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      navigatorObservers: [if (observer != null) observer],
      builder: (context, page) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: page!,
      ),
      home: child,
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  final shelf = _ColdShelf();
  final history = AppHistory.instance;
  setUpAll(() => m.app = shelf);
  setUp(() async {
    await history.resetForTest();
    shelf.pending = null;
    shelf.requests = 0;
    shelf.shelf
      ..clear()
      ..add(const ShelfItem(book: book, chapterCount: 3));
    await shelf.removeBookmark(bm);
    await shelf.removeUnderline(mark);
    await shelf.toggleBookmark(bm);
    await shelf.toggleUnderline(mark);
  });
  tearDown(() => history.resetForTest());

  test('切换不同类型的章节，只有含图的多段正文强制滚动', () {
    expect(ChapterImageLayout.of([]), ChapterImageLayout.text);
    expect(ChapterImageLayout.of(['正文']), ChapterImageLayout.text);
    expect(
      ChapterImageLayout.of([imageLine('3')]),
      ChapterImageLayout.imageOnly,
    );
    expect(
      ChapterImageLayout.of(['正文', imageLine('epub:1')]),
      ChapterImageLayout.mixed,
    );
    expect(ChapterImageLayout.of(['正文', '下一段']), ChapterImageLayout.text);
  });

  test('索引跟随增删、备注替换和重新读盘，查询副本不污染索引', () async {
    final dir = await Directory.systemTemp.createTemp('reading-state-');
    addTearDown(() => dir.delete(recursive: true));
    final state = AppState();
    await state.init(dir);
    expect(state.hasBookmark(book.id, 2, 7), isFalse);
    expect(state.underlineAt(book.id, 2, 9), isNull);
    await state.toggleBookmark(bm);
    await state.toggleUnderline(mark);
    state.underlinesOf(book.id, 2).clear();
    state.bookmarksOf(book.id).clear();
    expect(state.hasBookmark(book.id, 2, 7), isTrue);
    expect(state.hasUnderline(book.id, 2, 9), isTrue);
    expect(state.hasUnderline(book.id, 1, 9), isFalse);
    expect(state.bookmarksOf('other'), isEmpty);
    await state.updateBookmarkNote(bm, '新备注');
    await state.setUnderlineNote(mark, ' 新想法 ');
    expect(state.bookmarksOf(book.id).single.note, '新备注');
    expect(state.underlineAt(book.id, 2, 9)?.note, '新想法');
    final restored = AppState();
    expect(restored.underlinesOf(book.id, 2), isEmpty);
    expect(restored.bookmarksOf(book.id), isEmpty);
    await restored.init(dir);
    expect(restored.bookmarksOf(book.id).single.note, '新备注');
    expect(restored.underlinesOf(book.id, 2).single.note, '新想法');
    await restored.removeBookmark(bm);
    await restored.removeUnderline(mark);
    expect(restored.hasBookmark(book.id, 2, 7), isFalse);
    expect(restored.hasUnderline(book.id, 2, 9), isFalse);
    await state.toggleBookmark(bm);
    expect(await state.toggleUnderline(mark), isFalse);
    expect(state.bookmarksOf(book.id), isEmpty);
    expect(state.underlinesOf(book.id, 2), isEmpty);
  });

  test('删除历史后重新阅读，旧的撤销操作不能覆盖最新进度', () async {
    history.recordBook(book, kind: HistoryKind.novel, pageIndex: 3);
    final old = history.entries.single;
    await history.remove(old.id);
    history.restore(old);
    expect(history.entries.single.pageIndex, 3);
    await history.remove(old.id);
    history.recordBook(book, kind: HistoryKind.novel, pageIndex: 9);
    history.restore(old);
    expect(history.entries.single.pageIndex, 9);
  });

  for (final fromMark in [false, true]) {
    testWidgets('冷目录连点${fromMark ? "划线" : "书签"}只打开一次并保留原位置', (tester) async {
      final observer = _Observer();
      await showPage(tester, const BookmarksPage(), observer: observer);
      if (fromMark) {
        await tester.tap(find.text('划线'));
        await tester.pumpAndSettle();
      }
      final entry = find.text(fromMark ? mark.text : bm.chapterName);
      await tester.tap(entry);
      await tester.tap(entry);
      expect(shelf.requests, 1);
      expect(observer.pushed, isEmpty);
      shelf.pending!.complete(
        ShelfItem(
          book: book,
          chapters: List.generate(3, (i) => Chapter(name: '章$i', url: '$i')),
        ),
      );
      // 在路由首帧前核对传参，避免启动真实语音、网络和设备服务。
      await tester.idle();
      final page =
          observer.pushed.single.builder(tester.element(entry)) as ReaderPage;
      expect(page.item.chapters, hasLength(3));
      expect(page.startIndex, 2);
      expect(page.startPage, fromMark ? null : 7);
      expect(page.focusLine, fromMark ? 9 : null);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('目录缩短后提示用户，不误开别的章节', (tester) async {
    await showPage(tester, const BookmarksPage());
    await tester.tap(find.text('第三章'));
    shelf.pending!.complete(
      const ShelfItem(
        book: book,
        chapters: [Chapter(name: '第一章', url: 'a')],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('目录已变更'), findsOneWidget);
    expect(find.byType(ReaderPage), findsNothing);
  });

  testWidgets('320dp 大字号仍能选择想法，删除最后一条后保留选中项', (tester) async {
    await showPage(tester, const BookmarksPage(), scale: 1.6);
    await tester.ensureVisible(find.text('想法'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('想法'));
    await tester.pumpAndSettle();
    await tester.longPress(find.text(mark.text));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除划线'));
    await tester.pumpAndSettle();
    expect(find.text('还没有想法'), findsOneWidget);
    final last = tester.widgetList<IosPill>(find.byType(IosPill)).last;
    expect(last.active, isTrue);
    expect(last.count, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('编辑备注时键盘避让，保存后界面刷新', (tester) async {
    await showPage(tester, const BookmarksPage());
    await tester.longPress(find.text('第三章'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('编辑备注'));
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 260);
    await tester.enterText(find.byType(TextFormField), ' 新的备注 ');
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('保存'));
    await tester.pumpAndSettle();
    expect(tester.getBottomRight(find.text('保存')).dy, lessThanOrEqualTo(340));
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('新的备注'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('历史和书签共用计数筛选，窄屏大字号能切到空分类', (tester) async {
    history.recordBook(book, kind: HistoryKind.novel, chapterCount: 3);
    await showPage(tester, const HistoryPage(), scale: 1.6);
    expect(tester.widgetList<IosPill>(find.byType(IosPill)).first.count, 1);
    await tester.ensureVisible(find.text('漫画'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('漫画'));
    await tester.pumpAndSettle();
    expect(find.text('还没有漫画记录'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('历史删除的撤销提示 3 秒后自动消失', (tester) async {
    history.recordBook(book, kind: HistoryKind.novel, chapterCount: 3);
    await showPage(tester, const HistoryPage());

    await tester.tap(find.byIcon(IosIcons.delete_outline_rounded));
    await tester.pumpAndSettle();
    final snack = tester.widget<SnackBar>(find.byType(SnackBar));
    expect(snack.duration, const Duration(seconds: 3));
    expect(snack.persist, isFalse);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('历史普通提示 3 秒后自动消失', (tester) async {
    history.restore(
      const HistoryEntry(
        id: 'audio:missing',
        kind: HistoryKind.audio,
        title: '缺失听书记录',
        updatedAt: 1,
      ),
    );
    await showPage(tester, const HistoryPage());

    await tester.tap(find.text('缺失听书记录'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final snack = tester.widget<SnackBar>(find.byType(SnackBar));
    expect(snack.duration, const Duration(seconds: 3));
    expect(snack.persist, isFalse);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
  });
}
