// v1.26.37 三条改动的纯逻辑测试：音量键滚动步进、翻页预取下标。
//
// 只测「能脱离 widget 判断的」部分：真正按下音量键能不能被拦（`dispatchKeyEvent`）
// 必须真机验，Dart 侧无从验证；这里钉住的是**方向语义**和**边界**，
// 这两处写反了就是「按音量加翻到下一页」这类一眼看得出的错，但编译器不会报。
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/paging.dart';

void main() {
  group('keyScrollTarget：音量键在滚动模式下的步进', () {
    test('dir=+1（音量减）往下走约 0.94 屏', () {
      final t = keyScrollTarget(offset: 1000, viewport: 800, maxExtent: 9000, dir: 1);
      expect(t, 1000 + 800 * kKeyScrollScreenRatio);
      expect(t, closeTo(1752, 0.001));
    });

    test('dir=-1（音量加）往上走同样距离', () {
      final t = keyScrollTarget(offset: 1000, viewport: 800, maxExtent: 9000, dir: -1);
      expect(t, closeTo(248, 0.001));
    });

    test('留 6% 重叠：步进严格小于一屏', () {
      // 整屏步进会把上一屏末行压在屏幕顶端裁掉一半，读者以为漏字。
      final t = keyScrollTarget(offset: 0, viewport: 800, maxExtent: 9999, dir: 1);
      expect(t, lessThan(800));
      expect(t, greaterThan(800 * 0.9));
    });

    test('首尾钳制，不越界', () {
      expect(
        keyScrollTarget(offset: 0, viewport: 800, maxExtent: 9000, dir: -1),
        0,
      );
      expect(
        keyScrollTarget(offset: 8950, viewport: 800, maxExtent: 9000, dir: 1),
        9000,
      );
    });

    test('内容不足一屏时原地不动', () {
      // maxExtent = 0 表示内容没超出视口，按音量键不该有任何位移。
      expect(
        keyScrollTarget(offset: 0, viewport: 800, maxExtent: 0, dir: 1),
        0,
      );
      expect(
        keyScrollTarget(offset: 0, viewport: 800, maxExtent: 0, dir: -1),
        0,
      );
    });

    test('连续按两次正好越过一屏多一点', () {
      var o = 0.0;
      final t1 = keyScrollTarget(offset: o, viewport: 800, maxExtent: 99999, dir: 1);
      o = t1;
      final t2 = keyScrollTarget(offset: o, viewport: 800, maxExtent: 99999, dir: 1);
      expect(t2, greaterThan(800));
      expect(t2, lessThan(1600));
    });
  });

  group('prefetchIndices：翻页模式预取', () {
    test('从本屏最后一张往后取 3 张', () {
      // 单页：本屏最后一张 = 当前位置，往后 3 张
      expect(prefetchIndices(from: 5, total: 100), [6, 7, 8]);
    });

    test('双页起点用 perPage-1，不为本屏已有的图浪费名额', () {
      // 双页第 3 屏 → 页索引 6，本屏是 [6,7]，本屏最后一张是 7
      final first = 3 * 2; // 6
      final last = first + (2 - 1); // 7
      expect(prefetchIndices(from: last, total: 100), [8, 9, 10]);
      // 若错用本屏第一张当起点，会得到 [7,8,9]，7 本屏已有 → 只预到 9
      expect(prefetchIndices(from: first, total: 100), [7, 8, 9]);
      expect(prefetchIndices(from: last, total: 100).length, 3);
    });

    test('不越章：到末尾就停', () {
      expect(prefetchIndices(from: 97, total: 100), [98, 99]);
      expect(prefetchIndices(from: 99, total: 100), isEmpty);
      expect(prefetchIndices(from: 100, total: 100), isEmpty);
    });

    test('空章节与非法参数返回空表', () {
      expect(prefetchIndices(from: 0, total: 0), isEmpty);
      expect(prefetchIndices(from: 0, total: 10, n: 0), isEmpty);
      // 负起点没有可预取的下标（还没走到第 0 张），返回空表而不是抛异常
      expect(prefetchIndices(from: -5, total: 10), isEmpty);
    });

    test('n 可调，且结果无重复', () {
      final r = prefetchIndices(from: 0, total: 50, n: 5);
      expect(r, [1, 2, 3, 4, 5]);
      expect(r.toSet().length, r.length);
    });
  });
}