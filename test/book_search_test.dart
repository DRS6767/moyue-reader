import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/book_search.dart';
import 'package:moyue_reader/data/models.dart';

/// 造一本三章的书，正文由 [body] 提供（null = 这一章没下载）。
ShelfItem _book(List<List<String>?> body) {
  return ShelfItem(
    book: const Book(
      name: '测试书',
      bookUrl: 'local://t',
      sourceUrl: 'local',
      sourceName: '本地',
    ),
    chapters: [
      for (var i = 0; i < body.length; i++)
        Chapter(name: '第${i + 1}章 标题$i', url: 'u$i'),
    ],
  );
}

Future<BookSearchResult> _search(
  List<List<String>?> body,
  String q, {
  int perChapter = 3,
  int maxHits = 200,
  bool Function()? isCancelled,
}) {
  final item = _book(body);
  return searchBook(
    item,
    q,
    perChapter: perChapter,
    maxHits: maxHits,
    isCancelled: isCancelled,
    reader: (item, i) async => body[i],
  );
}

void main() {
  group('全书搜索', () {
    test('空问句什么都不做', () async {
      final r = await _search(
        [
          ['有内容'],
        ],
        '   ',
      );
      expect(r.hits, isEmpty);
      expect(r.scanned, 0);
    });

    test('正文命中带上下文，高亮位置对得上', () async {
      final r = await _search(
        [
          ['他抬起头，看见窗外的雨还没停。'],
        ],
        '窗外',
      );
      expect(r.hits, hasLength(1));
      final h = r.hits.first;
      expect(h.inTitle, isFalse);
      // 高亮切片必须正好是问句本身，否则界面上会「框住旁边的字」
      expect(
        h.snippet.substring(h.matchStart, h.matchStart + h.matchLength),
        '窗外',
      );
    });

    test('章名命中单独成组，且排在正文命中之前', () async {
      final r = await _search(
        [
          ['正文里没有那个词'],
          ['这一章提到了青鸟'],
        ],
        '标题1',
      );
      // 「标题1」只在第 2 章的章名里出现
      expect(r.titleHits, hasLength(1));
      expect(r.titleHits.first.chapterIndex, 1);
      // 顺序：章名组在前
      expect(r.hits.first.inTitle, isTrue);
    });

    test('同一章最多收 perChapter 条', () async {
      final r = await _search(
        [
          ['雨', '雨', '雨', '雨', '雨'],
        ],
        '雨',
        perChapter: 2,
      );
      expect(r.hits.where((h) => !h.inTitle), hasLength(2));
    });

    test('命中数触上限时标记 truncated', () async {
      final r = await _search(
        [
          ['雨雨雨雨雨雨'],
          ['雨雨雨雨雨雨'],
          ['雨雨雨雨雨雨'],
        ],
        '雨',
        perChapter: 6,
        maxHits: 4,
      );
      expect(r.hits.length, lessThanOrEqualTo(6));
      expect(r.truncated, isTrue);
    });

    test('没下载的章计入 total 但不计入 cached', () async {
      final r = await _search(
        [
          ['有正文的一章'],
          null,
          null,
        ],
        '正文',
      );
      expect(r.total, 3);
      expect(r.cached, 1);
      expect(r.scanned, 3);
    });

    test('繁体正文里搜简体词也能命中', () async {
      final r = await _search(
        [
          ['他摸了摸自己的頭髮，還是濕的。'],
        ],
        '头发',
      );
      expect(r.hits, hasLength(1));
      // 片段必须显示原文（繁体），不能把正文一起转成简体
      expect(r.hits.first.snippet, contains('頭髮'));
    });

    test('简体正文里搜繁体词也能命中', () async {
      final r = await _search(
        [
          ['他摸了摸自己的头发，还是湿的。'],
        ],
        '頭髮',
      );
      expect(r.hits, hasLength(1));
    });

    test('行里有连续空格/制表符时高亮不偏移', () async {
      final r = await _search(
        [
          ['　　他抬起头，　　　看见窗外的雨。'],
        ],
        '窗外',
      );
      expect(r.hits, hasLength(1));
      final h = r.hits.first;
      expect(
        h.snippet.substring(h.matchStart, h.matchStart + h.matchLength),
        '窗外',
      );
    });

    test('图片段不参与搜索', () async {
      final r = await _search(
        [
          ['image://abc.png', '文字里有个雨字'],
        ],
        '雨',
      );
      expect(r.hits, hasLength(1));
      expect(r.hits.first.snippet, contains('文字里'));
    });

    test('取消后尽快停下，已找到的结果照常返回', () async {
      final body = [
        for (var i = 0; i < 40; i++) ['雨$i'],
      ];
      var calls = 0;
      final r = await _search(
        body,
        '雨',
        perChapter: 1,
        maxHits: 1000,
        isCancelled: () => ++calls > 6,
      );
      expect(r.scanned, lessThan(40));
      expect(r.hits, isNotEmpty);
    });
  });

  group('可信正文集合收窄（D1）', () {
    /// 造一本 [names] 章的书，正文由 [body] 提供（null = 这一章没下载）。
    ShelfItem buildBook(List<String> names, List<List<String>?> body) {
      final chapters = <Chapter>[
        for (var i = 0; i < names.length; i++)
          Chapter(name: names[i], url: 'u$i'),
      ];
      return ShelfItem(
        book: const Book(
          name: '测试书',
          bookUrl: 'local://t',
          sourceUrl: 'local',
          sourceName: '本地',
        ),
        chapters: chapters,
      );
    }

    Future<BookSearchResult> runSearch(
      ShelfItem item,
      List<List<String>?> body,
      String q, {
      Set<int>? cachedBodyIndexes,
      Set<int>? onlyChapters,
      required List<int> calls,
      SearchTextCache? cache,
    }) {
      return searchBook(
        item,
        q,
        cache: cache,
        onlyChapters: onlyChapters,
        cachedBodyIndexes: cachedBodyIndexes,
        reader: (item, i) async {
          calls.add(i);
          return body[i];
        },
      );
    }

    test('可信集合下正文只读集合内的章，章名仍对全量候选匹配', () async {
      const names = ['第一章 窗外', '第二章 窗外奇谈', '第三章 风'];
      final body = [
        ['窗外有雨'],
        null,
        ['窗外有风'],
      ];
      final calls = <int>[];
      final item = buildBook(names, body);
      final r = await runSearch(item, body, '窗外', cachedBodyIndexes: {0, 2}, calls: calls);

      // 正文只读 0、2 两章；集合外的第 1 章不碰盘
      expect(calls, containsAll(<int>[0, 2]));
      expect(calls, isNot(contains(1)));
      // 章名命中仍覆盖全部候选章：第 1 章章名里有「窗外」
      expect(r.titleHits.map((h) => h.chapterIndex), contains(1));
      // 正文命中来自集合内的 0、2 章
      expect(r.bodyHits.map((h) => h.chapterIndex), unorderedEquals(<int>[0, 2]));
      expect(r.cached, 2);
      expect(r.total, 3);
      expect(r.scanned, 3);
    });

    test('下载清单多报的章读不到正文，不计入 cached 也不误判命中', () async {
      const names = ['第一章', '第二章', '第三章'];
      final body = [
        ['正文里有雨'],
        null, // 清单说有、实际文件缺失
        ['正文里有风'],
      ];
      final calls = <int>[];
      final item = buildBook(names, body);
      // 清单（不可当真文件）把三章都报成已下载
      final r = await runSearch(item, body, '正文', cachedBodyIndexes: {0, 1, 2}, calls: calls);

      // 集合内的章仍真读一遍盘，缺失章返回 null
      expect(calls, contains(1));
      expect(r.cached, 2);
      expect(r.bodyHits.map((h) => h.chapterIndex), unorderedEquals(<int>[0, 2]));
      expect(r.bodyHits.any((h) => h.chapterIndex == 1), isFalse);
    });

    test('集合为 null 时回退旧逻辑：逐章探测，章章都读', () async {
      const names = ['第一章', '第二章', '第三章'];
      final body = [
        ['有正文'],
        null,
        ['有正文'],
      ];
      final calls = <int>[];
      final item = buildBook(names, body);
      final r = await runSearch(item, body, '正文', calls: calls);
      expect(calls, unorderedEquals(<int>[0, 1, 2]));
      expect(r.cached, 2);
    });

    test('集合里的越界章号被丢弃，不炸也不拿去读盘', () async {
      const names = ['第一章', '第二章'];
      final body = [
        ['有正文'],
        null,
      ];
      final calls = <int>[];
      final item = buildBook(names, body);
      final r = await runSearch(
        item,
        body,
        '正文',
        cachedBodyIndexes: {-1, 5, 0},
        calls: calls,
      );
      expect(calls, <int>[0]);
      expect(r.cached, 1);
    });

    test('正文集合与候选收窄取交集：两边都不在的章不读', () async {
      const names = ['第一章 雨', '第二章', '第三章 雨'];
      final body = [
        ['雨声'],
        ['雨声'],
        ['雨声'],
      ];
      final calls = <int>[];
      final item = buildBook(names, body);
      final r = await runSearch(
        item,
        body,
        '雨',
        onlyChapters: {0, 2},
        cachedBodyIndexes: {0, 1},
        calls: calls,
      );
      // 窄化把 1 排除，集合把 2 排除，正文只轮到第 0 章
      expect(calls, <int>[0]);
      expect(r.narrowed, isTrue);
      // 章名仍在窄化候选（0、2）里比
      expect(r.titleHits.map((h) => h.chapterIndex), contains(2));
    });

    test('同一轮缓存命中：第二次搜索不再回盘读正文', () async {
      const names = ['第一章', '第二章'];
      final body = [
        ['窗外有雨'],
        ['窗外有风'],
      ];
      var rawCalls = 0;
      final item = buildBook(names, body);
      final cache = SearchTextCache();
      Future<String?> rawReader(ShelfItem item, int i) async {
        rawCalls++;
        return body[i].join('\n');
      }

      await searchBook(item, '窗外', cache: cache, rawReader: rawReader);
      expect(rawCalls, 2);
      await searchBook(item, '窗外', cache: cache, rawReader: rawReader);
      // 第二次全走内存缓存，不再读盘
      expect(rawCalls, 2);
    });
  });
}
