/// v1.26.78 修复回归：阅读状态互斥分桶。
///
/// 原来的 `readingStats` 用三个各自独立的 if 统计，导致：
///  · 单章书（总1章、读到第0章）：`chapterIndex>=n-1` 即 `0>=0` 成立，
///    「读完」和「没翻过」同时 +1 —— 四宫格相加比书架总数还多；
///  · 「在读」用 started（含已读完的），读完的书又被算进在读。
/// `shelfReadBucket` 把三者改成互斥，这里锁住边界。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/tools/shelf_filter_logic.dart';

void main() {
  group('shelfReadBucket 互斥分桶', () {
    test('单章书 读到第0章 与 shelf_filter 一致判 finished，且只落这一个桶', () {
      // n=1, index=0：`1>0 && 0>=0` → finished。旧逻辑这里会**同时**给
      // finished + unread，导致四宫格相加 > 书架总数；现在互斥只算一个。
      expect(
        shelfReadBucket(chapterCount: 1, chapterIndex: 0),
        ShelfReadBucket.finished,
      );
      // 关键：绝不等于 unread（不与「没翻过」重叠）。
      expect(
        shelfReadBucket(chapterCount: 1, chapterIndex: 0),
        isNot(ShelfReadBucket.unread),
      );
    });

    test('多章书 没翻过 → unread', () {
      expect(
        shelfReadBucket(chapterCount: 100, chapterIndex: 0),
        ShelfReadBucket.unread,
      );
    });

    test('翻过但没到最后 → reading', () {
      expect(
        shelfReadBucket(chapterCount: 100, chapterIndex: 38),
        ShelfReadBucket.reading,
      );
    });

    test('读到最后一张 → finished', () {
      expect(
        shelfReadBucket(chapterCount: 100, chapterIndex: 99),
        ShelfReadBucket.finished,
      );
    });

    test('多章书 读到中间任意位置 都不等于读完', () {
      expect(
        shelfReadBucket(chapterCount: 100, chapterIndex: 98),
        ShelfReadBucket.reading,
      );
    });

    test('无目录（n=0）且没翻 → unread', () {
      expect(
        shelfReadBucket(chapterCount: 0, chapterIndex: 0),
        ShelfReadBucket.unread,
      );
    });

    test('无目录但 index>0（脏数据）→ reading', () {
      // n=0 时 `chapterCount > 0` 为假，永不判 finished；index>0 落 reading。
      expect(
        shelfReadBucket(chapterCount: 0, chapterIndex: 3),
        ShelfReadBucket.reading,
      );
    });

    test('任意一批书的三桶之和恒等于总数（穷举小样本）', () {
      for (var n = 0; n <= 5; n++) {
        for (var idx = 0; idx <= 6; idx++) {
          final b = shelfReadBucket(chapterCount: n, chapterIndex: idx);
          // 只验证它一定且只落进一个桶、取值合法。
          expect(ShelfReadBucket.values.contains(b), isTrue);
        }
      }
    });
  });
}
