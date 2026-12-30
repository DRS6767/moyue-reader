/// 上下文窗口探测 / 动态预算 / 无进展超时 的回归测试。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/core/agent.dart';
import 'package:moyue_reader/assistant/core/context_compactor.dart';
import 'package:moyue_reader/assistant/core/llm_fc.dart';
import 'package:moyue_reader/assistant/core/round_budget.dart';

void main() {
  group('上游 /models 上下文窗口解析', () {
    test('OpenRouter 风格：context_length + top_provider', () {
      const body = '''
{"data":[
  {"id":"anthropic/claude-3.5-sonnet","name":"Claude 3.5",
   "context_length":200000,"top_provider":{"context_length":200000,"max_completion_tokens":8192}},
  {"id":"deepseek/deepseek-chat","context_length":128000}
]}''';
      final info = LlmFcClient.parseModelInfo(
        body,
        'anthropic/claude-3.5-sonnet',
      );
      expect(info, isNotNull);
      expect(info!.contextWindow, 200000);
      expect(info.maxOutputTokens, 8192);
    });

    test('Groq 风格：context_window 字段与字符串单位', () {
      const body = '''
{"data":[
  {"id":"llama-3.3-70b-versatile","context_window":"128k","max_completion_tokens":"32k"}
]}''';
      final info = LlmFcClient.parseModelInfo(
        body,
        'llama-3.3-70b-versatile',
      );
      expect(info!.contextWindow, 128000);
      expect(info.maxOutputTokens, 32000);
    });

    test('无供应商前缀时用 / 后半段匹配', () {
      const body = '''
{"models":[
  {"name":"models/gemini-2.5-pro","inputTokenLimit":1000000}
]}''';
      final info = LlmFcClient.parseModelInfo(body, 'gemini-2.5-pro');
      expect(info?.contextWindow, 1000000);
    });

    test('上游没公布窗口字段时返回 null，不瞎编', () {
      const body = '{"data":[{"id":"m"}]}';
      expect(LlmFcClient.parseModelInfo(body, 'm'), isNull);
    });

    test('空体 / 非法 JSON 不抛异常', () {
      expect(LlmFcClient.parseModelInfo('', 'm'), isNull);
      expect(LlmFcClient.parseModelInfo('<html>', 'm'), isNull);
    });

    test('1M 单位解析', () {
      const body = '{"data":[{"id":"m","context_length":"1M"}]}';
      expect(LlmFcClient.parseModelInfo(body, 'm')?.contextWindow, 1000000);
    });

    test('逗号分隔数字解析', () {
      const body = '{"data":[{"id":"m","context_window":"1,000,000"}]}';
      expect(LlmFcClient.parseModelInfo(body, 'm')?.contextWindow, 1000000);
    });

    test('Gemini 风格 inputTokenLimit / outputTokenLimit 解析', () {
      const body = '''
{"models":[{"name":"models/gemini-2.5-pro","inputTokenLimit":1048576,"outputTokenLimit":65536}]}''';
      final info = LlmFcClient.parseModelInfo(body, 'gemini-2.5-pro');
      expect(info?.contextWindow, 1048576);
      expect(info?.maxOutputTokens, 65536);
    });

    test('/models 地址幂等，不会拼成 /models/models', () {
      expect(
        LlmFcClient.modelsUriForTest('https://a/v1/models').toString(),
        'https://a/v1/models',
      );
      expect(
        LlmFcClient.modelsUriForTest('https://a/v1/chat/completions').toString(),
        'https://a/v1/models',
      );
    });
  });

  group('总时长改成无进展计时', () {
    test('持续有成功结果时跑超过 45 分钟也不停', () {
      final b = RoundBudget();
      b.startClock();
      b.debugElapse(const Duration(minutes: 20));
      b.onTool(isLongTask: true, outcome: ToolOutcome.success);
      b.debugElapse(const Duration(minutes: 50));
      b.onTool(isLongTask: true, outcome: ToolOutcome.success);
      b.debugElapse(const Duration(minutes: 80));
      expect(b.exhausted, isFalse);
      expect(b.pauseReason, isNull);
    });

    test('最后一次成功后 45 分钟没有新结果才停', () {
      final b = RoundBudget();
      b.startClock();
      b.debugElapse(const Duration(minutes: 10));
      b.onTool(isLongTask: true, outcome: ToolOutcome.success);
      b.debugElapse(const Duration(minutes: 56));
      expect(b.pauseReason, isNotNull);
      expect(b.pauseReason, contains('没有新进展'));
    });

    test('深度档没有轮次上限，连续成功不会被轮次剪断', () {
      final b = RoundBudget();
      b.startClock();
      for (var i = 0; i < 15; i++) {
        b.onRound();
        b.onTool(isLongTask: true, outcome: ToolOutcome.success);
        b.debugElapse(Duration(minutes: i * 10));
      }
      expect(b.deep, isTrue);
      expect(b.roundLimit, isNull);
      expect(b.exhausted, isFalse);
    });
  });

  group('历史截断尊重预算', () {
    test('高预算下完整保留长工具结果与助手正文', () {
      final recent = List<ChatMessage>.generate(8, (i) => ChatMessage.user('继续$i'));
      final tail = <ChatMessage>[
        ChatMessage.tool('c1', '章' * 5000),
        ChatMessage(role: 'assistant', content: '文' * 5000),
        ...recent,
      ];
      final out = AssistantAgent.clipHistory(tail, budget: 1000000);
      expect(out[0].content.length, 5000);
      expect(out[1].content.length, 5000);
    });

    test('不传预算（旧调用）仍按 900/1600 字截断', () {
      final recent = List<ChatMessage>.generate(8, (i) => ChatMessage.user('继续$i'));
      final tail = <ChatMessage>[
        ChatMessage.tool('c1', '章' * 5000),
        ChatMessage(role: 'assistant', content: '文' * 5000),
        ...recent,
      ];
      final out = AssistantAgent.clipHistory(tail);
      expect(out[0].content.length, lessThan(1200));
      expect(out[1].content.length, lessThan(1900));
    });
  });

  group('预算随窗口变化', () {
    test('128K 与 1M 的预算明显高于旧的 24K 写死值', () {
      expect(
        ContextCompactor.budgetForWindow(128000),
        greaterThan(ContextCompactor.budgetTokens * 4),
      );
      expect(
        ContextCompactor.budgetForWindow(1000000),
        greaterThan(ContextCompactor.budgetTokens * 30),
      );
    });

    test('真实用量校准：估算偏小 1.5 倍就按比例收紧预算', () {
      final nominal = ContextCompactor.budgetForWindow(128000);
      final scaled = ContextCompactor.applyEstimateScale(nominal, 1.5);
      expect(scaled, lessThan(nominal));
      expect(scaled, closeTo(nominal / 1.5, 1));
      expect(
        ContextCompactor.applyEstimateScale(nominal, 2.0),
        closeTo(nominal / 2.0, 1),
      );
      expect(
        ContextCompactor.applyEstimateScale(nominal, 0.5),
        nominal * 2,
      );
      // 异常比例被夹住，不把预算打到极端
      expect(
        ContextCompactor.applyEstimateScale(nominal, 99),
        closeTo(nominal / 2.0, 1),
      );
      expect(ContextCompactor.applyEstimateScale(nominal, double.nan), nominal);
    });

    test('force=true 时即使本地估算未超也允许切最早一段摘要', () {
      final tail = List<ChatMessage>.generate(
        12,
        (i) => ChatMessage.user('第 $i 条'),
      );
      expect(
        ContextCompactor.nextSplit(tail, budget: 1000000),
        isNull,
      );
      final split = ContextCompactor.nextSplit(
        tail,
        budget: 1000000,
        force: true,
      );
      expect(split, isNotNull);
      expect(split! > 0, isTrue);
    });
  });
}