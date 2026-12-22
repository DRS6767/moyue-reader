import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/pdf_spread.dart';

/// 双页配对是「翻过去再翻回来页不重复、不丢页」的基础。这里用不变量测，
/// 不测具体数字 —— 以后改配对规则（比如封面也跟第 1 页拼）时，只要这些
/// 性质还成立就不会把阅读进度搞乱。
void main() {
  group('页面全覆盖且不重复', () {
    for (final count in [1, 2, 3, 4, 5, 6, 7, 128, 129]) {
      test('$count 页：每一页刚好出现在一摊里', () {
        final seen = <int, int>{};
        for (var s = 0; s < pdfSpreadCount(count); s++) {
          for (final p in pdfPagesOfSpread(s, count)) {
            expect(seen.containsKey(p), isFalse, reason: '第 $p 页出现了两次');
            seen[p] = s;
          }
        }
        expect(seen.length, count, reason: '有页没被分配到任何一摊');
        expect(seen.keys.toSet(), {for (var i = 0; i < count; i++) i});
      });
    }
  });

  group('配对锚定页号', () {
    test('封面单独一摊', () {
      expect(pdfPagesOfSpread(0, 10), [0]);
      expect(pdfSpreadOfPage(0), 0);
    });

    test('正文按 (1,2)、(3,4) 顺序成对', () {
      expect(pdfPagesOfSpread(1, 10), [1, 2]);
      expect(pdfPagesOfSpread(2, 10), [3, 4]);
      expect(pdfSpreadOfPage(1), 1);
      expect(pdfSpreadOfPage(2), 1);
      expect(pdfSpreadOfPage(3), 2);
      expect(pdfSpreadOfPage(4), 2);
    });

    test('奇数页的最后一摊只有一页', () {
      expect(pdfPagesOfSpread(pdfSpreadCount(7) - 1, 7), [5, 6]);
      expect(pdfPagesOfSpread(pdfSpreadCount(8) - 1, 8), [7]);
    });

    test('同一页反复换算结果不变（翻过去再翻回来）', () {
      for (var p = 0; p < 200; p++) {
        final s = pdfSpreadOfPage(p);
        expect(pdfSpreadOfPage(pdfFirstPageOfSpread(s)), s);
        // 摊内第二页也必须映射回同一摊
        final pages = pdfPagesOfSpread(s, 200);
        for (final q in pages) {
          expect(pdfSpreadOfPage(q), s);
        }
      }
    });

    test('向前翻一摊，页号严格增加（不会退回去重看）', () {
      var last = -1;
      for (var s = 0; s < pdfSpreadCount(50); s++) {
        final first = pdfFirstPageOfSpread(s);
        expect(first, greaterThan(last));
        last = first;
      }
    });
  });

  group('标签', () {
    test('单页就是页码', () {
      expect(pdfPageLabel(0, 10, twoUp: false), '1');
      expect(pdfPageLabel(9, 10, twoUp: false), '10');
    });

    test('双页给出范围', () {
      expect(pdfPageLabel(1, 10, twoUp: true), '2-3');
      expect(pdfPageLabel(0, 10, twoUp: true), '1');
      expect(pdfPageLabel(pdfSpreadCount(8) - 1, 8, twoUp: true), '8');
    });

    test('空文档不抛', () {
      expect(pdfSpreadCount(0), 0);
      expect(pdfPagesOfSpread(0, 0), isEmpty);
      expect(pdfPageLabel(0, 0, twoUp: true), '');
    });
  });
}
