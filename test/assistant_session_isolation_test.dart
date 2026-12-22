/// AI 助手 · 会话隔离回归（不联网、不写盘）
///
/// 修的是一个用户能明确感知的 bug：
/// 「用户在一个会话中进行中切换到另一个历史会话，输出结果会出现在另一个
/// 历史记录中」。
///
/// 根因是 `AssistantAgent` 全程用 `SessionStore.instance.current` 这个**运行时
/// 可变指针**写消息。用户中途切会话 → `current` 被换掉 → 本轮 assistant /
/// tool 消息全落进被切过去的那个会话。
///
/// 修法：`append(sessionId: ...)` 按 id 定位；`Agent.run(sessionId: ...)` 一轮
/// 绑定一个 id。下面用「发起会话 A → 中途把 current 切到 B → 继续写 A」来
/// 精确复现这个时序。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/core/llm_fc.dart';
import 'package:moyue_reader/assistant/core/session_store.dart';

void main() {
  final store = SessionStore.instance;

  // 会话 A（先建）与 B（后建、当前停留在 B）。
  late String aId;
  late String bId;

  setUp(() {
    aId = store.newSession().id;
    bId = store.newSession().id;
  });

  tearDown(() {
    for (final s in store.sessions.toList()) {
      store.deleteSession(s.id);
    }
  });

  group('SessionStore.append(sessionId:) 按 id 定位', () {    test('写进指定会话，不碰 current 指向的另一个会话', () async {
      final a = store.byId(aId)!;
      final b = store.byId(bId)!;
      expect(store.current?.id, b.id); // 当前停在 B

      // 模拟「一轮对话发起在 A」，中途用户切到了 B，但这一轮仍按 A 的 id 写
      await store.append(
        ChatMessage.user('来自 A 的问题'),
        sessionId: a.id,
        persist: false,
      );
      await store.append(
        ChatMessage.assistant('给 A 的答复'),
        sessionId: a.id,
        persist: false,
      );

      expect(a.messages.length, 2, reason: '两条都该进 A');
      expect(b.messages, isEmpty, reason: 'B 一条都不该有（这是 bug 的核心）');
    });

    test('一轮对话里 current 被切走，后续写仍回原会话', () async {
      final a = store.byId(aId)!;
      final b = store.byId(bId)!;

      await store.append(
        ChatMessage.user('q'),
        sessionId: a.id,
        persist: false,
      );
      // 用户中途切到 B
      store.select(b.id);
      expect(store.current?.id, b.id);
      // 这一轮还没结束，继续写 A
      await store.append(
        ChatMessage.assistant('a2'),
        sessionId: a.id,
        persist: false,
      );

      expect(a.messages.length, 2);
      expect(b.messages, isEmpty);
    });

    test('目标会话已被删 → 返回 null，绝不串到别的会话', () async {
      final b = store.byId(bId)!;
      await store.deleteSession(aId);

      final r = await store.append(
        ChatMessage.user('迟到的一条'),
        sessionId: aId,
        persist: false,
      );

      expect(r, isNull);
      expect(b.messages, isEmpty, reason: '不能因为找不到 A 就写进 B');
    });

    test('不传 sessionId 时维持旧行为（写 current）', () async {
      final b = store.byId(bId)!;
      await store.append(ChatMessage.user('随便'), persist: false);
      expect(b.messages.length, 1, reason: '不指定时写当前会话');
    });

    test('会话标题仍按首条用户消息生成（按 id 写也一样）', () async {
      final a = store.byId(aId)!;
      expect(a.title, '新对话');
      await store.append(
        ChatMessage.user('帮我找三体'),
        userTextForTitle: '帮我找三体',
        sessionId: a.id,
        persist: false,
      );
      expect(a.title, '帮我找三体');
    });
  });

  group('SessionStore.byId', () {
    test('按 id 精确取回，找不到返回 null', () {
      expect(store.byId(aId)?.id, aId);
      expect(store.byId('不存在的 id'), isNull);
    });
  });

  group('newSession 会话相互独立', () {
    test('连开多条会话 id 两两不同（撞了会共用落盘文件）', () {
      final ids = <String>{aId, bId};
      for (var i = 0; i < 50; i++) {
        ids.add(store.newSession().id);
      }
      // 52 条会话、52 个不同 id（撞 id 就会小于 52）
      expect(ids.length, 52);
    });

    test('删一条会话不影响另一条的内容', () async {
      final a = store.byId(aId)!;
      final b = store.byId(bId)!;
      await store.append(ChatMessage.user('A 的话'), sessionId: a.id, persist: false);
      await store.append(ChatMessage.user('B 的话'), sessionId: b.id, persist: false);
      await store.deleteSession(a.id);
      expect(b.messages.length, 1);
      expect(b.messages.first.content, 'B 的话');
      expect(store.byId(a.id), isNull);
      expect(store.byId(b.id), isNotNull);
    });
  });

  group('deleteSession 的当前指针（v1.26.26 历史面板删除按钮依赖）', () {
    test('删掉当前会话 → current 变 null、列表里也没有它', () async {
      expect(store.current?.id, bId);
      await store.deleteSession(bId);
      expect(store.current, isNull);
      expect(store.byId(bId), isNull);
      expect(store.byId(aId), isNotNull, reason: '不该连坐别的会话');
    });

    test('删掉非当前会话 → current 不动', () async {
      expect(store.current?.id, bId);
      await store.deleteSession(aId);
      expect(store.current?.id, bId);
    });

    test('删光所有会话也不会抛（面板全删完再关）', () async {
      for (final s in store.sessions.toList()) {
        await store.deleteSession(s.id);
      }
      expect(store.sessions, isEmpty);
      expect(store.current, isNull);
      // 界面层（_openHistory）看到 current == null 会 newSession() 补一条，
      // 这里只验证 store 侧不会把状态搞坏。
      final s = store.newSession();
      expect(store.current?.id, s.id);
      expect(store.sessions.length, 1);
    });
  });

  group('appendToBranch 的返回值（会话没了就别再写）', () {
    test('写进活着的会话：返回那条消息', () async {
      await store.append(
        ChatMessage.user('问题'),
        sessionId: aId,
        persist: false,
      );
      final s = store.byId(aId)!;
      final ti = s.turns.length - 1;
      final msg = ChatMessage(role: 'assistant', content: '答');
      final r = await store.appendToBranch(
        msg,
        sessionId: aId,
        turnIndex: ti,
        branchIndex: s.turns[ti].active,
        persist: false,
      );
      expect(r, same(msg));
      expect(s.turns[ti].current.messages.last.content, '答');
    });

    test('会话中途被删：返回 null，绝不串到别的会话', () async {
      await store.append(
        ChatMessage.user('问题'),
        sessionId: aId,
        persist: false,
      );
      final ti = store.byId(aId)!.turns.length - 1;
      await store.deleteSession(aId);
      final before = store.byId(bId)!.messages.length;
      final r = await store.appendToBranch(
        ChatMessage(role: 'assistant', content: '答'),
        sessionId: aId,
        turnIndex: ti,
        branchIndex: 0,
        persist: false,
      );
      expect(r, isNull);
      expect(
        store.byId(bId)!.messages.length,
        before,
        reason: '后台那一轮写不进原会话时，一个字都不许挪到当前会话',
      );
    });
  });

  group('dropTurn 只删一轮（重试不清空历史）', () {
    test('删最后一轮，前面的轮次原样保留', () async {
      final s = store.byId(aId)!;
      // 造两轮：问题1 / 问题2
      await store.append(
        ChatMessage.user('第一个问题'),
        sessionId: aId,
        persist: false,
      );
      await store.append(
        ChatMessage(role: 'assistant', content: '第一个回答'),
        sessionId: aId,
        persist: false,
      );
      await store.append(
        ChatMessage.user('第二个问题'),
        sessionId: aId,
        persist: false,
      );
      final before = s.turns.length;
      expect(before, 2);

      await store.dropTurn(sessionId: aId, turnIndex: before - 1);

      expect(s.turns.length, before - 1, reason: '只该少掉失败的那一轮');
      expect(
        s.turns.first.userText,
        '第一个问题',
        reason: '前面的对话必须还在（这是「重试删光历史」bug 的回归点）',
      );
      expect(s.turns.any((t) => t.userText == '第二个问题'), isFalse);
    });

    test('越界下标是空操作，不会误删', () async {
      await store.append(
        ChatMessage.user('唯一'),
        sessionId: aId,
        persist: false,
      );
      final n = store.byId(aId)!.turns.length;
      await store.dropTurn(sessionId: aId, turnIndex: 99);
      await store.dropTurn(sessionId: aId, turnIndex: -1);
      expect(store.byId(aId)!.turns.length, n);
    });
  });
}
