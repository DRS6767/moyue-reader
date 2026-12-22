/// 流式实时态与已落盘消息的去重判定（v1.26.82）。
///
/// 这几条钉住的是「同一段话不要在时间线里出现两遍」这个观感底线：
/// `appendToBranch` 是先 notify 再写盘，写盘那几十毫秒里历史气泡和底部流式
/// 气泡会同时存在；判定写松了会看到自我复制的对话，写紧了会把正在流式的
/// 正文整段藏掉（用户盯着空屏等）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/core/live_settle.dart';

void main() {
  group('liveTextSettled（正文）', () {
    test('流式中途不判已落盘：比已落盘那条短', () {
      expect(
        liveTextSettled(liveText: '我先查一下', lastAssistant: '我先查一下相关资料'),
        isFalse,
      );
    });

    test('完全相等才判已落盘', () {
      expect(
        liveTextSettled(liveText: '我先查一下相关资料', lastAssistant: '我先查一下相关资料'),
        isTrue,
      );
    });

    test('两侧空白差异不算不同', () {
      expect(
        liveTextSettled(
          liveText: '  我先查一下相关资料\n',
          lastAssistant: '我先查一下相关资料',
        ),
        isTrue,
      );
    });

    test('实时为空 → 否（没有内容谈不上落盘）', () {
      expect(liveTextSettled(liveText: '', lastAssistant: '旧回答'), isFalse);
      expect(liveTextSettled(liveText: '   ', lastAssistant: '旧回答'), isFalse);
    });

    test('会话里还没有 assistant（首轮）→ 否', () {
      expect(liveTextSettled(liveText: '正在写', lastAssistant: null), isFalse);
      expect(liveTextSettled(liveText: '正在写', lastAssistant: ''), isFalse);
    });

    test('新一轮正文更长，不该被上一轮落盘内容挡住', () {
      expect(
        liveTextSettled(liveText: '查完了，结论是', lastAssistant: '我先查一下'),
        isFalse,
      );
    });
  });

  group('liveReasoningSettled（思考块）', () {
    test('正文已在流式 → 思考块跟着正文一起显示，不单独判隐藏', () {
      expect(
        liveReasoningSettled(
          liveReasoning: '先想一下',
          liveText: '结论是 A',
          lastReasoning: '先想一下',
        ),
        isFalse,
      );
    });

    test('只有思考、且与已落盘的一致 → 挡掉重复', () {
      expect(
        liveReasoningSettled(
          liveReasoning: '先想一下',
          liveText: '',
          lastReasoning: '先想一下',
        ),
        isTrue,
      );
    });

    test('只有思考、但内容还在长 → 照常显示', () {
      expect(
        liveReasoningSettled(
          liveReasoning: '先想一',
          liveText: '',
          lastReasoning: '先想一下再查',
        ),
        isFalse,
      );
    });

    test('思考为空 → 否', () {
      expect(
        liveReasoningSettled(
          liveReasoning: '',
          liveText: '',
          lastReasoning: '先想一下',
        ),
        isFalse,
      );
    });

    test('会话里没有上一轮的思考 → 否', () {
      expect(
        liveReasoningSettled(
          liveReasoning: '先想一下',
          liveText: '',
          lastReasoning: null,
        ),
        isFalse,
      );
    });
  });
}