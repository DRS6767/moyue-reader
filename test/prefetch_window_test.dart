import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/tts/prefetch_window.dart';

void main() {
  group('nextPrefetchTarget', () {
    int? pick({
      required int count,
      required int current,
      int lookAhead = 12,
      int warmLimit = 48,
      Set<int> ready = const {},
      Set<int> tried = const {},
    }) => nextPrefetchTarget(
      count: count,
      current: current,
      lookAhead: lookAhead,
      warmLimit: warmLimit,
      isReady: ready.contains,
      isTried: tried.contains,
    );

    test('优先窗口内取最靠前的未备好句', () {
      // current=0, 窗口 1..=12：从 1 开始挑
      expect(pick(count: 20, current: 0), 1);
      expect(pick(count: 20, current: 0, ready: {1}), 2);
      expect(pick(count: 20, current: 0, ready: {1, 2, 3}), 4);
    });

    test('窗口内备齐后继续向后整章预热（预存多点）', () {
      final ready = {for (var i = 1; i <= 12; i++) i};
      // 窗口 1..=12 全备好 → 从窗口外最靠前的 13 继续
      expect(pick(count: 20, current: 0, ready: ready), 13);
      // 全章只剩最后一句没备好
      expect(
        pick(count: 20, current: 0, ready: {for (var i = 1; i <= 18; i++) i}),
        19,
      );
    });

    test('本轮失败（tried）的跳过不重试，但不影响下一轮', () {
      // 1 失败过：跳过 1 挑 2
      expect(pick(count: 20, current: 0, tried: {1}), 2);
      // 窗口内全失败：继续窗口外（不掐链）
      expect(
        pick(count: 20, current: 0, tried: {for (var i = 1; i <= 12; i++) i}),
        13,
      );
      // 窗口与窗口外都试过：没有可挑的（本轮收工）
      expect(
        pick(count: 14, current: 0, tried: {for (var i = 1; i <= 13; i++) i}),
        null,
      );
    });

    test('预热有上限，不一口气把整章几百条请求打出去', () {
      // 窗口 12 全试过、warmLimit=5 → 只预热 13..17
      expect(
        pick(
          count: 200,
          current: 0,
          warmLimit: 5,
          tried: {for (var i = 1; i <= 12; i++) i},
        ),
        13,
      );
      expect(
        pick(
          count: 200,
          current: 0,
          warmLimit: 5,
          tried: {for (var i = 1; i <= 17; i++) i},
        ),
        null,
      );
      // 播放推进后窗口前移，继续向后续上
      expect(
        pick(
          count: 200,
          current: 10,
          warmLimit: 5,
          tried: {for (var i = 1; i <= 17; i++) i},
        ),
        18,
      );
    });

    test('全部备好返回 null', () {
      expect(pick(count: 5, current: 0, ready: {1, 2, 3, 4}), null);
      expect(pick(count: 5, current: 4, ready: {}), null); // 已在末句
    });

    test('边界：空章 / 负值 / 超长 lookAhead', () {
      expect(pick(count: 0, current: 0), null);
      expect(pick(count: 3, current: -1), 0); // current 无效时从 0 起
      expect(pick(count: 3, current: 0, lookAhead: 999), 1);
    });

    test('小窗口（旧版=3）也遵守同一优先级', () {
      expect(pick(count: 20, current: 0, lookAhead: 3), 1);
      expect(pick(count: 20, current: 0, lookAhead: 3, ready: {1, 2, 3}), 4);
      expect(pick(count: 20, current: 5, lookAhead: 3, ready: {6, 7, 8}), 9);
    });

    test('多 worker 并发取活不会重复挑同一句（认领语义）', () {
      // 模拟两个 worker 依次调用：第一个拿到 1 并立刻标 tried，第二个拿 2
      final tried = <int>{};
      final first = nextPrefetchTarget(
        count: 20,
        current: 0,
        lookAhead: 12,
        isReady: const <int>{}.contains,
        isTried: tried.contains,
      );
      tried.add(first!);
      final second = nextPrefetchTarget(
        count: 20,
        current: 0,
        lookAhead: 12,
        isReady: const <int>{}.contains,
        isTried: tried.contains,
      );
      expect(first, 1);
      expect(second, 2);
    });
  });
}
