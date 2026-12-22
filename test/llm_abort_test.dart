/// 「停止」必须真的停：掐断在飞的流，但已经吐出来的正文不能丢。
///
/// 以前只置一个标志：不再执行工具、不再续轮，但 HTTP 流照样吐字 ——
/// 用户按了停止还得等十几秒才安静，那段时间的 token 是白烧的。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/core/llm_fc.dart';

/// 一个永远不结束的 SSE 服务：先吐一段，然后挂住。
Future<HttpServer> _hangingServer(String firstChunk, Completer<void> hold) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((req) async {
    req.response.headers.contentType = ContentType(
      'text',
      'event-stream',
      charset: 'utf-8',
    );
    // 不关掉缓冲的话，flush() 之后客户端也可能一个字节都收不到
    // （几行小数据躺在 Dart 的发送缓冲里）。
    req.response.bufferOutput = false;
    req.response.add(utf8.encode(
      'data: ${jsonEncode({
        'choices': [
          {
            'delta': {'content': firstChunk},
          },
        ],
      })}\n\n',
    ));
    await req.response.flush();
    await hold.future;
  });
  return server;
}

void main() {
  test('abort 立刻掐断连接：流中断并抛 LlmAborted，前半段已经收到', () async {
    final hold = Completer<void>();
    final server = await _hangingServer('前半段', hold);
    final client = LlmFcClient(
      baseUrl: 'http://127.0.0.1:${server.port}',
      apiKey: 'k',
      model: 'm',
    );
    final got = StringBuffer();

    final running = client.streamChat(
      [ChatMessage.user('你好')],
      onDelta: got.write,
    );
    // 先挂上断言再中断：否则 Future 里的 LlmAborted 会在「还没有人听」的
    // 那 300ms 里被当成未捕获异常，测试直接判失败。
    final aborted = expectLater(running, throwsA(isA<LlmAborted>()));

    // 让第一块真的到达，再中断。
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(got.toString(), '前半段');

    client.abort();
    await aborted;

    hold.complete();
    await server.close(force: true);
  });

  test('中断之后不再发新请求：直接拒绝，不占一次网络往返', () async {
    final client = LlmFcClient(
      baseUrl: 'http://127.0.0.1:1',
      apiKey: '',
      model: 'm',
    );
    client.abort();
    await expectLater(
      client.streamChat([ChatMessage.user('还在吗')]),
      throwsA(isA<LlmAborted>()),
    );
  });

  test('重复 abort 是幂等的（停止键可以被连点）', () {
    final client = LlmFcClient(
      baseUrl: 'http://127.0.0.1:1',
      apiKey: '',
      model: 'm',
    );
    expect(() {
      client.abort();
      client.abort();
      client.abort();
    }, returnsNormally);
  });

  test('正常结束的流不受影响（别把 abort 做成疑神疑鬼）', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      req.response.headers.contentType = ContentType(
      'text',
      'event-stream',
      charset: 'utf-8',
    );
    req.response.bufferOutput = false;
      for (final piece in ['你', '好', '呀']) {
        req.response.add(utf8.encode(
          'data: ${jsonEncode({
            'choices': [
              {
                'delta': {'content': piece},
              },
            ],
          })}\n\n',
        ));
      }
      req.response.add(utf8.encode('data: [DONE]\n\n'));
      await req.response.close();
    });

    final client = LlmFcClient(
      baseUrl: 'http://127.0.0.1:${server.port}',
      apiKey: 'k',
      model: 'm',
    );
    final got = StringBuffer();
    final reply = await client.streamChat(
      [ChatMessage.user('hi')],
      onDelta: got.write,
    );
    expect(reply.content, '你好呀');
    expect(got.toString(), '你好呀');
    client.dispose();
    await server.close(force: true);
  });
}
