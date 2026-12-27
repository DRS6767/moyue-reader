// 通用书源搜索/解析兼容层单测：高亮与实体清洗、字段别名、曾用名、作者匹配、
// 通用收口排序，以及单源超时/失败隔离与搜索 URL 旧式写法兼容。
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/search_compat.dart';
import 'package:moyue_reader/data/source_repo.dart';
import 'package:moyue_reader/ui/search_merge.dart';
import 'package:moyue_reader/ui/search_result_index.dart';
import 'package:moyue_reader/ui/search_sort.dart';

BookSource _src(String url) => BookSource(
  name: '测试源',
  url: url,
  searchUrl: '$url/search?q=%s',
  ruleSearch: const {'bookList': 'ul li'},
);

Book _book(
  String name, {
  String author = '',
  String sourceUrl = 'https://example.com',
  String bookUrl = 'https://example.com/book/1',
  List<String> aliases = const [],
  bool authorMatched = false,
  String intro = '',
}) => Book(
  name: name,
  author: author,
  bookUrl: bookUrl,
  sourceUrl: sourceUrl,
  sourceName: '测试源',
  aliases: aliases,
  authorMatched: authorMatched,
  intro: intro,
);

class _SlowRepo extends SourceRepo {
  _SlowRepo(this.src);

  final BookSource src;
  final Completer<List<Book>> gate = Completer<List<Book>>();

  @override
  List<BookSource> get enabled => [src];

  @override
  Future<List<Book>> performSearch(BookSource s, String keyword) =>
      gate.future;
}

void main() {
  group('文本与作者清洗', () {
    test('高亮标签、HTML 实体、数字实体、零宽字符与空白', () {
      expect(cleanSearchText('<em>诡秘</em>&amp;之主'), '诡秘&之主');
      expect(cleanSearchText('&#x8BE1;秘&nbsp;之主'), '诡秘 之主');
      expect(cleanSearchText('<b>剑来</b><br/>第二部'), '剑来 第二部');
      expect(cleanSearchText('  <span class="hl">十日</span>\u200B终焉  '), '十日终焉');
      expect(cleanSearchText('&lt;em&gt;剑来&lt;/em&gt;'), '剑来');
    });

    test('作者字段去掉「作者：」前缀，但保留「著」的原始档位', () {
      expect(cleanSearchAuthor(' 作者：杀虫队队员 '), '杀虫队队员');
      expect(cleanSearchAuthor('作 者: 江南著'), '江南著');
      expect(cleanSearchText('正常作者'), '正常作者');
    });
  });

  group('别名与字段兜底', () {
    test('标题/简介中的「原名/又名/别名」提取', () {
      expect(
        extractAliasesFromText('美少女圣贤跪求魔女先祖回归（原名：封印邪神，代价是变成魔女眷属）'),
        contains('封印邪神，代价是变成魔女眷属'),
      );
      expect(extractAliasesFromText('新书 又名：旧书A、旧书B'), containsAll(['旧书A', '旧书B']));
      expect(extractAliasesFromText('简介里写着原名：最初的名字'), contains('最初的名字'));
    });

    test('JSON 字段别名兼容 snake_case / camelCase / 嵌套与列表别名', () {
      final snake = <String, dynamic>{
        'book_name': '<em>新书名</em>',
        'author_name': '作者：张三',
        'book_id': 123,
        'cover_url': 'https://img.example/1.jpg',
        'original_book_name': '旧书名',
      };
      expect(jsonBookName(snake), '新书名');
      expect(jsonAuthor(snake), '张三');
      expect(jsonId(snake), '123');
      expect(jsonCover(snake), 'https://img.example/1.jpg');
      expect(aliasesFromJson(snake, primary: '新书名'), contains('旧书名'));

      final camel = <String, dynamic>{
        'bookName': '新书名',
        'authorName': '张三',
        'bookId': '456',
        'oldName': '旧书名',
        'aliasList': ['别名一', '别名二'],
      };
      expect(jsonBookName(camel), '新书名');
      expect(jsonAuthor(camel), '张三');
      expect(jsonId(camel), '456');
      expect(aliasesFromJson(camel, primary: '新书名'), containsAll(['旧书名', '别名一', '别名二']));

      final nested = <String, dynamic>{
        'book_info': <String, dynamic>{
          'title': '嵌套书名',
          'author_name': '嵌套作者',
          'id': '789',
        },
      };
      expect(jsonBookName(nested), '嵌套书名');
      expect(jsonAuthor(nested), '嵌套作者');
      expect(jsonId(nested), '789');

      final list = <String, dynamic>{
        'title': '主名',
        'aliases': ['旧名甲', '旧名乙'],
        'original_title': '原始标题',
      };
      expect(aliasesFromJson(list, primary: '主名'), containsAll(['旧名甲', '旧名乙', '原始标题']));
    });

    test('统一分档：精确书名/别名 > 作者精确 > 前缀 > 包含', () {
      expect(searchMatchRank('旧书名', title: '新书名', aliases: ['旧书名']), 0);
      expect(searchMatchRank('张三', title: '某书', author: '张三'), 1);
      expect(searchMatchRank('张三', title: '某书', author: '张三', authorMatched: true), 1);
      expect(searchMatchRank('新书', title: '新书第二部', author: '张三'), 2);
      expect(searchMatchRank('第二部', title: '新书第二部', author: '张三'), 3);
      expect(searchMatchRank('无关', title: '新书', author: '张三'), 4);
      expect(authorMatchesKeyword('杀虫队队员', '杀虫队队员'), isTrue);
      expect(authorMatchesKeyword('杀虫队队员', '杀虫队'), isTrue);
      expect(authorMatchesKeyword('杀虫队队员', '杀虫'), isFalse);
    });
  });

  group('通用搜索结果收口', () {
    test('清标签/去空/去广告/去重/别名展示/作者匹配标记，且幂等', () {
      final raw = <Book>[
        _book(' <em>新书名</em>&amp;之主 ', author: ' 作者：张三 ', aliases: ['旧书名'], bookUrl: 'https://x/1'),
        _book('新书名&之主', author: '张三', bookUrl: 'https://x/2'),
        _book('', bookUrl: 'https://x/3'),
        _book('广告', bookUrl: 'https://x/4'),
        _book('坏链接', bookUrl: 'javascript:void(0)'),
      ];
      final once = prepareSearchBooks(raw, '旧书名');
      expect(once.length, 1);
      expect(once.first.name, '新书名&之主（原名：旧书名）');
      expect(once.first.author, '张三');
      expect(once.first.aliases, contains('旧书名'));
      expect(once.first.authorMatched, isFalse);

      final twice = prepareSearchBooks(once, '旧书名');
      expect(twice.first.name, '新书名&之主（原名：旧书名）');
      expect('（原名：'.allMatches(twice.first.name).length, 1);

      final authorSearch = prepareSearchBooks(
        [_book('十日终焉', author: '杀虫队队员', bookUrl: 'https://x/9')],
        '杀虫队队员',
      );
      expect(authorSearch.first.authorMatched, isTrue);
    });

    test('相关性：别名精确置顶且高于前缀，authorMatched 在同档靠前', () {
      final aliasExact = SourceRepo.relevanceOfBook(
        '封印邪神，代价是变成魔女眷属',
        _book(
          '美少女圣贤跪求魔女先祖回归',
          author: '拾叶小洛',
          aliases: const ['封印邪神，代价是变成魔女眷属'],
        ),
      );
      final prefix = SourceRepo.relevanceOfBook(
        '封印邪神，代价是变成魔女眷属',
        _book('封印邪神，代价是变成魔女眷属 第二部'),
      );
      expect(aliasExact, greaterThan(prefix));

      final marked = SourceRepo.relevanceOf('张三', '其他书', '张三');
      final markedBoost = SourceRepo.relevanceWithTerms(
        SourceRepo.relevanceTerms('张三'),
        '其他书',
        '张三',
        authorMatched: true,
      );
      expect(markedBoost, greaterThan(marked));
    });

    test('SearchResultIndex 接收别名命中结果并排在普通前缀前', () {
      final idx = SearchResultIndex('封印邪神，代价是变成魔女眷属');
      idx.add([
        _book('封印邪神，代价是变成魔女眷属 第二部', bookUrl: 'https://x/2'),
        _book(
          '美少女圣贤跪求魔女先祖回归',
          author: '拾叶小洛',
          aliases: const ['封印邪神，代价是变成魔女眷属'],
          bookUrl: 'https://x/1',
        ),
      ]);
      final sorted = idx.sorted(SearchSortMode.timeDesc);
      expect(sorted.first.name, '美少女圣贤跪求魔女先祖回归');
      expect(sorted.first.items.first.aliases, contains('封印邪神，代价是变成魔女眷属'));
    });

    test('聚合键先清洗再归一化：带高亮标签的同书合并为一组', () {
      final groups = <String, BookGroup>{};
      mergeSearchBooks(
        groups,
        [
          _book('<em>诡秘</em>之主', author: '爱潜水的乌贼', sourceUrl: 'https://a', bookUrl: 'https://a/1'),
          _book('诡秘之主', author: '爱潜水的乌贼', sourceUrl: 'https://b', bookUrl: 'https://b/1'),
        ],
        weight: (_) => 1,
      );
      expect(groups.length, 1);
      expect(groups.keys.first, bookGroupKey(_book('诡秘之主', author: '爱潜水的乌贼')));
    });
  });

  group('搜索 URL / 分页 / 单源超时兼容', () {
    test('单引号选项兼容：POST、body、charset 与 {{page}}', () {
      final r = SourceRepo.parseSearchUrlForTest(
        "https://example.com/search.php,{'method':'POST','body':'k={{key}}&p={{page}}','charset':'gbk'}",
        '剑来',
        'https://example.com',
        page: 2,
      );
      expect(r, isNotNull);
      expect(r!.method, 'POST');
      expect(r.charset, 'gbk');
      expect(r.body, contains('p=2'));
      expect(r.body, contains(Uri.encodeQueryComponent('剑来')));

      final r2 = SourceRepo.parseSearchUrlForTest(
        'https://example.com/s?q={{key}}&p={{page}}',
        '剑来',
        'https://example.com',
        page: 3,
      );
      expect(r2!.url, contains('p=3'));
    });

    test('单源超时按失败抛出并释放槽位，不拖住后续请求', () async {
      final old = SourceRepo.searchSourceTimeout;
      SourceRepo.searchSourceTimeout = const Duration(milliseconds: 40);
      try {
        final src = _src('https://slow.example');
        final repo = _SlowRepo(src);
        await expectLater(
          repo.searchOne(src, '剑来'),
          throwsA(isA<TimeoutException>()),
        );
        // 超时后同一源同词可以重新发起（旧的 _inflightSearch 已清理）。
        await expectLater(
          repo.searchOne(src, '剑来'),
          throwsA(isA<TimeoutException>()),
        );
      } finally {
        SourceRepo.searchSourceTimeout = old;
      }
    });

    test('失败隔离：一个源抛错不影响另一个源返回结果', () async {
      final okSrc = _src('https://ok.example');
      final badSrc = _src('https://bad.example');
      final repo = _MixedRepo(okSrc, badSrc);
      final results = await repo.search('剑来').toList();
      expect(results.length, 2);
      expect(results.where((r) => !r.failed).length, 1);
      expect(results.where((r) => r.failed).length, 1);
    });
  });
}

class _MixedRepo extends SourceRepo {
  _MixedRepo(this.okSrc, this.badSrc);

  final BookSource okSrc;
  final BookSource badSrc;

  @override
  List<BookSource> get enabled => [okSrc, badSrc];

  @override
  Future<List<Book>> performSearch(BookSource src, String keyword) async {
    if (src.url == badSrc.url) throw Exception('源超时/挂了');
    return [
      _book('剑来', author: '烽火戏诸侯', sourceUrl: src.url, bookUrl: '${src.url}/1'),
    ];
  }
}