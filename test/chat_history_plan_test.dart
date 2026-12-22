/// 性能卡 B4：对话历史的轻量描述（纯逻辑，不出组件）。
///
/// 重点两件事：① 描述出来的每一行与旧实现 `_renderMessages` 的取舍逐条一致；
/// ② 版本没变的轮次不重新描述。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/core/llm_fc.dart';
import 'package:moyue_reader/assistant/core/session.dart';
import 'package:moyue_reader/assistant/core/session_store.dart';
import 'package:moyue_reader/assistant/ui/chat_history_plan.dart';

const _turns = 500;

SessionTurn _turn(
  int i, {
  bool tool = false,
  String user = '问题 ',
  String answer = '答 ',
}) {
  return SessionTurn(
    branches: [
      TurnBranch(
        createdAt: 100 + i,
        messages: [
          ChatMessage.user('$user$i'),
          if (tool) ...[
            ChatMessage(
              role: 'assistant',
              content: '',
              toolCalls: [
                ToolCallReq(id: 'c$i', name: 'lookup_notes', arguments: '{"q":"$i"}'),
              ],
            ),
            ChatMessage.tool('c$i', '{"ok":true,"data":{"n":$i}}'),
          ],
          ChatMessage.assistant('$answer$i'),
        ],
      ),
    ],
  );
}

AssistantSession _session(
  String id, {
  bool tool = false,
  int n = _turns,
  String answer = '答 ',
}) => AssistantSession(
  id: id,
  title: 't',
  createdAt: 1,
  updatedAt: 2,
  turns: [for (var i = 0; i < n; i++) _turn(i, tool: tool, answer: answer)],
);

/// 旧实现的取舍，原样照抄一遍当参照。
List<(int, int)> _reference(AssistantSession s) {
  final out = <(int, int)>[];
  for (var ti = 0; ti < s.turns.length; ti++) {
    final turn = s.turns[ti];
    if (turn.branches.length > 1) out.add((ti, -1));
    final msgs = turn.current.messages;
    for (var k = 0; k < msgs.length; k++) {
      final m = msgs[k];
      if (m.role == 'user' && m.content.trim().isNotEmpty) out.add((ti, k));
      if (m.role == 'assistant' && m.content.trim().isNotEmpty) {
        out.add((ti, k));
      }
      if (m.role == 'tool') out.add((ti, k));
    }
  }
  return out;
}

/// 按描述走一遍，取出每个子项对应的消息正文（分支切换条记成 `‹n›`）。
List<String> _texts(ChatHistoryPlan plan, AssistantSession s) => [
  for (var c = 0; c < plan.childCount; c++)
    switch (plan.slotAt(c)) {
      ChatHistorySlot(isBranchBar: true, turn: final ti) =>
        '‹${s.turns[ti].branches.length}›',
      ChatHistorySlot(turn: final ti, message: final k) =>
        s.turns[ti].current.messages[k].content,
    },
];

void main() {
  group('行数与取舍', () {
    test('$_turns 轮纯问答：$_turns 个子项对 ${_turns * 2} 行，顺序与旧实现一致', () {
      final s = _session('s_plain');
      final plan = ChatHistoryPlan()..sync(s);
      expect(plan.childCount, _turns * 2);
      final ref = _reference(s);
      expect(ref, hasLength(_turns * 2));
      for (var c = 0; c < plan.childCount; c++) {
        final slot = plan.slotAt(c);
        expect((slot.turn, slot.message), ref[c], reason: '第 $c 个子项');
      }
      final texts = _texts(plan, s);
      expect(texts.first, '问题 0');
      expect(texts.last, '答 ${_turns - 1}');
      // 问答成对
      for (var i = 0; i < _turns; i++) {
        expect(texts[2 * i], '问题 $i');
        expect(texts[2 * i + 1], '答 $i');
      }
    });

    test('带工具调用：提问、工具轨迹、回答各占一行，空的 assistant 不占', () {
      final s = _session('s_tool', tool: true, n: 40);
      final plan = ChatHistoryPlan()..sync(s);
      expect(plan.childCount, 40 * 3);
      final ref = _reference(s);
      for (var c = 0; c < plan.childCount; c++) {
        expect((plan.slotAt(c).turn, plan.slotAt(c).message), ref[c]);
      }
      expect(_texts(plan, s).take(3).toList(), [
        '问题 0',
        '{"ok":true,"data":{"n":0}}',
        '答 0',
      ]);
    });

    test('空正文、纯空白的提问都不占行；工具消息总是占', () {
      final s = AssistantSession(
        id: 's_edge',
        title: 't',
        createdAt: 1,
        updatedAt: 2,
        turns: [
          SessionTurn(
            branches: [
              TurnBranch(
                messages: [
                  ChatMessage.user('   '),
                  ChatMessage(role: 'assistant', content: ''),
                  ChatMessage.tool('x', '结果'),
                  ChatMessage.system('系统消息不显示'),
                ],
              ),
            ],
          ),
        ],
      );
      final plan = ChatHistoryPlan()..sync(s);
      expect(plan.childCount, 1);
      expect(plan.slotAt(0).message, 2);
      expect(plan.entry(0).answerIdx, -1);
    });

    test('多分支：每个子项记着当时的分支号；最终回答是最后一条有正文的 assistant', () {
      final s = AssistantSession(
        id: 's_branch',
        title: 't',
        createdAt: 1,
        updatedAt: 2,
        turns: [
          SessionTurn(
            active: 1,
            branches: [
              TurnBranch(messages: [ChatMessage.user('问'), ChatMessage.assistant('答一')]),
              TurnBranch(
                messages: [
                  ChatMessage.user('问'),
                  ChatMessage.assistant('先想想'),
                  ChatMessage.tool('c', '结果'),
                  ChatMessage.assistant('答二'),
                ],
              ),
            ],
          ),
        ],
      );
      final plan = ChatHistoryPlan()..sync(s);
      expect(plan.childCount, 5, reason: '分支切换条 + 提问 + 两段正文 + 工具');
      expect(plan.slotAt(0).isBranchBar, isTrue);
      expect(plan.slotAt(0).active, 1);
      expect(plan.slotAt(1).message, 0);
      expect(plan.slotAt(2).message, 1);
      expect(plan.slotAt(3).message, 2);
      expect(plan.slotAt(4).message, 3);
      expect(plan.entry(0).answerIdx, 3, reason: '最终回答是最后一条有正文的 assistant');
      expect(plan.entry(0).hasBranchBar, isTrue);
      expect(_texts(plan, s), ['‹2›', '问', '先想想', '结果', '答二']);
    });
  });

  group('按版本复用', () {
    test('$_turns 轮：只描述一次；没变就什么都不做；动哪轮只重算哪轮', () {
      final s = _session('s_reuse');
      final plan = ChatHistoryPlan();
      plan.sync(s);
      expect(plan.debugTurns, _turns);
      expect(plan.debugFullWalks, 1);

      plan.sync(s);
      expect(plan.debugTurns, _turns, reason: '没变的轮次不重新描述');

      // 往第 7 轮回填一条工具结果：条数变了。
      s.turns[7].current.messages.add(ChatMessage.tool('c7', '结果'));
      plan.sync(s);
      expect(plan.debugTurns, _turns + 1);
      expect(plan.debugFullWalks, 1, reason: '不是整段重算');
      expect(plan.childCount, _turns * 2 + 1);
      expect(plan.slotAt(14).message, 0);
      expect(plan.slotAt(15).message, 1);
      expect(plan.slotAt(16).message, 2, reason: '第 7 轮回填的工具结果排在它原有消息之后');

      // 同长度编辑（原地替换第 9 轮的回答）也算变化。
      s.turns[9].current.messages[1] = ChatMessage.assistant('改写');
      plan.sync(s);
      expect(plan.debugTurns, _turns + 2);
      expect(_texts(plan, s)[19], '问题 9');
      expect(_texts(plan, s)[20], '改写');

      // 切换第 3 轮到另一个分支。
      s.turns[3].branches.add(TurnBranch(messages: [ChatMessage.user('问'), ChatMessage.assistant('另一版')]));
      plan.sync(s);
      expect(plan.debugTurns, _turns + 3, reason: '新增分支只动了这一轮');
      expect(plan.slotAt(6).isBranchBar, isTrue, reason: '第 3 轮现在有分支切换条');
      s.turns[3].active = 1;
      plan.sync(s);
      expect(plan.debugTurns, _turns + 4);
      expect(_texts(plan, s).sublist(6, 9), ['‹2›', '问', '另一版']);
    });

    test('删掉一轮之后下标顺移，描述跟着重排，内容仍然对得上', () {
      final s = _session('s_drop', n: 50);
      final plan = ChatHistoryPlan()..sync(s);
      s.turns.removeAt(0);
      plan.sync(s);
      expect(plan.childCount, 49 * 2);
      final texts = _texts(plan, s);
      expect(texts.first, '问题 1');
      expect(texts.last, '答 49');
      for (var c = 0; c < plan.childCount; c++) {
        expect((plan.slotAt(c).turn, plan.slotAt(c).message), _reference(s)[c]);
      }
    });

    test('换了会话（哪怕 id 相同、对象不同）就整段重来', () {
      final plan = ChatHistoryPlan()..sync(_session('s_a', n: 10));
      expect(plan.debugFullWalks, 1);
      plan.sync(_session('s_a', n: 10, answer: '别的 '));
      expect(plan.debugFullWalks, 2);
      expect(plan.debugTurns, 20);
      plan.sync(null);
      expect(plan.childCount, 0);
      expect(plan.sessionId, isNull);
    });
  });

  group('子项下标与身份互为逆运算', () {
    test('每个子项都能由位置查到身份，再由身份查回同一个位置', () {
      final s = _session('s_index', tool: true, n: 60);
      final plan = ChatHistoryPlan()..sync(s);
      for (var c = 0; c < plan.childCount; c++) {
        expect(plan.childIndexOf(plan.slotAt(c)), c, reason: '第 $c 个子项');
      }
      final slot = plan.slotAt(5);
      expect(slot, ChatHistorySlot('s_index', 1, 0, 3));
      expect(slot.persistId, 's_index:1:3');
      expect(slot.hashCode, ChatHistorySlot('s_index', 1, 0, 3).hashCode);

      // 切到别的会话 / 别的分支：旧行不再对应任何位置。
      expect(plan.childIndexOf(ChatHistorySlot('s_other', 1, 0, 2)), isNull);
      expect(plan.childIndexOf(ChatHistorySlot('s_index', 1, 1, 2)), isNull);
      expect(plan.childIndexOf(ChatHistorySlot('s_index', 999, 0, 0)), isNull);
    });

    test('二分定位：轮次很多、每轮行数不等时也不串行', () {
      final turns = <SessionTurn>[];
      for (var i = 0; i < 300; i++) {
        final extra = i % 7; // 每轮工具行数不一样
        turns.add(
          SessionTurn(
            branches: [
              TurnBranch(
                messages: [
                  ChatMessage.user('问 $i'),
                  for (var k = 0; k < extra; k++) ChatMessage.tool('t$i-$k', '结果'),
                  ChatMessage.assistant('答 $i'),
                ],
              ),
            ],
          ),
        );
      }
      final s = AssistantSession(
        id: 's_bisect',
        title: 't',
        createdAt: 1,
        updatedAt: 2,
        turns: turns,
      );
      var expected = 0;
      for (var i = 0; i < 300; i++) {
        expected += 2 + i % 7;
      }
      final plan = ChatHistoryPlan()..sync(s);
      expect(plan.childCount, expected);
      for (var c = 0; c < plan.childCount; c++) {
        expect((plan.slotAt(c).turn, plan.slotAt(c).message), _reference(s)[c]);
        expect(plan.childIndexOf(plan.slotAt(c)), c);
      }
    });
  });

  group('经 SessionStore 的真实写入', () {
    final store = SessionStore.instance;

    tearDown(() => store.resetForTest());

    test('流式过程中每落一条消息：只有最后一轮重新描述', () async {
      final sid = store.newSession().id;
      for (var i = 0; i < 20; i++) {
        await store.append(ChatMessage.user('问 $i'), sessionId: sid, persist: false);
        await store.append(
          ChatMessage.assistant('答 $i'),
          sessionId: sid,
          persist: false,
        );
      }
      final s = store.byId(sid)!;
      final plan = ChatHistoryPlan()..sync(s);
      final before = plan.debugTurns;
      final last = s.turns.length - 1;
      await store.appendToBranch(
        ChatMessage.tool('cx', '结果'),
        sessionId: sid,
        turnIndex: last,
        branchIndex: s.turns[last].active,
        persist: false,
      );
      plan.sync(s);
      expect(plan.debugTurns, before + 1);
      await store.dropTurn(sessionId: sid, turnIndex: last);
      plan.sync(s);
      expect(plan.childCount, 19 * 2, reason: '删掉最后一轮不用重排前面的描述');
      expect(_texts(plan, s).last, '答 18');
    });
  });
}
