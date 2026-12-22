/// 批 76 回归测试：搜索排序权重只算一次、相关性打分复用词表、
/// RuleEngine 净化替换支持 `$1` 组引用。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/rule_engine.dart';
import 'package:moyue_reader/data/source_repo.dart';

Book _book(String name, String sourceUrl, {String author = '作者'}) => Book(
  name: name,
  author: author,
  bookUrl: 'https://example.com/$name',
  sourceUrl: sourceUrl,
  sourceName: sourceUrl,
);

void main() {
  test('排序权重每个条目只计算一次，不在每次比较里重复回调', () {
    final books = List<Book>.generate(
      64,
      (i) => _book('书名$i', i.isEven ? 'https://fanqienovel.com' : 'https://x$i'),
    );
    var calls = 0;
    int weight(Book b) {
      calls++;
      return b.sourceUrl == 'https://fanqienovel.com' ? 1000 : 0;
    }

    calls = 0;
    final byPriority = SourceRepo.sortBySourcePriority<Book>(
      books,
      keyword: '书名',
      title: (b) => b.name,
      author: (b) => b.author,
      weight: weight,
    );
    expect(calls, books.length);
    expect(byPriority.first.sourceUrl, 'https://fanqienovel.com');

    calls = 0;
    final byRelevance = SourceRepo.sortByRelevanceThenWeight<Book>(
      books,
      keyword: '书名',
      title: (b) => b.name,
      author: (b) => b.author,
      weight: weight,
    );
    expect(calls, books.length);
    expect(byRelevance.length, books.length);

    calls = 0;
    final byWeight = SourceRepo.sortByWeight<Book>(books, weight);
    expect(calls, books.length);
    expect(byWeight.first.sourceUrl, 'https://fanqienovel.com');
  });

  test('relevanceWithTerms 与 relevanceOf 逐条等价（多关键词/全半角）', () {
    const keywords = ['十日终焉 杀虫队', '诡秘・之主', '  ', 'MING　日'];
    const cases = [
      ('十日终焉', '杀虫队队员'),
      ('十日终焉 完整版', '杀虫队队员'),
      ('别的东西', '十日终焉'),
      ('诡秘之主', '爱潜水的乌贼'),
      ('明 日', '作者'),
    ];
    for (final kw in keywords) {
      final terms = SourceRepo.relevanceTerms(kw);
      for (final (title, author) in cases) {
        expect(
          SourceRepo.relevanceWithTerms(terms, title, author),
          SourceRepo.relevanceOf(kw, title, author),
          reason: 'kw=$kw title=$title author=$author',
        );
      }
    }
  });

  test(r'RuleEngine.extract 支持 ##正则##$1 组引用', () {
    final doc = html_parser.parse(
      '<html><body><a href="https://img.example.com/a/cover.jpg">封面</a></body></html>',
    );
    final out = RuleEngine.extract(
      r'a@href##^https://([^/]+)/(.*)$##https://$1/$2',
      doc,
      'https://example.com',
    );
    expect(out, 'https://img.example.com/a/cover.jpg');
  });

  test('RuleEngine.extract 普通净化与非法正则不抛异常', () {
    final doc = html_parser.parse(
      '<html><body><a href="https://x.test/1">  hi  </a></body></html>',
    );
    expect(RuleEngine.extract('a@href##\\s+##', doc, ''), 'https://x.test/1');
    expect(
      RuleEngine.extract('a@href##([##', doc, ''),
      'https://x.test/1',
      reason: '非法 pattern 忽略净化，保留原文',
    );
  });
}