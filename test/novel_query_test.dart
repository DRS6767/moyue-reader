/// 书名降级变体与章节对齐判定。
///
/// 这两件事错了用户看到的分别是「搜不到」和「补进来的章张冠李戴」，
/// 都是静默错误 —— 所以用纯函数钉住。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/novel_query.dart';

void main() {
  group('书名降级变体', () {
    test('原名永远排第一', () {
      final v = NovelQuery.variants('剑来');
      expect(v.first, '剑来');
    });

    test('带副标题 → 拆出主标题', () {
      final v = NovelQuery.variants('诡秘之主：宿命之环');
      expect(v, contains('诡秘之主'));
      expect(v.first, '诡秘之主：宿命之环');
    });

    test('带「全文阅读」尾缀 → 去掉', () {
      final v = NovelQuery.variants('大奉打更人全文阅读');
      expect(v, contains('大奉打更人'));
    });

    test('书名号包裹 → 去掉书名号', () {
      final v = NovelQuery.variants('《三体》');
      expect(v.first, '三体');
    });

    test('不拆成单字（少于 2 字的变体丢弃）', () {
      final v = NovelQuery.variants('A：很长很长的副标题');
      for (final s in v) {
        expect(s.length, greaterThanOrEqualTo(2));
      }
    });

    test('变体不重复', () {
      final v = NovelQuery.variants('剑来：剑来');
      expect(v.toSet().length, v.length);
    });
  });

  group('同书判定', () {
    test('完全一致', () {
      expect(NovelQuery.sameTitle('三体', '三体'), isTrue);
    });

    test('标点/空格差异不算不同书', () {
      expect(NovelQuery.sameTitle('诡秘 之主', '诡秘之主'), isTrue);
    });

    test('短书名不靠互含判定（三体 ≠ 三体前传）', () {
      expect(NovelQuery.sameTitle('三体', '三体前传'), isFalse);
    });

    test('长书名互含算同一本（带副标题）', () {
      expect(NovelQuery.sameTitle('诡秘之主：宿命之环', '诡秘之主'), isTrue);
    });
  });

  group('章节对齐', () {
    test('章号优先：第137章 夜行 ≈ 137 夜行', () {
      expect(NovelQuery.sameChapter('第137章 夜行', '137 夜行'), isTrue);
      expect(NovelQuery.chapterNo('第137章 夜行'), 137);
      expect(NovelQuery.chapterNo('137 夜行'), 137);
    });

    test('章号不同就是不同章（哪怕标题一样）', () {
      expect(NovelQuery.sameChapter('第12章 夜行', '第13章 夜行'), isFalse);
    });

    test('都认不出章号时退回标题主干', () {
      expect(NovelQuery.sameChapter('序章 落雪', '序章 落雪'), isTrue);
      expect(NovelQuery.sameChapter('序章 落雪', '后记'), isFalse);
    });

    test('主干会剥掉章号前缀', () {
      expect(NovelQuery.chapterStem('第9章 夜行'), '夜行');
    });
  });
}
