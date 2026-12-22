/// 「模型思考」开关必须真的落到请求体上，而不只是 UI 上变个色。
///
/// 判据很直接：起一个本地 SSE 服务，把收到的请求体抓下来，看
/// `reasoning_effort` 这个字段**在不在**。
///
/// 为什么非要抓请求体：这个开关的全部作用就是「让模型先想/不许想」，而
/// 这一点只能通过请求参数表达。UI 改了个 bool、toast 也弹了、但请求里
/// 一个字节没变 —— 用户看到的是「关了思考还是一样慢」，而他无从判断
/// 是不是自己理解错了。这条测试把那个猜测变成可验证事实。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/core/llm_fc.dart';

/// 一个只回一帧就结束的 SSE 服务，同时把请求体吐回来。
Future<({HttpServer server, Future<Map<String, dynamic>> body})> _echoServer()
    async {
  final gotBody = Completer<Map<String, dynamic>>();
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((req) async {
    final raw = await utf8.decoder.bind(req).join();
    try {
      gotBody.complete(jsonDecode(raw) as Map<String, dynamic>);
    } catch (e) {
      // 解码失败也要把 completer 解开，否则 await 那头会一直挂着、
      // 测试超时后报的是一句无信息量的 "Test timed out"。
      if (!gotBody.isCompleted) gotBody.completeError(e);
    }
    req.response.headers.contentType = ContentType(
      'text',
      'event-stream',
      charset: 'utf-8',
    );
    req.response.bufferOutput = false;
    req.response.add(utf8.encode(
      'data: ${jsonEncode({
        'choices': [
          {
            'delta': {'content': '好'},
          },
        ],
      })}\n\n',
    ));
    req.response.add(utf8.encode('data: [DONE]\n\n'));
    await req.response.flush();
    await req.response.close();
  });
  return (server: server, body: gotBody.future);
}

void main() {
  test('思考开着：请求体里**不写** reasoning_effort，交给渠道默认档', () async {
    final s = await _echoServer();
    final client = LlmFcClient(
      baseUrl: 'http://127.0.0.1:${s.server.port}',
      apiKey: 'k',
      model: 'm',
      thinking: true,
    );
    await client.streamChat([ChatMessage.user('你好')]);
    final body = await s.body;
    await s.server.close(force: true);

    // 不写 ≠ 写 true。写了 `reasoning_effort: "high"` 反而会覆盖掉
    // 用户渠道自己的默认档位（DeepSeek 默认想、GPT 默认不想）。
    expect(
      body.containsKey('reasoning_effort'),
      isFalse,
      reason: '思考开着时不该塞 reasoning_effort，否则会盖掉渠道默认档位',
    );
  });

  test('思考关着：请求体里必须是 reasoning_effort: none', () async {
    final s = await _echoServer();
    final client = LlmFcClient(
      baseUrl: 'http://127.0.0.1:${s.server.port}',
      apiKey: 'k',
      model: 'm',
      thinking: false,
    );
    await client.streamChat([ChatMessage.user('你好')]);
    final body = await s.body;
    await s.server.close(force: true);

    expect(body['reasoning_effort'], 'none');
  });

  test('单次覆盖 think: 优先于实例上的 thinking', () async {
    final s = await _echoServer();
    final client = LlmFcClient(
      baseUrl: 'http://127.0.0.1:${s.server.port}',
      apiKey: 'k',
      model: 'm',
      thinking: true,
    );
    await client.streamChat([ChatMessage.user('你好')], think: false);
    final body = await s.body;
    await s.server.close(force: true);

    expect(body['reasoning_effort'], 'none');
  });
}