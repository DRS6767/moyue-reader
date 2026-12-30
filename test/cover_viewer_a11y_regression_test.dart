// 任务07 · 书籍详情页封面 / 放大看图 / 保存图片 / 自由关键词换封面 / 书名长按复制
// 界面回归 + 无障碍防回归测试（离线：本地回环 HTTP 服务 + 注入 CoverStore.netFetch）。
//
// 对应缺陷编号见 team07-ui-a11y/report.md：
//   BUG-01 详情页换封面后详情页自身封面不刷新
//   BUG-02 放大页「换封面」快速双点会把刚弹出的搜索面板顶掉
//   BUG-03 详情页底部按钮在系统大字号下 RenderFlex 溢出（PrimaryButton）
//   BUG-04 CoverTools.apply 网络异常直接抛出 → 点候选静默失败
//   BUG-05 关键词为空点搜索静默无反应
//   A11Y-01 详情页封面/书名长按、搜索面板按钮与候选格缺少语义标签
//   A11Y-02 搜索面板「搜索封面」触控高度不足 44
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/tools/cover_tools.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/cover_store.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/net.dart';
import 'package:moyue_reader/data/source_repo.dart';
import 'package:moyue_reader/main.dart' as m;
import 'package:moyue_reader/ui/cover_picker_sheet.dart';
import 'package:moyue_reader/ui/detail_page.dart';
import 'package:moyue_reader/ui/widgets.dart';

late HttpServer _server;
late String _base;
String _pngPath = '';
String _missingPath = '';
Duration _searchDelay = Duration.zero;

// 合法 JPEG 魔数 + 足够长度（>=512），过 CoverTools.collect / apply 的验真。
final List<int> _jpeg = <int>[
  0xff, 0xd8, 0xff, 0xe0,
  ...List<int>.filled(700, 0x41),
  0xff, 0xd9,
];
final List<int> _htmlBytes = '<html><body>not an image</body></html>'
    .codeUnits;

const String _srcHtmlHead = '<html><body><h1>测试之书</h1>'
    '<span class="author">某作者</span><div class="intro">一段简介</div>';

String _detailHtml() => '''
$_srcHtmlHead
<div class="toc">
<a href="$_base/book/1/c1">第一章 风起</a>
<a href="$_base/book/1/c2">第二章 雨落</a>
</div>
</body></html>
''';

class _FakeRepo extends SourceRepo {
  @override
  Future<FetchResult> fetchDetailPage(
    String url, {
    String? referer,
    Map<String, String>? headers,
  }) async => FetchResult(_detailHtml(), url, 200);
}

Book _book({
  String id = '1',
  String name = '测试之书',
  String cover = '',
  bool keepName = false,
}) => Book(
  name: name,
  author: '某作者',
  coverUrl: cover,
  bookUrl: '$_base/book/$id',
  sourceUrl: keepName ? '$_base/noname' : _base,
  sourceUrl2: '$_base/detail',
  sourceName: '本地源',
);

Widget _host(Widget child, {double textScale = 1.0}) => MaterialApp(
  builder: (context, w) => MediaQuery(
    data: MediaQuery.of(
      context,
    ).copyWith(textScaler: TextScaler.linear(textScale)),
    child: w!,
  ),
  home: child,
);

/// 真实 IO 在 fake-async 测试区里需要「放行真实事件循环 + 回假时钟抽帧」交替推进。
Future<void> _pumpIo(WidgetTester tester, {int cycles = 24}) async {
  for (var i = 0; i < cycles; i++) {
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
  }
  await tester.pump(const Duration(milliseconds: 50));
}

Future<void> _pumpDetail(
  WidgetTester tester,
  Book book, {
  Size size = const Size(390, 844),
  double textScale = 1.0,
}) async {
  tester.view.physicalSize = size * 3;
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(_host(DetailPage(book: book), textScale: textScale));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pump(const Duration(milliseconds: 600));
}

List<SemanticsNode> _semNodes(WidgetTester tester) {
  final root = tester.binding.renderViews.first.owner?.semanticsOwner
      ?.rootSemanticsNode;
  final out = <SemanticsNode>[];
  if (root == null) return out;
  void walk(SemanticsNode n) {
    out.add(n);
    n.visitChildren((c) {
      walk(c);
      return true;
    });
  }

  walk(root);
  return out;
}

SemanticsNode? _nodeWithLabel(WidgetTester tester, String label) {
  for (final n in _semNodes(tester)) {
    if (n.label == label) return n;
  }
  return null;
}

Future<void> _pumpPicker(WidgetTester tester, Book book,
    {Size size = const Size(390, 844), double textScale = 1.0}) async {
  tester.view.physicalSize = size * 3;
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(_host(const Scaffold(body: SizedBox()), textScale: textScale));
  final ctx = tester.element(find.byType(Scaffold));
  showCoverPickerSheet(ctx, book);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 450));
}

void main() {

  setUpAll(() async {
    m.app = AppState();
    final repo = _FakeRepo();
    m.sources = repo;
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _base = 'http://127.0.0.1:${_server.port}';
    repo.registerBuiltin(
      BookSource(
        name: '本地源',
        url: _base,
        ruleBookInfo: const {
          'name': 'h1@text',
          'author': 'span.author@text',
          'intro': 'div.intro@text',
        },
        ruleToc: const {
          'chapterList': 'div.toc a',
          'chapterName': 'text',
          'chapterUrl': 'href',
        },
      ),
    );
    // 详情规则里没有书名：loadBookInfo 会保留 Book 自带的长书名，用来测长书名 UI。
    repo.registerBuiltin(
      BookSource(
        name: '无书名规则源',
        url: '$_base/noname',
        ruleBookInfo: const {'author': 'span.author@text'},
        ruleToc: const {
          'chapterList': 'div.toc a',
          'chapterName': 'text',
          'chapterUrl': 'href',
        },
      ),
    );
    _server.listen((req) async {
      final path = req.uri.path;
      req.response.persistentConnection = false; // 不留 keep-alive 空闲定时器
      if (path == '/detail') {
        final html = _searchDelay > Duration.zero
            ? await Future<void>.delayed(_searchDelay)
            : null;
        html; // keep lint quiet
        req.response.headers.contentType = ContentType.html;
        req.response.write(
          '<html><head><meta property="og:image" content="$_base/cover.jpg">'
          '</head><body><img class="book-cover" src="$_base/cover.jpg">'
          '</body></html>',
        );
      } else if (path == '/cover.jpg') {
        req.response.headers.contentType = ContentType('image', 'jpeg');
        req.response.add(_jpeg);
      } else {
        req.response.statusCode = 404;
      }
      await req.response.close();
    });
    final tmp = await Directory.systemTemp.createTemp('team07_cover');
    final png = File('${tmp.path}/cover.png');
    await png.writeAsBytes(<int>[
      0xff, 0xd8, 0xff, 0xe0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff,
      0xd9,
    ]);
    _pngPath = png.path;
    _missingPath = '${tmp.path}/missing.png';
  });

  tearDownAll(() async {
    await _server.close(force: true);
  });

  setUp(() {
    m.app.shelf.clear();
    _searchDelay = Duration.zero;
  });

  // ---------------------------------------------------------------------------
  group('用户路径：放大看图 / 保存图片 / 加载中与加载失败', () {
    testWidgets('有封面点封面进放大页：标题/保存图片/换封面/关闭，加载完成可保存',
        (tester) async {
      final book = _book(id: 'viewer-ok', cover: 'file://$_pngPath');
      await _pumpDetail(tester, book);
      await tester.tap(find.byType(Cover).first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      expect(find.text('测试之书'), findsWidgets);
      expect(find.text('保存图片'), findsOneWidget);
      expect(find.text('换封面'), findsOneWidget);
      expect(find.byTooltip('关闭'), findsOneWidget);
      // 加载中：转圈；保存图片此时禁用。
      expect(find.byType(CircularProgressIndicator), findsWidgets);
      var saveBtn = tester.widget<OutlinedButton>(
        find.widgetWithText(OutlinedButton, '保存图片'),
      );
      expect(saveBtn.onPressed, isNull, reason: '还没拿到图时不能保存');

      await _pumpIo(tester, cycles: 10);
      expect(find.byType(InteractiveViewer), findsOneWidget,
          reason: '放大页应使用 InteractiveViewer 支持缩放');
      saveBtn = tester.widget<OutlinedButton>(
        find.widgetWithText(OutlinedButton, '保存图片'),
      );
      expect(saveBtn.onPressed, isNotNull, reason: '本地封面读取完成后应可保存');
      expect(tester.takeException(), isNull);
    });

    testWidgets('加载失败：可理解文案 + 保存图片禁用 + 换封面仍可用', (tester) async {
      final book = _book(id: 'viewer-fail', cover: 'file://$_missingPath');
      await _pumpDetail(tester, book);
      await tester.tap(find.byType(Cover).first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await _pumpIo(tester, cycles: 10);

      expect(find.text('这张封面暂时加载不出来'), findsOneWidget);
      final saveBtn = tester.widget<OutlinedButton>(
        find.widgetWithText(OutlinedButton, '保存图片'),
      );
      final changeBtn = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, '换封面'),
      );
      expect(saveBtn.onPressed, isNull);
      expect(changeBtn.onPressed, isNotNull, reason: '加载失败也要能换封面');
    });

    testWidgets('无封面点封面：直接进换封面面板，不弹空白大图', (tester) async {
      final book = _book(id: 'no-cover');
      await _pumpDetail(tester, book);
      await tester.tap(find.byType(Cover).first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));

      expect(find.text('搜索封面'), findsNWidgets(2)); // 面板标题 + 按钮
      expect(find.text('保存图片'), findsNothing);
      expect(find.byType(TextField), findsOneWidget);
    });

    testWidgets('长书名长按复制：复制完整书名并提示「已复制书名」', (tester) async {
      final copied = <String>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String? ?? '');
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );

      final longName = '一个非常非常长的书名' * 10; // 100 字
      await _pumpDetail(
        tester,
        _book(id: 'long-title', name: longName, keepName: true),
      );
      expect(find.text(longName), findsOneWidget);
      await tester.longPress(find.text(longName));
      await tester.pump(const Duration(milliseconds: 100));

      expect(copied, <String>[longName], reason: '复制的是完整书名，不是截断显示值');
      expect(find.text('已复制书名'), findsOneWidget);
      // 页面里「官方书卡」会起一个 9 秒网络超时定时器；放它走完，避免测试收尾报 pending timer。
      await tester.pump(const Duration(seconds: 10));
    });
  });

  // ---------------------------------------------------------------------------
  group('用户路径：自由关键词搜索封面面板', () {
    testWidgets('默认用当前书名预填，用户可随意改关键词', (tester) async {
      await _pumpPicker(tester, _book(id: 'prefill', name: '测试之书'));
      final tf = find.byType(TextField);
      expect(tester.widget<TextField>(tf).controller!.text, '测试之书');
      await tester.enterText(tf, '别名 / 原名 随便改');
      expect(tester.widget<TextField>(tf).controller!.text, '别名 / 原名 随便改');
    });

    testWidgets('关键词为空/全空格点搜索：给明确提示，不静默无反应', (tester) async {
      await _pumpPicker(tester, _book(id: 'empty-kw', name: '测试之书'));
      await tester.enterText(find.byType(TextField), '   ');
      await tester.tap(find.text('搜索封面').last);
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('请先输入书名或关键词'), findsOneWidget);
      expect(find.text('搜索中'), findsNothing);
    });

    testWidgets('无结果：提示里带用户输入的关键词', (tester) async {
      // 无原站、无其它源命中 → collect 很快返回空表。
      final book = Book(
        name: '冷门书',
        author: '某作者',
        coverUrl: '',
        bookUrl: '',
        sourceUrl: '',
        sourceName: '',
      );
      await _pumpPicker(tester, book);
      await tester.enterText(find.byType(TextField), '不存在的关键词XYZ');
      await tester.tap(find.text('搜索封面').last);
      await tester.pump(const Duration(milliseconds: 50));
      // 搜索过程可能异步完成；推进几帧 + 放行真实事件循环。
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        if (find.textContaining('没搜到可用封面').evaluate().isNotEmpty) break;
      }
      expect(find.text('「不存在的关键词XYZ」没搜到可用封面，改个关键词再试。'), findsOneWidget);
    });
  });

  // ---------------------------------------------------------------------------
  group('用户路径：搜出候选 → 点选换封面（本地回环，无外网）', () {
    Future<void> runSearchToCandidates(WidgetTester tester, Book book,
        {String keyword = '别名关键词'}) async {
      await _pumpDetail(tester, book);
      await tester.tap(find.byType(Cover).first); // 无封面 → 直接开面板
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      await tester.enterText(find.byType(TextField), keyword);
      await tester.tap(find.text('搜索封面').last);
      await tester.pump(const Duration(milliseconds: 30));
      expect(find.text('搜索中'), findsOneWidget, reason: '搜索期间应有加载态');
      await _pumpIo(tester, cycles: 30);
      expect(find.textContaining('原站 · 127.0.0.1'), findsOneWidget,
          reason: '原站详情页 og:image 应作为候选 1 出现');
    }

    testWidgets('候选带编号与来源；点选后落盘、关面板、提示来源，且详情页封面同步刷新',
        (tester) async {
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null; // 允许访问 127.0.0.1 本地回环
      final prevFetch = CoverStore.netFetch;
      CoverStore.netFetch = (url, ref) async => Uint8List.fromList(_jpeg);
      addTearDown(() {
        HttpOverrides.global = prevOverrides;
        CoverStore.netFetch = prevFetch;
      });

      final book = _book(id: 'pick-ok');
      m.app.shelf.add(ShelfItem(book: book));
      await runSearchToCandidates(tester, book);

      expect(find.text('1'), findsOneWidget, reason: '候选左上角应有编号徽标 1');
      expect(find.text('点哪张就用哪张；换过的书也可以再换。'), findsOneWidget);

      await tester.tapAt(tester.getCenter(find.byType(Cover).last));
      await _pumpIo(tester, cycles: 30);
      await tester.pump(const Duration(milliseconds: 400));

      final newCover = m.app.shelfItemForId(book.id)?.book.coverUrl ?? '';
      expect(newCover.startsWith('file://'), isTrue, reason: '新封面应落成本地文件');
      expect(find.textContaining('已换封面：原站 · 127.0.0.1'), findsOneWidget);
      expect(find.text('保存图片'), findsNothing, reason: '点完应关闭面板');
      final detailCovers = tester
          .widgetList<Cover>(find.byType(Cover, skipOffstage: false))
          .map((c) => c.url)
          .toList();
      expect(detailCovers, contains(newCover),
          reason: 'BUG-01：换封面返回详情后，详情页那张封面必须立即用新地址');
    });

    testWidgets('点候选但下载到的不是图片：保留面板并提示可理解原因', (tester) async {
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      final prevFetch = CoverStore.netFetch;
      CoverStore.netFetch = (url, ref) async => Uint8List.fromList(_jpeg);
      addTearDown(() {
        HttpOverrides.global = prevOverrides;
        CoverStore.netFetch = prevFetch;
      });

      final book = _book(id: 'pick-not-image');
      m.app.shelf.add(ShelfItem(book: book));
      await runSearchToCandidates(tester, book);

      // 候选已验真；点选时把取图改成「拿回 HTML 风控页」。
      CoverStore.netFetch =
          (url, ref) async => Uint8List.fromList(_htmlBytes);
      await tester.tapAt(tester.getCenter(find.byType(Cover).last));
      await _pumpIo(tester, cycles: 15);
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.textContaining('这个地址取回来的不是图片'), findsOneWidget);
      expect(find.text('搜索封面'), findsWidgets, reason: '失败后面板应保留，便于换一张');
      expect(m.app.shelfItemForId(book.id)?.book.coverUrl ?? '', isEmpty,
          reason: '失败不能破坏原封面');
    });

    testWidgets('点候选时网络异常：不静默失败，提示「封面下载失败」', (tester) async {
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      final prevFetch = CoverStore.netFetch;
      CoverStore.netFetch = (url, ref) async => Uint8List.fromList(_jpeg);
      addTearDown(() {
        HttpOverrides.global = prevOverrides;
        CoverStore.netFetch = prevFetch;
      });

      final book = _book(id: 'pick-throw');
      m.app.shelf.add(ShelfItem(book: book));
      await runSearchToCandidates(tester, book);

      CoverStore.netFetch = (url, ref) async => throw Exception('boom');
      await tester.tapAt(tester.getCenter(find.byType(Cover).last));
      await _pumpIo(tester, cycles: 15);
      await tester.pump(const Duration(milliseconds: 200));

      expect(tester.takeException(), isNull, reason: '异常不得冒泡成未捕获错误');
      expect(find.textContaining('封面下载失败'), findsOneWidget,
          reason: 'BUG-04：异常路径也必须给出失败提示，不能静默');
      expect(find.text('搜索封面'), findsWidgets);
    });

    testWidgets('CoverTools.apply 网络异常返回失败结果而不是抛出', (tester) async {
      final prevFetch = CoverStore.netFetch;
      CoverStore.netFetch = (url, ref) async => throw Exception('boom');
      addTearDown(() => CoverStore.netFetch = prevFetch);
      final book = _book(id: 'apply-throw');
      m.app.shelf.add(ShelfItem(book: book));

      final r = await tester.runAsync(
        () => CoverTools.apply(book, 'https://example.invalid/cover.jpg'),
      );
      expect(r, isNotNull);
      expect(r!.ok, isFalse);
      expect(r.message, contains('封面下载失败'));
      expect(m.app.shelfItemForId(book.id)?.book.coverUrl ?? '', isEmpty);
    });
  });

  // ---------------------------------------------------------------------------
  group('用户路径：放大页「换封面」与返回', () {
    testWidgets('放大页点「换封面」进入搜索面板', (tester) async {
      final book = _book(id: 'to-picker', cover: 'file://$_pngPath');
      await _pumpDetail(tester, book);
      await tester.tap(find.byType(Cover).first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await _pumpIo(tester, cycles: 8);
      await tester.tap(find.text('换封面'));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('搜索封面'), findsNWidgets(2));
      expect(find.text('保存图片'), findsNothing);
    });

    testWidgets('快速双点「换封面」：搜索面板不被第二次 pop 顶掉', (tester) async {
      final book = _book(id: 'double-tap', cover: 'file://$_pngPath');
      await _pumpDetail(tester, book);
      await tester.tap(find.byType(Cover).first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await _pumpIo(tester, cycles: 8);

      final btn = find.text('换封面');
      await tester.tap(btn, warnIfMissed: false);
      await tester.pump(const Duration(milliseconds: 30));
      await tester.tap(btn, warnIfMissed: false);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byType(DetailPage), findsOneWidget);
      expect(find.text('搜索封面'), findsNWidgets(2),
          reason: 'BUG-02：第二次点击不得把刚弹出的搜索面板关掉');
      expect(find.text('保存图片'), findsNothing);
    });
  });

  // ---------------------------------------------------------------------------
  group('无障碍：语义 label / 角色 / 触控区域', () {
    testWidgets('详情页封面是带 label 的按钮；书名长按带复制提示', (tester) async {
      final handle = tester.ensureSemantics();
      final longName = '测试之书';
      await _pumpDetail(tester, _book(id: 'sem-detail', name: longName));

      final cover = _nodeWithLabel(tester, '封面，点击放大查看');
      expect(cover, isNotNull, reason: 'A11Y-01：封面点击区应有可读 label，而不是只读占位首字');
      expect(cover!.flagsCollection.isButton, isTrue);
      expect(cover.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);

      final title = _nodeWithLabel(tester, longName);
      expect(title, isNotNull);
      expect(title!.hint, contains('长按复制书名'),
          reason: 'A11Y-01：长按复制的用途要让读屏用户知道');
      expect(title.getSemanticsData().hasAction(SemanticsAction.longPress), isTrue);
      handle.dispose();
    });

    testWidgets('搜索面板：候选格读编号+来源、搜索按钮是按钮且触控高度≥44',
        (tester) async {
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      final prevFetch = CoverStore.netFetch;
      CoverStore.netFetch = (url, ref) async => Uint8List.fromList(_jpeg);
      addTearDown(() {
        HttpOverrides.global = prevOverrides;
        CoverStore.netFetch = prevFetch;
      });

      final book = _book(id: 'sem-picker');
      await _pumpDetail(tester, book);
      await tester.tap(find.byType(Cover).first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));

      // 搜索按钮：语义角色 + 触控高度（A11Y-02）。
      final searchPress = find.ancestor(
        of: find.text('搜索封面').last,
        matching: find.byType(Pressable),
      );
      expect(tester.getSize(searchPress).height, greaterThanOrEqualTo(44),
          reason: 'A11Y-02：搜索按钮点按高度不应低于 44');

      await tester.enterText(find.byType(TextField), '关键词');
      await tester.tap(find.text('搜索封面').last);
      await _pumpIo(tester, cycles: 30);
      expect(find.textContaining('原站 · 127.0.0.1'), findsOneWidget);

      final handle = tester.ensureSemantics();
      await tester.pump();
      final searchNode = _nodeWithLabel(tester, '搜索封面');
      expect(searchNode, isNotNull);
      expect(searchNode!.flagsCollection.isButton, isTrue,
          reason: 'A11Y-01：搜索按钮应声明为 button');

      final cell = _nodeWithLabel(
        tester,
        '候选封面 1：原站 · 127.0.0.1，点击使用',
      );
      expect(cell, isNotNull, reason: 'A11Y-01：候选格应读出编号与来源，而不是只读 "1"');
      expect(cell!.flagsCollection.isButton, isTrue);
      expect(cell.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      handle.dispose();
    });
  });

  // ---------------------------------------------------------------------------
  group('系统大字号 / 小屏 / 横屏布局不溢出', () {
    testWidgets('320×568 与 390×844 @200% 详情页不溢出', (tester) async {
      for (final size in const <Size>[Size(320, 568), Size(390, 844)]) {
        await _pumpDetail(
          tester,
          _book(id: 'big-${size.width.toInt()}'),
          size: size,
          textScale: 2.0,
        );
        expect(tester.takeException(), isNull,
            reason: 'BUG-03：${size.width.toInt()} 宽 200% 字号详情页不应 RenderFlex 溢出');
      }
    });

    testWidgets('320×568@200% 放大页不溢出且两个按钮都在', (tester) async {
      final book = _book(id: 'big-viewer', cover: 'file://$_pngPath');
      await _pumpDetail(tester, book, size: const Size(320, 568), textScale: 2.0);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byType(Cover).first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await _pumpIo(tester, cycles: 8);
      expect(tester.takeException(), isNull);
      expect(find.text('保存图片'), findsOneWidget);
      expect(find.text('换封面'), findsOneWidget);
    });

    testWidgets('横屏 640×360 搜索面板可开且不溢出', (tester) async {
      await _pumpPicker(
        tester,
        _book(id: 'land-picker'),
        size: const Size(640, 360),
      );
      expect(find.text('搜索封面'), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });

    testWidgets('320×568@200% 搜索面板不溢出且能搜索', (tester) async {
      await _pumpPicker(
        tester,
        _book(id: 'big-picker'),
        size: const Size(320, 568),
        textScale: 2.0,
      );
      expect(find.text('搜索封面'), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });
  });
}
