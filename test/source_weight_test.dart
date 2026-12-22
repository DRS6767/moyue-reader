import 'package:flutter_test/flutter_test.dart';

import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/source_repo.dart';

Book _book(String sourceUrl, String sourceName) => Book(
      name: '十日终焉',
      bookUrl: 'https://example.com/1',
      sourceUrl: sourceUrl,
      sourceName: sourceName,
    );

void main() {
  group('搜索结果权重', () {
    test('番茄权重最高，其它源默认 0', () {
      expect(
        SourceRepo.weightOfSource(SourceRepo.fanqieSourceUrl),
        greaterThan(SourceRepo.weightOfSource('https://example.com')),
      );
      expect(SourceRepo.weightOfSource('https://example.com'), 0);
    });

    test('同名书按权重排序，番茄排第一', () {
      final a = _book('https://example.com', 'A 源');
      final f = _book(SourceRepo.fanqieSourceUrl, '番茄小说');
      final b = _book('https://test.com', 'B 源');

      final sorted = SourceRepo.sortByWeight(
        <Book>[a, b, f],
        SourceRepo.weightOfBook,
      );

      expect(sorted.map((e) => e.sourceName).toList(), <String>[
        '番茄小说',
        'A 源',
        'B 源',
      ]);
    });

    test('同权重保留原有到达顺序', () {
      final a = _book('https://a.com', 'A');
      final b = _book('https://b.com', 'B');
      final c = _book('https://c.com', 'C');

      final sorted = SourceRepo.sortByWeight(
        <Book>[b, a, c],
        SourceRepo.weightOfBook,
      );

      expect(sorted.map((e) => e.sourceName).toList(), <String>['B', 'A', 'C']);
    });

    test('BookSource 也一样按权重排，番茄优先发起搜索', () {
      final fanqie = BookSource(
        name: '番茄小说',
        url: SourceRepo.fanqieSourceUrl,
        searchUrl: '{{key}}',
      );
      final other = BookSource(
        name: '其它源',
        url: 'https://example.com',
        searchUrl: 'https://example.com?q={{key}}',
      );

      final sorted = SourceRepo.sortByWeight(
        <BookSource>[other, fanqie],
        (s) => SourceRepo.weightOfSource(s.url),
      );

      expect(sorted.first.url, SourceRepo.fanqieSourceUrl);
    });
  });

  group('输入联想排序', () {
    Book book(
      String name, {
      String author = '',
      String source = 'https://x.com',
    }) => Book(
      name: name,
      author: author,
      bookUrl: 'https://x.com/1',
      sourceUrl: source,
      sourceName: source,
    );

    test('同样是前缀：补全最短的排最前，压过番茄的续作', () {
      final sequel = book(
        '斗破苍穹之无上之境',
        source: SourceRepo.fanqieSourceUrl,
      );
      final target = book('斗破苍穹', source: 'https://other.com');

      expect(
        SourceRepo.relevanceOf('斗破', '斗破苍穹', ''),
        greaterThan(
          SourceRepo.relevanceOf('斗破', '斗破苍穹之无上之境', ''),
        ),
      );
      final sorted = SourceRepo.sortByRelevanceThenWeight(
        <Book>[sequel, target],
        keyword: '斗破',
        title: (b) => b.name,
        author: (b) => b.author,
        weight: SourceRepo.weightOfBook,
      );
      expect(sorted.first.name, '斗破苍穹');
    });

    test('书名包含：关键词出现得越靠前越优先', () {
      expect(
        SourceRepo.relevanceOf('十日终焉', '我的十日终焉', ''),
        greaterThan(
          SourceRepo.relevanceOf('十日终焉', '重生之后我才看懂十日终焉', ''),
        ),
      );
    });

    test('在线联想丢掉书名里根本没有关键词的番茄结果', () {
      // 番茄搜「诡秘」返回的是同人（灰雾、邪神…），书名里没有「诡秘」。
      final fanqieJunk = book('灰雾：余火重燃', source: SourceRepo.fanqieSourceUrl);
      final real = book('诡秘之主', source: 'https://biquge.com');
      final ranked = SourceRepo.rankBooks('诡秘', [fanqieJunk, real]);
      expect(ranked.map((b) => b.name).toList(), <String>['诡秘之主']);
    });

    test('在线联想：同名书只留番茄那条，前缀短的排前', () {
      final other = book('诡秘之主', source: 'https://other.com');
      final fanqie = book('诡秘之主', source: SourceRepo.fanqieSourceUrl);
      final sequel = book('诡秘之主外传', source: SourceRepo.fanqieSourceUrl);
      final ranked = SourceRepo.rankBooks('诡秘', [sequel, other, fanqie]);
      expect(ranked.length, 2);
      expect(ranked.first.name, '诡秘之主');
      expect(ranked.first.sourceUrl, SourceRepo.fanqieSourceUrl);
    });

    test('本地联想：书名前缀 > 书名包含 > 作者，短的那条在前', () {
      final shelf = <Book>[
        book('十日终焉 第二部'),
        book('十日终焉', author: '杀虫队队员'),
        book('龙族', author: '十日终焉爱好者'),
      ];
      final out = SourceRepo.rankSuggestions(
        '十日',
        history: const ['看过十日终焉的同人'],
        shelf: shelf,
      );
      expect(out.take(3).toList(), <String>[
        '十日终焉',
        '十日终焉 第二部',
        '看过十日终焉的同人',
      ]);
      expect(out.last, '十日终焉爱好者');
    });

    test('本地联想：输入全名时，书架里的那本排第一', () {
      final shelf = <Book>[book('诡秘之主', author: '爱潜水的乌贼')];
      final out = SourceRepo.rankSuggestions(
        '诡秘之主',
        history: const ['诡秘之主 同人'],
        shelf: shelf,
      );
      expect(out.first, '诡秘之主');
    });

    test('本地联想：热词书名与分类名也能命中（零网络）', () {
      final out = SourceRepo.rankSuggestions(
        '悬疑',
        history: const [],
        shelf: const [],
        extraTitles: const ['悬疑小说合集'],
        extraTerms: const ['悬疑'],
      );
      expect(out, ['悬疑小说合集', '悬疑']);
    });
  });

  group('搜索结果文本相关性', () {
    Book book(
      String name, {
      String author = '',
      String source = 'https://x.com',
    }) => Book(
      name: name,
      author: author,
      bookUrl: 'https://x.com/1',
      sourceUrl: source,
      sourceName: source,
    );

    List<Book> sort(String keyword, List<Book> input) =>
        SourceRepo.sortByRelevanceThenWeight(
          input,
          keyword: keyword,
          title: (b) => b.name,
          author: (b) => b.author,
          weight: SourceRepo.weightOfBook,
        );

    test('书名精确 > 前缀 > 包含 > 作者精确 > 作者包含 > 无关', () {
      final exact = SourceRepo.relevanceOf('十日终焉', '十日终焉', '');
      final prefix = SourceRepo.relevanceOf('十日终焉', '十日终焉 第二部', '');
      final contains = SourceRepo.relevanceOf('十日终焉', '我的十日终焉', '');
      final authorExact = SourceRepo.relevanceOf('江南', '龙族', '江南');
      final authorContains = SourceRepo.relevanceOf('江南', '龙族', '江南著');
      final none = SourceRepo.relevanceOf('十日终焉', '龙族', '江南');
      expect(exact, greaterThan(prefix));
      expect(prefix, greaterThan(contains));
      expect(contains, greaterThan(authorExact));
      expect(authorExact, greaterThan(authorContains));
      expect(authorContains, greaterThan(none));
    });

    test('全角与分隔符不影响相关性', () {
      expect(
        SourceRepo.relevanceOf('刀剑神域', '刀剑・神域', ''),
        SourceRepo.relevanceOf('刀剑神域', '刀剑神域', ''),
      );
      expect(
        SourceRepo.relevanceOf('ＳＡＯ', 'SAO', ''),
        greaterThan(0),
      );
    });

    test('多关键词逐词累加：书名命中 + 作者命中高于只命中一个', () {
      final both = SourceRepo.relevanceOf('十日终焉 杀虫队', '十日终焉', '杀虫队队员');
      final titleOnly = SourceRepo.relevanceOf('十日终焉 杀虫队', '十日终焉', '');
      expect(both, greaterThan(titleOnly));
    });

    test('相关性优先于番茄权重：番茄的弱命中不能盖过别源的精确命中', () {
      // 番茄源返回一本只是「提到」关键词的书，别源返回书名精确命中的书。
      final weakFanqie = book(
        '十日终焉同人大全',
        source: SourceRepo.fanqieSourceUrl,
      );
      final exactOther = book('十日终焉', source: 'https://other.com');
      final sorted = sort('十日终焉', <Book>[weakFanqie, exactOther]);
      expect(sorted.first.name, '十日终焉');
    });

    test('相关性相同时番茄权重决定先后', () {
      final other = book('十日终焉', source: 'https://other.com');
      final fanqie = book('十日终焉', source: SourceRepo.fanqieSourceUrl);
      final sorted = sort('十日终焉', <Book>[other, fanqie]);
      expect(sorted.first.sourceUrl, SourceRepo.fanqieSourceUrl);
    });

    test('相关性与权重都相同时保留到达顺序', () {
      final a = book('十日终焉', source: 'https://a.com');
      final b = book('十日终焉', source: 'https://b.com');
      final c = book('十日终焉', source: 'https://c.com');
      final sorted = sort('十日终焉', <Book>[b, a, c]);
      expect(
        sorted.map((e) => e.sourceUrl).toList(),
        <String>['https://b.com', 'https://a.com', 'https://c.com'],
      );
    });

    test('多个不同书名按命中程度整体重排', () {
      final fanqieLoose = book('末日之后', source: SourceRepo.fanqieSourceUrl);
      final authorHit = book('龙族', author: '十日终焉', source: 'https://x.com');
      final titleHit = book('我的十日终焉', source: 'https://y.com');
      final exact = book('十日终焉', source: 'https://z.com');
      final sorted = sort(
        '十日终焉',
        <Book>[fanqieLoose, authorHit, titleHit, exact],
      );
      expect(
        sorted.map((e) => e.name).toList(),
        <String>['十日终焉', '我的十日终焉', '龙族', '末日之后'],
      );
    });
  });
}
