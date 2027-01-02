/// 设置首页渐进披露（v1.36）的针对性测试。
///
/// 钉住四件事：
///   1. 首屏只有「常用」的少数几行 + 带文字、带计数的「更多设置」入口，其余分组不铺；
///   2. 点一下就在原地展开其余分组（再点收起），展开态由页面持有、父级重建不丢；
///   3. 大字（2.5×）与深色下不溢出、不截断，色板跟着 ThemeScope 走；
///   4. 读屏：入口是按钮节点，label / 计数 / 展开态 / 可点按都齐。
/// 末了一组读源码的接线断言：4 个常用行只由一份方法构造、展开时不重复出现。
library;

import 'dart:io';
import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/theme.dart';
import 'package:moyue_reader/ui/ios27/components.dart';
import 'package:moyue_reader/ui/ios27/icons.dart';
import 'package:moyue_reader/ui/settings_home.dart';

Widget _cell(String title, {String? value, VoidCallback? onTap}) => IosCell(
  icon: IosIcons.tune_rounded,
  title: title,
  value: value,
  onTap: onTap ?? () {},
  showChevron: onTap != null,
);

List<Widget> _pinned() => <Widget>[
  _cell('深色模式', value: '跟随系统', onTap: () {}),
  _cell('定时关闭', value: '关闭', onTap: () {}),
  _cell('下载', value: '12 项 · 3.4 MB', onTap: () {}),
  _cell('书源管理', value: '3 / 40 启用', onTap: () {}),
];

List<SettingsSection> _rest() => <SettingsSection>[
  SettingsSection('书源', IosIcons.auto_stories_rounded, <Widget>[
    for (var i = 0; i < 4; i++) _cell('书源行$i'),
  ]),
  SettingsSection('外观', IosIcons.dark_mode_outlined, <Widget>[
    for (var i = 0; i < 6; i++) _cell('外观行$i'),
  ]),
  SettingsSection('关于', IosIcons.info_outline_rounded, <Widget>[
    for (var i = 0; i < 2; i++) _cell('关于行$i'),
  ]),
];

class _Host extends StatefulWidget {
  const _Host({required this.textScale});

  final double textScale;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  bool expanded = false;

  /// 测试用：从外部触发一次父级重建（`setState` 是 protected，测试里不直接调）。
  void rebuild() => setState(() {});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      builder: (context, child) => ThemeScope(
        signal: themeSignal,
        child: MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(widget.textScale)),
          child: child!,
        ),
      ),
      home: Scaffold(
        body: SettingsHomeDisclosure(
          pinned: _pinned(),
          sections: _rest(),
          expanded: expanded,
          onToggle: () => setState(() => expanded = !expanded),
          topInset: 8,
          bottomInset: 8,
          groupBuilder:
              (
                String title,
                List<Widget> children, {
                String? badge,
                int? index,
              }) => IosGroup(
                header: title,
                headerBadge: badge,
                staggerIndex: index,
                children: children,
              ),
        ),
      ),
    );
  }
}

Future<_HostState> _pump(WidgetTester tester, {double textScale = 1.0}) async {
  tester.view.physicalSize = const Size(390, 844) * 3;
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(_Host(textScale: textScale));
  await tester.pumpAndSettle();
  return tester.state<_HostState>(find.byType(_Host));
}

SemanticsNode? _nodeWithLabel(WidgetTester tester, String label) {
  SemanticsNode? found;
  void walk(SemanticsNode n) {
    if (n.label == label) found ??= n;
    n.visitChildren((c) {
      walk(c);
      return true;
    });
  }

  final root =
      tester.binding.renderViews.first.owner?.semanticsOwner?.rootSemanticsNode;
  if (root != null) walk(root);
  return found;
}

void main() {
  setUp(() {
    AppColors.setDark(false);
    themeSignal.bump();
  });
  tearDown(() {
    AppColors.setDark(false);
    themeSignal.bump();
  });

  group('首屏（折叠态）', () {
    testWidgets('只铺「常用」4 行 + 带文字的「更多设置」入口，其余分组不出现', (tester) async {
      await _pump(tester);

      expect(find.text(SettingsHomeDisclosure.kPinnedTitle), findsOneWidget);
      for (final t in <String>['深色模式', '定时关闭', '下载', '书源管理']) {
        expect(find.text(t), findsOneWidget, reason: '常用行缺失：$t');
      }
      expect(find.text('跟随系统'), findsOneWidget);
      expect(find.text('3 / 40 启用'), findsOneWidget);

      // 入口必须是文字入口，不是只靠图标自解释。
      expect(find.byType(SettingsMoreEntry), findsOneWidget);
      expect(find.text(SettingsHomeDisclosure.kExpandLabel), findsOneWidget);
      expect(find.text(SettingsHomeDisclosure.kCollapseLabel), findsNothing);
      expect(find.text('其余 3 组 · 12 项'), findsOneWidget);

      // 折叠状态下，其余分组与它们的行一个都不铺。
      for (final t in <String>['书源', '外观', '关于', '书源行0', '外观行0', '关于行0']) {
        expect(find.text(t), findsNothing, reason: '折叠时不该出现：$t');
      }
    });
  });

  group('就地展开 / 收起', () {
    testWidgets('点入口展开其余分组，再点收起；展开态由页面持有', (tester) async {
      final host = await _pump(tester);
      expect(host.expanded, isFalse);

      await tester.tap(find.byType(SettingsMoreEntry));
      await tester.pumpAndSettle();

      expect(host.expanded, isTrue);
      expect(find.text(SettingsHomeDisclosure.kCollapseLabel), findsOneWidget);
      expect(find.text(SettingsHomeDisclosure.kExpandLabel), findsNothing);
      // 首屏的「常用」还在，展开是就地追加，不是换页。
      expect(find.text('深色模式'), findsOneWidget);

      // 第一组就在原地露出来。
      expect(find.text('书源'), findsOneWidget);
      expect(find.text('书源行0'), findsOneWidget);

      // 后面的分组在 ListView 懒构建里，滚到底再看。
      await tester.scrollUntilVisible(find.text('关于行1'), 240);
      expect(find.text('关于'), findsOneWidget);
      expect(find.text('关于行1'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 父级重建（例如状态刷新）不把展开态丢掉：展开态在页面 State 里。
      host.rebuild();
      await tester.pumpAndSettle();
      expect(find.text('关于行1'), findsOneWidget);

      // 收起：入口滚回视口内再点（入口在顶部）。
      await tester.scrollUntilVisible(find.byType(SettingsMoreEntry), -400);
      await tester.tap(find.byType(SettingsMoreEntry));
      await tester.pumpAndSettle();
      expect(host.expanded, isFalse);
      expect(find.text(SettingsHomeDisclosure.kExpandLabel), findsOneWidget);
      expect(find.text('书源'), findsNothing);
      expect(find.text('关于行1'), findsNothing);
    });

    testWidgets('折叠和展开都不出现重复分组标题', (tester) async {
      await _pump(tester);
      expect(find.text('书源'), findsNothing);
      await tester.tap(find.byType(SettingsMoreEntry));
      await tester.pumpAndSettle();
      // 单列里每个分组只铺一次（平板双窗格自己有一份左栏，不走这里）。
      expect(find.text('书源'), findsOneWidget);
      expect(find.text('外观'), findsOneWidget);
    });
  });

  group('大字与深色', () {
    testWidgets('2.5× 字号：折叠与展开都不溢出，入口文案不截断', (tester) async {
      await _pump(tester, textScale: 2.5);
      expect(tester.takeException(), isNull);
      expect(find.text(SettingsHomeDisclosure.kExpandLabel), findsOneWidget);

      await tester.tap(find.byType(SettingsMoreEntry));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 大字下滚一遍，把每组都铺出来，确认没有溢出异常。
      for (var i = 0; i < 12; i++) {
        await tester.drag(find.byType(Scrollable).first, const Offset(0, -200));
        await tester.pump();
        expect(tester.takeException(), isNull);
      }
      await tester.scrollUntilVisible(find.text('关于'), 240);
      expect(find.text('关于'), findsOneWidget);
    });

    testWidgets('深色：入口文字用墨色、箭头用主色，切换后跟着变', (tester) async {
      await _pump(tester);
      Text labelText() =>
          tester.widget<Text>(find.text(SettingsHomeDisclosure.kExpandLabel));
      expect(labelText().style?.color, AppColors.ink);

      AppColors.setDark(true);
      themeSignal.bump();
      await tester.pumpAndSettle();
      expect(labelText().style?.color, AppColors.ink);
      final arrow = tester.widget<Icon>(
        find.byIcon(IosIcons.expand_more_rounded),
      );
      expect(arrow.color, AppColors.accent);
      expect(tester.takeException(), isNull);

      AppColors.setDark(false);
      themeSignal.bump();
      await tester.pumpAndSettle();
      expect(labelText().style?.color, AppColors.ink);
    });
  });

  group('读屏', () {
    testWidgets('入口是按钮节点：label / 计数 / 展开态 / 可点按', (tester) async {
      final handle = tester.ensureSemantics();
      await _pump(tester);

      final collapsed = _nodeWithLabel(
        tester,
        SettingsHomeDisclosure.kExpandLabel,
      );
      expect(collapsed, isNotNull, reason: '入口要有可读 label');
      expect(collapsed!.flagsCollection.isButton, isTrue);
      expect(collapsed.flagsCollection.isExpanded, Tristate.isFalse);
      expect(collapsed.value, '其余 3 组 · 12 项');
      expect(collapsed.hint, contains('展开'));
      expect(
        collapsed.getSemanticsData().hasAction(SemanticsAction.tap),
        isTrue,
      );

      // 用读屏的 tap 动作（不是直接点组件）也能展开，说明语义动作接对了。
      tester.binding.renderViews.first.owner!.semanticsOwner!.performAction(
        collapsed.id,
        SemanticsAction.tap,
      );
      await tester.pumpAndSettle();

      final expanded = _nodeWithLabel(
        tester,
        SettingsHomeDisclosure.kCollapseLabel,
      );
      expect(expanded, isNotNull);
      expect(expanded!.flagsCollection.isExpanded, Tristate.isTrue);
      expect(expanded.hint, contains('收起'));
      expect(
        _nodeWithLabel(tester, SettingsHomeDisclosure.kExpandLabel),
        isNull,
      );

      handle.dispose();
    });
  });

  group('接线（读源码）', () {
    final src = File('lib/ui/settings_page.dart').readAsStringSync();

    test('4 个常用行只有一份构造，并在展开时让位给首屏', () {
      const names = <String>[
        '_pinnedSourcesRow',
        '_pinnedThemeRow',
        '_pinnedSleepRow',
        '_pinnedDownloadRow',
      ];
      for (final name in names) {
        expect(
          RegExp('if \\(includePinned\\)\\s+$name').hasMatch(src),
          isTrue,
          reason: '$name 在 _sections 里必须带 includePinned 守卫，否则展开后会与首屏重复',
        );
        expect(
          '$name('.allMatches(src).length,
          3,
          reason: '$name 应只有 1 处定义 + 2 处调用（_sections 与首屏「常用」）',
        );
      }
    });

    test('手机单列走渐进披露，平板双窗格仍拿全量分组', () {
      expect(src.contains('SettingsHomeDisclosure('), isTrue);
      expect(src.contains('includePinned: false'), isTrue);
      expect(src.contains('SettingsTwoPane('), isTrue);
      expect(src.contains('_moreExpanded'), isTrue);
    });

    test('常用行的原值与跳转没被搬走', () {
      const kept = <String>[
        "title: '书源管理'",
        r"value: '$enabled / $total 启用'",
        "title: '深色模式'",
        "value: const ['跟随系统', '浅色', '深色'][app.themeMode]",
        "onTap: _pickTheme,",
        "title: '定时关闭'",
        'value: sleepTimerLabel(tts.sleepMinutes)',
        'onTap: _pickSleep,',
        "title: '下载'",
        'value: _stats.ready',
        'onTap: _openCacheManager,',
      ];
      for (final s in kept) {
        expect(src.contains(s), isTrue, reason: '常用行少了一段原实现：$s');
      }
    });

    test('SettingsSection 搬到 settings_home.dart 后仍从 settings_page.dart 导出', () {
      expect(
        src.contains("export 'settings_home.dart' show SettingsSection;"),
        isTrue,
      );
      expect(
        File('lib/ui/settings_home.dart').readAsStringSync(),
        contains('class SettingsSection'),
      );
    });
  });
}
