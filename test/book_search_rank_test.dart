/// AI 找书（电子书 / 文献）结果的相关性排序。
///
/// 起因：用户「AI 找书相关性高的排前面」。以前 `BookSearchService.search`
/// 按源的拼接顺序原样返回（lit 源 → zlib → anna），搜「三体」时一堆近似
/// 无关条目排在最前面。这里锁住「整串命中 > 前缀 > 包含 > 反包含 > 沾边」
/// 的排序口径，并保证同分稳定、空查询不炸。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/book_search_service.dart';
import 'package:moyue_reader/lit/lit_models.dart';

LitHit hit(String title, {String author = '', String year = '', int ext = 0}) =>
    LitHit(
      source: 'libgen',
      id: 'id$ext',
      title: title,
      author: author,
      year: year,
      ext: 'epub',
    );

List<String> titlesOf(List<LitHit> hits) =>
    [for (final h in hits) h.title];

void main() {
  group('AI 找书相关性排序', () {
    test('整串命中排最前，其次是包含、再是沾边', () {
      final out = BookSearchService.rankByRelevance([
        hit('无关的书'),
        hit('我的三体笔记'), // 包含但非开头
        hit('三体'),
        hit('三体全集'), // 以「三体」开头
      ], '三体');
      // 「三体」完全一致第一；「三体全集」前缀第二；「我的三体笔记」包含第三
      expect(titlesOf(out).first, '三体');
      expect(titlesOf(out)[1], '三体全集');
      expect(titlesOf(out)[2], '我的三体笔记');
      expect(titlesOf(out).last, '无关的书');
    });

    test('书名是查询词子串（用户多打了副标题）也能排上来', () {
      final out = BookSearchService.rankByRelevance([
        hit('完全无关'),
        hit('三体'),
      ], '三体全集典藏版');
      expect(titlesOf(out).first, '三体', reason: '书名是查询词子串，应压过完全无关的');
    });

    test('同分保持原顺序（稳定排序，不打乱同源结果）', () {
      final input = [hit('书A', ext: 0), hit('书B', ext: 1), hit('书C', ext: 2)];
      final out = BookSearchService.rankByRelevance(input, '毫不相干');
      expect(titlesOf(out), ['书A', '书B', '书C']);
    });

    test('信息完整度参与：同命中程度时有作者/年份的更靠前', () {
      final out = BookSearchService.rankByRelevance([
        hit('三体'),
        hit('三体', author: '刘慈欣', year: '2008'),
      ], '三体');
      expect(out.first.author, '刘慈欣', reason: '同分时信息更全的排前面');
    });

    test('空查询 / 空列表不崩', () {
      expect(BookSearchService.rankByRelevance(const [], '三体'), isEmpty);
      final out = BookSearchService.rankByRelevance([hit('a'), hit('b')], '  ');
      expect(out.length, 2);
    });
  });
}
