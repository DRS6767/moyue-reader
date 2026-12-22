/// 模型上拉框（批 81 精简版）：只剩档案列表，不再有「联网搜索 / 模型思考」开关。
///
/// 锁三件事：① 上拉框里没有任何 Switch，也不出现「联网搜索」「模型思考」文字；
/// ② 档案列表仍能点选并高亮；③ 点「完成」回传后当前档案真切过去了，
/// 且不再顺手改 prefs 里的思考开关。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:moyue_reader/assistant/config/profile.dart';
import 'package:moyue_reader/assistant/config/profile_store.dart';
import 'package:moyue_reader/assistant/config/ui_prefs.dart';
import 'package:moyue_reader/assistant/core/agent_runner.dart';
import 'package:moyue_reader/assistant/ui/chat_page.dart';
import 'package:moyue_reader/core/theme.dart';

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 10; i++) {
    await t.pump(const Duration(milliseconds: 40));
  }
}

void main() {
  testWidgets('上拉框：无旧开关，选档案点完成 → 当前档案真切过去', (tester) async {
    final prefs = AssistantPrefs.instance;
    await prefs.setModelThinking(true);

    final store = ProfileStore.instance;
    final p1 = AiProfile(
      id: 'batch81_sheet_a',
      name: '渠道甲',
      baseUrl: 'http://127.0.0.1:1',
      model: 'm-a',
    );
    final p2 = AiProfile(
      id: 'batch81_sheet_b',
      name: '渠道乙',
      baseUrl: 'http://127.0.0.1:2',
      model: 'm-b',
    );
    await store.upsert(p1);
    await store.upsert(p2);
    await store.setActive(p1.id);
    addTearDown(() async {
      await store.setActive(p1.id);
      await prefs.setModelThinking(true);
    });

    tester.view.physicalSize = const Size(390 * 3, 900 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(),
        home: const Scaffold(body: AssistantChatPage()),
      ),
    );
    await _settle(tester);

    // 打开上拉框：左侧会话栏底部「更多」菜单里的「模型与接口」。
    await tester.tap(find.byTooltip('打开侧边栏'));
    await _settle(tester);
    await tester.tap(find.byTooltip('更多'));
    await _settle(tester);
    await tester.tap(find.text('模型与接口'));
    await _settle(tester);

    expect(find.text('模型'), findsWidgets, reason: '上拉框标题应为「模型」');
    expect(find.text('切换模型'), findsOneWidget);
    expect(find.text('完成'), findsOneWidget);

    // 旧的两个开关必须彻底消失。
    expect(find.byType(Switch), findsNothing, reason: '上拉框里不该再有 Switch');
    expect(find.text('联网搜索'), findsNothing, reason: '「联网搜索」旧开关行应已删除');
    expect(find.text('模型思考'), findsNothing, reason: '「模型思考」旧开关行应已删除');

    // 档案列表还在，且两份都能看到。
    expect(find.text('渠道甲'), findsWidgets);
    expect(find.text('渠道乙'), findsWidgets);

    await tester.tap(find.text('渠道乙').last);
    await _settle(tester);
    await tester.tap(find.text('完成'));
    await _settle(tester);

    expect(store.active?.id, p2.id, reason: '点「完成」后应切到选中的「渠道乙」');
    expect(prefs.modelThinking, isTrue,
        reason: '上拉框不再管思考开关，关闭后 prefs 不应被改');

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await AgentRunner.instance.stop();
    });
  });
}