/// 深浅色切换「跟着变」回归（批 81）。
///
/// 用户反馈：切换深色 / 浅色后，阅读报告页（今天已读 … / 目标 … 分钟）
/// 与书架上的阅读打卡条还停在旧色板。
///
/// 根因：`AppColors` 是静态可变色板，读它的 `build` 必须通过
/// `ThemeScope.watch(context)` 注册依赖才会在 `themeSignal.bump()` 时重跑。
/// 这两块一个挂在 `MaterialPageRoute` 缓存页上、一个是 `const _ReadingCheckIn()`，
/// 父级重建都传不进去。
///
/// 本文件钉住：
///   1. `ReadingReportPage` 在 `ThemeScope` 下随深/浅切换更新底色和文字色；
///   2. 书架上 `const _ReadingCheckIn()` 打卡条随深/浅切换更新文字色；
///   3. 来回切换都能跟着变（不是只变一次）。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/ios27.dart';
import 'package:moyue_reader/core/theme.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/main.dart' as m;
import 'package:moyue_reader/ui/ios27/page_chrome.dart';
import 'package:moyue_reader/ui/reading_report_page.dart';
import 'package:moyue_reader/ui/shelf_page.dart';

class _Host extends StatefulWidget {
  const _Host({required this.child});

  final Widget child;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  void toggle(bool dark) {
    AppColors.setDark(dark);
    themeSignal.bump();
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      builder: (context, child) => ThemeScope(
        signal: themeSignal,
        child: child ?? const SizedBox.shrink(),
      ),
      home: widget.child,
    );
  }
}

// 透明 Scaffold 只承载提示，页面的渐变底色由 PageChrome 提供。
Color _reportBg(WidgetTester tester) =>
    tester.widget<PageChrome>(find.byType(PageChrome)).background!;

void main() {
  tearDown(() => AppColors.setDark(false));

  testWidgets('ReadingReportPage 随深浅切换更新底色与标题色', (tester) async {
    // const 页面：模拟 MaterialPageRoute 缓存 / IndexedStack 里同一个 widget 实例。
    await tester.pumpWidget(const _Host(child: ReadingReportPage()));
    await tester.pump();

    expect(_reportBg(tester), Ios27Colors.light['bg']);
    expect(
      tester.widget<Text>(find.text('历史')).style?.color,
      Ios27Colors.light['accent'],
    );

    tester.state<_HostState>(find.byType(_Host)).toggle(true);
    await tester.pumpAndSettle();

    expect(_reportBg(tester), Ios27Colors.dark['bg']);
    expect(
      tester.widget<Text>(find.text('历史')).style?.color,
      Ios27Colors.dark['accent'],
      reason: '切深色后阅读报告页文字应换深色色板，不再停在旧色',
    );

    tester.state<_HostState>(find.byType(_Host)).toggle(false);
    await tester.pumpAndSettle();

    expect(_reportBg(tester), Ios27Colors.light['bg']);
    expect(
      tester.widget<Text>(find.text('历史')).style?.color,
      Ios27Colors.light['accent'],
    );
  });

  testWidgets('书架阅读打卡条（const _ReadingCheckIn）随深浅切换更新文字色', (tester) async {
    final state = AppState();
    m.app = state;
    state.shelf
      ..clear()
      ..addAll(<ShelfItem>[
        ShelfItem(
          book: const Book(
            name: '甲书',
            bookUrl: 'http://s/1',
            sourceUrl: 'http://s',
            sourceName: '源',
          ),
          chapterCount: 100,
          chapterIndex: 10,
          updatedAt: 100,
        ),
      ]);

    await tester.pumpWidget(const _Host(child: Scaffold(body: ShelfPage())));
    await tester.pump();

    // 打卡条尾部固定有「报告」二字（T.caption → AppColors.inkSoft）。
    final report = find.text('报告');
    expect(report, findsWidgets, reason: '书架打卡条应已渲染');
    expect(
      tester.widget<Text>(report.first).style?.color,
      Ios27Colors.light['inkSoft'],
    );

    tester.state<_HostState>(find.byType(_Host)).toggle(true);
    await tester.pumpAndSettle();

    expect(
      tester.widget<Text>(report.first).style?.color,
      Ios27Colors.dark['inkSoft'],
      reason: '切深色后书架打卡条文字应换深色色板（const 子项也要跟着变）',
    );

    tester.state<_HostState>(find.byType(_Host)).toggle(false);
    await tester.pumpAndSettle();
    expect(
      tester.widget<Text>(report.first).style?.color,
      Ios27Colors.light['inkSoft'],
    );
  });
}
