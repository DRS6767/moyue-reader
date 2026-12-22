/// 展开状态的跨销毁存活（v1.26.83）。
///
/// 对话页是 `ListView(children:)`：滑出缓存区的子元素会被**销毁**，滑回来时
/// 重新创建。展开态原本只存在组件私有字段里，于是「往下翻两屏再翻回来，
/// 刚点开的那张卡自己合上了」。这里用的做法是把状态写进 `PageStorage`
/// （`Navigator` 每条路由自带一个 bucket）。
///
/// 所以测试的核心不是「点一下会变」，而是**把它从树上摘掉再挂回去**还开着。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/tools/tool.dart';
import 'package:moyue_reader/assistant/ui/widgets/assistant_widgets.dart';
import 'package:moyue_reader/assistant/ui/widgets/expand_state.dart';
import 'package:moyue_reader/core/theme.dart';

/// 用一个真实 `Navigator` 包着，才能拿到 `PageStorage`。
/// 内容由一个 `ValueNotifier` 控制：置 false 时把它从树上彻底撤掉 —— 模拟
/// `ListView` 卸载滑出屏幕的子元素。
Widget _host(ValueNotifier<bool> mounted, Widget child) {
  return MaterialApp(
    home: Scaffold(
      backgroundColor: AppColors.bg,
      body: ValueListenableBuilder<bool>(
        valueListenable: mounted,
        builder: (_, on, __) => on
            ? SingleChildScrollView(child: child)
            : const SizedBox.shrink(),
      ),
    ),
  );
}

Widget _card(String persistId) => ToolTraceTile(
  name: 'web_search',
  persistId: persistId,
  result: OpResult.ok('', data: {'query': '关键词', 'items': const []}),
  details: const Text('DETAILS-BODY'),
);

void main() {
  group('ToolTraceTile 展开态跨销毁存活', () {
    testWidgets('展开 → 卸载 → 重新挂上，仍然是展开的', (tester) async {
      final alive = ValueNotifier<bool>(true);
      addTearDown(alive.dispose);

      await tester.pumpWidget(_host(alive, _card('s1:0:3')));
      expect(find.text('DETAILS-BODY'), findsNothing);

      await tester.tap(find.byType(InkWell).first);
      await tester.pumpAndSettle();
      expect(find.text('DETAILS-BODY'), findsOneWidget);

      // 模拟滑出缓存区：整棵子树被销毁
      alive.value = false;
      await tester.pumpAndSettle();
      expect(find.text('DETAILS-BODY'), findsNothing);

      // 滑回来：重新创建，但状态应该被恢复
      alive.value = true;
      await tester.pumpAndSettle();
      expect(find.text('DETAILS-BODY'), findsOneWidget);
    });

    testWidgets('收起后卸载再回来，仍然收起', (tester) async {
      final alive = ValueNotifier<bool>(true);
      addTearDown(alive.dispose);

      await tester.pumpWidget(_host(alive, _card('s1:0:4')));
      await tester.tap(find.byType(InkWell).first);
      await tester.pumpAndSettle();
      await tester.tap(find.byType(InkWell).first); // 再收起来
      await tester.pumpAndSettle();
      expect(find.text('DETAILS-BODY'), findsNothing);

      alive.value = false;
      await tester.pumpAndSettle();
      alive.value = true;
      await tester.pumpAndSettle();
      expect(find.text('DETAILS-BODY'), findsNothing, reason: '收起也是用户的选择');
    });

    testWidgets('不同 persistId 各记各的，互不串', (tester) async {
      final alive = ValueNotifier<bool>(true);
      addTearDown(alive.dispose);

      await tester.pumpWidget(_host(alive, _card('s1:0:5')));
      await tester.tap(find.byType(InkWell).first);
      await tester.pumpAndSettle();
      expect(find.text('DETAILS-BODY'), findsOneWidget);

      // 换成另一张卡（别的键）：不该继承上一张的展开态
      alive.value = false;
      await tester.pumpAndSettle();
      await tester.pumpWidget(_host(alive, _card('s9:7:1')));
      await tester.pumpAndSettle();
      alive.value = true;
      await tester.pumpAndSettle();
      expect(find.text('DETAILS-BODY'), findsNothing);
    });

    testWidgets('没有 persistId 时行为不变（单测/临时挂载场景）', (tester) async {
      final alive = ValueNotifier<bool>(true);
      addTearDown(alive.dispose);

      await tester.pumpWidget(
        _host(
          alive,
          ToolTraceTile(
            name: 'web_search',
            result: OpResult.ok(''),
            details: const Text('DETAILS-BODY'),
          ),
        ),
      );
      await tester.tap(find.byType(InkWell).first);
      await tester.pumpAndSettle();
      expect(find.text('DETAILS-BODY'), findsOneWidget);

      alive.value = false;
      await tester.pumpAndSettle();
      alive.value = true;
      await tester.pumpAndSettle();
      // 没有键就不持久化，回到默认收起 —— 这是明确的取舍，不是 bug
      expect(find.text('DETAILS-BODY'), findsNothing);
    });
  });

  group('实时卡 → 历史卡 交棒（v1.26.85）', () {
    // 工具卡在一轮里有两条轨道：流式时由实时层画（`AgentRunner.tools`），
    // 结果落盘后由历史层画（会话里的 tool 消息）。两张卡是**同一个 widget**，
    // 唯一能连起来的线是持久化键 —— 键一致，用户点开的卡在交棒那一刻还开着；
    // 键不一致，卡片会当着他的面自己合上。
    testWidgets('同一个 callId 键：交棒后仍是展开的', (tester) async {
      final alive = ValueNotifier<bool>(true);
      addTearDown(alive.dispose);

      // 流式阶段的实时卡
      await tester.pumpWidget(_host(alive, _card('call:c1')));
      await tester.tap(find.byType(InkWell).first);
      await tester.pumpAndSettle();
      expect(find.text('DETAILS-BODY'), findsOneWidget);

      // 落盘：实时卡被收掉
      alive.value = false;
      await tester.pumpAndSettle();
      expect(find.text('DETAILS-BODY'), findsNothing);

      // 历史卡上线（另一个位置、另一个实例，但同一个 callId 键）
      await tester.pumpWidget(_host(alive, _card('call:c1')));
      await tester.pumpAndSettle();
      alive.value = true;
      await tester.pumpAndSettle();
      expect(
        find.text('DETAILS-BODY'),
        findsOneWidget,
        reason: '交棒不是「重新开始」，用户点开的卡要跟着过去',
      );
    });

    testWidgets('旧的两套键（live: vs 位置键）交棒会丢 —— 这就是要改的原因', (tester) async {
      final alive = ValueNotifier<bool>(true);
      addTearDown(alive.dispose);

      await tester.pumpWidget(_host(alive, _card('live:c1')));
      await tester.tap(find.byType(InkWell).first);
      await tester.pumpAndSettle();
      expect(find.text('DETAILS-BODY'), findsOneWidget);

      alive.value = false;
      await tester.pumpAndSettle();
      await tester.pumpWidget(_host(alive, _card('s1:0:3')));
      await tester.pumpAndSettle();
      alive.value = true;
      await tester.pumpAndSettle();
      expect(find.text('DETAILS-BODY'), findsNothing);
    });
  });

  group('readExpandState / writeExpandState', () {
    testWidgets('没有 PageStorage 祖先时读写都是安全的空操作', (tester) async {
      // 直接挂在 MaterialApp.home 下但不经过 Navigator 的独立子树，
      // 用 Builder 取 context 验证「不抛」。
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              expect(readExpandState(context, 'k'), isNull);
              writeExpandState(context, 'k', true);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
    });

    testWidgets('写进去再读出来是同一个值（同一条路由内）', (tester) async {
      late BuildContext ctx;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              ctx = context;
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      writeExpandState(ctx, 'probe', true);
      expect(readExpandState(ctx, 'probe'), isTrue);
      writeExpandState(ctx, 'probe', false);
      expect(readExpandState(ctx, 'probe'), isFalse);
    });
  });
}