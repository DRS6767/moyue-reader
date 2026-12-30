/// AI 长任务前台保活：只拉起一次服务、多任务合并通知、进度节流、结束收干净。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/core/ai_task_foreground.dart';

void main() {
  late List<(String, String, String)> calls;
  late DateTime now;

  setUp(() {
    AiTaskForeground.resetForTest();
    calls = [];
    now = DateTime(2026, 1, 1);
    AiTaskForeground.debugNow = () => now;
    AiTaskForeground.debugPush = (kind, title, text) async {
      calls.add((kind, title, text));
    };
  });

  tearDown(() => AiTaskForeground.resetForTest());

  test('单个任务：begin 启动前台服务，update 更新，end 停服务', () async {
    await AiTaskForeground.begin('a', text: '正在准备扒书');
    await AiTaskForeground.update('a', '正在执行：scrape_book');
    await AiTaskForeground.end('a');
    expect(calls.map((e) => e.$1).toList(), ['start', 'update', 'stop']);
    expect(calls[0].$2, 'AI 助手正在执行');
    expect(calls[0].$3, '正在准备扒书');
    expect(calls[1].$3, '正在执行：scrape_book');
  });

  test('两个会话并行：只启动一次，通知正文带任务数，全部结束才停', () async {
    await AiTaskForeground.begin('a', text: '任务A');
    await AiTaskForeground.begin('b', text: '任务B');
    await AiTaskForeground.end('a');
    await AiTaskForeground.end('b');
    final kinds = calls.map((e) => e.$1).toList();
    expect(kinds.where((k) => k == 'start').length, 1);
    expect(kinds.last, 'stop');
    expect(calls[1].$3, '2 个任务 · 任务B');
    expect(calls[2].$3, '任务B');
  });

  test('进度 1.2 秒内节流，超过间隔才刷新；阶段更新不节流', () async {
    await AiTaskForeground.begin('a', text: '准备');
    calls.clear();
    await AiTaskForeground.progress('a', '第 1/10 章');
    expect(calls.length, 1, reason: '首条进度立即刷新，不白白等 1.2s');
    now = now.add(const Duration(milliseconds: 300));
    await AiTaskForeground.progress('a', '第 2/10 章');
    expect(calls.length, 1, reason: '300ms 后仍在节流窗口内');
    now = now.add(const Duration(seconds: 2));
    await AiTaskForeground.progress('a', '第 3/10 章');
    expect(calls.length, 2);
    expect(calls.last.$3, '第 3/10 章');
    await AiTaskForeground.update('a', '正在整理上下文…');
    expect(calls.length, 3, reason: '阶段变化不节流');
  });

  test('未登记的 key 更新/进度/结束都是空操作', () async {
    await AiTaskForeground.update('x', 'x');
    await AiTaskForeground.progress('x', 'x');
    await AiTaskForeground.end('x');
    expect(calls, isEmpty);
  });

  test('通知文案压成一行并截断过长任务名', () {
    expect(AiTaskForeground.composeText({}), '');
    expect(
      AiTaskForeground.composeText({'k': '第一行\n第二行'}),
      '第一行 第二行',
    );
    final long = '书' * 120;
    final out = AiTaskForeground.composeText({'k': long});
    expect(out.length, 90);
    expect(out.endsWith('…'), isTrue);
  });
}