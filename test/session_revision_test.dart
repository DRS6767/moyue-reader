/// 性能卡 B4：轮次 / 分支的内容版本。
///
/// 对话页靠 `SessionTurn.revision` 判断一段历史能不能沿用上一份描述。
/// 这里逐个核对：哪些改动会让版本变，哪些不会。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/core/llm_fc.dart';
import 'package:moyue_reader/assistant/core/session.dart';
import 'package:moyue_reader/assistant/core/session_store.dart';

SessionTurn _turn() => SessionTurn(
  branches: [
    TurnBranch(
      messages: [ChatMessage.user('问'), ChatMessage.assistant('答')],
      createdAt: 7,
    ),
  ],
);

void main() {
  final store = SessionStore.instance;

  tearDown(() => store.resetForTest());

  test('追加一条消息：分支和轮次的版本都变', () {
    final t = _turn();
    final r0 = t.revision;
    final b0 = t.current.revision;
    t.current.messages.add(ChatMessage.tool('c1', '{}'));
    expect(t.current.revision, greaterThan(b0));
    expect(t.revision, greaterThan(r0));
    expect(t.current.messages, hasLength(3));
  });

  test('同长度编辑（原地替换一条）也算变化', () {
    final t = _turn();
    final r0 = t.revision;
    t.current.messages[1] = ChatMessage.assistant('改写后的回答');
    expect(t.revision, greaterThan(r0));
    expect(t.current.messages[1].content, '改写后的回答');
    expect(t.current.messages, hasLength(2), reason: '条数没变，但内容变了');
  });

  test('读取、序列化、换成同一个对象都不变', () {
    final t = _turn();
    final r0 = t.revision;
    expect(t.current.messages, hasLength(2));
    expect(t.userText, '问');
    expect(t.hasReply, isTrue);
    jsonEncode(t.toJson());
    t.active = 0;
    t.current.messages[0] = t.current.messages[0];
    expect(t.revision, r0);
  });

  test('切换分支、新增分支各变一次；切回原值再变一次', () {
    final t = SessionTurn(
      branches: [
        TurnBranch(messages: [ChatMessage.user('问'), ChatMessage.assistant('答一')]),
        TurnBranch(messages: [ChatMessage.user('问'), ChatMessage.assistant('答二')]),
      ],
    );
    final r0 = t.revision;
    t.active = 1;
    expect(t.revision, greaterThan(r0));
    expect(t.current.messages.last.content, '答二');
    final r1 = t.revision;
    t.active = 1;
    expect(t.revision, r1, reason: '切到当前分支不算变化');
    t.active = 0;
    expect(t.revision, greaterThan(r1));

    final r2 = t.revision;
    t.branches.add(TurnBranch(messages: [ChatMessage.user('问')]));
    expect(t.revision, greaterThan(r2));
    expect(t.branches, hasLength(3));
  });

  test('别的分支里改消息，这一轮的版本也变', () {
    final t = SessionTurn(
      branches: [
        TurnBranch(messages: [ChatMessage.user('问'), ChatMessage.assistant('答一')]),
        TurnBranch(messages: [ChatMessage.user('问'), ChatMessage.assistant('答二')]),
      ],
      active: 0,
    );
    final r0 = t.revision;
    t.branches[1].messages.add(ChatMessage.assistant('补一句'));
    expect(t.revision, greaterThan(r0));
    expect(t.current.messages, hasLength(2), reason: '当前分支的内容没变');
  });

  test('空参构造仍然补一个空分支；传进来的空列表也一样', () {
    expect(SessionTurn().branches, hasLength(1));
    expect(SessionTurn(branches: const []).branches, hasLength(1));
    expect(SessionTurn(branches: const []).current.messages, isEmpty);
    expect(TurnBranch().messages, isEmpty);
    expect(TurnBranch().createdAt, 0);
  });

  test('旧数据迁移出来的轮次：版本稳定，内容按 user 切分', () {
    final s = AssistantSession.fromJson({
      'id': 's_old',
      'messages': [
        {'role': 'user', 'content': '一'},
        {'role': 'assistant', 'content': '二'},
        {'role': 'user', 'content': '三'},
      ],
    });
    final revs = s.turns.map((t) => t.revision).toList();
    expect(s.turns, hasLength(2));
    expect(s.messages.map((m) => m.content), ['一', '二', '三']);
    expect(s.turns[0].hasReply, isTrue);
    jsonEncode(s.toJson());
    expect(s.turns.map((t) => t.revision).toList(), revs, reason: '读和存都不该动版本');
  });

  group('经 SessionStore 的真实写入口', () {
    late String sid;

    setUp(() => sid = store.newSession().id);

    test('appendToBranch 之后那一轮的版本变了，别的轮次不变', () async {
      await store.append(ChatMessage.user('第一问'), sessionId: sid, persist: false);
      await store.append(ChatMessage.user('第二问'), sessionId: sid, persist: false);
      final s = store.byId(sid)!;
      final [r0, r1] = s.turns.map((t) => t.revision).toList();

      await store.appendToBranch(
        ChatMessage.assistant('答第二问'),
        sessionId: sid,
        turnIndex: 1,
        branchIndex: 0,
        persist: false,
      );
      expect(s.turns[0].revision, r0);
      expect(s.turns[1].revision, greaterThan(r1));
    });

    test('新分支、切分支、删一轮之后，界面上依赖版本的地方都能看出来', () async {
      await store.append(ChatMessage.user('问'), sessionId: sid, persist: false);
      final s = store.byId(sid)!;

      await store.append(
        ChatMessage.assistant('答一'),
        sessionId: sid,
        persist: false,
      );
      final afterAnswer = s.turns.single.revision;

      await store.newBranch(sessionId: sid);
      expect(s.turns.single.revision, greaterThan(afterAnswer));
      expect(s.turns.single.current.messages, hasLength(1), reason: '新分支只有提问');

      await store.setActiveBranch(sessionId: sid, turnIndex: 0, branchIndex: 0);
      expect(s.turns.single.current.messages, hasLength(2));
      await store.dropTurn(sessionId: sid, turnIndex: 0);
      expect(s.turns, isEmpty);
    });
  });
}
