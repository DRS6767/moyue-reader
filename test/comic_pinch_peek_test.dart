/// 批 82：漫画双指捏合临时放大（松手回弹还原）。
///
/// 需求：看漫画时双指捏合放大看细节，松手自动回到原适配比例/位置；
/// 同时不能破坏翻页（PageView）/条漫滑动（ListView），单指手势不能被抢。
/// 这里用真实双指指针事件验证：捏合时 Transform 放大 + 平移，
/// 锁住翻页/滚动；松手 180ms 回弹到 1× / 原点；之后单指横滑/纵滑照旧。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/main.dart' as m;
import 'package:moyue_reader/manga/upscale_prefs.dart';
import 'package:moyue_reader/ui/comic_page.dart';
import 'package:moyue_reader/ui/glass/glass_components.dart';

const _tinyPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';

class _TestAppState extends AppState {
  List<File>? cached;
  int cachedIndex = -1;

  @override
  Future<List<File>?> readCachedImages(ShelfItem item, int index) async =>
      index == cachedIndex && cached != null
      ? cached
      : super.readCachedImages(item, index);
}

Matrix4 _pinchMatrix(WidgetTester tester) {
  final t = tester.widget<Transform>(
    find.byKey(const ValueKey('comic-pinch-transform')).first,
  );
  return t.transform.clone();
}

double _scaleOf(Matrix4 m) => m.getMaxScaleOnAxis();

double _txOf(Matrix4 m) => m.entry(0, 3);
double _tyOf(Matrix4 m) => m.entry(1, 3);

void main() {
  late Directory dir;
  late _TestAppState state;
  late Book book;
  late ShelfItem item;

  setUpAll(() async {
    // `m.app` 是 late final，整个 isolate 只能赋一次；AppState 复用，
    // 每个用例只换一份新的 ShelfItem 和 comicMode。
    dir = await Directory.systemTemp.createTemp('moyue_comic_pinch_');
    state = _TestAppState();
    await state.init(dir);
    await state.prepareComicCache();
    m.app = state;

    final png = base64Decode(_tinyPngBase64);
    book = const Book(
      name: '测试漫画',
      bookUrl: 'manga:qq:1',
      sourceUrl: 'https://ac.qq.com',
      sourceName: '腾讯漫画',
      mediaType: MediaKind.comic,
    );
    final seed = ShelfItem(
      book: book,
      chapters: const [Chapter(name: '第1话', url: 'manga:qq:1:c0')],
      chapterIndex: 0,
      pageIndex: 0,
      updatedAt: 1,
    );
    await state.writeCachedImages(seed, 0, [png, png, png, png]);
    state.cached = await state.readCachedImages(seed, 0);
    state.cachedIndex = 0;
    expect(state.cached?.length, 4);
  });

  setUp(() {
    state.settings.comicMode = 0;
    item = ShelfItem(
      book: book,
      chapters: const [Chapter(name: '第1话', url: 'manga:qq:1:c0')],
      chapterIndex: 0,
      pageIndex: 0,
      updatedAt: 1,
    );
    state.shelf
      ..clear()
      ..add(item);
  });

  tearDownAll(() async {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
  });
  Future<void> pumpComic(WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: ComicPage(item: item)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  Future<void> disposeComic(WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pump();
    // 把退出时 260ms 合并落盘定时器跑完，别留给测试框架报 pending timer。
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('单页模式：双指捏合临时放大 → 松手回弹还原 → 单指横滑仍能翻页', (tester) async {
    state.settings.comicMode = 1;
    await pumpComic(tester);

    expect(find.byType(PageView), findsOneWidget);
    expect(
      _scaleOf(_pinchMatrix(tester)),
      closeTo(1.0, 0.001),
      reason: '默认适配态应为 1×',
    );

    final center = const Offset(200, 400);
    final g1 = await tester.startGesture(
      center + const Offset(-20, 0),
      pointer: 11,
    );
    final g2 = await tester.startGesture(
      center + const Offset(20, 0),
      pointer: 12,
    );
    await tester.pump();

    // 两指从相距 40 拉到 120：放大 3×。
    await g1.moveTo(center + const Offset(-60, 0));
    await g2.moveTo(center + const Offset(60, 0));
    await tester.pump();
    var m = _pinchMatrix(tester);
    expect(_scaleOf(m), closeTo(3.0, 0.05), reason: '双指张开应临时放大（40→120 = 3×）');

    // 两指同时向右平移 100：焦点跟着走，画面跟着平移但不翻页。
    await g1.moveTo(center + const Offset(40, 0));
    await g2.moveTo(center + const Offset(160, 0));
    await tester.pump();
    m = _pinchMatrix(tester);
    expect(_scaleOf(m), closeTo(3.0, 0.05), reason: '平行移动不改变比例');
    expect(_txOf(m), isNot(closeTo(-400, 1)), reason: '基准焦点平移后画面应跟着平移（tx 应变化）');
    final pv = tester.widget<PageView>(find.byType(PageView));
    expect(
      pv.controller!.page ?? 0,
      closeTo(0, 0.001),
      reason: '捏合期间双指横移不能把页翻走（滚动已锁）',
    );

    // 松手：先出现回弹中间态，180ms 后完全回到 1× / 原点。
    await g1.up();
    await g2.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final mid = _scaleOf(_pinchMatrix(tester));
    expect(mid, greaterThan(1.0), reason: '松手瞬间正在回弹，不应瞬跳');
    expect(mid, lessThan(3.0), reason: '回弹应已经开始收敛');
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    m = _pinchMatrix(tester);
    expect(_scaleOf(m), closeTo(1.0, 0.001), reason: '松手后应还原到适配比例 1×');
    expect(_txOf(m), closeTo(0, 0.01));
    expect(_tyOf(m), closeTo(0, 0.01));

    // 回弹后单指横滑照常翻到下一页。
    await tester.fling(find.byType(PageView), const Offset(-320, 0), 1200);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    final pv2 = tester.widget<PageView>(find.byType(PageView));
    expect(
      pv2.controller!.page,
      closeTo(1, 0.05),
      reason: '临时放大结束后，单指横滑翻页必须照旧可用',
    );

    await disposeComic(tester);
  });

  testWidgets('条漫模式：捏合放大期间锁滚动，松手回弹后单指纵滑照旧', (tester) async {
    state.settings.comicMode = 0;
    await pumpComic(tester);

    expect(find.byType(ListView), findsWidgets);
    final listFinder = find.byType(ListView).first;
    final listCtrl = tester.widget<ListView>(listFinder).controller!;
    expect(listCtrl.offset, 0);

    final center = const Offset(200, 400);
    final g1 = await tester.startGesture(
      center + const Offset(-20, 0),
      pointer: 21,
    );
    final g2 = await tester.startGesture(
      center + const Offset(20, 0),
      pointer: 22,
    );
    await tester.pump();
    await g1.moveTo(center + const Offset(-60, 0));
    await g2.moveTo(center + const Offset(60, 0));
    await tester.pump();
    expect(
      _scaleOf(_pinchMatrix(tester)),
      closeTo(3.0, 0.05),
      reason: '条漫模式同样支持双指临时放大',
    );

    // 两指一起上移 150：画面跟着焦点上移，但列表不能滚。
    await g1.moveTo(center + const Offset(-60, -150));
    await g2.moveTo(center + const Offset(60, -150));
    await tester.pump();
    expect(listCtrl.offset, 0, reason: '捏合期间必须锁住 ListView 滚动，不能一边放大一边滚屏');
    final m = _pinchMatrix(tester);
    expect(_scaleOf(m), closeTo(3.0, 0.05));
    expect(_tyOf(m), isNot(closeTo(-800, 1)), reason: '焦点上移，画面应跟着上移');

    await g1.up();
    await g2.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 260));
    expect(
      _scaleOf(_pinchMatrix(tester)),
      closeTo(1.0, 0.001),
      reason: '条漫松手也要回弹还原到 1×',
    );
    expect(listCtrl.offset, 0);

    // 回弹后单指上滑照常滚动条漫。
    await tester.drag(listFinder, const Offset(0, -300));
    await tester.pump();
    expect(listCtrl.offset, greaterThan(0), reason: '临时放大结束后，条漫单指上下滑动必须照旧可用');

    await disposeComic(tester);
  });

  testWidgets('高清放大首次开启的说明显示在样式弹层内', (tester) async {
    state.settings.comicMode = 0;
    mangaUpscalePrefs.debugSet(enabled: false, noticeSeen: false);
    addTearDown(
      () => mangaUpscalePrefs.debugSet(enabled: false, noticeSeen: false),
    );
    await pumpComic(tester);

    await tester.tapAt(const Offset(200, 400));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('条漫'));
    await tester.pumpAndSettle();
    expect(find.text('阅读方式'), findsOneWidget);

    final row = find
        .ancestor(of: find.text('高清放大'), matching: find.byType(Row))
        .first;
    final toggle = find.descendant(of: row, matching: find.byType(GlassToggle));
    expect(toggle, findsOneWidget);
    await tester.tap(toggle);
    await tester.pumpAndSettle();

    expect(
      find.text('已开启高清放大，首次处理会稍慢，之后不会重复处理'),
      findsOneWidget,
      reason: '弹层盖住底层 SnackBar，首次说明必须出现在弹层内',
    );
    expect(find.byType(SnackBar), findsNothing);

    await disposeComic(tester);
  });
  testWidgets('旧的双击常驻缩放不回归：双击进入 InteractiveViewer，再双击退出', (tester) async {
    state.settings.comicMode = 1;
    await pumpComic(tester);

    final center = const Offset(200, 400);
    await tester.tapAt(center);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(center);
    await tester.pump(const Duration(milliseconds: 200));

    expect(
      find.byType(InteractiveViewer),
      findsOneWidget,
      reason: '双击仍应进入原来的常驻缩放态',
    );
    expect(
      find.byKey(const ValueKey('comic-pinch-transform')),
      findsNothing,
      reason: '常驻缩放态下临时捏合层应让位，避免双重缩放',
    );

    await tester.tapAt(center);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(center);
    await tester.pump(const Duration(milliseconds: 200));
    expect(
      find.byType(InteractiveViewer),
      findsNothing,
      reason: '再双击退出缩放态回到适配态',
    );
    expect(find.byKey(const ValueKey('comic-pinch-transform')), findsOneWidget);

    await disposeComic(tester);
  });
}
