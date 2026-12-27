// 统一书城 · 书源目录与选择器回归。
//
// 用户要求：书城的选择器要和「找书」聚合页的 AndroidSourcePicker 一样，
// 列出全部可用 / 已登录的书源和平台（番茄必须可见），选中单源展示自己的页面。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/fanqie_client.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/qimao_client.dart';
import 'package:moyue_reader/manga/manga_models.dart';
import 'package:moyue_reader/manga/manga_rating.dart';
import 'package:moyue_reader/manga/manga_source.dart';
import 'package:moyue_reader/ui/android/material_search.dart';
import 'package:moyue_reader/ui/bookstore_page.dart';
import 'package:moyue_reader/ui/bookstore_sources.dart';
import 'package:moyue_reader/ui/fanqie_store_page.dart';
import 'package:moyue_reader/ui/qimao_store_page.dart';
import 'package:moyue_reader/wenku/wenku_platforms.dart';

class _FakeMangaSource extends MangaSource {
  @override
  final String id;
  @override
  final String name;
  @override
  final String baseUrl;
  final MangaAgeRating _rating;

  _FakeMangaSource({
    required this.id,
    required this.name,
    required this.baseUrl,
    MangaAgeRating rating = MangaAgeRating.general,
  }) : _rating = rating;

  @override
  MangaAgeRating get ageRating => _rating;

  @override
  Future<List<MangaBrief>> search(String keyword) async => const [];

  @override
  Future<MangaDetail> detail(MangaBrief brief) => throw UnimplementedError();

  @override
  Future<List<MangaPage>> pages(
    MangaDetail detail,
    MangaChapter chapter,
  ) async => const [];
}

List<BookstoreSourceEntry> _testCatalog({required bool allLoggedIn}) {
  final auth = BookstoreAuthState(
    fanqieLoggedIn: allLoggedIn,
    wenkuLoggedIn: allLoggedIn,
    renrenLoggedIn: allLoggedIn,
    sfLoggedIn: allLoggedIn,
    cwmLoggedIn: allLoggedIn,
  );
  return buildBookstoreCatalog(
    platforms: <BookstoreSourceEntry>[
      ...buildOfficialStoreEntries(auth),
      ...buildWenkuPlatformEntries(auth),
    ],
    novelSources: <BookSource>[
      // 这些应被官方/文库专用入口去重，不再以书源身份重复出现。
      BookSource(name: '番茄小说', url: kFanqieSourceUrl, group: '内置'),
      BookSource(name: '七猫免费小说', url: kQimaoSourceUrl, group: '内置'),
      BookSource(name: '人人书库', url: 'https://api.renren.test', goSite: 'renren'),
      BookSource(name: 'SF 菠萝包', url: 'https://sfacg.test', goSite: 'sfacg'),
      BookSource(name: '刺猬猫', url: 'https://ciweimao.test', goSite: 'ciweimao'),
      BookSource(name: '轻小说文库', url: 'https://wenku8.test', goSite: 'wenku8'),
      // 普通书源 / 需登录书源。
      BookSource(name: '笔尖中文', url: 'https://example.com', group: '综合'),
      BookSource(
        name: '需登录源',
        url: 'https://login.example.com',
        group: '测试',
        needsLogin: true,
      ),
    ],
    audioSources: <BookSource>[
      BookSource(
        name: '听书甲',
        url: 'https://audio.example.com',
        type: MediaKind.audio,
      ),
    ],
    mangaSources: <MangaSource>[
      _FakeMangaSource(
        id: 'jm',
        name: '禁漫',
        baseUrl: 'https://18comic.test',
        rating: MangaAgeRating.adult,
      ),
      _FakeMangaSource(id: 'tx', name: '腾讯漫画', baseUrl: 'https://ac.qq.test'),
    ],
    adultUnlocked: allLoggedIn,
  );
}

void main() {
  test('书城目录包含番茄、全部已登录平台、漫画图源与启用书源且不重复', () {
    final catalog = _testCatalog(allLoggedIn: true);
    final names = catalog.map((e) => e.name).toList();

    expect(catalog.first.id, 'store:fanqie');
    expect(catalog.first.name, '番茄');
    expect(catalog.first.loggedIn, isTrue);
    expect(catalog.first.status, '已登录');

    for (final name in <String>[
      '番茄',
      '七猫',
      '人人',
      '轻小说文库',
      '人人书库',
      'SF 菠萝包',
      '刺猬猫',
      '禁漫',
      '腾讯漫画',
      '听书甲',
      '笔尖中文',
      '需登录源',
    ]) {
      expect(names, contains(name), reason: '书城目录缺少 $name');
    }

    // 专用平台不重复出现。
    expect(names.where((n) => n == 'SF 菠萝包').length, 1);
    expect(names.where((n) => n == '刺猬猫').length, 1);
    expect(names.where((n) => n == '轻小说文库').length, 1);
    expect(names, isNot(contains('番茄小说')));
    expect(names, isNot(contains('七猫免费小说')));

    // 登录 / 可用状态逐项可见。
    final byName = <String, BookstoreSourceEntry>{
      for (final e in catalog) e.name: e,
    };
    expect(byName['人人']!.loggedIn, isTrue);
    expect(byName['轻小说文库']!.loggedIn, isTrue);
    expect(byName['人人书库']!.loggedIn, isTrue);
    expect(byName['SF 菠萝包']!.loggedIn, isTrue);
    expect(byName['刺猬猫']!.loggedIn, isTrue);
    expect(byName['禁漫']!.status, contains('已解锁'));
    expect(byName['笔尖中文']!.status, '可用');
    expect(byName['需登录源']!.status, '需登录');
    expect(byName['番茄']!.pickerSubtitle, contains('已登录'));
  });

  test('未登录状态仍列出平台但标明未登录，成人图源未解锁时不出现', () {
    final catalog = _testCatalog(allLoggedIn: false);
    final names = catalog.map((e) => e.name).toList();
    final byName = <String, BookstoreSourceEntry>{
      for (final e in catalog) e.name: e,
    };

    expect(names, contains('番茄'));
    expect(byName['番茄']!.status, '未登录 · 可匿名使用');
    expect(byName['轻小说文库']!.status, '未登录 · 需登录');
    expect(byName['SF 菠萝包']!.status, '未登录 · 需登录');
    expect(names, isNot(contains('禁漫')));
    expect(names, contains('腾讯漫画'));
  });

  testWidgets('书城选择器列出番茄与所有已登录平台，且可切换到单源', (tester) async {
    final catalog = _testCatalog(allLoggedIn: true);
    final opened = <BookstoreSourceEntry>[];

    await tester.pumpWidget(
      MaterialApp(
        home: BookstorePage(
          catalogOverride: catalog,
          onOpenExternal: opened.add,
        ),
      ),
    );
    await tester.pump();

    // 默认就是番茄的嵌入页，书城选择器上也显示番茄。
    expect(find.byType(FanqieStorePage), findsOneWidget);
    expect(find.byType(AndroidSourcePicker), findsOneWidget);
    expect(find.text('番茄'), findsWidgets);

    // 打开选择器：所有已登录平台 / 漫画 / 书源都在列，且没有聚合项。
    await tester.tap(find.byType(AndroidSourcePicker));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('选择书城/书源'), findsOneWidget);
    for (final name in <String>[
      '番茄',
      '七猫',
      '人人',
      '轻小说文库',
      '人人书库',
      'SF 菠萝包',
      '刺猬猫',
      '禁漫',
      '腾讯漫画',
      '笔尖中文',
    ]) {
      // 弹层是懒加载长列表，用筛选逐项确认每个源都在目录里。
      await tester.enterText(find.byType(TextField).last, name);
      await tester.pump();
      expect(find.text(name), findsWidgets, reason: '选择器中缺少 $name');
    }
    await tester.enterText(find.byType(TextField).last, '');
    await tester.pump();
    expect(find.textContaining('已登录'), findsWidgets);

    // 切到七猫：单源嵌入页生效。
    await tester.tap(find.text('七猫').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(QimaoStorePage), findsOneWidget);
    expect(find.byType(FanqieStorePage), findsNothing);
    expect(find.text('七猫'), findsWidgets);

    // 再切回番茄：番茄必须可再次选择。
    await tester.tap(find.byType(AndroidSourcePicker));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.text('番茄').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(FanqieStorePage), findsOneWidget);
    expect(find.byType(QimaoStorePage), findsNothing);

    // 选外部文库平台：打开它自己的页面（此处在测试里用回调截获）。
    await tester.tap(find.byType(AndroidSourcePicker));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.enterText(find.byType(TextField).last, 'SF 菠萝包');
    await tester.pump();
    await tester.tap(find.text('SF 菠萝包').last);
    await tester.pump();
    expect(opened.single.name, 'SF 菠萝包');
    expect(opened.single.wenkuPlatform, WenkuPlatform.sf);
    expect(find.textContaining('SF 菠萝包'), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
