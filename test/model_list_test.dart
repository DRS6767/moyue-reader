/// 模型列表拉取：地址拼接与响应解析。
///
/// 这两处坏掉的后果都是「点了没反应 / 列表空着」，而用户会以为是网络问题。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/core/llm_fc.dart';

void main() {
  group('/models 地址拼接', () {
    test('常规 /v1 结尾', () {
      expect(
        LlmFcClient.modelsUriForTest('https://api.deepseek.com/v1').toString(),
        'https://api.deepseek.com/v1/models',
      );
    });

    test('末尾多一个斜杠也认', () {
      expect(
        LlmFcClient.modelsUriForTest('https://api.deepseek.com/v1/').toString(),
        'https://api.deepseek.com/v1/models',
      );
    });

    test('用户填了完整 chat/completions 时换成 models，不是拼在后面', () {
      expect(
        LlmFcClient.modelsUriForTest(
          'https://gw.example.com/v1/chat/completions',
        ).toString(),
        'https://gw.example.com/v1/models',
      );
    });

    test('局域网自建网关（带端口与路径前缀）', () {
      expect(
        LlmFcClient.modelsUriForTest('http://192.168.1.9:8080/openai/v1').toString(),
        'http://192.168.1.9:8080/openai/v1/models',
      );
    });

    test('空地址与非法地址要报错，不能静默拼出一个假 URL', () {
      expect(() => LlmFcClient.modelsUriForTest('   '), throwsA(isA<LlmFcException>()));
      expect(
        () => LlmFcClient.modelsUriForTest('api.deepseek.com'),
        throwsA(isA<LlmFcException>()),
      );
    });
  });

  group('/models 响应解析', () {
    test('OpenAI 标准形状', () {
      final body = jsonEncode({
        'object': 'list',
        'data': [
          {'id': 'gpt-4o', 'object': 'model'},
          {'id': 'gpt-4o-mini', 'object': 'model'},
        ],
      });
      expect(LlmFcClient.parseModels(body), ['gpt-4o', 'gpt-4o-mini']);
    });

    test('data 直接是字符串数组（部分自建网关）', () {
      expect(
        LlmFcClient.parseModels(jsonEncode({'data': ['qwen-max', 'qwen-plus']})),
        ['qwen-max', 'qwen-plus'],
      );
    });

    test('Ollama 风格的 models[].name', () {
      expect(
        LlmFcClient.parseModels(jsonEncode({
          'models': [
            {'name': 'llama3'},
            {'name': 'qwen2'},
          ],
        })),
        ['llama3', 'qwen2'],
      );
    });

    test('去重且排序（同一模型可能被列两次）', () {
      expect(
        LlmFcClient.parseModels(jsonEncode({
          'data': [
            {'id': 'b'},
            {'id': 'a'},
            {'id': 'b'},
          ],
        })),
        ['a', 'b'],
      );
    });

    test('不是 JSON / 结构不认识 → 空列表，不抛异常', () {
      expect(LlmFcClient.parseModels('<html>502</html>'), isEmpty);
      expect(LlmFcClient.parseModels('{}'), isEmpty);
      expect(LlmFcClient.parseModels('[1,2,3]'), isEmpty);
    });

    test('空字符串与缺字段的条目被丢掉', () {
      expect(
        LlmFcClient.parseModels(jsonEncode({
          'data': [
            {'id': ''},
            {'id': '  '},
            {'name': 'ok'},
            {},
          ],
        })),
        ['ok'],
      );
    });
  });
}
