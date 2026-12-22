/// 性能卡 B4：AI 长对话只更新正在变化的内容。
///
/// 以前运行器约 48ms 合并一次通知，对话页每次通知都 setState，把全部轮次、
/// 分支、工具结果重走一遍，并提前构造好每一行。五百轮历史里模型每吐一段字，
/// 这一千行就重算一遍。
/// 这里用真实对话页 + 真实 `SessionStore` / `AgentRunner`，数「整页重建」
/// 「历史重算」「历史行构造」各发生了几次；并打印每次通知后一帧的耗时
/// （本机 Debug、widget 测试环境，只用于新旧对照，不代表真机帧时间）。
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:moyue_reader/assistant/core/agent_runner.dart';
import 'package:moyue_reader/assistant/core/llm_fc.dart';
import 'package:moyue_reader/assistant/core/session_store.dart';
import 'package:moyue_reader/assistant/ui/chat_page.dart';
import 'package:moyue_reader/assistant/ui/render/markdown_view.dart';
import 'package:moyue_reader/assistant/ui/widgets/assistant_widgets.dart';
import 'package:moyue_reader/core/theme.dart';
import 'package:moyue_reader/ui/ios27/icons.dart';

const _turns = 500;
const _notes = 200;

/// 工具结果：约 1.2KB 的 JSON，模拟一次普通检索的返回体。
String _toolResult(int i) => jsonEncode({
  'ok': true,
  'message': '',
  'data': {
    'query': '关键词 $i',
    'items': [
      for (var k = 0; k < 12; k++)
        {
          'title': '第 $i 次检索的第 $k 条笔记标题',
          'snippet': '这是一段用来凑长度的摘要文字，模拟真实工具结果里的正文片段。',
          'score': k / 12,
        },
    ],
  },
});

String _answer(int i) => '回答 $i：这是第 $i 轮的结论。';

/// 往 [sid] 追加一轮完整对话。不落盘。
Future<void> _addTurn(
  SessionStore store,
  String sid,
  int i, {
  bool tool = false,
}) async {
  await store.append(
    ChatMessage.user('问题 $i'),
    sessionId: sid,
    persist: false,
  );
  final s = store.byId(sid)!;
  final ti = s.turns.length - 1;
  Future<void> put(ChatMessage m) => store.appendToBranch(
    m,
    sessionId: sid,
    turnIndex: ti,
    branchIndex: s.turns[ti].active,
    persist: false,
  );

  if (tool) {
    await put(
      ChatMessage(
        role: 'assistant',
        content: '',
        toolCalls: [
          ToolCallReq(id: 'c$i', name: 'lookup_notes', arguments: '{"q":"$i"}'),
        ],
      ),
    );
    await put(ChatMessage.tool('c$i', _toolResult(i)));
  }
  await put(ChatMessage.assistant(_answer(i)));
}

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 12; i++) {
    await t.pump(const Duration(milliseconds: 40));
  }
}

Future<void> _pumpChat(WidgetTester t) async {
  t.view.physicalSize = const Size(390 * 3, 900 * 3);
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    MaterialApp(
      theme: AppTheme.build(),
      home: const Scaffold(body: AssistantChatPage()),
    ),
  );
  await _settle(t);
}

/// 让 [sid] 的这一轮「跑起来」：[_notes] 次尾部通知，每次单独走一帧。
/// 返回每帧耗时（微秒）。
Future<List<int>> _stream(
  WidgetTester t,
  AgentRun run,
  String sid, {
  _Rebuilds? w,
}) async {
  run
    ..sessionId = sid
    ..running = true
    ..streamText = '开始回答。';
  run.notifyListeners();
  await t.pump();
  // 这一帧是「开始运行」，本来就该整页重建：从下一帧开始数。
  w?.reset();
  final out = <int>[];
  final sw = Stopwatch();
  for (var i = 1; i <= _notes; i++) {
    run.streamText += '第 $i 句，模型还在继续写。';
    run.notifyListeners();
    sw
      ..reset()
      ..start();
    await t.pump();
    sw.stop();
    out.add(sw.elapsedMicroseconds);
  }
  return out;
}

String _report(String name, List<int> xs) {
  final s = xs.toList()..sort();
  String pct(int p) => '${s[(s.length - 1) * p ~/ 100]}';
  return 'B4 $name: turns=$_turns notes=${xs.length} '
      'p50_us=${pct(50)} p95_us=${pct(95)} max_us=${s.last}';
}

ScrollController _scrollOf(WidgetTester t) =>
    t.widget<ListView>(find.byType(ListView).first).controller!;

/// 当前挂载的回答正文（含流式气泡），按屏幕位置从上到下。
List<String> _answers(WidgetTester t) {
  final rows = [
    for (final m in t.widgetList<AssistantMarkdown>(
      find.byType(AssistantMarkdown),
    ))
      (t.getTopLeft(find.byWidget(m)).dy, m.text),
  ]..sort((a, b) => a.$1.compareTo(b.$1));
  return [for (final r in rows) r.$2];
}

List<String> _liveTexts(WidgetTester t) => [
  for (final m in t.widgetList<AssistantMarkdown>(find.byType(AssistantMarkdown)))
    if (m.streaming) m.text,
];

/// 谁被重建了：整页、历史里的回答、正在流式输出的那一块。
class _Rebuilds {
  int page = 0;
  int history = 0;
  int live = 0;

  void reset() {
    page = 0;
    history = 0;
    live = 0;
  }

  void bind() {
    debugOnRebuildDirtyWidget = (el, _) {
      final w = el.widget;
      if (w is AssistantChatPage) {
        page++;
      } else if (w is AssistantMarkdown) {
        if (w.streaming) {
          live++;
        } else {
          history++;
        }
      }
    };
  }
}

/// 落盘收尾：最终回答写进会话，运行器停掉并清空实时文本。
Future<void> _finish(
  WidgetTester t,
  AgentRun run,
  String sid,
  String finalText,
) async {
  final s = SessionStore.instance.byId(sid)!;
  final ti = s.turns.length - 1;
  await SessionStore.instance.appendToBranch(
    ChatMessage.assistant(finalText),
    sessionId: sid,
    turnIndex: ti,
    branchIndex: s.turns[ti].active,
    persist: false,
  );
  run
    ..running = false
    ..streamText = ''
    ..streamReasoning = '';
  run.notifyListeners();
  await _settle(t);
}

void main() {
  final store = SessionStore.instance;

  setUp(() async {
    AgentRunner.instance.resetForTest();
    await store.resetForTest();
    AssistantChatPage.debugHistoryWalks = 0;
    AssistantChatPage.debugHistoryRows = 0;
    AssistantChatPage.debugHistoryTurns = 0;
    AssistantChatPage.debugTailBuilds = 0;
    clearMarkdownCache();
  });

  tearDown(() async {
    debugOnRebuildDirtyWidget = null;
    AgentRunner.instance.resetForTest();
    await store.resetForTest();
  });

  /// 造 [_turns] 轮并打开对话页。
  ///
  /// 返回会话 id，以及停在列表顶部那一帧构造了几行历史。
  /// 注意随后会自动跳到最新一轮：跳过去时列表要把中间每一行量一遍高度，
  /// 这是按需列表的固有行为（旧实现跳转时同样要逐行建元素），不算「预建」。
  Future<({String sid, int rowsFirstFrame})> boot(
    WidgetTester t, {
    bool tool = false,
  }) async {
    final sid = store.newSession().id;
    for (var i = 0; i < _turns; i++) {
      await _addTurn(store, sid, i, tool: tool);
    }
    await _pumpChat(t);
    AssistantChatPage.debugHistoryRows = 0;
    store.select(sid);
    await t.pump();
    final rowsFirstFrame = AssistantChatPage.debugHistoryRows;
    await _settle(t);
    return (sid: sid, rowsFirstFrame: rowsFirstFrame);
  }

  for (final tool in const [false, true]) {
    final name = tool ? '带工具调用' : '纯问答';

    testWidgets('$name：$_turns 轮历史，$_notes 次尾部通知，稳定历史不重算', (
      tester,
    ) async {
      final b = await boot(tester, tool: tool);
      final sid = b.sid;
      final firstAnswers = _answers(tester);
      // 跳到最新一轮之后，做一次不改内容的重建：只有挂着的行会重建。
      AssistantChatPage.debugHistoryRows = 0;
      store.select(sid);
      await tester.pump();
      final rowsPerRebuild = AssistantChatPage.debugHistoryRows;
      final turnsAfterFirst = AssistantChatPage.debugHistoryTurns;

      AssistantChatPage.debugHistoryWalks = 0;
      AssistantChatPage.debugHistoryRows = 0;
      final w = _Rebuilds()..bind();
      final run = AgentRunner.instance.of(sid);
      final us = await _stream(tester, run, sid, w: w);
      // ignore: avoid_print
      print(_report(name, us));

      expect(
        b.rowsFirstFrame,
        lessThan(_turns ~/ 4),
        reason: '停在顶部时只构造视口附近的行（共 ${tool ? 1500 : 1000} 行）',
      );
      expect(
        rowsPerRebuild,
        lessThan(_turns ~/ 4),
        reason: '不改内容的重建只重建挂着的行',
      );
      expect(
        turnsAfterFirst,
        _turns,
        reason: '首轮把每一轮各描述一次，之后的重建按版本复用',
      );
      expect(firstAnswers.last, _answer(_turns - 1), reason: '打开时停在最新一轮');
      expect(w.page, 0, reason: '尾部通知不该让整页重建');
      expect(w.history, 0, reason: '历史里的回答一块都不该跟着尾部重建');
      expect(w.live, _notes, reason: '正在输出的那一块必须每次都刷新');
      expect(AssistantChatPage.debugHistoryWalks, 0, reason: '稳定历史不该重算');
      // 跟着输出往下走时，列表底部的高度有一阵只是估算值，偶尔会把视口里那几行
      // 重新挂一遍。这是按需列表的固有行为（旧实现同样会），关键是远少于通知数 ×
      // 行数：旧实现每次通知都构造 1000 / 1500 行。
      expect(AssistantChatPage.debugHistoryRows, lessThan(40));

      // 贴底时跟着输出走；流式内容是最新的。
      final pos = _scrollOf(tester).position;
      expect(pos.extentAfter, lessThan(28), reason: '贴底时要跟着输出走');
      await tester.pump(const Duration(milliseconds: 130));
      expect(_liveTexts(tester).single, contains('第 $_notes 句'));
      run.streamText += '最后再补一句。';
      run.notifyListeners();
      await tester.pump();
      expect(pos.extentAfter, lessThan(28), reason: '节流上屏后仍要贴底');

      // 落盘收尾：同一段话只出现一次，流式气泡消失。
      // 历史里第 499 轮本来就有一条回答；落盘的用另一段文字，才分得清是不是重复。
      const finalText = '流式结束后落盘的最终回答。';
      await _finish(tester, run, sid, finalText);
      expect(
        _answers(tester).where((a) => a == finalText),
        hasLength(1),
        reason: '流式内容转成正式消息后只展示一次',
      );
      expect(_liveTexts(tester), isEmpty);

      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('已提交的历史变化：只重新描述动过的那一轮', (tester) async {
    final sid = (await boot(tester)).sid;
    final run = AgentRunner.instance.of(sid);
    await _stream(tester, run, sid);
    // 先停掉这一轮，下面的比较只看历史。
    run
      ..running = false
      ..streamText = '';
    run.notifyListeners();
    await tester.pump();

    // 流式过程中一次工具调用落盘：当前轮先多一条 tool_calls 消息。
    var s = store.byId(sid)!;
    final ti = s.turns.length - 1;
    Future<void> put(ChatMessage m) => store.appendToBranch(
      m,
      sessionId: sid,
      turnIndex: ti,
      branchIndex: s.turns[ti].active,
      persist: false,
    );

    AssistantChatPage.debugHistoryWalks = 0;
    AssistantChatPage.debugHistoryRows = 0;
    AssistantChatPage.debugHistoryTurns = 0;
    await put(
      ChatMessage(
        role: 'assistant',
        content: '',
        toolCalls: const [
          ToolCallReq(id: 'cx', name: 'lookup_notes', arguments: '{"q":"x"}'),
        ],
      ),
    );
    await tester.pump();
    expect(AssistantChatPage.debugHistoryWalks, 0, reason: '不是整段重算');
    expect(AssistantChatPage.debugHistoryTurns, 1, reason: '只动了最后一轮');
    expect(
      AssistantChatPage.debugHistoryRows,
      lessThan(_turns ~/ 4),
      reason: '只重建视口附近的历史行',
    );

    await put(ChatMessage.tool('cx', _toolResult(0)));
    await tester.pump();
    expect(AssistantChatPage.debugHistoryTurns, 2);
    expect(find.byType(ToolTraceTile), findsWidgets);

    // 重新生成 → 新分支；切回旧分支；删掉这一轮。
    await tester.runAsync(
      () => store.newBranch(sessionId: sid, turnIndex: ti),
    );
    await tester.pump();
    expect(AssistantChatPage.debugHistoryTurns, 3);
    expect(_answers(tester).last, isNot(_answer(_turns - 1)), reason: '新分支只有提问');

    await tester.runAsync(
      () => store.setActiveBranch(
        sessionId: sid,
        turnIndex: ti,
        branchIndex: 0,
      ),
    );
    await tester.pump();
    expect(AssistantChatPage.debugHistoryTurns, 4);
    expect(_answers(tester).last, _answer(_turns - 1), reason: '切回旧分支');

    await tester.runAsync(
      () => store.dropTurn(sessionId: sid, turnIndex: ti),
    );
    await tester.pump();
    s = store.byId(sid)!;
    expect(s.turns.length, _turns - 1);
    expect(_answers(tester).last, _answer(_turns - 2));
    expect(AssistantChatPage.debugHistoryWalks, 0);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('空会话里开始输出：界面要从空态切到流式气泡', (tester) async {
    await _pumpChat(tester);
    final sid = store.current!.id;
    final run = AgentRunner.instance.of(sid);
    run
      ..sessionId = sid
      ..running = true
      ..streamText = '第一句话';
    run.notifyListeners();
    await tester.pump();
    expect(_liveTexts(tester), ['第一句话'], reason: '空态下收到尾部通知也必须显示出来');

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('上滑看历史时不被拉回；回到最新内容后继续跟随', (tester) async {
    final sid = (await boot(tester)).sid;
    final run = AgentRunner.instance.of(sid);
    run
      ..sessionId = sid
      ..running = true
      ..streamText = '正在回答。';
    run.notifyListeners();
    await _settle(tester);

    // 尾部很矮：列表底部的高度是实测值，这里只验证「跟不跟随」本身。
    final pos = _scrollOf(tester).position;
    expect(pos.extentAfter, lessThan(28), reason: '开始时贴底');
    pos.jumpTo(0);
    await _settle(tester);
    expect(pos.extentAfter, greaterThan(28), reason: '应该已经离开底部');

    // 流式继续：位置不动。
    for (var i = 0; i < 20; i++) {
      run.streamText += '又一句。';
      run.notifyListeners();
      await tester.pump();
    }
    expect(pos.pixels, 0, reason: '看历史时不能被拽回底部');
    expect(
      _answers(tester).first,
      _answer(0),
      reason: '现在看到的是最早的历史',
    );
    expect(_liveTexts(tester), isEmpty, reason: '离得很远的流式气泡不预建');

    // 点小圆钮回到最新内容。
    final btn = find.byWidgetPredicate(
      (w) => w is Icon && w.size == 16 && w.icon == IosIcons.keyboard_arrow_down_rounded,
    );
    expect(btn, findsOneWidget);
    await tester.tap(btn);
    await _settle(tester);
    expect(pos.extentAfter, lessThan(28), reason: '回到最新内容后贴底');
    for (var i = 0; i < 5; i++) {
      run.streamText += '再一句。';
      run.notifyListeners();
      await tester.pump();
    }
    expect(pos.extentAfter, lessThan(28), reason: '贴底后继续跟随输出');
    expect(_liveTexts(tester).single, contains('再一句'));

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('切会话不串字：别的会话的实时输出不会跟过来', (tester) async {
    final sid = (await boot(tester)).sid;
    final other = store.newSession().id;
    await _addTurn(store, other, 900);

    final run = AgentRunner.instance.of(sid);
    run
      ..sessionId = sid
      ..running = true
      ..streamText = '这是 A 会话的半截回答';
    run.notifyListeners();
    await tester.pump();

    store.select(other);
    await _settle(tester);
    expect(_liveTexts(tester), isEmpty, reason: 'B 会话里不该出现 A 的流式内容');
    expect(_answers(tester), [_answer(900)]);

    // A 还在跑：它的通知不该让 B 这页重建。
    final w = _Rebuilds()..bind();
    for (var i = 0; i < 10; i++) {
      run.streamText += 'A 继续写。';
      run.notifyListeners();
      await tester.pump();
    }
    expect(w.page, 0, reason: '别的会话的通知不该重建这一页');
    expect(_liveTexts(tester), isEmpty);

    // 切回 A：实时内容还在。
    store.select(sid);
    await _settle(tester);
    run.notifyListeners();
    await tester.pump();
    expect(_liveTexts(tester).single, contains('A 继续写'));

    // 删掉 A：它的内容不再出现。
    await tester.runAsync(() => store.deleteSession(sid));
    await _settle(tester);
    expect(store.current?.id, isNot(sid));
    expect(
      _answers(tester).any((a) => a.contains('A 会话的半截回答')),
      isFalse,
      reason: '会话删掉后不能还挂着它的实时内容',
    );

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('超长单条回答：尾部照常逐次刷新，历史不受影响', (tester) async {
    final sid = (await boot(tester)).sid;
    final run = AgentRunner.instance.of(sid);
    final w = _Rebuilds()..bind();
    run
      ..sessionId = sid
      ..running = true
      ..streamText = '';
    run.notifyListeners();
    await tester.pump();

    w.reset();
    // 每次约 300 字、带 Markdown 结构的分段，200 次后约 6 万字。
    final sw = Stopwatch();
    final us = <int>[];
    for (var i = 1; i <= _notes; i++) {
      run.streamText +=
          '## 第 $i 节\n\n${'这是一段比较长的正文，用来模拟模型一口气写出的长回答。' * 10}\n\n'
          '- 要点一：第 $i 节的第一个要点\n- 要点二：第 $i 节的第二个要点\n\n';
      run.notifyListeners();
      sw
        ..reset()
        ..start();
      await tester.pump();
      sw.stop();
      us.add(sw.elapsedMicroseconds);
      // 流式正文有 120ms 节流：隔几次走一次时钟，让它真的重新排版。
      if (i % 5 == 0) await tester.pump(const Duration(milliseconds: 130));
    }
    // ignore: avoid_print
    print(_report('超长单条', us));
    expect(w.history, lessThan(10), reason: '历史块只在偶尔重新挂载时才重建');
    expect(w.live, greaterThanOrEqualTo(_notes), reason: '尾部每次都要刷新');
    expect(run.streamText.length, greaterThan(50000));

    await tester.pumpWidget(const SizedBox());
  });
}
