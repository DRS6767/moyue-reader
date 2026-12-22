/// 暂存引导队列的行为测试。
///
/// 全在内存里跑：队列的 dispatcher 换成假的，prefs 不挂文件（写盘跳过），
/// 所以不需要 flutter 引擎之外的任何东西。
///
/// 【v1.26.92 重点】这一整套测试守的是同一条规矩：**队列里的东西不会自己发出去**。
/// 以前这里是「tick 到 0 → 自动派发」，用户实测反馈「几秒后自己发了」不可接受，
/// 所以现在所有「到点自动发」的用例都必须**反向断言**：tick 多少次都不派发。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:moyue_reader/assistant/config/ui_prefs.dart';
import 'package:moyue_reader/assistant/core/steer_queue.dart';

void main() {
  setUp(() => SteerQueue.instance.resetForTest());

  Future<void> settle() async {
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
  }

  group('暂存队列 · 只存不发', () {
    test('空文本不入队', () {
      expect(SteerQueue.instance.enqueue('  '), isNull);
      expect(SteerQueue.instance.isEmpty, isTrue);
    });

    test('入队后是「待发送」，没有任何倒计时', () {
      final q = SteerQueue.instance;
      final it = q.enqueue('这句等下轮再说')!;
      expect(it.stateLabel, '待发送');
      expect(it.secondsLeft, 0);
      expect(q.pendingCount, 1);
      expect(q.isEmpty, isFalse);
    });

    test('tick 一百次也不会自己发出去', () async {
      final sent = <String>[];
      SteerQueue.dispatcher = (item) async => sent.add(item.text);
      final q = SteerQueue.instance;
      q.enqueue('我不想让它自己发');
      for (var i = 0; i < 100; i++) {
        q.tick();
      }
      await settle();
      expect(sent, isEmpty, reason: '没有用户按 ▶，一条都不该发');
      expect(q.items.length, 1);
      expect(q.pendingCount, 1);
    });

    test('多条排队 + 时间流逝，依然一条都不发', () async {
      final sent = <String>[];
      SteerQueue.dispatcher = (item) async => sent.add(item.text);
      final q = SteerQueue.instance;
      q.enqueue('第一条');
      q.enqueue('第二条');
      q.enqueue('第三条');
      for (var i = 0; i < 30; i++) {
        q.tick();
      }
      await settle();
      expect(sent, isEmpty);
      expect(q.items.length, 3);
    });

    test('改词不触发发送，也不动计时', () {
      final q = SteerQueue.instance;
      final it = q.enqueue('原文')!;
      q.edit(it.id, '改过的');
      expect(it.text, '改过的');
      expect(it.secondsLeft, 0);
      expect(it.isPending, isTrue);
    });

    test('空改词被忽略，原文字不动', () {
      final q = SteerQueue.instance;
      final it = q.enqueue('原文')!;
      q.edit(it.id, '   ');
      expect(it.text, '原文');
    });

    test('拖动排序按「摘掉再插入」的新语义，不额外减一', () {
      final q = SteerQueue.instance;
      final a = q.enqueue('A')!;
      final b = q.enqueue('B')!;
      final c = q.enqueue('C')!;
      q.reorder(0, 1);
      expect(q.items.map((e) => e.id).toList(), [b.id, a.id, c.id]);
      q.reorder(2, 0);
      expect(q.items.map((e) => e.id).toList(), [c.id, b.id, a.id]);
    });

    test('删除后队列里没有它', () {
      final q = SteerQueue.instance;
      final it = q.enqueue('要删的')!;
      q.remove(it.id);
      expect(q.isEmpty, isTrue);
    });
  });

  group('手动发送', () {
    test('按 ▶ 才发，顺序按队列顺序，一次一条', () async {
      final sent = <String>[];
      SteerQueue.dispatcher = (item) async => sent.add(item.text);
      final q = SteerQueue.instance;
      final a = q.enqueue('第一条')!;
      final b = q.enqueue('第二条')!;
      // 没按之前一条都没发
      for (var i = 0; i < 10; i++) {
        q.tick();
      }
      await settle();
      expect(sent, isEmpty);

      await q.sendNow(a.id);
      expect(sent, ['第一条']);
      expect(q.items.map((e) => e.id).toList(), [b.id]);

      await q.sendNow(b.id);
      expect(sent, ['第一条', '第二条']);
      expect(q.isEmpty, isTrue);
    });

    test('单条派发失败不拖累后面的', () async {
      final sent = <String>[];
      SteerQueue.dispatcher = (item) async {
        if (item.text == '坏的') throw StateError('接口挂了');
        sent.add(item.text);
      };
      final q = SteerQueue.instance;
      final bad = q.enqueue('坏的')!;
      final good = q.enqueue('好的')!;
      await q.sendNow(bad.id);
      expect(sent, isEmpty);
      // 失败的这条留在队列里（放回原位），用户可以再按一次重试 —— 不能静默吞掉。
      expect(q.items.map((e) => e.text).toList(), ['坏的', '好的']);
      await q.sendNow(good.id);
      expect(sent, ['好的']);
      expect(q.items.map((e) => e.text).toList(), ['坏的']);
    });

    test('重复按同一条不会再发一次', () async {
      final sent = <String>[];
      SteerQueue.dispatcher = (item) async => sent.add(item.text);
      final q = SteerQueue.instance;
      final it = q.enqueue('只发一次')!;
      await q.sendNow(it.id);
      await q.sendNow(it.id);
      expect(sent, ['只发一次']);
    });
  });

  group('实时通道', () {
    test('没有在跑的会话时返回 false，不留回执', () async {
      expect(await SteerQueue.instance.inject('现在就按这句答'), isFalse);
      expect(SteerQueue.instance.isEmpty, isTrue);
    });
  });

  group('提问计数与按天提示', () {
    test('todayKey 用本地日期，不是 UTC', () {
      expect(
        AssistantPrefs.todayKey(DateTime(2026, 12, 5, 23, 59)),
        '2026-12-05',
      );
      expect(
        AssistantPrefs.todayKey(DateTime(2026, 1, 2, 0, 1)),
        '2026-01-02',
      );
    });

    test('跨天自动归零', () async {
      final p = AssistantPrefs.forTest();
      expect(await p.countQuestion(now: DateTime(2026, 12, 5)), 1);
      expect(await p.countQuestion(now: DateTime(2026, 12, 5)), 2);
      expect(await p.countQuestion(now: DateTime(2026, 12, 6)), 1);
    });

    test('一天最多提示一次', () async {
      final p = AssistantPrefs.forTest();
      expect(await p.takeStrongTip(now: DateTime(2026, 12, 5)), isTrue);
      expect(await p.takeStrongTip(now: DateTime(2026, 12, 5, 20)), isFalse);
      // 第二天又可以提示
      expect(await p.takeStrongTip(now: DateTime(2026, 12, 6)), isTrue);
    });
  });
}
