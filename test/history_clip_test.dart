/// 历史压缩：发给模型的是副本，磁盘上的会话一个字都不能变。
///
/// 这里判错的后果分两种，都很糟：
///   · 没压 → 读几章之后请求直接顶穿上下文（12k 字一章，中文约 1 字 1 token）；
///   · 压到了原对象 → 用户回看历史，发现 AI 当时读到的正文只剩开头一段。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/core/agent.dart';
import 'package:moyue_reader/assistant/core/llm_fc.dart';

void main() {
  group('历史压缩', () {
    test('最近 8 条原样保留，更早的长工具结果被压短', () {
      final msgs = <ChatMessage>[
        ChatMessage.tool('c1', 'X' * 12000),
        ChatMessage.assistant('好的，我读完了。'),
        ...List.generate(
          8,
          (i) => ChatMessage.user('第 $i 个后续问题'),
        ),
      ];
      final out = AssistantAgent.clipHistory(msgs);
      expect(out.length, msgs.length);
      // 第一条是 9 条之外的「更早」，被压
      expect(out.first.content.length, lessThan(1200));
      expect(out.first.content, contains('已截断'));
      expect(out.first.content, contains('12000 字'));
      // 它后面的 assistant 很短，不压
      expect(out[1].content, '好的，我读完了。');
      // 最近 8 条一个字都没动
      for (var i = 2; i < out.length; i++) {
        expect(out[i].content, msgs[i].content);
      }
    });

    test('压缩不改原消息：磁盘上的会话必须还是全文', () {
      final tool = ChatMessage.tool('c1', 'Y' * 5000);
      final before = tool.content;
      AssistantAgent.clipHistory([tool, ...List.generate(9, (_) => ChatMessage.user('q'))]);
      expect(tool.content, before);
      expect(tool.content.length, 5000);
    });

    test('保留 toolCalls 与 toolCallId：配不上对网关会 400', () {
      final call = ToolCallReq(
        id: 'call_1',
        name: 'read_book_text',
        arguments: '{"title":"斗破"}',
      );
      final a = ChatMessage(
        role: 'assistant',
        content: 'Z' * 9000,
        toolCalls: [call],
      );
      final out = AssistantAgent.clipHistory([
        a,
        ...List.generate(9, (_) => ChatMessage.user('q')),
      ]);
      expect(out.first.toolCalls.length, 1);
      expect(out.first.toolCalls.first.id, 'call_1');
      expect(out.first.toolCalls.first.name, 'read_book_text');
      expect(out.first.content, contains('已截断'));
    });

    test('tool 消息的 toolCallId 不能在压缩时丢掉', () {
      final t = ChatMessage.tool('call_9', 'W' * 4000);
      final out = AssistantAgent.clipHistory([
        t,
        ...List.generate(9, (_) => ChatMessage.user('q')),
      ]);
      expect(out.first.toolCallId, 'call_9');
    });

    test('用户自己写的话不压（再长也是他让我看的）', () {
      final long = 'U' * 20000;
      final out = AssistantAgent.clipHistory([
        ChatMessage.user(long),
        ...List.generate(9, (_) => ChatMessage.user('q')),
      ]);
      expect(out.first.content.length, 20000);
    });

    test('短消息一条都不动：别没事找事改写上下文', () {
      final msgs = [
        ChatMessage.user('你好'),
        ChatMessage.assistant('在的'),
        ChatMessage.tool('c1', '短结果'),
      ];
      final out = AssistantAgent.clipHistory(msgs);
      expect(out.length, 3);
      for (var i = 0; i < 3; i++) {
        expect(out[i].content, msgs[i].content);
      }
    });

    test('刚好不超过阈值时不加提示尾巴', () {
      final s = 'A' * AssistantAgent.toolKeepChars;
      final out = AssistantAgent.clipHistory([
        ChatMessage.tool('c1', s),
        ...List.generate(9, (_) => ChatMessage.user('q')),
      ]);
      expect(out.first.content.length, s.length);
      expect(out.first.content.contains('已截断'), isFalse);
    });

    test('阈值量级是「几百到一千多字」，不是把整段删掉', () {
      expect(AssistantAgent.toolKeepChars, greaterThanOrEqualTo(500));
      expect(AssistantAgent.toolKeepChars, lessThanOrEqualTo(2000));
      expect(AssistantAgent.textKeepChars, greaterThan(AssistantAgent.toolKeepChars));
    });
  });

  group('停止时留下的半截回答', () {
    test('有正文：原样保留，标上模型名与时间', () {
      final m = AssistantAgent.partialReply(
        text: '他看着那扇门，忽然想起',
        reasoning: '先写场景再转折',
        model: 'deepseek-chat',
      );
      expect(m, isNotNull);
      expect(m!.role, 'assistant');
      expect(m.content, '他看着那扇门，忽然想起');
      expect(m.reasoning, '先写场景再转折');
      expect(m.model, 'deepseek-chat');
      expect(m.at, isNotNull);
    });

    test('只有思维链也算：用户能看到它想到哪了', () {
      final m = AssistantAgent.partialReply(
        text: '',
        reasoning: '先查一下书里这个人叫什么',
        model: 'r1',
      );
      expect(m, isNotNull);
      expect(m!.content, isEmpty);
      expect(m.reasoning, isNotEmpty);
    });

    test('一个字都没有：返回 null，不许往历史里塞空消息', () {
      expect(
        AssistantAgent.partialReply(text: '', reasoning: '', model: 'm'),
        isNull,
      );
      expect(
        AssistantAgent.partialReply(text: '  \n ', reasoning: '\t', model: 'm'),
        isNull,
      );
    });

    test('不带 toolCalls：停止就是工具一个都不跑，带了会和结果配不上对', () {
      final m = AssistantAgent.partialReply(
        text: '好的，我这就去下载',
        reasoning: '',
        model: 'm',
      );
      expect(m!.toolCalls, isEmpty);
    });
  });
}
