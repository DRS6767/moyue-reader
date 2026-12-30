/// 流式请求韧性：429/5xx 退避重试、400 不重试、TTFB/SSE 空闲超时、流中断不重放。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/core/llm_fc.dart';

Future<HttpServer> _serve(
  Future<void> Function(HttpRequest req, int index) handler,
) async {
  var count = 0;
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((req) async {
    final i = count++;
    try {
      await handler(req, i);
    } catch (_) {
      // 测试收尾时连接被 force close 会抛，忽略即可。
    }
  });
  return server;
}

void _sseText(HttpResponse resp, String text) {
  resp.headers.contentType = ContentType('text', 'event-stream', charset: 'utf-8');
  resp.bufferOutput = false;
  resp.add(
    utf8.encode(
      'data: ${jsonEncode({
        'choices': [
          {
            'delta': {'content': text},
          },
        ],
      })}\n\n',
    ),
  );
}

void main() {
  test('429 返回 Retry-After 后重试成功，总请求数 2', () async {
    var count = 0;
    final server = await _serve((req, i) async {
      count++;
      if (i == 0) {
        req.response.statusCode = 429;
        req.response.headers.set('retry-after', '0');
        req.response.write('{"error":{"message":"rate limited"}}');
        await req.response.close();
        return;
      }
      _sseText(req.response, '重试成功');
      req.response.add(utf8.encode('data: [DONE]\n\n'));
      await req.response.close();
    });
    final client = LlmFcClient(
      baseUrl: 'http://127.0.0.1:${server.port}',
      apiKey: 'k',
      model: 'm',
      retryBaseDelay: const Duration(milliseconds: 5),
      retryMaxDelay: const Duration(milliseconds: 20),
    );
    final reply = await client.streamChat([ChatMessage.user('hi')]);
    expect(reply.content, '重试成功');
    expect(count, 2);
    client.dispose();
    await server.close(force: true);
  });

  test('5xx 连续失败达到 maxAttempts 后把 HTTP 错误抛给上层', () async {
    var count = 0;
    final server = await _serve((req, i) async {
      count++;
      req.response.statusCode = 503;
      req.response.write('{"error":{"message":"busy"}}');
      await req.response.close();
    });
    final client = LlmFcClient(
      baseUrl: 'http://127.0.0.1:${server.port}',
      apiKey: 'k',
      model: 'm',
      maxAttempts: 3,
      retryBaseDelay: const Duration(milliseconds: 5),
      retryMaxDelay: const Duration(milliseconds: 10),
    );
    await expectLater(
      client.streamChat([ChatMessage.user('hi')]),
      throwsA(
        isA<LlmFcException>().having((e) => e.statusCode, 'statusCode', 503),
      ),
    );
    expect(count, 3);
    client.dispose();
    await server.close(force: true);
  });

  test('400 上下文超限不重试，并带 contextOverflow 标记', () async {
    var count = 0;
    final server = await _serve((req, i) async {
      count++;
      req.response.statusCode = 400;
      req.response.write(
        '{"error":{"message":"This model\'s maximum context length is 128000 tokens"}}',
      );
      await req.response.close();
    });
    final client = LlmFcClient(
      baseUrl: 'http://127.0.0.1:${server.port}',
      apiKey: 'k',
      model: 'm',
      maxAttempts: 3,
      retryBaseDelay: const Duration(milliseconds: 5),
    );
    await expectLater(
      client.streamChat([ChatMessage.user('hi')]),
      throwsA(
        isA<LlmFcException>().having((e) => e.isContextOverflow, 'overflow', true),
      ),
    );
    expect(count, 1);
    client.dispose();
    await server.close(force: true);
  });

  test('401 鉴权错误不浪费重试', () async {
    var count = 0;
    final server = await _serve((req, i) async {
      count++;
      req.response.statusCode = 401;
      req.response.write('{"error":{"message":"invalid api key"}}');
      await req.response.close();
    });
    final client = LlmFcClient(
      baseUrl: 'http://127.0.0.1:${server.port}',
      apiKey: 'bad',
      model: 'm',
      maxAttempts: 3,
      retryBaseDelay: const Duration(milliseconds: 5),
    );
    await expectLater(
      client.streamChat([ChatMessage.user('hi')]),
      throwsA(
        isA<LlmFcException>().having((e) => e.statusCode, 'statusCode', 401),
      ),
    );
    expect(count, 1);
    client.dispose();
    await server.close(force: true);
  });

  test('TTFB 超时会中断并重试，最终给出明确超时文案', () async {
    var count = 0;
    final server = await _serve((req, i) async {
      count++;
      await Future<void>.delayed(const Duration(seconds: 2));
      try {
        req.response.write('late');
        await req.response.close();
      } catch (_) {}
    });
    final client = LlmFcClient(
      baseUrl: 'http://127.0.0.1:${server.port}',
      apiKey: 'k',
      model: 'm',
      ttfbTimeout: const Duration(milliseconds: 80),
      maxAttempts: 2,
      retryBaseDelay: const Duration(milliseconds: 5),
      retryMaxDelay: const Duration(milliseconds: 10),
    );
    await expectLater(
      client.streamChat([ChatMessage.user('hi')]),
      throwsA(
        isA<LlmFcException>().having((e) => e.message, 'message', contains('超时')),
      ),
    );
    expect(count, 2);
    client.dispose();
    await server.close(force: true);
  });

  test('SSE 流中途静默超时：抛 LlmStreamInterrupted，不重放，已收到的文字保留', () async {
    var count = 0;
    final hold = Completer<void>();
    final server = await _serve((req, i) async {
      count++;
      _sseText(req.response, '前半段');
      await req.response.flush();
      await hold.future;
    });
    final client = LlmFcClient(
      baseUrl: 'http://127.0.0.1:${server.port}',
      apiKey: 'k',
      model: 'm',
      streamIdleTimeout: const Duration(milliseconds: 120),
      maxAttempts: 3,
      retryBaseDelay: const Duration(milliseconds: 5),
    );
    final got = StringBuffer();
    final future = client.streamChat(
      [ChatMessage.user('hi')],
      onDelta: got.write,
    );
    final expected = expectLater(
      future,
      throwsA(isA<LlmStreamInterrupted>()),
    );
    await expected;
    expect(got.toString(), '前半段');
    expect(count, 1, reason: '已经吐字后不能重放请求');
    hold.complete();
    client.dispose();
    await server.close(force: true);
  });

  test('Retry-After 解析：秒数与 HTTP 日期都支持', () {
    expect(LlmFcClient.parseRetryAfter('5'), const Duration(seconds: 5));
    expect(LlmFcClient.parseRetryAfter('0'), Duration.zero);
    expect(LlmFcClient.parseRetryAfter(null), isNull);
    expect(LlmFcClient.parseRetryAfter('garbage'), isNull);
    final now = DateTime.utc(2026, 1, 1, 0, 0, 0);
    final at = now.add(const Duration(seconds: 30));
    expect(
      LlmFcClient.parseRetryAfter(HttpDate.format(at), now: now),
      const Duration(seconds: 30),
    );
  });

  test('错误文案识别常见上下文超限说法', () {
    expect(
      LlmFcException.looksLikeContextOverflow(
        'This model\'s maximum context length is 8192 tokens',
      ),
      isTrue,
    );
    expect(
      LlmFcException.looksLikeContextOverflow('context_length_exceeded'),
      isTrue,
    );
    expect(LlmFcException.looksLikeContextOverflow('invalid api key'), isFalse);
  });
}