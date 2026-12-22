/// AI 助手 · 轮次预算单测（纯逻辑，不联网 / 不碰 Flutter）
///
/// 覆盖用户三条诉求的落地：扒书时不因轮次被剪断、普通对话仍然省 token、
/// 真正卡住（空转 / 超时）时能一键继续而不是报错重来。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/core/round_budget.dart';

void main() {
  group('RoundBudget 分级轮次', () {
    test('1. 普通对话 6 次 → exhausted', () {
      final b = RoundBudget()..startClock();
      for (var i = 0; i < 6; i++) {
        b.onRound();
      }
      expect(b.exhausted, isTrue);
    });

    test('2. 普通对话 5 次 → 未 exhausted', () {
      final b = RoundBudget()..startClock();
      for (var i = 0; i < 5; i++) {
        b.onRound();
      }
      expect(b.exhausted, isFalse);
    });

    test('3. 命中 1 次长任务工具 → 上限变 40', () {
      final b = RoundBudget()..startClock();
      b.onTool(isLongTask: true, outcome: ToolOutcome.success);
      expect(b.roundLimit, 40);
      expect(b.deep, isFalse);
    });

    test('4. 命中 3 次长任务工具 → 进入无限档，100 次也未 exhausted', () {
      final b = RoundBudget()..startClock();
      for (var i = 0; i < 3; i++) {
        b.onTool(isLongTask: true, outcome: ToolOutcome.success);
      }
      expect(b.deep, isTrue);
      expect(b.roundLimit, isNull);
      for (var i = 0; i < 100; i++) {
        b.onRound();
      }
      expect(b.exhausted, isFalse);
    });

    test('5. 无限档下连续 8 次失败 → exhausted，pauseReason 含「空转」', () {
      final b = RoundBudget()..startClock();
      for (var i = 0; i < 3; i++) {
        b.onTool(isLongTask: true, outcome: ToolOutcome.success);
      }
      for (var i = 0; i < 8; i++) {
        b.onTool(isLongTask: true, outcome: ToolOutcome.noNew);
      }
      expect(b.exhausted, isTrue);
      expect(b.pauseReason, contains('空转'));
    });

    test('6. 无限档下「成功-失败」交替 20 次 → 未 exhausted（交替不算空转）', () {
      final b = RoundBudget()..startClock();
      for (var i = 0; i < 3; i++) {
        b.onTool(isLongTask: true, outcome: ToolOutcome.success);
      }
      for (var i = 0; i < 20; i++) {
        b.onTool(isLongTask: true, outcome: ToolOutcome.success);
        b.onTool(isLongTask: true, outcome: ToolOutcome.noNew);
      }
      expect(b.stuckStreak, 1);
      expect(b.exhausted, isFalse);
    });

    test('7. 超时 45 分钟 → exhausted，pauseReason 含「45 分钟」', () {
      final b = RoundBudget()..startClock();
      b.debugElapse(const Duration(minutes: 45));
      expect(b.exhausted, isTrue);
      expect(b.pauseReason, contains('45 分钟'));
    });

    test('8. 时间没到 + 有成功结果 → 未 exhausted', () {
      final b = RoundBudget()..startClock();
      b.debugElapse(const Duration(minutes: 10));
      for (var i = 0; i < 5; i++) {
        b.onTool(isLongTask: true, outcome: ToolOutcome.success);
      }
      expect(b.exhausted, isFalse);
    });
  });
}
