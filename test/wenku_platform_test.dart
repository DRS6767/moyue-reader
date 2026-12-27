// 「文库书城」多平台切换与单平台搜索适配回归。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/theme.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/book_query.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/main.dart' as m;
import 'package:moyue_reader/ui/search_disclaimer.dart';
import 'package:moyue_reader/ui/wenku/wenku_page.dart';
import 'package:moyue_reader/wenku/wenku_models.dart';
import 'package:moyue_reader/wenku/wenku_platforms.dart';
import 'package:moyue_reader/wenku/wenku_repository.dart';
import 'package:moyue_reader/wenku/wenku_session.dart';

class _FakeSession extends WenkuSession {
  _FakeSession({this.loggedIn = true});

  bool loggedIn;

  @override
  Future<bool> verifyLoggedIn() async => loggedIn;
}

class _FakeRepo extends WenkuRepository {
  _FakeRepo(this.session) : super(session);

  final _FakeSession session;
  int searchCalls = 0;
  Completer<List<WenkuBookBrief>>? completer;

  @override
  Future<List<WenkuBookBrief>> search(
    String keyword, {
    BookSearchField field = BookSearchField.all,
  }) {
    searchCalls++;
    return completer?.future ??
        Future<List<WenkuBookBrief>>.value(const <WenkuBookBrief>[]);
  }

  @override
  Future<String?> probeMirror() async => '线路 A';
}

BookSource _src({
  required String name,
  required String url,
  required String goSite,
  bool enabled = true,
}) => BookSource(
  name: name,
  url: url,
  goSite: goSite,
  enabled: enabled,
);

Future<void> _pump(
  WidgetTester tester,
  _FakeRepo repo, {
  Future<void> Function(BuildContext)? loginOverride,
}) async {
  const size = Size(360, 800);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.build(),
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

  group('文库书城平台定义', () {
    test('覆盖四个平台且各有独立 key / focus / 历史 scope', () {
      expect(
        WenkuPlatform.values.map((e) => e.label).toList(),
        <String>['轻小说文库', '人人书库', 'SF 菠萝包', '刺猬猫'],
      );
      expect(WenkuPlatform.wenku.loginFocus, 'wenku');
      expect(WenkuPlatform.renren.loginFocus, 'renren');
      expect(WenkuPlatform.sf.loginFocus, 'sf');
      expect(WenkuPlatform.cwm.loginFocus, 'cwm');
      expect(WenkuPlatform.sf.goSite, 'sfacg');
      expect(WenkuPlatform.cwm.goSite, 'ciweimao');
      expect(WenkuPlatform.wenku.usesGoSite, isFalse);
      expect(WenkuPlatform.renren.usesGoSite, isFalse);
      expect(WenkuPlatform.wenku.loginRequiredTitle, '文库要求登录后才能搜索');
      expect(WenkuPlatform.cwm.loginRequiredTitle, '刺猬猫 需要登录后才能搜索');
    });

    test('人人平台：少于 2 字直接明确提示且不发请求', () async {
      var called = false;
      await expectLater(
        () => searchRenrenPlatform(
          'a',
          search: (q, {int page = 1, String type = 'all'}) async {
            called = true;
            return const <Map<String, dynamic>>[];
          },
        ),
        throwsA(
          isA<WenkuPlatformSearchException>().having(
            (e) => e.message,
            'message',
            contains('至少需要 2 个字'),
          ),
        ),
      );
      expect(called, isFalse);
    });

    test('人人平台：单平台结果映射、去重并传递 type', () async {
      String? gotType;
      final books = await searchRenrenPlatform(
        '拾叶小洛',
        type: 'author',
        search: (q, {int page = 1, String type = 'all'}) async {
          gotType = type;
          return <Map<String, dynamic>>[
            <String, dynamic>{
              'book_id': 101,
              'title': '书一',
              'author': q,
              'cover': 'https://img/1.jpg',
            },
            <String, dynamic>{
              'book_id': 101,
              'title': '书一',
              'author': q,
            },
            <String, dynamic>{'book_id': 102, 'title': '书二', 'author': q},
          ];
        },
      );
      expect(gotType, 'author');
      expect(books.map((b) => b.name).toList(), <String>['书一', '书二']);
      expect(books.first.author, '拾叶小洛');
      expect(books.first.bookUrl, contains('101'));
    });

    test('SF/刺猬猫：复用 goSite 书源池；素材缺失时明确报错不伪造结果', () async {
      final pool = <BookSource>[
        _src(name: '菠萝包轻小说·SF（go）', url: 'https://s.sfacg.com', goSite: 'sfacg'),
        _src(
          name: '刺猬猫（go）',
          url: 'https://www.ciweimao.com',
          goSite: 'ciweimao',
          enabled: false,
        ),
      ];
      final sfSrc = findGoSiteSource('sfacg', pool);
      expect(sfSrc?.url, 'https://s.sfacg.com');
      expect(findGoSiteSource('ciweimao', pool)?.name, '刺猬猫（go）');
      expect(findGoSiteSource('', pool), isNull);

      BookSource? gotSrc;
      final books = await searchGoSitePlatform(
        goSite: 'ciweimao',
        label: '刺猬猫',
        keyword: '魔女',
        sourcePool: pool,
        adapter: (src, kw) async {
          gotSrc = src;
          return <Book>[
            Book(
              name: '刺猬猫书',
              author: '作者',
              bookUrl: 'https://www.ciweimao.com/book/1',
              sourceUrl: src.url,
              sourceName: src.name,
            ),
            Book(
              name: '刺猬猫书',
              author: '作者',
              bookUrl: 'https://www.ciweimao.com/book/1',
              sourceUrl: src.url,
              sourceName: src.name,
            ),
            Book(
              name: '第二本',
              author: '作者',
              bookUrl: 'https://www.ciweimao.com/book/2',
              sourceUrl: src.url,
              sourceName: src.name,
            ),
          ];
        },
      );
      expect(gotSrc?.goSite, 'ciweimao');
      expect(books.map((b) => b.name).toList(), <String>['刺猬猫书', '第二本']);

      await expectLater(
        () => searchGoSitePlatform(
          goSite: 'sfacg',
          label: 'SF 菠萝包',
          keyword: '魔女',
          sourcePool: const <BookSource>[],
          adapter: (src, kw) async => const <Book>[],
        ),
        throwsA(
          isA<WenkuPlatformSearchException>().having(
            (e) => e.message,
            'message',
            contains('没有可用的 SF 菠萝包 搜索适配'),
          ),
        ),
      );
    });
  });

  group('文库书城页面', () {
    testWidgets('标题改为文库书城，顶部有四个平台切换项，默认轻小说文库', (tester) async {
      await _pump(tester, _FakeRepo(_FakeSession()));
      expect(find.text('文库书城'), findsOneWidget);
      expect(find.text('轻小说文库'), findsOneWidget);
      expect(find.text('人人书库'), findsOneWidget);
      expect(find.text('SF 菠萝包'), findsOneWidget);
      expect(find.text('刺猬猫'), findsOneWidget);
      expect(find.text('检测线路'), findsOneWidget);
      // 平台切换器 key 可被测试/自动化稳定定位。
      expect(find.byKey(const ValueKey('wenku:platform:wenku')), findsOneWidget);
      expect(find.byKey(const ValueKey('wenku:platform:renren')), findsOneWidget);
      expect(find.byKey(const ValueKey('wenku:platform:sf')), findsOneWidget);
      expect(find.byKey(const ValueKey('wenku:platform:cwm')), findsOneWidget);
    });

    testWidgets('全部书城/书源选择器列出番茄与全部已登录平台并可切换', (tester) async {
      await _pump(tester, _FakeRepo(_FakeSession()));
      expect(find.byKey(const ValueKey('wenku:all-sources')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('wenku:all-sources')));
      await tester.pumpAndSettle();
      expect(find.text('选择书城/书源'), findsOneWidget);
      for (final name in <String>[
        '番茄',
        '七猫',
        '人人',
        '轻小说文库',
        '人人书库',
        'SF 菠萝包',
        '刺猬猫',
      ]) {
        await tester.enterText(find.byType(TextField).last, name);
        await tester.pump();
        expect(find.text(name), findsWidgets, reason: '文库书城选择器缺少 $name');
      }

      // 选中 SF 菠萝包后落到该平台自己的搜索页（不聚合）。
      await tester.enterText(find.byType(TextField).last, 'SF 菠萝包');
      await tester.pump();
      await tester.tap(find.text('SF 菠萝包').last);
      await tester.pumpAndSettle();
      expect(find.text('SF 菠萝包 需要登录后才能搜索'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('切换到其它平台会刷新搜索框提示、隐藏线路检测并显示对应登录态', (tester) async {
      var loginCalls = 0;
      await _pump(
        tester,
        _FakeRepo(_FakeSession()),
        loginOverride: (_) async {
          loginCalls++;
        },
      );

      await tester.tap(find.byKey(const ValueKey('wenku:platform:renren')));
      await tester.pumpAndSettle();
      expect(find.text('检测线路'), findsNothing);
      expect(find.text('人人书库 需要登录后才能搜索'), findsOneWidget);
      // 搜索框提示切到人人书库（至少 2 字）。
      expect(find.textContaining('人人书库至少 2 个字'), findsOneWidget);

      // 去登录调用统一登录入口（正常路径推 AccountsPage(focus: renren)）。
      await tester.tap(find.text('去登录'));
      await tester.pumpAndSettle();
      expect(loginCalls, 1);

      await tester.tap(find.byKey(const ValueKey('wenku:platform:sf')));
      await tester.pumpAndSettle();
      expect(find.text('SF 菠萝包 需要登录后才能搜索'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('wenku:platform:cwm')));
      await tester.pumpAndSettle();
      expect(find.text('刺猬猫 需要登录后才能搜索'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('切换平台会作废旧平台在途请求，旧结果不得串到新平台', (tester) async {
      final repo = _FakeRepo(_FakeSession());
      repo.completer = Completer<List<WenkuBookBrief>>();
      await _pump(tester, repo);

      await tester.enterText(find.byType(TextField).first, '测试关键词');
      await tester.tap(find.text('搜索'));
      await tester.pump();
      expect(repo.searchCalls, 1);
      expect(find.text('正在检索文库…'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('wenku:platform:cwm')));
      await tester.pumpAndSettle();
      expect(find.text('刺猬猫 需要登录后才能搜索'), findsOneWidget);

      // 旧平台的请求迟到返回：不得覆盖新平台空态/登录态。
      repo.completer!.complete(const <WenkuBookBrief>[
        WenkuBookBrief(id: 1, name: '旧平台迟到的结果'),
      ]);
      await tester.pumpAndSettle();
      expect(find.text('旧平台迟到的结果'), findsNothing);
      expect(find.text('刺猬猫 需要登录后才能搜索'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('非文库平台未登录点搜索会拦截并提示去登录，不发混淆请求', (tester) async {
      final repo = _FakeRepo(_FakeSession());
      await _pump(tester, repo);
      await tester.tap(find.byKey(const ValueKey('wenku:platform:sf')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, '魔女');
      await tester.tap(find.text('搜索'));
      await tester.pumpAndSettle();
      expect(repo.searchCalls, 0, reason: 'SF 未登录不应调用轻小说文库仓库');
      expect(find.text('登录后才能搜索SF 菠萝包'), findsOneWidget);
      expect(find.text('去登录'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}