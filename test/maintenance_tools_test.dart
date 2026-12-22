import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/tools/summarize_tools.dart';
import 'package:moyue_reader/assistant/tools/shelf_filter_logic.dart';
import 'package:moyue_reader/data/source_repo.dart';

void main() {
  group('sampleChapterIndexes · 摘要抽样', () {
    test('总数不超过上限 → 全取，顺序完整', () {
      final r = SummarizeTools.sampleChapterIndexes(10, 40);
      expect(r, [0, 1, 2, 3, 4, 5, 6, 7, 8, 9]);
    });

    test('正好等于上限 → 全取', () {
      final r = SummarizeTools.sampleChapterIndexes(40, 40);
      expect(r.length, 40);
      expect(r.first, 0);
      expect(r.last, 39);
    });

    test('超过上限 → 均匀抽样，必含首尾，长度≈上限、不重复、递增', () {
      final r = SummarizeTools.sampleChapterIndexes(700, 40);
      expect(r.first, 0);
      expect(r.last, 699);
      expect(r.length, lessThanOrEqualTo(40));
      expect(r.length, greaterThanOrEqualTo(38));
      // 严格递增且不重复
      for (var i = 1; i < r.length; i++) {
        expect(r[i], greaterThan(r[i - 1]));
      }
      // 都在范围内
      for (final x in r) {
        expect(x, inInclusiveRange(0, 699));
      }
    });

    test('抽样应覆盖中段（不是只取开头）', () {
      final r = SummarizeTools.sampleChapterIndexes(1000, 30);
      final mid = r.where((x) => x > 400 && x < 600).length;
      expect(mid, greaterThan(0));
    });

    test('极小总数也能工作', () {
      expect(SummarizeTools.sampleChapterIndexes(1, 40), [0]);
      expect(SummarizeTools.sampleChapterIndexes(2, 40), [0, 1]);
    });
  });

  group('healthSnapshot 排序 · scoreFrom', () {
    test('全成功快速 → 正分；全挂 → 负分', () {
      final good = SourceRepo.scoreFrom(ok: 100, fail: 0, ms: 100000); // 1s/次
      final bad = SourceRepo.scoreFrom(ok: 0, fail: 50, ms: 0);
      expect(good, greaterThan(0));
      expect(bad, lessThan(0));
      expect(bad, greaterThanOrEqualTo(-64)); // ok=0 时按 6s 兜底再下移 40 → -64 是实际下限
    });

    test('没战绩 → 0 分', () {
      expect(SourceRepo.scoreFrom(ok: 0, fail: 0, ms: 0), 0);
    });

    test('成功率相同，慢的分数低', () {
      final fast = SourceRepo.scoreFrom(ok: 10, fail: 0, ms: 10000); // 1s/次
      final slow = SourceRepo.scoreFrom(ok: 10, fail: 0, ms: 100000); // 10s/次
      expect(slow, lessThan(fast));
    });
  });

  group('shelf_filter · cache 范围关键词归一', () {
    test('纸白/夜间等中文别名仍正确映射（回归）', () {
      expect(paperThemeIndexOf('纸白'), 0);
      expect(paperThemeIndexOf('夜间'), 2);
      expect(paperThemeIndexOf('纯黑'), 3);
    });
  });
}
