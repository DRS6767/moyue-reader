/// 未完成任务恢复：持久化标记、重启读回、状态机（等待→排队→恢复中→已接回/失败）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/core/task_recovery.dart';

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('task_recovery_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  ActiveRunMarker marker(String sid, {String title = '会话', String text = '继续扒书'}) {
    return ActiveRunMarker(
      sessionId: sid,
      userText: text,
      title: title,
      profileId: 'p1',
      presetId: 'preset',
      webSearchEnabled: true,
      memoryEnabled: true,
      modelThinking: false,
      startedAt: 123,
    );
  }

  test('活跃标记落盘，重启后读回为 awaiting 并保留字段', () async {
    final a = TaskRecovery.forTest();
    await a.load(tempDir);
    await a.markRunning(marker('s_1', title: '扒一本小说'));
    await a.flushForTest();
    final file = File('${tempDir.path}/assistant/active_runs.json');
    expect(await file.exists(), isTrue);
    final raw = jsonDecode(await file.readAsString()) as Map;
    expect((raw['runs'] as Map).containsKey('s_1'), isTrue);

    // 模拟重启：新实例读同一目录
    final b = TaskRecovery.forTest();
    await b.load(tempDir);
    expect(b.awaitingCount, 1);
    expect(b.worthShowing, isTrue);
    final m = b.awaitingItems.single.marker;
    expect(m.sessionId, 's_1');
    expect(m.userText, '继续扒书');
    expect(m.title, '扒一本小说');
    expect(m.profileId, 'p1');
    expect(m.presetId, 'preset');
    expect(m.webSearchEnabled, isTrue);
    expect(m.modelThinking, isFalse);
    expect(m.startedAt, 123);
  });

  test('全部恢复：成功后状态 resumed 且标记从磁盘移除', () async {
    final a = TaskRecovery.forTest();
    await a.load(tempDir);
    await a.markRunning(marker('s_1'));
    await a.markRunning(marker('s_2'));
    await a.flushForTest();

    final b = TaskRecovery.forTest();
    await b.load(tempDir);
    expect(b.awaitingCount, 2);
    final seen = <String>[];
    final statusWhileRunning = <String>[];
    await b.resume((m) async {
      seen.add(m.sessionId);
      statusWhileRunning.add(
        b.items.firstWhere((e) => e.sessionId == m.sessionId).status.name,
      );
      // 模拟运行器开始新一轮时的标记重写：不应该把正在恢复的展示项删掉
      await b.markRunning(m);
      return true;
    });
    expect(seen, ['s_1', 's_2']);
    expect(statusWhileRunning, ['resuming', 'resuming']);
    expect(b.awaitingCount, 0);
    expect(b.items.every((e) => e.status == AutoResumeStatus.resumed), isTrue);
    expect(b.worthShowing, isFalse);
    expect(b.hasSettled, isTrue);

    // 磁盘上已没有待恢复标记
    final c = TaskRecovery.forTest();
    await c.load(tempDir);
    expect(c.items, isEmpty);

    b.clearSettled();
    expect(b.items, isEmpty);
  });

  test('恢复失败：状态 failed 带原因，且不会在下次启动重复弹出', () async {
    final a = TaskRecovery.forTest();
    await a.load(tempDir);
    await a.markRunning(marker('s_1'));
    await a.flushForTest();

    final b = TaskRecovery.forTest();
    await b.load(tempDir);
    await b.resume((m) async => false);
    final it = b.items.single;
    expect(it.status, AutoResumeStatus.failed);
    expect(it.error, isNotNull);
    expect(b.awaitingCount, 0);
    expect(b.worthShowing, isFalse);

    final c = TaskRecovery.forTest();
    await c.load(tempDir);
    expect(c.items, isEmpty, reason: '失败项已从磁盘标记移除，不重复打扰');
  });

  test('忽略等待项 / 正常结束清理 / 删除会话清理', () async {
    final a = TaskRecovery.forTest();
    await a.load(tempDir);
    await a.markRunning(marker('s_1'));
    await a.markRunning(marker('s_2'));
    await a.flushForTest();
    // 重启后两条都进入「等待决定」
    final b = TaskRecovery.forTest();
    await b.load(tempDir);
    expect(b.awaitingCount, 2);
    await b.clear('s_1'); // 正常完成 / 用户停止
    expect(b.awaitingItems.map((e) => e.sessionId), ['s_2']);
    await b.dismiss(['s_2']);
    expect(b.items, isEmpty);
    expect(b.worthShowing, isFalse);

    await b.markRunning(marker('s_3'));
    await b.forgetSession('s_3');
    final c = TaskRecovery.forTest();
    await c.load(tempDir);
    expect(c.items, isEmpty);
  });

  test('启动时剔除已删除会话的残留标记', () async {
    final a = TaskRecovery.forTest();
    await a.load(tempDir);
    await a.markRunning(marker('s_alive'));
    await a.markRunning(marker('s_gone'));
    await a.flushForTest();
    final b = TaskRecovery.forTest();
    await b.load(tempDir);
    expect(b.awaitingCount, 2);
    await b.pruneMissing({'s_alive'});
    expect(b.awaitingItems.map((e) => e.sessionId), ['s_alive']);
  });

  test('没有标题时用用户原话生成展示标题', () {
    final it = AutoResumeItem(
      marker: marker('s_1', title: '新对话', text: '帮我扒一本很长很长的书名测试标题截断效果'),
    );
    expect(it.displayTitle.endsWith('…'), isTrue);
    expect(it.displayTitle.length, 19);
  });
}