/// P1 能力：Prompt Cache 亲和 / 缓存命中记账 / 失败自动续跑策略 / 结果通知。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/core/agent.dart';
import 'package:moyue_reader/assistant/core/ai_task_alerts.dart';
import 'package:moyue_reader/assistant/core/auto_continue.dart';
import 'package:moyue_reader/assistant/core/llm_fc.dart';

void main() {
  group('Prompt Cache 亲和键', () {
    test('会话 id 生成稳定合法的 key；非法字符被替换、超长被截断', () {
      expect(LlmFcClient.cacheKeyForSession('s_abc123'), 'moyue-s_abc123');
      expect(
        LlmFcClient.cacheKeyForSession('s_abc123'),
        LlmFcClient.cacheKeyForSession('s_abc123'),
      );
      expect(LlmFcClient.normalizePromptCacheKey('  a.b:c-d  '), 'a.b:c-d');
      expect(LlmFcClient.normalizePromptCacheKey('a b/c'), 'a_b_c');
      expect(LlmFcClient.normalizePromptCacheKey('   '), isNull);
      final long = LlmFcClient.cacheKeyForSession('s' * 100);
      expect(long.length, LlmFcClient.maxPromptCacheKeyLen);
      expect(RegExp(r'^[\w.:-]{1,64}$').hasMatch(long), isTrue);
      // 没有会话 id 时同一次运行内给固定种子仍可复现
      expect(
        LlmFcClient.cacheKeyForSession(null, fallbackSeed: 'run1'),
        LlmFcClient.cacheKeyForSession(null, fallbackSeed: 'run1'),
      );
    });

    test('请求带 session-id 亲和头；非 OpenAI 官方端点不写 body.prompt_cache_key', () async {
      Map<String, dynamic>? seenBody;
      Map<String, String>? seenHeaders;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        seenHeaders = {
          'session-id': req.headers.value('session-id') ?? '',
          'authorization': req.headers.value('authorization') ?? '',
        };
        seenBody = jsonDecode(await utf8.decodeStream(req)) as Map<String, dynamic>;
        req.response.headers.contentType = ContentType('text', 'event-stream');
        req.response.add(
          utf8.encode(
            'data: ${jsonEncode({
              'choices': [
                {
                  'delta': {'content': 'ok'},
                },
              ],
            })}\n\ndata: [DONE]\n\n',
          ),
        );
        await req.response.close();
      });
      final client = LlmFcClient(
        baseUrl: 'http://127.0.0.1:${server.port}',
        apiKey: 'k',
        model: 'm',
        promptCacheKey: 'moyue-s_1',
      );
      final reply = await client.streamChat([ChatMessage.user('hi')]);
      expect(reply.content, 'ok');
      expect(seenHeaders?['session-id'], 'moyue-s_1');
      expect(seenBody?.containsKey('prompt_cache_key'), isFalse);
      client.dispose();
      await server.close(force: true);
    });

    test('解析三种 cached token 字段并随消息持久化', () async {
      Future<Map<String, dynamic>> usageChunk(Map<String, dynamic> usage) async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        server.listen((req) async {
          await req.drain<void>();
          req.response.headers.contentType = ContentType('text', 'event-stream');
          req.response.add(
            utf8.encode(
              'data: ${jsonEncode({
                'choices': [
                  {
                    'delta': {'content': 'ok'},
                  },
                ],
              })}\n\n'
              'data: ${jsonEncode({
                'choices': [],
                'usage': usage,
              })}\n\ndata: [DONE]\n\n',
            ),
          );
          await req.response.close();
        });
        final client = LlmFcClient(
          baseUrl: 'http://127.0.0.1:${server.port}',
          apiKey: 'k',
          model: 'm',
        );
        final reply = await client.streamChat([ChatMessage.user('hi')]);
        client.dispose();
        await server.close(force: true);
        return {
          'prompt': reply.promptTokens,
          'completion': reply.completionTokens,
          'cached': reply.cachedTokens,
        };
      }

      final openai = await usageChunk({
        'prompt_tokens': 100,
        'completion_tokens': 5,
        'prompt_tokens_details': {'cached_tokens': 80},
      });
      expect(openai, {'prompt': 100, 'completion': 5, 'cached': 80});

      final deepseek = await usageChunk({
        'prompt_tokens': 200,
        'completion_tokens': 6,
        'prompt_cache_hit_tokens': 150,
      });
      expect(deepseek, {'prompt': 200, 'completion': 6, 'cached': 150});

      final generic = await usageChunk({
        'prompt_tokens': 10,
        'completion_tokens': 2,
        'cached_tokens': 4,
      });
      expect(generic, {'prompt': 10, 'completion': 2, 'cached': 4});

      final msg = ChatMessage(
        role: 'assistant',
        content: 'a',
        promptTokens: 100,
        completionTokens: 5,
        cachedTokens: 80,
      );
      final round = ChatMessage.fromStorageJson(msg.toStorageJson());
      expect(round.cachedTokens, 80);
      expect(msg.toJson().containsKey('cachedTokens'), isFalse, reason: '不发给模型');
    });
  });

  group('失败回合自动续跑策略', () {
    test('仅瞬时失败且未达上限且未停止时续跑', () {
      expect(
        AutoContinue.shouldRetry(retryable: true, stopped: false, attemptsUsed: 0),
        isTrue,
      );
      expect(
        AutoContinue.shouldRetry(retryable: true, stopped: false, attemptsUsed: 1),
        isTrue,
      );
      expect(
        AutoContinue.shouldRetry(retryable: true, stopped: false, attemptsUsed: 2),
        isFalse,
      );
      expect(
        AutoContinue.shouldRetry(retryable: false, stopped: false, attemptsUsed: 0),
        isFalse,
      );
      expect(
        AutoContinue.shouldRetry(retryable: true, stopped: true, attemptsUsed: 0),
        isFalse,
      );
    });

    test('退避递增且提示文案可读', () {
      expect(AutoContinue.delayFor(1), const Duration(seconds: 2));
      expect(AutoContinue.delayFor(2), const Duration(seconds: 5));
      expect(AutoContinue.delayFor(9), const Duration(seconds: 5));
      expect(
        AutoContinue.note(1, const Duration(seconds: 2), maxAttempts: 2),
        contains('1/2'),
      );
    });

    test('异常分类：瞬时失败可续，鉴权/参数/上下文超限不续', () {
      expect(const LlmFcException('busy', statusCode: 503).isAutoRetryable, isTrue);
      expect(const LlmFcException('rate', statusCode: 429).isAutoRetryable, isTrue);
      expect(const LlmFcException('timeout').isAutoRetryable, isTrue);
      expect(
        const LlmStreamInterrupted('mid-stream').isAutoRetryable,
        isTrue,
      );
      expect(const LlmFcException('auth', statusCode: 401).isAutoRetryable, isFalse);
      expect(const LlmFcException('bad', statusCode: 400).isAutoRetryable, isFalse);
      expect(
        const LlmFcException(
          'maximum context length exceeded',
          statusCode: 400,
        ).isAutoRetryable,
        isFalse,
      );
    });

    test('AgentEvent.context 兼容两段/三段，error 携带 retryable', () {
      expect(AgentEvent.context(10, 100).text, '10|100');
      expect(AgentEvent.context(10, 100, cached: 8).text, '10|100|8');
      expect(AgentEvent.error('x').retryable, isFalse);
      expect(AgentEvent.error('x', retryable: true).retryable, isTrue);
    });
  });

  group('任务结果通知', () {
    setUp(() {
      AiTaskAlerts.resetForTest();
      AiTaskAlerts.debugTaskNotifications = true;
    });
    tearDown(AiTaskAlerts.resetForTest);

    test('文案固定，不包含会话正文或标题', () {
      for (final kind in AiAlertKind.values) {
        final msg = AiTaskAlerts.compose(kind, stallSeconds: 30);
        expect(msg.title, contains('AI 助手'));
        expect(msg.text.contains('会话标题'), isFalse);
      }
      expect(
        AiTaskAlerts.compose(AiAlertKind.stuck, stallSeconds: 30).text,
        contains('30 秒'),
      );
    });

    test('前台不发；后台且开启时发送带会话 id 与事件 tag 的通知', () async {
      final sent = <Map<String, Object>>[];
      AiTaskAlerts.debugSend = ({
        required String title,
        required String text,
        required String sessionId,
        required int tag,
      }) async {
        sent.add({
          'title': title,
          'text': text,
          'sessionId': sessionId,
          'tag': tag,
        });
        return true;
      };

      AiTaskAlerts.debugForeground = true;
      expect(await AiTaskAlerts.emit(AiAlertKind.done, sessionId: 's_1'), isFalse);
      expect(sent, isEmpty);

      AiTaskAlerts.debugForeground = false;
      expect(await AiTaskAlerts.emit(AiAlertKind.done, sessionId: 's_1'), isTrue);
      expect(await AiTaskAlerts.emit(AiAlertKind.failed, sessionId: 's_1'), isTrue);
      expect(await AiTaskAlerts.emit(AiAlertKind.stuck, sessionId: 's_1'), isTrue);
      expect(sent.map((e) => e['tag']).toList(), [0, 1, 2]);
      expect(sent.first['sessionId'], 's_1');
      expect(sent.first['title'], 'AI 助手 · 已完成');

      // 关闭开关 / 空会话 id：静默跳过
      sent.clear();
      AiTaskAlerts.debugTaskNotifications = false;
      expect(await AiTaskAlerts.emit(AiAlertKind.done, sessionId: 's_1'), isFalse);
      AiTaskAlerts.debugTaskNotifications = true;
      expect(await AiTaskAlerts.emit(AiAlertKind.done, sessionId: '  '), isFalse);
      expect(sent, isEmpty);
    });
  });
}