/// 会话列表删除按钮：点一下 + 确认后，会话必须从存储和列表里一起消失。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:moyue_reader/assistant/core/agent_runner.dart';
import 'package:moyue_reader/assistant/core/session_store.dart';
import 'package:moyue_reader/assistant/ui/chat_page.dart';
import 'package:moyue_reader/core/theme.dart';

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 12; i++) {
    await t.pump(const Duration(milliseconds: 40));
  }
}

void main() {
  testWidgets('删除对话：确认后从侧栏和 SessionStore 移除', (tester) async {
    final store = SessionStore.instance;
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

    final targetId = store.current?.id ?? store.sessions.first.id;
    expect(store.byId(targetId), isNotNull);

    // 打开左侧会话抽屉。
    await tester.tap(find.byTooltip('打开侧边栏'));
    await _settle(tester);

    // 每行都有明显可见的删除键。
    final deleteButtons = find.byTooltip('删除对话');
    expect(deleteButtons, findsWidgets, reason: '会话行没有删除按钮');

    // 找到目标会话那一行（Dismissible 自身就带 ValueKey(s.id)）里的删除按钮。
    final targetRow = find.byKey(ValueKey(targetId));
    expect(targetRow, findsOneWidget);
    await tester.tap(
      find.descendant(of: targetRow, matching: find.byTooltip('删除对话')),
      warnIfMissed: false,
    );
    await _settle(tester);

    expect(find.text('删除这个对话'), findsOneWidget, reason: '点删除没有弹出确认框');
    await tester.tap(find.text('删除'));
    await _settle(tester);

    expect(store.byId(targetId), isNull, reason: '确认后会话还留在 SessionStore 里');
    expect(
      find.byKey(ValueKey(targetId)),
      findsNothing,
      reason: '确认后会话行还留在侧栏里',
    );

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await AgentRunner.instance.stop();
    });
  });
}