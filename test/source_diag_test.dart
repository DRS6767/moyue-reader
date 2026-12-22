// 「加载失败」分类契约测试。
//
// 判据顺序是这套文案正确的前提：超时排在连不上之前（超时异常文本里也常带
// socket 字样）；状态码优先于「目录为空」（403 风控页上目录当然为空，但那是
// 被挡了，不是规则失效，建议完全不同）。

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:moyue_reader/data/source_diag.dart';

void main() {
  SourceLoadDiag diag({
    String stage = 'toc',
    int? status,
    String url = 'https://www.example-novel.com/book/12345/',
    bool viaAdapter = false,
    int parsedItems = 0,
  }) =>
      SourceLoadDiag()
        ..stage = stage
        ..status = status
        ..url = url
        ..viaAdapter = viaAdapter
        ..parsedItems = parsedItems;

  /// 每条都该给出能看的标题、实证、建议 —— 缺一句用户就只能猜。
  void expectReadable(SourceLoadProblem p) {
    expect(p.title.trim(), isNotEmpty, reason: '${p.kind} 缺 title');
    expect(p.hint.trim(), isNotEmpty, reason: '${p.kind} 缺 hint');
    expect(p.advice.trim(), isNotEmpty, reason: '${p.kind} 缺 advice');
  }

  group('diagnoseSourceLoad', () {
    test('书源被删 → noSource', () {
      final p = diagnoseSourceLoad(Exception('书源已被删除'), diag());
      expect(p.kind, SourceLoadKind.noSource);
      expect(p.retryable, isFalse);
      expect(p.tryOtherSource, isTrue);
      expectReadable(p);
    });

    test('本地书文件没了 → localMissing（stage=local 优先于一切）', () {
      final p = diagnoseSourceLoad(
        Exception('这本书没有可读的本地文件，可能已被清理'),
        diag(stage: 'local'),
      );
      expect(p.kind, SourceLoadKind.localMissing);
      expect(p.retryable, isFalse);
      expectReadable(p);
    });

    test('SocketException（DNS/连接失败）→ unreachable', () {
      final e = const SocketException(
        'Failed host lookup',
        osError: OSError('nodename nor servname provided', 8),
      );
      final p = diagnoseSourceLoad(e, diag());
      expect(p.kind, SourceLoadKind.unreachable);
      expect(p.hint, contains('example-novel.com'));
      expect(p.retryable, isTrue);
      expectReadable(p);
    });

    test('ClientException(Connection closed) → unreachable', () {
      final e = http.ClientException('Connection closed before full header');
      final p = diagnoseSourceLoad(e, diag());
      expect(p.kind, SourceLoadKind.unreachable);
      expectReadable(p);
    });

    test('TimeoutException → timedOut', () {
      final e = TimeoutException('no answer', const Duration(seconds: 20));
      final p = diagnoseSourceLoad(e, diag());
      expect(p.kind, SourceLoadKind.timedOut);
      expect(p.retryable, isTrue);
      expectReadable(p);
    });

    test('文本带 timed out → timedOut（不是 unreachable）', () {
      final p = diagnoseSourceLoad(
        Exception('Request timed out after 20s (socket closed)'),
        diag(),
      );
      expect(p.kind, SourceLoadKind.timedOut);
      expectReadable(p);
    });

    test('超时优先于连不上：SocketException + timed out 文本 → timedOut', () {
      final e = const SocketException('timed out');
      final p = diagnoseSourceLoad(e, diag());
      expect(p.kind, SourceLoadKind.timedOut);
    });

    test('HTTP 403 风控页 → blocked，hint 里有 403', () {
      final p = diagnoseSourceLoad(Exception('目录为空，这个源可能已失效'),
          diag(status: 403));
      expect(p.kind, SourceLoadKind.blocked);
      expect(p.hint, contains('403'));
      expect(p.retryable, isFalse);
      expect(p.tryOtherSource, isTrue);
      expectReadable(p);
    });

    test('HTTP 503 → blocked（不是 serverError）', () {
      final p = diagnoseSourceLoad(Exception('目录为空，这个源可能已失效'),
          diag(status: 503));
      expect(p.kind, SourceLoadKind.blocked);
      expect(p.hint, contains('503'));
      expectReadable(p);
    });

    test('HTTP 429 → blocked', () {
      final p = diagnoseSourceLoad(
          Exception('HTTP 429: too many requests'), diag(status: 429));
      expect(p.kind, SourceLoadKind.blocked);
      expectReadable(p);
    });

    test('HTTP 404 → notFound', () {
      final p = diagnoseSourceLoad(Exception('目录为空，这个源可能已失效'),
          diag(status: 404));
      expect(p.kind, SourceLoadKind.notFound);
      expect(p.retryable, isFalse);
      expectReadable(p);
    });

    test('HTTP 410 → notFound', () {
      final p = diagnoseSourceLoad(Exception('gone'), diag(status: 410));
      expect(p.kind, SourceLoadKind.notFound);
      expectReadable(p);
    });

    test('HTTP 500 → serverError', () {
      final p = diagnoseSourceLoad(Exception('boom'), diag(status: 500));
      expect(p.kind, SourceLoadKind.serverError);
      expect(p.hint, contains('500'));
      expect(p.retryable, isTrue);
      expectReadable(p);
    });

    test('200 且目录规则 0 条 → tocEmpty，hint 点明「规则」', () {
      final p = diagnoseSourceLoad(
        Exception('目录为空，这个源可能已失效'),
        diag(status: 200, parsedItems: 0),
      );
      expect(p.kind, SourceLoadKind.tocEmpty);
      expect(p.hint, contains('规则'));
      expect(p.hint, contains('200'));
      expect(p.hint, contains('0 条'));
      expect(p.retryable, isFalse);
      expect(p.tryOtherSource, isTrue);
      expectReadable(p);
    });

    test('3xx 跳转没跟到底 → unknown，但 hint 带状态码', () {
      final p = diagnoseSourceLoad(Exception('目录为空，这个源可能已失效'),
          diag(status: 302));
      expect(p.kind, SourceLoadKind.unknown);
      expect(p.hint, contains('302'));
      expectReadable(p);
    });

    test('其它异常 → unknown，hint 保留原异常文本', () {
      final p = diagnoseSourceLoad(Exception('渲染引擎返回了 null'), diag());
      expect(p.kind, SourceLoadKind.unknown);
      expect(p.hint, contains('渲染引擎返回了 null'));
      expect(p.retryable, isTrue);
      expectReadable(p);
    });

    test('内置适配器通道（无状态码）连不上 → unreachable，提示不编造域名', () {
      final e = const SocketException('Connection refused');
      final p = diagnoseSourceLoad(
        e,
        diag(status: null, url: '', viaAdapter: true),
      );
      expect(p.kind, SourceLoadKind.unreachable);
      expect(p.hint, contains('内置站点通道'));
      expectReadable(p);
    });
  });
}
