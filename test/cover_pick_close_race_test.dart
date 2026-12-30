/// 回归：详情页放大看图页 / 自由关键词换封面面板的**关面板竞态**与状态归位。
///
/// 旧事故形态（detail_page.dart 封面候选空指针）：点封面会直接弹「正在去内置书源找封面…」
/// 的面板，CoverTools.collect 最长跑 14 秒；中途关掉面板后 await sheet 先返回，但 collect
/// 还在跑，回来时若对已 dispose 的 StatefulBuilder 调 setSheet 就抛 setState-after-dispose。
/// 现在封面点击先进放大看图页，点「换封面」才进自由关键词搜索面板；closed/safeSet 守卫
/// 仍保留。这里钉住的是不变量：
///   · 点封面 → 放大页出现「保存图片 / 换封面」；
///   · 放大页点「换封面」→ 搜索面板出现「搜索封面」；
///   · 搜索面板中途关掉后再放行、再 pump，全程不抛异常（safeSet 丢弃），也不误退详情页。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/source_repo.dart';
import 'package:moyue_reader/main.dart' as m;
import 'package:moyue_reader/ui/detail_page.dart';
import 'package:moyue_reader/ui/widgets.dart';

const Book _book = Book(
  name: '测试之书',
  author: '某作者',
  coverUrl: 'https://example.invalid/c.jpg',
  bookUrl: 'https://example.invalid/book/1',
  sourceUrl: 'https://example.invalid',
  sourceName: '示例源',
);

Widget _host(Widget child) => MaterialApp(home: child);

void main() {
  setUpAll(() {
    m.app = AppState();
    m.sources = SourceRepo();
    m.sources.registerBuiltin(BookSource(name: '示例源', url: _book.sourceUrl));
  });

  testWidgets('换封面面板：打开→中途关闭→再放行，不抛 setState-after-dispose', (tester) async {
    await tester.pumpWidget(_host(const DetailPage(book: _book)));

    // 首帧有封面：点它进放大看图页（不再直接弹搜索面板，也不触发 collect）。
    final coverFinder = find.byType(Cover).first;
    expect(coverFinder, findsOneWidget, reason: '详情页首帧应已渲染封面');
    await tester.tap(coverFinder);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('保存图片'), findsOneWidget, reason: '放大页应有「保存图片」按钮');
    expect(find.text('换封面'), findsOneWidget, reason: '放大页应有「换封面」按钮');

    expect(find.text('保存图片'), findsOneWidget, reason: '放大页应有「保存图片」按钮');
    expect(find.text('换封面'), findsOneWidget, reason: '放大页应有「换封面」按钮');

    // 由放大页点「换封面」进入自由关键词搜索面板。
    // 放大页会先吸收一小段点击（防快速双击穿透），约 180ms 后再关页弹面板。
    await tester.tap(find.text('换封面'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('搜索封面'), findsWidgets, reason: '换封面应进入搜索面板');

    // 用户中途关掉面板：弹掉最上层 route（sheet）。
    final ctx = tester.element(find.byType(DetailPage));
    Navigator.of(ctx).pop();
    await tester.pump();

    // 放行后台（若 collect 尚未返回），再多 pump 几次让异步回调落地。
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1200)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(
      tester.takeException(),
      isNull,
      reason: '面板关闭后 collect 返回不得再对死 State 调 setState',
    );
    expect(find.byType(DetailPage), findsOneWidget, reason: '面板关闭后不应误退详情页');
  });
}
