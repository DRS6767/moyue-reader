import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:moyue_reader/assistant/core/context_compactor.dart';
import 'package:moyue_reader/assistant/core/llm_fc.dart';
import 'package:moyue_reader/assistant/core/session.dart';
import 'package:moyue_reader/data/legado_rule.dart';

void main() {
  group('批 79：text. 关键词原始文本预检', () {
    test('不含空白的关键词仍能命中含多余空白的精确文本', () {
      final d = html_parser.parse(
        '<html><body>'
        '<a href="/sp">  开始阅读  </a>'
        '</body></html>',
      );
      expect(LegadoRule.extract('text.开始阅读@href', d, ''), '/sp');
    });

    test('关键词自身含空白时走折叠路径，仍能命中', () {
      final d = html_parser.parse(
        '<html><body>'
        '<a href="/two">开始   阅读</a>'
        '</body></html>',
      );
      expect(LegadoRule.extract('text.开始 阅读@href', d, ''), '/two');
    });

    test('含换行的文本折叠后保留空格，不会被无空白关键词误判命中', () {
      final d = html_parser.parse(
        '<html><body>'
        '<a href="/split">开始\n阅读</a>'
        '<a href="/ok">开始阅读</a>'
        '</body></html>',
      );
      expect(LegadoRule.extract('text.开始阅读@href', d, ''), '/ok');
    });
  });

  group('批 79：estimateTokens 码元快路径', () {
    test('代理对按一个码点计入 other，与 runes 口径一致', () {
      expect(ContextCompactor.estimateTokens('😀'), 1);
      expect(ContextCompactor.estimateTokens('😀😀😀😀'), 2);
      expect(ContextCompactor.estimateTokens('你好😀'), 3);
    });

    test('BMP 中英文与全角标点估算保持原值', () {
      expect(ContextCompactor.estimateTokens('你好'), 2);
      expect(ContextCompactor.estimateTokens('abcd'), 2);
      expect(ContextCompactor.estimateTokens('，。'), 2);
    });
  });

  group('批 79：会话 JSON 不再重复写旧 messages 快照', () {
    test('toJson 只有 turns，往返仍保留分支与内容', () {
      final s = AssistantSession(
        id: 's79',
        title: 't',
        createdAt: 1,
        updatedAt: 2,
        turns: [
          SessionTurn(
            active: 1,
            branches: [
              TurnBranch(messages: [ChatMessage.user('问'), ChatMessage.assistant('答一')]),
              TurnBranch(messages: [ChatMessage.user('问'), ChatMessage.assistant('答二')]),
            ],
          ),
        ],
      );
      final j = s.toJson();
      expect(j.containsKey('messages'), isFalse);
      final back = AssistantSession.fromJson(
        Map<String, dynamic>.from(jsonDecode(jsonEncode(j)) as Map),
      );
      expect(back.turns.single.active, 1);
      expect(back.messages.last.content, '答二');
    });

    test('旧版只有扁平 messages 的会话文件仍能迁移读取', () {
      final old = {
        'id': 'old79',
        'title': '旧会话',
        'created_at': 1,
        'updated_at': 2,
        'messages': [
          ChatMessage.user('旧问').toStorageJson(),
          ChatMessage.assistant('旧答').toStorageJson(),
        ],
      };
      final s = AssistantSession.fromJson(old);
      expect(s.turns.single.current.messages.length, 2);
      expect(s.messages.last.content, '旧答');
    });
  });
}