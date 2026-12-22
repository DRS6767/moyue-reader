/// 回归：详情页「换封面」面板的 **关面板竞态** 与状态归位。
///
/// 事故形态（App 体检报告 `detail_page.dart` 封面候选空指针）：
/// 点封面会开一个「正在去内置书源找封面…」的面板，背后的 `CoverTools.collect`
/// 最长跑 14 秒（原站详情页 + 全源搜索 + 逐张验真）。用户**中途关掉面板**走人
/// 后，`await sheet` 先返回、但 collect 还在跑；等它回来时若仍对已 dispose 的
/// StatefulBuilder 调 `setSheet(...)`，就抛「setState() called after dispose」，
/// 表现为「点封面报错 / 卡住没反应」。
///
/// 修复：`closed` 标志 + `safeSet()`，面板关掉后的任何状态更新一律丢弃；
/// `pick` 成功后的 pop 也只在面板还开着时才做（不再误退详情页）。
///
/// 说明：真机 collect 会跑满十几秒才回来，flutter_test 用假 HTTP（候选恒空、
/// 秒回），无法在测试里复现那段真实网络悬挂。因此这里钉住的是**不变量**：
///   · 面板能正常打开并显示「正在找」；
///   · 面板中途关掉后再放行、再 pump，全程不抛异常（safeSet 丢弃 + 不崩）；
///   · 面板关掉后详情页仍在（不被多余 pop 误退）。
/// 真机上真正消除该竞态的，是 closed/safeSet 这两处守卫（见实现注释）。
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

    // 骨架态首帧就有封面（入口）。**立即**点它 —— 若先跑网络，详情页会切到
    // 错误视图、封面消失，就点不到了。
    final coverFinder = find.byType(Cover).first;
    expect(coverFinder, findsOneWidget, reason: '详情页首帧应已渲染封面（换封面入口）');
    await tester.tap(coverFinder);
    await tester.pump();

    // 面板应已出现（首帧是「正在去内置书源找封面…」）。
    expect(
      find.textContaining('正在去内置书源找封面').evaluate().isNotEmpty ||
          find.textContaining('选一张封面').evaluate().isNotEmpty,
      isTrue,
      reason: '点封面后应弹出换封面面板',
    );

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
