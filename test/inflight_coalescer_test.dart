/// single-flight 合并器测试：
/// 同一块的并发合成请求必须共享同一次合成，绝不重复发起——
/// 「前台块切换打断后台预合成、自己重来一遍」是「播几段就卡一下」的根因。
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/tts/inflight_coalescer.dart';

void main() {
  group('run：同 key 共享一次执行', () {
    test('并发两次 run，body 只跑一次，拿到同一结果', () async {
      final c = InflightCoalescer<String, int>();
      var calls = 0;
      Future<int> body() async {
        calls++;
        await Future<void>.delayed(const Duration(milliseconds: 50));
        return 42;
      }

      final f1 = c.run('k', body);
      final f2 = c.run('k', body); // 第二个到达时已在飞
      final r1 = await f1;
      final r2 = await f2;
      expect(calls, 1);
      expect(r1, 42);
      expect(r2, 42);
    });

    test('不同 key 各自执行', () async {
      final c = InflightCoalescer<String, int>();
      var calls = 0;
      Future<int> body() async {
        final n = ++calls;
        await Future<void>.delayed(const Duration(milliseconds: 30));
        return n;
      }

      final rs = await Future.wait([c.run('a', body), c.run('b', body)]);
      expect(calls, 2);
      expect(rs.toSet().length, 2); // 两次执行的结果不同
    });

    test('完成后清账，下一次同 key 重新发起', () async {
      final c = InflightCoalescer<String, int>();
      var calls = 0;
      Future<int> body() async => ++calls;

      await c.run('k', body);
      expect(c.activeCount, 0); // 已清账
      await c.run('k', body);
      expect(calls, 2); // 第二次真跑了
    });

    test('body 抛异常也清账，后续调用不卡死', () async {
      final c = InflightCoalescer<String, int>();
      Future<int> boom() async => throw StateError('x');
      await expectLater(c.run('k', boom), throwsStateError);
      expect(c.activeCount, 0);
      // 异常之后还能重新发起
      final ok = await c.run('k', () async => 7);
      expect(ok, 7);
    });
  });

  group('join：等在飞的结果，可随时撒手', () {
    test('在飞时 join 拿到合成结果', () async {
      final c = InflightCoalescer<String, int>();
      final gate = Completer<int>();
      final inflight = c.run('k', () => gate.future);
      final joined = c.join('k', ifCancelled: null);
      gate.complete(99);
      expect(await inflight, 99);
      expect(await joined, 99);
    });

    test('不在飞时立即返回 ifCancelled', () async {
      final c = InflightCoalescer<String, int>();
      final r = await c.join('nobody', ifCancelled: null);
      expect(r, isNull);
    });

    test('cancelled 为真时提前撒手，但不打断在飞的合成', () async {
      final c = InflightCoalescer<String, int>();
      final gate = Completer<int>();
      var bodyDone = false;
      final inflight = c.run('k', () async {
        final v = await gate.future;
        bodyDone = true;
        return v;
      });

      var cancelled = false;
      final wait = c.join(
        'k',
        ifCancelled: null,
        cancelled: () => cancelled,
      );
      // 120ms 轮询粒度，稍等一拍再取消
      await Future<void>.delayed(const Duration(milliseconds: 20));
      cancelled = true;

      // 撒手：不等合成完就返回
      final r = await wait.timeout(const Duration(milliseconds: 400));
      expect(r, isNull);
      expect(bodyDone, isFalse); // 合成还在跑

      // 合成方继续把自己的活干完，结果留给后来人
      gate.complete(5);
      expect(await inflight, 5);
      expect(bodyDone, isTrue);
    });

    test('撒手后再次 join 仍能拿到最终结果', () async {
      final c = InflightCoalescer<String, int>();
      final gate = Completer<int>();
      c.run('k', () => gate.future);

      var cancelled = true;
      final first = await c.join(
        'k',
        ifCancelled: null,
        cancelled: () => cancelled,
      );
      expect(first, isNull);

      cancelled = false;
      final second = c.join('k', ifCancelled: null, cancelled: () => false);
      gate.complete(3);
      expect(await second, 3);
    });
  });
}
