/// 平板适配的界面层验证：定宽到底有没有生效、有没有把该铺满的东西也收窄。
///
/// 判据只看几何：`getSize` / `getRect`，不比对像素颜色——玻璃和模糊
/// 在 `flutter_test` 里光栅化极慢，颜色断言会让整轮跑上好几分钟。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/layout.dart';
import 'package:moyue_reader/ui/ios27/page_chrome.dart';
import 'package:moyue_reader/ui/ios27/progressive_blur.dart';
import 'package:moyue_reader/ui/ios27/tablet.dart';

/// 按真实屏幕尺寸泵一帧。
///
/// 只塞 `MediaQuery(size:)` 不够：`tester.view.physicalSize` 决定的是真实
/// 布局约束，两者不一致时「按 MediaQuery 判成平板、按约束排成 800 宽」，
/// 量出来的左边缘会差一半 —— 上一轮的失败就是栽在这里。
Future<void> _pump(WidgetTester t, Widget child, Size size) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(_app(child, size));
}

Widget _app(Widget child, Size size) => MediaQuery(
  data: MediaQueryData(size: size),
  child: MaterialApp(home: SizedBox.expand(child: child)),
);

/// 一个能被 `find` 定位到的实心块，用来量它的宽度。
Widget _probe(String key) => Container(
  key: ValueKey<String>(key),
  color: const Color(0xFF336699),
  height: 40,
);

void main() {
  testWidgets('contentMaxWidth 为 null 时内容铺满整屏', (tester) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      _app(
        PageChrome(
          headerHeight: 60,
          header: const SizedBox.shrink(),
          content: _probe('c'),
        ),
        const Size(1200, 1600),
      ),
    );

    expect(tester.getSize(find.byKey(const ValueKey<String>('c'))).width, 1200);
  });

  testWidgets('contentMaxWidth 生效：内容收到 720 并居中', (tester) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      _app(
        PageChrome(
          headerHeight: 60,
          contentMaxWidth: Layout.listMaxWidth,
          header: const SizedBox.shrink(),
          content: _probe('c'),
        ),
        const Size(1200, 1600),
      ),
    );

    final r = tester.getRect(find.byKey(const ValueKey<String>('c')));
    expect(r.width, Layout.listMaxWidth);
    // 居中：(1200 - 720) / 2 = 240
    expect(r.left, 240);
    expect(r.right, 960);
  });

  testWidgets('内容仍占满整高（收窄不能把高度塌掉）', (tester) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      _app(
        PageChrome(
          headerHeight: 60,
          contentMaxWidth: Layout.listMaxWidth,
          header: const SizedBox.shrink(),
          content: const SizedBox.expand(key: ValueKey<String>('fill')),
        ),
        const Size(1200, 1600),
      ),
    );

    final s = tester.getSize(find.byKey(const ValueKey<String>('fill')));
    expect(s.width, Layout.listMaxWidth);
    expect(s.height, 1600);
  });

  testWidgets('标题栏铺满整屏（返回键才能贴着屏幕左边）', (tester) async {
    // 【v1.26.38】这一条原来是「标题栏一起被收窄」，注释还写着「和内容一起
    // 收窄才对齐」。实际用下来是错的：内容收 720 时，header 也被收窄，于是
    // 平板上所有二级页的返回键都落在 x=240 处 —— 用户报的「有些返回键跑到
    // 屏幕中间」就是这个。现在 header 拿整屏宽，只有内容列居中。
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      _app(
        PageChrome(
          headerHeight: 40,
          contentMaxWidth: Layout.listMaxWidth,
          header: SizedBox(
            key: const ValueKey<String>('h'),
            height: 40,
            child: const SizedBox.expand(),
          ),
          content: _probe('c'),
        ),
        const Size(1200, 1600),
      ),
    );

    final r = tester.getRect(find.byKey(const ValueKey<String>('h')));
    expect(r.width, 1200);
    expect(r.left, 0);
  });

  testWidgets('手机宽度小于上限时不产生负的边距，也不报溢出', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      _app(
        PageChrome(
          headerHeight: 60,
          contentMaxWidth: Layout.listMaxWidth,
          header: const SizedBox.shrink(),
          content: _probe('c'),
        ),
        const Size(360, 800),
      ),
    );

    final r = tester.getRect(find.byKey(const ValueKey<String>('c')));
    expect(r.width, 360);
    expect(r.left, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('磨砂带仍然铺满整屏（不能跟着内容一起收窄）', (tester) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      _app(
        PageChrome(
          headerHeight: 60,
          contentMaxWidth: Layout.listMaxWidth,
          header: const SizedBox.shrink(),
          content: _probe('c'),
        ),
        const Size(1200, 1600),
      ),
    );

    // 磨砂带是 PageChrome 内部第一个 ClipRect；它必须横贯整屏，
    // 否则两侧各露一条未被模糊的滚动内容。
    //
    // 页面在顶部时进度为 0，`ProgressiveBlurBand` 不建滤镜（等于原项目
    // active=false 那一支），所以这里直接量那条带的外框宽度。
    final band = find.descendant(
      of: find.byType(PageChrome),
      matching: find.byType(ProgressiveBlurBand),
    );
    expect(band, findsOneWidget);
    expect(tester.getSize(band).width, 1200);
    expect(
      tester.getSize(band).height,
      60 +
          MediaQuery.paddingOf(tester.element(find.byType(ProgressiveBlurBand)))
              .top +
          PageChrome.frostSupport,
    );
  });

  group('NavBack：全站唯一的返回键', () {
    test('常量：图标中心固定在离左边 28dp', () {
      // 28 = leading(6) + hitSize(44)/2。全站返回键「同一个位置」就是靠
      // 这三个常量同一个来源：页面只许让出 leading，不许自己加 Padding 挪它。
      expect(NavBack.leading, 6);
      expect(NavBack.hitSize, 44);
      expect(NavBack.iconSize, 20);
      expect(NavBack.iconCenterX, 28);
    });

    testWidgets('渲染后图标中心正好在 28dp、行高 44', (tester) async {
      await _pump(
        tester,
        const Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            height: 44,
            child: Row(
              children: [
                Padding(
                  padding: EdgeInsets.only(left: NavBack.leading),
                  child: NavBack(),
                ),
              ],
            ),
          ),
        ),
        const Size(400, 800),
      );
      final c = tester.getCenter(find.byType(Icon));
      // 玻璃按钮的变换会产生亚像素偏差，仍约束在 0.01dp 内。
      expect(c.dx, closeTo(NavBack.iconCenterX, 0.01));
      expect(c.dy, closeTo(22, 0.01));
      expect(tester.widget<Icon>(find.byType(Icon)).size, NavBack.iconSize);
      expect(tester.getSize(find.byType(NavBack)).width, NavBack.hitSize);
    });

    testWidgets('点一下会调 onTap', (tester) async {
      var tapped = 0;
      await _pump(tester, NavBack(onTap: () => tapped++), const Size(400, 800));
      await tester.tap(find.byType(NavBack));
      await tester.pump();
      expect(tapped, 1);
    });

    testWidgets('简单模式：图标位置、点击区不变，仍可点击', (tester) async {
      var tapped = 0;
      await _pump(
        tester,
        Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            height: 44,
            child: Row(
              children: [
                const Padding(
                  padding: EdgeInsets.only(left: NavBack.leading),
                  child: NavBack(glass: false),
                ),
                NavBack(glass: false, onTap: () => tapped++),
              ],
            ),
          ),
        ),
        const Size(400, 800),
      );
      final c = tester.getCenter(find.byType(Icon).first);
      expect(c.dx, closeTo(NavBack.iconCenterX, 0.01));
      expect(tester.getSize(find.byType(NavBack).first).width, NavBack.hitSize);
      await tester.tap(find.byType(NavBack).last);
      await tester.pump();
      expect(tapped, 1);
    });

    test('阅读页（小说 / 漫画 / PDF）返回键走简单样式，其余页面保持默认', () {
      expect(
        File('lib/ui/reader_page.dart').readAsStringSync(),
        contains('NavBack(color: theme.fg, glass: false)'),
      );
      expect(
        File('lib/ui/reader_page.dart').readAsStringSync(),
        contains('NavClose(color: Colors.white, glass: false)'),
      );
      expect(
        File('lib/ui/comic_page.dart').readAsStringSync(),
        contains('NavBack(color: Colors.white, glass: false)'),
      );
      expect(
        File('lib/ui/pdf_page.dart').readAsStringSync(),
        contains('const NavBack(color: Colors.white, glass: false)'),
      );
    });
  });

  group('TabletFrame：只对平板生效', () {
    testWidgets('平板（1200 宽）收到 720 居中', (tester) async {
      await _pump(
        tester,
        TabletFrame(maxWidth: 720, child: _probe('t')),
        const Size(1200, 900),
      );
      final r = tester.getRect(find.byKey(const ValueKey<String>('t')));
      expect(r.width, 720);
      expect(r.left, 240);
    });

    testWidgets('手机竖屏（400 宽）原样铺满', (tester) async {
      await _pump(
        tester,
        TabletFrame(maxWidth: 720, child: _probe('t')),
        const Size(400, 800),
      );
      expect(
        tester.getSize(find.byKey(const ValueKey<String>('t'))).width,
        400,
      );
    });

    testWidgets('手机横屏（844×390）不算平板', (tester) async {
      // 短边 390 < 600。这一条钉的是「按短边判」：按宽度判的话 844 会被
      // 当成平板，手机横屏就会莫名其妙地收窄。
      await _pump(
        tester,
        TabletFrame(maxWidth: 720, child: _probe('t')),
        const Size(844, 390),
      );
      expect(
        tester.getSize(find.byKey(const ValueKey<String>('t'))).width,
        844,
      );
    });

    testWidgets('maxWidth 传 null = 明确不收窄（平板也铺满）', (tester) async {
      // 找书页把 contentMaxWidthForSize 的可空结果直接丢进来：手机上它是
      // null，平板上有值。null 时 TabletFrame 必须原样放行，不能再自己
      // 套一个默认 720 —— 那会把手机横屏也收窄。
      await _pump(
        tester,
        const TabletFrame(maxWidth: null, child: SizedBox.expand()),
        const Size(1200, 900),
      );
      expect(
        tester.getSize(find.byType(TabletFrame)).width,
        1200,
        reason: 'maxWidth 为 null 时应铺满整屏，而不是回落到默认 720',
      );
    });
  });

  group('TabletActionRow：平板上不拉长', () {
    Widget two() => TabletActionRow(
      children: [
        Container(key: const ValueKey<String>('a'), height: 48),
        Container(key: const ValueKey<String>('b'), height: 48),
      ],
    );

    testWidgets('手机：两颗平分整宽', (tester) async {
      await _pump(tester, two(), const Size(400, 800));
      final a = tester.getSize(find.byKey(const ValueKey<String>('a'))).width;
      final b = tester.getSize(find.byKey(const ValueKey<String>('b'))).width;
      expect((a - b).abs() < 0.01, isTrue);
      expect(a, greaterThan(150));
    });

    testWidgets('平板：每颗封到 240', (tester) async {
      await _pump(tester, two(), const Size(1200, 900));
      expect(
        tester.getSize(find.byKey(const ValueKey<String>('a'))).width,
        240,
      );
      expect(
        tester.getSize(find.byKey(const ValueKey<String>('b'))).width,
        240,
      );
    });

    testWidgets('平板单颗也是一条 240 的按钮，不是横幅', (tester) async {
      await _pump(
        tester,
        TabletActionRow(
          children: [
            Container(key: const ValueKey<String>('solo'), height: 48),
          ],
        ),
        const Size(1200, 900),
      );
      expect(
        tester.getSize(find.byKey(const ValueKey<String>('solo'))).width,
        240,
      );
    });
  });

  group('源码约束：按钮与返回键不许各自为政', () {
    test('书详情页底部两颗按钮走 TabletActionRow', () {
      final src = File('lib/ui/detail_page.dart').readAsStringSync();
      expect(src, contains('TabletActionRow('));
      expect(
        RegExp(r'Expanded\(\s*child: (GhostButton|PrimaryButton)')
            .hasMatch(src),
        isFalse,
        reason: 'Expanded 会让平板上出现两条半屏长的按钮',
      );
    });

    test('漫画详情页：按钮定宽，导航栏不跟着内容列收窄', () {
      final src = File('lib/ui/manga/manga_detail_page.dart')
          .readAsStringSync();
      expect(src, contains('TabletActionRow('));
      expect(
        RegExp(r'Widget _header\(\)[\s\S]{0,400}?\+ side').hasMatch(src),
        isFalse,
        reason: '导航栏跟着内容列收窄 = 返回键跑到屏幕中间',
      );
    });

    test('书详情页：平板专属信息条在手机上整块不渲染', () {
      final src = File('lib/ui/detail_page.dart').readAsStringSync();
      expect(src, contains('_tabletFacts()'));
      expect(
        RegExp(
          r'Widget _tabletFacts\(\)[\s\S]{0,200}?Layout\.isTablet\(context\)',
        ).hasMatch(src),
        isTrue,
        reason: '手机上渲染这块会把目录挤到屏幕外',
      );
    });

    test('文献库：导航行不跟内容列，搜索区跟', () {
      final src = File('lib/ui/lit_page.dart').readAsStringSync();
      expect(src, contains('const NavBack()'));
      expect(src, contains('TabletFrame('));
    });

    test('找书页：搜索框与分段跟着内容列（v1.26.39）', () {
      // PageChrome 的 header 是整屏宽，若控件不平移，平板上「搜索框从 0 起、
      // 书卡从 140 起」，上下左缘对不齐。控件必须套 TabletFrame。
      final src = File('lib/ui/search_page.dart').readAsStringSync();
      expect(src, contains('TabletFrame('));
      expect(src, contains('contentMaxWidthForSize'));
      // 不得再用只传宽度的旧重载（手机横屏会被误判成平板算出上限）
      expect(
        RegExp(r'contentMaxWidthFor\(\s*MediaQuery').hasMatch(src),
        isFalse,
        reason: '页面应改用 contentMaxWidthForSize，先判短边设备类型',
      );
    });

    test('漫画书城：搜索条与结果网格受同一内容上限约束（v1.26.39）', () {
      final src = File('lib/ui/manga/manga_search_page.dart')
          .readAsStringSync();
      expect(src, contains('TabletFrame('));
      expect(src, contains('contentMaxWidthForSize'));
      // 列数必须按内容列宽算（计入列间隙），不能拿屏宽 − 32 硬算
      expect(
        RegExp(r'gridColumnsForGaps').hasMatch(src),
        isTrue,
        reason: '窄内容列里用 gridColumnsFor 会多算一列被裁',
      );
    });

    test('文献详情底部按钮不走「平分的长条」（v1.26.39）', () {
      final src = File('lib/ui/lit_detail_page.dart').readAsStringSync();
      // LitActionBar 的主按钮原来是 Expanded 整宽，平板拉成长条；现套定宽。
      expect(src, contains('TabletFrame('));
    });
  });
}
