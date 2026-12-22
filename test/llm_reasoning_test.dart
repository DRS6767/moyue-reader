/// 思维链与「回答元信息」的持久化。
///
/// 这两项都有同一个坑：**存错了不报错**。思维链一旦混进 `toJson()`（发给
/// 模型的那个），多数网关会直接 400；时间/模型名一旦没进 storage，回看历史
/// 时那一行字就凭空消失。两者都不会抛异常，只会「安静地不对」。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/core/llm_fc.dart';

void main() {
  group('思维链只在本地，不回传给模型', () {
    test('toStorageJson 带上 reasoning，toJson 不带', () {
      final m = ChatMessage(
        role: 'assistant',
        content: '答案',
        reasoning: '先看第一章，再判断……',
      );
      expect(m.toStorageJson()['reasoning'], '先看第一章，再判断……');
      // 关键：发给模型的那份里不能出现这个字段。
      expect(m.toJson().containsKey('reasoning'), isFalse);
      expect(m.toJson()['content'], '答案');
    });

    test('空的思维链不落盘（省得每条消息都多一个键）', () {
      final m = ChatMessage(role: 'assistant', content: '答案');
      expect(m.toStorageJson().containsKey('reasoning'), isFalse);
      expect(m.toStorageJson().containsKey('at'), isFalse);
      expect(m.toStorageJson().containsKey('model'), isFalse);
    });

    test('存取往返不丢 reasoning / at / model', () {
      final at = DateTime(2026, 11, 26, 22, 35).millisecondsSinceEpoch;
      final m = ChatMessage(
        role: 'assistant',
        content: '答案',
        reasoning: '思考内容',
        at: at,
        model: 'Hy4 flash',
        elapsedMs: 12400,
        promptTokens: 900,
        completionTokens: 300,
      );
      final back = ChatMessage.fromStorageJson(m.toStorageJson());
      expect(back.reasoning, '思考内容');
      expect(back.at, at);
      expect(back.model, 'Hy4 flash');
      expect(back.elapsedMs, 12400);
      expect(back.promptTokens, 900);
      expect(back.completionTokens, 300);
    });

    test('旧会话（没有这几个字段）读出来是空值，不炸', () {
      final back = ChatMessage.fromStorageJson({
        'role': 'assistant',
        'content': '老消息',
      });
      expect(back.reasoning, '');
      expect(back.at, isNull);
      expect(back.model, isNull);
      expect(back.content, '老消息');
    });
  });

  group('FcReply 的 reasoning 默认值', () {
    test('模型不返回思维链时是空串，不是 null', () {
      const r = FcReply('答案', []);
      expect(r.reasoning, '');
      expect(r.hasToolCalls, isFalse);
    });
  });
}
