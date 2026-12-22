// error_kind 的分类契约测试。
//
// 每条用例都拿真实的报错文本：不是我们编的措辞，是线上真见过的那几种
// —— 断网时 `ClientException with SocketException`、超时那句
// `TimeoutException after 0:02:00`、网关回的 `HTTP 429: {...}`。
// 分类错一次，用户就会被建议去做一件没用的事（比如密钥错了让他重试）。

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/core/error_kind.dart';

void main() {
  group('classifyChatError', () {
    test('断网（SocketException）→ network', () {
      final e = const SocketException(
        'Connection failed',
        osError: OSError('Network is unreachable', 101),
      );
      expect(classifyChatError(e), ChatErrorKind.network);
    });

    test('ClientException(Connection closed) → network', () {
      // http 包把底层 socket 错包成 ClientException，toString 里只剩这一句。
      final e = _FakeClientException('Connection closed before full header');
      expect(classifyChatError(e), ChatErrorKind.network);
    });

    test('TimeoutException → timeout', () {
      final e = TimeoutException('no answer', const Duration(minutes: 2));
      expect(classifyChatError(e), ChatErrorKind.timeout);
    });

    test('HTTP 401 → auth', () {
      final e = Exception('HTTP 401: {"error":{"message":"Invalid API key"}}');
      expect(classifyChatError(e), ChatErrorKind.auth);
    });

    test('HTTP 403 → auth', () {
      final e = Exception('HTTP 403: 没有权限访问这个模型');
      expect(classifyChatError(e), ChatErrorKind.auth);
    });

    test('只有 invalid api key 文字、没有状态码 → auth', () {
      final e = Exception('{"error":{"message":"Incorrect API key provided"}}');
      expect(classifyChatError(e), ChatErrorKind.auth);
    });

    test('HTTP 429 → rateLimit', () {
      final e = Exception('HTTP 429: Too Many Requests');
      expect(classifyChatError(e), ChatErrorKind.rateLimit);
    });

    test('quota 字样 → rateLimit', () {
      final e = Exception('insufficient_quota: you exceeded your free quota');
      expect(classifyChatError(e), ChatErrorKind.rateLimit);
    });

    test('HTTP 400 + body 含 context length → contextTooLong', () {
      final e = Exception('HTTP 400: {"error":{"message":"bad request"}}');
      expect(
        classifyChatError(
          e,
          body: '{"error":{"message":"This model\'s maximum context length is '
              '8192 tokens"}}',
        ),
        ChatErrorKind.contextTooLong,
      );
    });

    test('HTTP 400 + body 含 max_tokens → contextTooLong', () {
      final e = Exception('HTTP 400: bad request');
      expect(
        classifyChatError(e, body: '{"error":"max_tokens is too large"}'),
        ChatErrorKind.contextTooLong,
      );
    });

    test('HTTP 400 其它 → badRequest', () {
      final e = Exception(
        'HTTP 400: {"error":{"message":"model not found: gpt-4"}}',
      );
      expect(classifyChatError(e), ChatErrorKind.badRequest);
    });

    test('HTTP 500 / 502 / 503 → serverError', () {
      expect(
        classifyChatError(Exception('HTTP 500: Internal Server Error')),
        ChatErrorKind.serverError,
      );
      expect(
        classifyChatError(Exception('HTTP 502: Bad Gateway')),
        ChatErrorKind.serverError,
      );
      expect(
        classifyChatError(Exception('HTTP 503: Service Unavailable')),
        ChatErrorKind.serverError,
      );
    });

    test('choices 为空 → emptyReply', () {
      final e = Exception('HTTP 200 回来了但什么都没吐');
      expect(
        classifyChatError(e, body: '{"id":"x","choices":[],"usage":{}}'),
        ChatErrorKind.emptyReply,
      );
    });

    test('content 为空 → emptyReply', () {
      final e = Exception('响应内容为空');
      expect(classifyChatError(e), ChatErrorKind.emptyReply);
    });

    test('认不出来的 → unknown', () {
      expect(classifyChatError(StateError('有点怪')), ChatErrorKind.unknown);
    });

    test('接口地址不合法 → badRequest（是我们填错了，不是对方坏了）', () {
      final e = Exception('接口地址不合法：api.deepseek.com');
      expect(classifyChatError(e), ChatErrorKind.badRequest);
    });

    test('用户主动掐断的不算错 → unknown，且不建议重试', () {
      final k = classifyChatError(Exception('请求已取消'));
      expect(k, ChatErrorKind.unknown);
      expect(chatErrorRetryable(k), isFalse);
    });
  });

  group('chatErrorRetryable', () {
    test('外部一时的问题值得原样再发一遍', () {
      for (final k in [
        ChatErrorKind.network,
        ChatErrorKind.timeout,
        ChatErrorKind.serverError,
        ChatErrorKind.rateLimit,
      ]) {
        expect(chatErrorRetryable(k), isTrue, reason: '$k 应该可重试');
      }
    });

    test('需要用户动手的，重试没用', () {
      for (final k in [
        ChatErrorKind.auth,
        ChatErrorKind.badRequest,
        ChatErrorKind.contextTooLong,
        ChatErrorKind.emptyReply,
        ChatErrorKind.unknown,
      ]) {
        expect(chatErrorRetryable(k), isFalse, reason: '$k 重试没用');
      }
    });
  });

  group('文案', () {
    test('每一类都有标题和建议，且都是中文、不空', () {
      for (final k in ChatErrorKind.values) {
        final title = chatErrorTitle(k);
        final advice = chatErrorAdvice(k);
        expect(title.trim(), isNotEmpty, reason: '$k 缺标题');
        expect(advice.trim(), isNotEmpty, reason: '$k 缺建议');
        expect(title.length, lessThan(30), reason: '$k 标题太长，界面上是一行');
        expect(advice.length, lessThan(60), reason: '$k 建议太长，界面上是一行');
        // 不许把英文异常名当标题甩给用户。
        expect(RegExp(r'[a-zA-Z]{6,}').hasMatch(title), isFalse);
      }
    });

    test('chatErrorText 是「标题 —— 建议 + 原始信息」', () {
      final e = _FakeClientException(
        'Connection refused (OS Error: Connection refused, errno = 111)',
      );
      final t = chatErrorText(e);
      expect(t.startsWith('连不上接口地址 —— '), isTrue);
      expect(t.contains('原始信息：'), isTrue);
      expect(t.contains('Connection refused'), isTrue);
      expect(t.contains('\n'), isFalse, reason: '界面上是一行，不能带换行');
    });

    test('原文过长会截断，不会把界面撑爆', () {
      final t = chatErrorText(Exception('x' * 500));
      expect(t.length, lessThan(320));
      expect(t.contains('…'), isTrue);
    });
  });
}

/// 假的 ClientException：不引 http 包，只要 runtimeType 名字对上。
class _FakeClientException implements Exception {
  _FakeClientException(this.message);
  final String message;
  @override
  String toString() => 'ClientException: $message';
}
