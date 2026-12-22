import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/tts/chapter_plan.dart';

/// 边合成边听的两个基础：
///   1. 分块要「首块极小、之后够大」——首块决定出声延迟，块大小决定块间切换次数；
///   2. 时间轴要「没合成出来也有长度」，否则进度条没法拖、也没法从某一段起读。
void main() {
  List<String> segs(int n) => [for (var i = 0; i < n; i++) '第 $i 段文字，长度差不多。'];

  group('进度条：未合成也要有长度', () {
    test('回跳、漏读与重试后，定位、总长、导出时间轴保持一致', () {
      final p = SpeechPlan(List.filled(6, '句子'));
      expect(p.startOf(5), 2000);
      p.applyReal(4, 330);
      p.markMissing(2);
      p.markMissing(3);
      p.applyReal(0, 500);
      expect(p.totalMs, 1630);
      expect(p.segmentAt(899), 1);
      expect(p.segmentAt(900), 4);
      expect(p.startOf(5), 1230);
      p.applyReal(2, 125);
      p.applyReal(0, 520);
      expect(p.realCount, 4);
      expect(p.totalMs, 1775);
      expect(p.segmentAt(1044), 2);
      expect(p.segmentAt(1045), 4);
      expect(p.toSpans().map((s) => s.startMs), [
        0,
        520,
        920,
        1045,
        1045,
        1375,
      ]);
    });

    test('全部是估算时，totalMs > 0 且每段都有起点', () {
      final p = SpeechPlan(segs(10));
      expect(p.totalMs, greaterThan(0));
      expect(p.hasEstimate, isTrue);
      for (var i = 0; i < 10; i++) {
        expect(p.durationOf(i), greaterThan(0));
        expect(p.startOf(i), greaterThanOrEqualTo(0));
      }
      expect(p.startOf(1), p.startOf(0) + p.durationOf(0));
    });

    test('segmentAt 落在正确的段上', () {
      final p = SpeechPlan(segs(5));
      expect(p.segmentAt(0), 0);
      expect(p.segmentAt(p.startOf(3)), 3);
      expect(p.segmentAt(p.startOf(3) + p.durationOf(3) - 1), 3);
      // 超出总长时钳到最后一段，而不是越界
      expect(p.segmentAt(p.totalMs + 999), 4);
      expect(p.segmentAt(-100), 0);
    });

    test('空段落不会被算成 0 毫秒（否则拖到那里会来回跳）', () {
      final p = SpeechPlan(['', '有内容的一段。', '   ']);
      expect(p.durationOf(0), greaterThan(0));
      expect(p.durationOf(2), greaterThan(0));
    });

    test('换成真实时长后总长收敛，且只影响这一段', () {
      final p = SpeechPlan(segs(4));
      final before = p.totalMs;
      final oldOther = p.durationOf(3);
      p.applyReal(0, 5000);
      expect(p.durationOf(0), 5000);
      expect(p.durationOf(3), oldOther);
      expect(p.totalMs, isNot(before));
      expect(p.hasEstimate, isTrue);
      for (var i = 1; i < 4; i++) {
        p.applyReal(i, 1000);
      }
      expect(p.hasEstimate, isFalse);
      expect(p.totalMs, 5000 + 3000);
    });

    test('合成不出来的段记 0，进度条不留白', () {
      final p = SpeechPlan(segs(3));
      p.markMissing(1);
      expect(p.durationOf(1), 0);
      expect(p.startOf(2), p.startOf(1));
    });

    test('校准：真实语速比默认慢时，下一章的估值会跟着变大', () {
      final p = SpeechPlan(segs(20));
      for (var i = 0; i < 20; i++) {
        p.applyReal(i, p.durationOf(i) * 2);
      }
      expect(p.calibratedMsPerChar(), greaterThan(200));
      expect(p.calibratedMsPerChar(), lessThanOrEqualTo(400));
    });

    test('样本太少时不做校准（宁可保持默认）', () {
      final p = SpeechPlan(['短']);
      p.applyReal(0, 1000);
      expect(p.calibratedMsPerChar(), 200);
    });

    // 性能卡 B3：真实时长恰好等于估值时，以前直接 return，这一段永远停在
    // 「估算」——面板一直显示「预计」，缓冲统计也一直当它没合成出来。
    test('真实时长恰好等于估值时，估计状态也要改成真实', () {
      final p = SpeechPlan(['句子', '另一句']);
      final estimate = p.durationOf(0);
      expect(p.hasEstimate, isTrue);

      p.applyReal(0, estimate);
      expect(p.isReal(0), isTrue);
      expect(p.realCount, 1);
      expect(p.hasEstimate, isTrue, reason: '第二段还没合成');

      p.applyReal(1, p.durationOf(1));
      expect(p.hasEstimate, isFalse);
      expect(p.realCount, 2);
    });

    test('重复上报同一真实时长不重复计数', () {
      final p = SpeechPlan(['句子', '另一句']);
      p.applyReal(0, p.durationOf(0));
      p.applyReal(0, p.durationOf(0));
      p.applyReal(0, 999);
      p.applyReal(0, 999);
      expect(p.realCount, 1);
      expect(p.durationOf(0), 999);
    });

    test('漏读的段后来拿到真实时长：只记一次真实', () {
      final p = SpeechPlan(['句子', '另一句']);
      p.markMissing(0);
      expect(p.isReal(0), isTrue);
      expect(p.durationOf(0), 0);
      p.applyReal(0, 300);
      expect(p.durationOf(0), 300);
      expect(p.realCount, 1);
    });

    test('revision：时长或真实状态真的变了才加一', () {
      final p = SpeechPlan(['句子', '另一句']);
      final r0 = p.revision;
      p.applyReal(0, 500);
      expect(p.revision, r0 + 1);
      p.applyReal(0, 500);
      expect(p.revision, r0 + 1, reason: '重复上报没有状态变化');
      p.applyReal(0, 500);
      p.applyReal(9, 100);
      p.applyReal(1, 0);
      p.applyReal(-1, 100);
      expect(p.revision, r0 + 1);
      p.markMissing(1);
      expect(p.revision, r0 + 2);
      p.markMissing(1);
      expect(p.revision, r0 + 2);
      // 时长没变、但状态从估算变成真实：也算一次变化
      final q = SpeechPlan(['句子']);
      final r1 = q.revision;
      q.applyReal(0, q.durationOf(0));
      expect(q.revision, r1 + 1);
    });
  });

  group('分块策略', () {
    test('首块只有 2 段：出声要快', () {
      final p = SpeechPlan(segs(30));
      expect(p.chunkStartOf(0), 0);
      expect(p.chunkStartOf(1), 0);
      expect(p.chunkEndOf(0), SpeechPlan.firstChunk);
      expect(SpeechPlan.firstChunk, lessThanOrEqualTo(3));
    });

    test('常规块 8 段：块越大切换空档越少（曾因 6 段「播几段卡一下」）', () {
      // 每次换块文件都有 100~200ms 装载空档；8 段 ≈ 32 秒一次（1 倍速），
      // 高倍速下也不会像 6 段那样每 8~12 秒卡一下。
      expect(SpeechPlan.chunkSize, 8);
      final p = SpeechPlan(segs(30));
      expect(p.chunkEndOf(0), SpeechPlan.firstChunk);
      expect(p.chunkEndOf(2), 2 + 8);
      expect(p.chunkEndOf(10), 10 + 8);
    });

    test('块首尾相接、不重不漏', () {
      final p = SpeechPlan(segs(35));
      var start = 0;
      var guard = 0;
      while (true) {
        final end = p.chunkEndOf(start);
        expect(end, greaterThan(start));
        final next = p.nextChunkStart(start);
        if (next == null) {
          expect(end, p.count);
          break;
        }
        expect(next, end, reason: '下一块必须从上一块的结尾开始');
        start = next;
        expect(guard++, lessThan(50));
      }
    });

    test('很短的章节只有一块', () {
      final p = SpeechPlan(segs(1));
      expect(p.chunkEndOf(0), 1);
      expect(p.nextChunkStart(0), isNull);
    });

    test('chunkStartOf 是幂等的：块内任意一段都指向同一个起点', () {
      final p = SpeechPlan(segs(40));
      final start = p.chunkStartOf(13);
      for (var i = start; i < p.chunkEndOf(start); i++) {
        expect(p.chunkStartOf(i), start);
      }
    });

    test('越界下标不会崩', () {
      final p = SpeechPlan(segs(5));
      expect(p.chunkStartOf(999), p.chunkStartOf(4));
      expect(p.chunkStartOf(-3), 0);
    });

    test('空章节不产生块', () {
      final p = SpeechPlan(const []);
      expect(p.count, 0);
      expect(p.totalMs, 0);
      expect(p.chunkEndOf(0), 0);
    });
  });

  test('toSpans 的时间轴与 startOf/durationOf 一致', () {
    final p = SpeechPlan(segs(6));
    p.applyReal(2, 1234);
    final spans = p.toSpans();
    expect(spans.length, 6);
    for (var i = 0; i < 6; i++) {
      expect(spans[i].segment, i);
      expect(spans[i].startMs, p.startOf(i));
      expect(spans[i].durationMs, p.durationOf(i));
    }
  });
}
