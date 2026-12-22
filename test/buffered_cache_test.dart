/// B3：听书进度条的「已缓冲」不再每次发布都从当前段扫到章末。
///
/// 旧实现：`buffered` 每次读都从 `_segmentIndex` 循环到 `plan.count`，
/// 一次发布状态还读两遍。上万段的长章里，播放位置每动一下都要重扫。
/// 新实现：段的预备状态或计划时长没变就直接取缓存；变了才重建一次后缀和。
///
/// 这里的参照（naive）就是旧实现的原样照搬，逐步对照。
library;

import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/tts/buffered_cache.dart';
import 'package:moyue_reader/tts/chapter_plan.dart';

/// 旧实现原样：从 [from] 到章末，已预备或已知真实时长的段的总时长。
int naiveMs(SpeechPlan plan, bool Function(int) ready, int from) {
  var ms = 0;
  for (var i = from; i < plan.count; i++) {
    if (ready(i) || plan.isReal(i)) {
      ms += plan.durationOf(i);
    }
  }
  return ms;
}

List<String> _segs(int n, [int seed = 7]) {
  final rnd = math.Random(seed);
  return [
    for (var i = 0; i < n; i++)
      '第 $i 段${'字' * rnd.nextInt(30)}。',
  ];
}

void main() {
  group('BufferedCache', () {
    test('一万段：只动播放位置的 1000 次发布，最多重建 1 次', () {
      final plan = SpeechPlan(_segs(10000));
      final ready = <int>{0, 1, 2, 500, 9999};
      bool isReady(int i) => ready.contains(i);
      final cache = BufferedCache();
      for (var i = 0; i < 1000; i++) {
        final from = i * 10;
        expect(
          cache.msFrom(from, plan: plan, preparedRevision: 0, isReady: isReady),
          naiveMs(plan, isReady, from),
        );
      }
      expect(cache.rebuilds, 1);
    });

    test('一次发布读两遍：第二遍直接取缓存', () {
      final plan = SpeechPlan(_segs(200));
      final cache = BufferedCache();
      bool isReady(int i) => i < 50;
      cache.msFrom(0, plan: plan, preparedRevision: 0, isReady: isReady);
      cache.msFrom(0, plan: plan, preparedRevision: 0, isReady: isReady);
      expect(cache.rebuilds, 1);
    });

    test('预备状态变化后重建，并与旧实现一致', () {
      final plan = SpeechPlan(_segs(200));
      final ready = <int>{};
      var rev = 0;
      final cache = BufferedCache();
      for (final i in [3, 40, 199, 100]) {
        ready.add(i);
        rev++;
        expect(
          cache.msFrom(10, plan: plan, preparedRevision: rev, isReady: ready.contains),
          naiveMs(plan, ready.contains, 10),
        );
      }
      expect(cache.rebuilds, 4);
      ready.remove(40);
      rev++;
      expect(
        cache.msFrom(10, plan: plan, preparedRevision: rev, isReady: ready.contains),
        naiveMs(plan, ready.contains, 10),
      );
      expect(cache.rebuilds, 5);
    });

    test('计划时长变化（合成出真实时长 / 漏读记 0）后重建', () {
      final plan = SpeechPlan(_segs(100));
      bool isReady(int i) => false;
      final cache = BufferedCache();
      expect(cache.msFrom(0, plan: plan, preparedRevision: 0, isReady: isReady), 0);
      for (final i in [5, 60, 99]) {
        plan.applyReal(i, 250 + i);
        expect(
          cache.msFrom(0, plan: plan, preparedRevision: 0, isReady: isReady),
          naiveMs(plan, isReady, 0),
        );
      }
      plan.markMissing(7);
      expect(
        cache.msFrom(0, plan: plan, preparedRevision: 0, isReady: isReady),
        naiveMs(plan, isReady, 0),
      );
      expect(cache.rebuilds, 5);
    });

    test('同一事件既改了预备表又改了时长：只重建一次', () {
      final plan = SpeechPlan(_segs(100));
      final ready = <int>{};
      final cache = BufferedCache();
      cache.msFrom(0, plan: plan, preparedRevision: 0, isReady: ready.contains);
      ready.add(4);
      plan.applyReal(4, 333);
      cache.msFrom(0, plan: plan, preparedRevision: 1, isReady: ready.contains);
      expect(cache.rebuilds, 2);
    });

    test('换章 / 换音色（换了计划实例）后重建', () {
      bool isReady(int i) => i < 3;
      final a = SpeechPlan(_segs(50));
      final b = SpeechPlan(_segs(50));
      final cache = BufferedCache();
      cache.msFrom(0, plan: a, preparedRevision: 0, isReady: isReady);
      cache.msFrom(0, plan: b, preparedRevision: 0, isReady: isReady);
      expect(cache.rebuilds, 2);
      // 回到旧的那份计划：同样要重建，不能吃另一份的缓存
      cache.msFrom(0, plan: a, preparedRevision: 0, isReady: isReady);
      expect(cache.rebuilds, 3);
    });

    test('固定种子：准备、移除、缺失、时长覆盖、跳转的随机序列逐步一致', () {
      final rnd = math.Random(20261220);
      final plan = SpeechPlan(_segs(400, 11));
      final ready = <int>{};
      var rev = 0;
      final cache = BufferedCache();
      for (var step = 0; step < 2000; step++) {
        final op = rnd.nextInt(6);
        final i = rnd.nextInt(plan.count);
        switch (op) {
          case 0:
            if (ready.add(i)) rev++;
            break;
          case 1:
            if (ready.remove(i)) rev++;
            break;
          case 2:
            plan.applyReal(i, rnd.nextInt(900) + 50);
            break;
          case 3:
            plan.markMissing(i);
            break;
          case 4:
            plan.applyReal(i, plan.durationOf(i));
            break;
        }
        final from = rnd.nextInt(plan.count + 5) - 2;
        expect(
          cache.msFrom(from, plan: plan, preparedRevision: rev, isReady: ready.contains),
          naiveMs(plan, ready.contains, from.clamp(0, plan.count - 1)),
          reason: 'step $step op $op',
        );
      }
    });

    test('空计划与越界下标不抛错', () {
      final empty = SpeechPlan(const []);
      final cache = BufferedCache();
      expect(cache.msFrom(0, plan: empty, preparedRevision: 0, isReady: (_) => true), 0);
      expect(cache.msFrom(99, plan: empty, preparedRevision: 0, isReady: (_) => true), 0);
      final plan = SpeechPlan(_segs(5));
      plan.applyReal(4, 100);
      expect(cache.msFrom(99, plan: plan, preparedRevision: 0, isReady: (_) => false), 100);
      expect(cache.msFrom(-3, plan: plan, preparedRevision: 0, isReady: (_) => false), 100);
    });
  });

  group('VersionedFileMap', () {
    test('增删清空都让版本变化，查询与普通 Map 一致', () {
      final m = VersionedFileMap();
      final f = File('a.wav');
      final r0 = m.revision;
      m[1] = f;
      expect(m.revision, r0 + 1);
      m[1] = File('b.wav');
      expect(m.revision, r0 + 2);
      expect(m.containsKey(1), isTrue);
      expect(m[1]!.path, 'b.wav');
      expect(m.length, 1);
      expect(m.remove(1)?.path, 'b.wav');
      expect(m.revision, r0 + 3);
      expect(m.containsKey(1), isFalse);
      expect(m.isEmpty, isTrue);
      // 删一个不存在的键：没有状态变化
      m.remove(1);
      expect(m.revision, r0 + 3);

      m[2] = f;
      m[3] = f;
      expect(m.keys.toList(), [2, 3]);
      m.clear();
      expect(m.revision, r0 + 6);
      expect(m.length, 0);
    });
  });
}
