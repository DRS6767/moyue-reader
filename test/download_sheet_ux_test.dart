import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/export_format.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/offline.dart';
import 'package:moyue_reader/main.dart' as m;
import 'package:moyue_reader/ui/download_sheet.dart';

class _FakeAppState extends AppState {
  Set<int> cached = <int>{};
  Object? exportError;
  File exportFile = File('share-test.txt');

  /// 每次预检实际传入的 `only`（null = 整本）。用来证明分享不再扫全书。
  List<List<int>?> onlyCalls = <List<int>?>[];
  List<List<int>> exportCalls = <List<int>>[];

  /// 预检里会列目录的次数：不带 `only`，或目标超过 32 章才走全库扫描。
  int get dirScanCalls =>
      onlyCalls.where((c) => c == null || c.length > 32).length;

  @override
  Future<ShelfItem> ensureToc(ShelfItem item) async => item;

  @override
  Future<Set<int>> cachedIndexSet(ShelfItem item, {List<int>? only}) async {
    onlyCalls.add(only == null ? null : [...only]);
    if (only == null) return {...cached};
    return {
      for (final i in only)
        if (cached.contains(i)) i,
    };
  }

  @override
  Future<File> exportChapters(
    ShelfItem item,
    List<int> indexes, {
    ExportFormat format = ExportFormat.txt,
  }) async {
    exportCalls.add([...indexes]);
    if (exportError != null) throw exportError!;
    return exportFile;
  }
}

class _FakeOffline extends OfflineCenter {
  bool isRunning = false;
  Object? downloadError;
  OfflineProgress? progressValue;
  int downloadCalls = 0;
  List<List<int>> downloadRequests = <List<int>>[];

  @override
  bool get running => isRunning;

  @override
  OfflineProgress? get progress => progressValue;

  @override
  Future<File?> downloadChapters(
    ShelfItem item, {
    required List<int> indexes,
    bool audio = false,
    ExportFormat? exportFormat,
    List<int>? exportIndexes,
  }) async {
    downloadCalls++;
    downloadRequests.add([...indexes]..sort());
    if (downloadError != null) throw downloadError!;
    return File('download-test.txt');
  }

  @override
  Future<File?> retryChapters(
    ShelfItem item, {
    required List<int> indexes,
    bool audio = false,
    ExportFormat? exportFormat,
    List<int>? exportIndexes,
  }) async {
    if (downloadError != null) throw downloadError!;
    return File('retry-test.txt');
  }
}

late _FakeAppState _fakeApp;
late _FakeOffline _fakeOffline;

ShelfItem _testItem() => ShelfItem(
  book: const Book(
    name: '测试长书名',
    author: '测试作者',
    bookUrl: 'https://example.com/book/1',
    sourceUrl: 'https://example.com',
    sourceName: '测试书源',
  ),
  chapters: const [
    Chapter(name: '第一章 开始', url: 'u1'),
    Chapter(name: '第二章 变化', url: 'u2'),
    Chapter(name: '第三章 结尾', url: 'u3'),
  ],
  chapterCount: 3,
  chapterIndex: 0,
);

Future<void> _openDownloadSheet(
  WidgetTester tester, {
  double textScale = 1,
}) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);

  final item = _testItem();
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child ?? const SizedBox.shrink(),
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: FilledButton(
              onPressed: () => showBookIo(context, item),
              child: const Text('打开下载弹层'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开下载弹层'));
  await tester.pumpAndSettle();
}

Future<void> _openShareOnlySheet(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);

  final item = _testItem();
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: FilledButton(
              onPressed: () async {
                await showDownloadSheet(
                  context,
                  item: item,
                  range: const DownloadRange(
                    from: 0,
                    to: 0,
                    indexes: [0],
                    label: '《测试长书名》· 第一章 开始',
                  ),
                  allowAudioToggle: false,
                  allowShare: false,
                  shareTargets: const [0],
                );
              },
              child: const Text('打开分享弹层'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开分享弹层'));
  await tester.pumpAndSettle();
}

Future<void> _openDirectShare(WidgetTester tester, {List<int>? indexes}) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);

  final item = _testItem();
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: FilledButton(
              onPressed: () async => shareBook(context, item, indexes: indexes),
              child: const Text('直接分享'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('直接分享'));
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('moyue/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUpAll(() {
    _fakeApp = _FakeAppState();
    _fakeOffline = _FakeOffline();
    m.app = _fakeApp;
    m.offline = _fakeOffline;
  });

  setUp(() {
    _fakeApp.cached = <int>{};
    _fakeApp.exportError = null;
    _fakeApp.onlyCalls = <List<int>?>[];
    _fakeApp.exportCalls = <List<int>>[];
    _fakeOffline.isRunning = false;
    _fakeOffline.downloadError = null;
    _fakeOffline.progressValue = null;
    _fakeOffline.downloadCalls = 0;
    _fakeOffline.downloadRequests = <List<int>>[];
    messenger.setMockMethodCallHandler(channel, null);
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  for (final scale in [1.0, 1.6, 2.0]) {
    testWidgets('360dp 手机 ${scale}x 字体下切换 EPUB / HTML 不溢出', (tester) async {
      await _openDownloadSheet(tester, textScale: scale);

      final epub = find.text('EPUB');
      await tester.ensureVisible(epub);
      await tester.pumpAndSettle();
      await tester.tap(epub);
      await tester.pumpAndSettle();
      expect(find.text(ExportFormat.epub.hint), findsOneWidget);
      expect(tester.takeException(), isNull);

      final html = find.text('HTML');
      await tester.ensureVisible(html);
      await tester.pumpAndSettle();
      await tester.tap(html);
      await tester.pumpAndSettle();
      expect(find.text(ExportFormat.html.hint), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('已有下载任务时打开弹层就显示面板内提示，主按钮不可误点', (tester) async {
    _fakeOffline.isRunning = true;
    await _openDownloadSheet(tester);

    expect(find.text('已经有一个下载任务在跑，等它完成再继续'), findsOneWidget);
    expect(find.text('查看下载任务'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    final start = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '开始下载（3 章）'),
    );
    expect(start.onPressed, isNull);
  });

  testWidgets('后台任务在弹层打开后才启动，也能立刻显示占用和查看入口', (tester) async {
    await _openDownloadSheet(tester);
    expect(find.text('已经有一个下载任务在跑，等它完成再继续'), findsNothing);

    _fakeOffline.isRunning = true;
    _fakeOffline.notifyListeners();
    await tester.pump();

    expect(find.text('已经有一个下载任务在跑，等它完成再继续'), findsOneWidget);
    expect(find.text('查看下载任务'), findsOneWidget);
  });

  testWidgets('点击查看下载任务会关闭弹层并进入任务页', (tester) async {
    _fakeOffline.isRunning = true;
    await _openDownloadSheet(tester);
    await tester.tap(find.text('查看下载任务'));
    await tester.pumpAndSettle();

    expect(find.text('开始下载（3 章）'), findsNothing);
    expect(find.text('下载任务'), findsWidgets);
  });

  testWidgets('下载异常在弹层内显示，不用会被遮住的 SnackBar', (tester) async {
    _fakeOffline.downloadError = StateError('网络断开');
    await _openDownloadSheet(tester);

    await tester.tap(find.text('开始下载（3 章）'));
    await tester.pumpAndSettle();

    expect(find.textContaining('下载失败：'), findsOneWidget);
    expect(find.textContaining('网络断开'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('重试失败章节仍失败时在弹层内显示原因', (tester) async {
    _fakeOffline.progressValue = const OfflineProgress(
      title: '测试长书名',
      chapter: 3,
      chapters: 3,
      doneInChapter: 0,
      totalInChapter: 0,
      phase: '完成',
      finished: true,
      failedIndexes: [1],
    );
    await _openDownloadSheet(tester);

    await tester.tap(find.text('开始下载（3 章）'));
    await tester.pumpAndSettle();
    final retry = find.text('重试失败章节（1 章）');
    expect(retry, findsOneWidget);

    _fakeOffline.downloadError = StateError('写入失败');
    await tester.ensureVisible(retry);
    await tester.tap(retry);
    await tester.pumpAndSettle();

    expect(find.textContaining('重试失败：'), findsOneWidget);
    expect(find.textContaining('写入失败'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('分享补齐下载抛错时在弹层内显示原因', (tester) async {
    _fakeOffline.downloadError = Exception('连接超时');
    await _openDownloadSheet(tester);

    await tester.tap(find.text('分享本章'));
    await tester.pumpAndSettle();

    expect(find.textContaining('分享失败：'), findsOneWidget);
    expect(find.textContaining('连接超时'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('没有能接收文件的应用时在弹层内显示原因', (tester) async {
    _fakeApp.cached = {0, 1, 2};
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'shareFile') return false;
      return null;
    });
    await _openDownloadSheet(tester);

    await tester.tap(find.text('分享本章'));
    await tester.pumpAndSettle();

    expect(find.text('没有找到可以接收文件的应用'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('分享补缺失败后仍明确提供重试下载并分享', (tester) async {
    _fakeOffline.downloadError = StateError('连接超时');
    final sharedPaths = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'shareFile') {
        sharedPaths.add((call.arguments as Map)['path'] as String);
        return true;
      }
      return null;
    });

    await _openShareOnlySheet(tester);

    expect(find.text('下载失败：连接超时'), findsOneWidget);
    expect(find.text('重试下载并分享（1 章）'), findsOneWidget);

    _fakeOffline.downloadError = null;
    _fakeApp.cached = {0};
    await tester.tap(find.text('重试下载并分享（1 章）'));
    await tester.pumpAndSettle();

    expect(_fakeOffline.downloadCalls, 2);
    expect(_fakeOffline.downloadRequests, [
      [0],
      [0],
    ]);
    expect(sharedPaths, ['download-test.txt']);
    expect(find.text('已下载 1/1 章'), findsOneWidget);
  });

  testWidgets('已下载书籍直接分享时导出失败会给出页面提示', (tester) async {
    _fakeApp.cached = {0, 1, 2};
    _fakeApp.exportError = StateError('磁盘已满');
    await _openDirectShare(tester);

    await tester.tap(find.text('导出并分享'));
    await tester.pumpAndSettle();

    expect(find.text('分享失败：磁盘已满'), findsOneWidget);
  });

  testWidgets('单章分享的预检只查选中的那一章，不扫全书', (tester) async {
    _fakeApp.cached = {1};
    await _openDirectShare(tester, indexes: const [1]);

    // 格式弹层已经出来：到这里预检只发生过一次，范围就是选中的那一章
    expect(_fakeApp.onlyCalls, [
      [1],
    ]);
    expect(_fakeApp.dirScanCalls, 0);

    await tester.tap(find.text('导出并分享'));
    await tester.pumpAndSettle();
    expect(_fakeApp.exportCalls, [
      [1],
    ]);
    // 导出、调起分享都不再触发第二次预检
    expect(_fakeApp.onlyCalls, [
      [1],
    ]);
  });

  testWidgets('整本分享的预检范围是全部章节，已缓存时直接导出', (tester) async {
    _fakeApp.cached = {0, 1, 2};
    await _openDirectShare(tester);

    expect(_fakeApp.onlyCalls, [
      [0, 1, 2],
    ]);
    expect(_fakeApp.dirScanCalls, 0);

    await tester.tap(find.text('导出并分享'));
    await tester.pumpAndSettle();
    expect(_fakeApp.exportCalls, [
      [0, 1, 2],
    ]);
  });

  testWidgets('下载面板里「分享本章」的预检只查当前章', (tester) async {
    _fakeApp.cached = {0};
    final sharedPaths = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'shareFile') {
        sharedPaths.add((call.arguments as Map)['path'] as String);
        return true;
      }
      return null;
    });
    await _openDownloadSheet(tester);

    await tester.tap(find.text('分享本章'));
    await tester.pumpAndSettle();

    // 面板的「已下载 x/y 章」仍按全书统计；分享自己的预检缩到当前这一章
    expect(_fakeApp.onlyCalls, [
      null,
      [0],
    ]);
    expect(_fakeApp.exportCalls, [
      [0],
    ]);
    expect(sharedPaths, ['share-test.txt']);
  });

  testWidgets('普通下载弹层的「已下载 x/y 章」仍按全书统计', (tester) async {
    _fakeApp.cached = {0, 1, 2};
    await _openDownloadSheet(tester);

    expect(_fakeApp.onlyCalls, [null]);
    expect(find.text('已下载 3/3 章'), findsWidgets);
  });

  testWidgets('要分享的章节下标越界时不导出、不抛错', (tester) async {
    _fakeApp.cached = {0, 1, 2};
    var shared = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'shareFile') shared++;
      return true;
    });

    await _openDirectShare(tester, indexes: const [7, -1]);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('要分享的章节不存在'), findsOneWidget);
    expect(_fakeApp.exportCalls, isEmpty);
    expect(shared, 0);
    expect(find.text('导出并分享'), findsNothing);
  });

  testWidgets('只传一个越界下标同样不抛错（旧版在这里 RangeError）', (tester) async {
    _fakeApp.cached = {0, 1, 2};
    await _openDirectShare(tester, indexes: const [7]);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('要分享的章节不存在'), findsOneWidget);
    expect(_fakeApp.onlyCalls, isEmpty);
    expect(find.text('下载并分享'), findsNothing);
  });

  testWidgets('分享下标里夹着越界值时只导出有效的那几章', (tester) async {
    _fakeApp.cached = {1};
    await _openDirectShare(tester, indexes: const [1, 9]);

    expect(_fakeApp.onlyCalls, [
      [1],
    ]);
    await tester.tap(find.text('导出并分享'));
    await tester.pumpAndSettle();
    expect(_fakeApp.exportCalls, [
      [1],
    ]);
  });
}
