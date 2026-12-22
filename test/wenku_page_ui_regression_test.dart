// 文库页回归：光标移动、重复提交、登录失效入口和大字体页头。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/theme.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/book_query.dart';
import 'package:moyue_reader/main.dart' as m;
import 'package:moyue_reader/ui/search_disclaimer.dart';
import 'package:moyue_reader/ui/wenku/wenku_page.dart';
import 'package:moyue_reader/wenku/wenku_exception.dart';
import 'package:moyue_reader/wenku/wenku_models.dart';
import 'package:moyue_reader/wenku/wenku_repository.dart';
import 'package:moyue_reader/wenku/wenku_session.dart';

class _FakeWenkuSession extends WenkuSession {
  _FakeWenkuSession({this.loggedIn = true});

  bool loggedIn;

  @override
  Future<bool> verifyLoggedIn() async => loggedIn;
}

class _FakeWenkuRepository extends WenkuRepository {
  _FakeWenkuRepository(this.fakeSession) : super(fakeSession);

  final _FakeWenkuSession fakeSession;

  int searchCalls = 0;
  Completer<List<WenkuBookBrief>>? searchCompleter;
  Object? searchError;
  String? probeResult;

  @override
  Future<List<WenkuBookBrief>> search(
    String keyword, {
    BookSearchField field = BookSearchField.all,
  }) {
    searchCalls++;
    final error = searchError;
    if (error != null) return Future<List<WenkuBookBrief>>.error(error);
    return searchCompleter?.future ??
        Future<List<WenkuBookBrief>>.value(const <WenkuBookBrief>[]);
  }

  @override
  Future<String?> probeMirror() async => probeResult;
}

Future<void> _pumpWenkuPage(
  WidgetTester tester,
  _FakeWenkuRepository repo, {
  double textScale = 1,
  Future<void> Function(BuildContext context)? loginOverride,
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
      home: WenkuPage(repo: repo, loginOverride: loginOverride),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() async {
    m.app = AppState();
    await SearchDisclaimer.instance.markShown();
  });

  testWidgets('文库结果加载后只移动光标不会清空结果', (tester) async {
    final session = _FakeWenkuSession();
    final repo = _FakeWenkuRepository(session)
      ..searchCompleter = Completer<List<WenkuBookBrief>>();
    await _pumpWenkuPage(tester, repo);

    await tester.enterText(find.byType(TextField).first, '测试关键词');
    await tester.tap(find.text('搜索'));
    await tester.pump();
    repo.searchCompleter!.complete(const <WenkuBookBrief>[
      WenkuBookBrief(id: 1234, name: '狼与香辛料'),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('狼与香辛料'), findsOneWidget);

    final field = tester.widget<TextField>(find.byType(TextField).first);
    field.controller!.selection = const TextSelection.collapsed(offset: 0);
    await tester.pump();

    expect(find.text('狼与香辛料'), findsOneWidget);
    expect(find.text('没有找到相关书籍'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('同一关键词搜索进行中再次提交不会并发第二轮请求', (tester) async {
    final session = _FakeWenkuSession();
    final repo = _FakeWenkuRepository(session)
      ..searchCompleter = Completer<List<WenkuBookBrief>>();
    await _pumpWenkuPage(tester, repo);

    await tester.enterText(find.byType(TextField).first, '测试关键词');
    await tester.tap(find.text('搜索'));
    await tester.pump();
    expect(repo.searchCalls, 1);
    expect(find.text('正在检索文库…'), findsOneWidget);

    await tester.tap(find.text('搜索'));
    await tester.pump();
    expect(repo.searchCalls, 1);

    repo.searchCompleter!.complete(const <WenkuBookBrief>[
      WenkuBookBrief(id: 5678, name: '文学少女'),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('文学少女'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('登录失效错误页直接提供去登录入口而不是无效重搜', (tester) async {
    final session = _FakeWenkuSession(loggedIn: false);
    final repo = _FakeWenkuRepository(session)
      ..searchError = WenkuException(
        WenkuErrorKind.notLoggedIn,
        '登录状态已过期',
        detail: '请重新登录后再搜索。',
      );
    await _pumpWenkuPage(tester, repo);

    await tester.enterText(find.byType(TextField).first, '测试关键词');
    await tester.tap(find.text('搜索'));
    await tester.pumpAndSettle();

    expect(find.text('登录状态已过期'), findsOneWidget);
    expect(find.text('去登录'), findsOneWidget);
    expect(find.text('重新搜索'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('登录成功返回后清除会话失效错误并自动续跑原搜索', (tester) async {
    final session = _FakeWenkuSession(loggedIn: false);
    final repo = _FakeWenkuRepository(session)
      ..searchError = WenkuException(
        WenkuErrorKind.notLoggedIn,
        '登录状态已过期',
        detail: '请重新登录后再搜索。',
      );
    await _pumpWenkuPage(
      tester,
      repo,
      loginOverride: (_) async {
        session.loggedIn = true;
        repo.searchError = null;
        repo.searchCompleter = Completer<List<WenkuBookBrief>>()
          ..complete(const <WenkuBookBrief>[
            WenkuBookBrief(id: 2468, name: '文学少女'),
          ]);
      },
    );

    await tester.enterText(find.byType(TextField).first, '测试关键词');
    await tester.tap(find.text('搜索'));
    await tester.pumpAndSettle();
    expect(find.text('登录状态已过期'), findsOneWidget);

    await tester.tap(find.text('去登录'));
    await tester.pumpAndSettle();

    expect(repo.searchCalls, 2);
    expect(find.text('文学少女'), findsOneWidget);
    expect(find.text('登录状态已过期'), findsNothing);
    expect(find.text('去登录'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('360dp、2 倍字体下页头与线路提示不溢出', (tester) async {
    final session = _FakeWenkuSession();
    final repo = _FakeWenkuRepository(session)..probeResult = null;
    await _pumpWenkuPage(tester, repo, textScale: 2);

    await tester.tap(find.text('检测线路'));
    await tester.pumpAndSettle();

    expect(find.textContaining('所有线路都不通'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
