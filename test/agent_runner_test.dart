/// 运行器的空闲态契约。
///
/// 真正的运行需要网络与模型，这里只钉住「不会误伤」的那几条：空闲时点停止
/// 不该抛异常、不该把自己标成运行中 —— 否则用户停在空闲页面按一下停止，
/// 输入框会一直显示成停止键，再也发不出消息。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/core/agent_runner.dart';

void main() {
  setUp(() => AgentRunner.instance.resetForTest());
  tearDown(() => AgentRunner.instance.resetForTest());

  test('初始状态：空闲、没有会话、没有工具', () {
    final r = AgentRunner.instance;
    expect(r.busy, isFalse);
    expect(r.running, isFalse);
    expect(r.sessionId, isNull);
    expect(r.streamText, isEmpty);
    expect(r.tools, isEmpty);
  });

  test('空闲时点停止是空操作', () async {
    final r = AgentRunner.instance;
    await r.stop();
    expect(r.running, isFalse);
    expect(r.busy, isFalse);
  });

  test('停止会清空实时态（发送键据此回到「发送」而不是「停止」）', () async {
    final r = AgentRunner.instance;
    await r.stop();
    expect(r.streamText, isEmpty);
    expect(r.streamReasoning, isEmpty);
    expect(r.tools, isEmpty);
  });

  // 【v1.26.28】运行器是单例，但界面按会话渲染。这两个谓词决定「本页的输入框
  // 显示发送还是停止」「本会话发的消息该走引导还是该被拦」——判错就会把 B 会话
  // 里说的话写进 A 的当前轮，或者让用户一点就停掉别的会话。
  group('runsFor / busyForOther（按会话归属判运行态）', () {
    test('空闲：谁都没在跑 → 两个谓词都 false', () {
      final r = AgentRunner.instance..resetForTest();
      expect(r.runsFor('a'), isFalse);
      expect(r.busyForOther('a'), isFalse);
      expect(r.runsFor(null), isFalse);
    });

    test('A 在跑：只有 A 算「本会话在跑」', () {
      final r = AgentRunner.instance..resetForTest();
      r.debugSeedRun('a');
      expect(r.runsFor('a'), isTrue, reason: 'A 自己发消息要走中途引导');
      expect(r.runsFor('b'), isFalse, reason: 'B 是另一份 run，不能算 A 在跑');
      expect(r.busyForOther('b'), isTrue, reason: 'B 至少能告诉用户「还有别的会话在跑」');
      expect(r.busyForOther('a'), isFalse, reason: 'A 自己不算「被别的会话占着」');
      expect(r.runsFor(null), isFalse, reason: '没有归属时保守判否，宁可少显示');
    });

    test('A、B 同时跑：两个会话各自算「本会话在跑」，不再互相拦', () {
      final r = AgentRunner.instance..resetForTest();
      r.debugSeedRun('a');
      r.debugSeedRun('b');
      expect(r.runsFor('a'), isTrue);
      expect(r.runsFor('b'), isTrue);
      expect(r.activeSessions.toSet(), {'a', 'b'});
      expect(r.activeCount, 2);
    });

    test('停某个会话只停它，另一轮还在跑', () {
      final r = AgentRunner.instance..resetForTest();
      final a = r.debugSeedRun('a');
      final b = r.debugSeedRun('b');
      a.running = false; // 模拟 A 已收尾（不真去 cancel 网络）
      expect(r.runsFor('a'), isFalse);
      expect(r.runsFor('b'), isTrue);
      expect(b.running, isTrue);
    });

    test('跑完（running=false）后即便残留旧 sessionId 也不算在跑', () {
      final r = AgentRunner.instance..resetForTest();
      final run = r.debugSeedRun('a');
      run.running = false;
      expect(r.runsFor('a'), isFalse);
      expect(r.busyForOther('b'), isFalse);
    });

    test('没有归属（sessionId 为空）的运行态：两个谓词都 false', () {
      final r = AgentRunner.instance..resetForTest();
      final run = r.of(null)..running = true;
      run.sessionId = null;
      expect(r.runsFor(null), isFalse);
      expect(r.busyForOther('a'), isFalse, reason: '找不到归属就不要硬拦用户');
    });
  });
}
