/// AI 对话长按悬浮菜单（批 81 精简版）：
///  - 用户消息：顶部「复制 / 修改 / 追问」，下方只保留「选取文字」；
///  - 模型输出：顶部「复制 / 朗读 / 追问」，下方只保留「选取文字」；
///  - 截图里的其他杂项（喜欢/不喜欢、创建文档、在新对话中继续、分享、
///    收藏、更多 等）一律不显示。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:moyue_reader/assistant/config/ui_prefs.dart';
import 'package:moyue_reader/assistant/core/agent_runner.dart';
import 'package:moyue_reader/assistant/core/llm_fc.dart';
import 'package:moyue_reader/assistant/core/session_store.dart';
import 'package:moyue_reader/assistant/ui/chat_page.dart';
import 'package:moyue_reader/core/theme.dart';
import 'package:moyue_reader/ui/ios27/icons.dart';

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 12; i++) {
    await t.pump(const Duration(milliseconds: 40));
  }
}

const _forbidden = [
  '喜欢',
  '不喜欢',
  '创建文档',
  '在新对话中继续',
  '分享',
  '收藏',
  '更多',
];

void _expectNoJunk() {
  for (final s in _forbidden) {
    expect(find.text(s), findsNothing, reason: '长按菜单不应出现「$s」');
  }
}

void main() {
  testWidgets('用户消息长按：复制/修改/追问 + 选取文字，无杂项', (tester) async {
    final store = SessionStore.instance;
    final prevLast = AssistantPrefs.instance.lastSessionId;
    final s = store.newSession();
    await AssistantPrefs.instance.rememberSession(s.id);
    addTearDown(() => AssistantPrefs.instance.rememberSession(prevLast));
    await store.append(ChatMessage.user('用户长按测试消息'), persist: false);
    await store.append(ChatMessage.assistant('模型长按测试回答'), persist: false);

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

    final userMsg = find.text('用户长按测试消息');
    expect(userMsg, findsWidgets);

    await tester.longPress(userMsg.first);
    await _settle(tester);

    expect(find.text('复制'), findsOneWidget);
    expect(find.text('修改'), findsOneWidget, reason: '用户消息顶部应有「修改」');
    expect(find.text('追问'), findsOneWidget);
    expect(find.text('朗读'), findsNothing, reason: '用户消息不该有「朗读」');
    expect(find.text('选取文字'), findsOneWidget, reason: '下方列表只应保留「选取文字」');
    _expectNoJunk();

    // 顶部三列顺序：复制 → 修改 → 追问。
    final copy = tester.getRect(find.text('复制'));
    final edit = tester.getRect(find.text('修改'));
    final ask = tester.getRect(find.text('追问'));
    expect(copy.center.dx, lessThan(edit.center.dx));
    expect(edit.center.dx, lessThan(ask.center.dx));
    expect((copy.center.dy - edit.center.dy).abs(), lessThan(2.0));
    expect((edit.center.dy - ask.center.dy).abs(), lessThan(2.0));

    // 顶部时刻小字：「今天/昨天/12月16日 HH:mm」。
    final timeHit = find.textContaining(RegExp(r'^(今天|昨天|\d+月\d+日) \d{2}:\d{2}$'));
    expect(timeHit, findsOneWidget, reason: '菜单顶部应显示消息时间');

    // 批 118：整块菜单按 2/3 缩放；批 119：再放大 1/4（×1.25）。
    final menuSize =
        tester.getSize(find.byKey(const ValueKey<String>('msg-context-menu')));
    expect(menuSize.width, closeTo(304 * 2 / 3 * 5 / 4, 0.5));
    final copyText = tester.widget<Text>(find.text('复制'));
    expect(copyText.style?.fontSize, closeTo(9 * 5 / 4, 0.2));
    final topIcon = tester.widget<Icon>(
      find.descendant(
        of: find.byKey(const ValueKey<String>('msg-context-menu')),
        matching: find.byWidgetPredicate(
          (w) => w is Icon && w.icon == IosIcons.copy_rounded,
        ),
      ),
    );
    expect(topIcon.size, closeTo(15 * 5 / 4, 0.5));

    // 点「选取文字」→ 不弹独立对话框，直接在原来的气泡里出现可选字区域。
    await tester.tap(find.text('选取文字'));
    await _settle(tester);
    expect(find.byType(Dialog), findsNothing,
        reason: '「选取文字」不应再弹出独立浮层');
    expect(find.byType(SelectionArea), findsOneWidget,
        reason: '原消息气泡应原地套上 SelectionArea');
    expect(find.text('用户长按测试消息'), findsWidgets);
    expect(find.byType(SelectableText), findsNothing,
        reason: '不应当靠独立 SelectableText 浮层来选字');

    // 右上角「完成」退出选字，恢复普通长按菜单。
    await tester.tap(find.byKey(const ValueKey<String>('msg-select-done')));
    await _settle(tester);
    expect(find.byType(SelectionArea), findsNothing);
    expect(find.text('完成'), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await AgentRunner.instance.stop();
    });
  });

  testWidgets('模型输出长按：复制/朗读/追问 + 选取文字，无杂项', (tester) async {
    final store = SessionStore.instance;
    final prevLast = AssistantPrefs.instance.lastSessionId;
    final s = store.newSession();
    await AssistantPrefs.instance.rememberSession(s.id);
    addTearDown(() => AssistantPrefs.instance.rememberSession(prevLast));
    await store.append(ChatMessage.user('用户长按测试消息'), persist: false);
    await store.append(ChatMessage.assistant('模型长按测试回答'), persist: false);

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

    final aiMsg = find.text('模型长按测试回答');
    expect(aiMsg, findsWidgets);

    await tester.longPress(aiMsg.first);
    await _settle(tester);

    expect(find.text('复制'), findsOneWidget);
    expect(find.text('朗读'), findsOneWidget, reason: '模型输出顶部应有「朗读」');
    expect(find.text('追问'), findsOneWidget);
    expect(find.text('修改'), findsNothing, reason: '模型输出不该有「修改」');
    expect(find.text('选取文字'), findsOneWidget, reason: '下方列表只应保留「选取文字」');
    _expectNoJunk();

    // 顶部三列顺序：复制 → 朗读 → 追问。
    final copy = tester.getRect(find.text('复制'));
    final speak = tester.getRect(find.text('朗读'));
    final ask = tester.getRect(find.text('追问'));
    expect(copy.center.dx, lessThan(speak.center.dx));
    expect(speak.center.dx, lessThan(ask.center.dx));

    // 点「追问」→ 输入框自动填上追问前缀并提示（不碰剪贴板通道，
    // 测试环境没挂 Clipboard mock，await 会悬住）。
    await tester.tap(find.text('追问'));
    await _settle(tester);
    expect(find.text('接着说你想追问什么'), findsOneWidget);
    expect(find.textContaining('关于「模型长按测试回答」'), findsOneWidget,
        reason: '追问应把带前缀的追问句填进输入框');

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await AgentRunner.instance.stop();
    });
  });

  testWidgets('模型输出「选取文字」：在原来的回答气泡内原地选字', (tester) async {
    final store = SessionStore.instance;
    final prevLast = AssistantPrefs.instance.lastSessionId;
    final s = store.newSession();
    await AssistantPrefs.instance.rememberSession(s.id);
    addTearDown(() => AssistantPrefs.instance.rememberSession(prevLast));
    await store.append(ChatMessage.user('用户长按测试消息'), persist: false);
    await store.append(ChatMessage.assistant('模型长按测试回答'), persist: false);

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

    final aiMsg = find.text('模型长按测试回答');
    expect(aiMsg, findsWidgets);
    await tester.longPress(aiMsg.first);
    await _settle(tester);
    await tester.tap(find.text('选取文字'));
    await _settle(tester);

    expect(find.byType(Dialog), findsNothing,
        reason: '模型输出的「选取文字」同样不弹独立框');
    expect(find.byType(SelectionArea), findsOneWidget,
        reason: '原回答气泡应原地进入可选字状态');
    expect(aiMsg, findsWidgets);
    await tester.tap(find.byKey(const ValueKey<String>('msg-select-done')));
    await _settle(tester);
    expect(find.byType(SelectionArea), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await AgentRunner.instance.stop();
    });
  });
}