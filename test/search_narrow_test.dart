import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/book_search.dart';
import 'package:moyue_reader/data/models.dart';

ShelfItem _book(List<String?> body, {List<String>? names}) {
  return ShelfItem(
    book: const Book(
      name: '测试书',
      bookUrl: 'local://t',
      sourceUrl: 'local',
      sourceName: '本地',
    ),
    chapters: [
      for (var i = 0; i < body.length; i++)
        Chapter(name: names?[i] ?? '第${i + 1}章 标题', url: 'u$i'),
    ],
  );
}

Future<BookSearchResult> _search(
  ShelfItem item,
  String q, {
  Set<int>? only,
  Future<String?> Function(ShelfItem, int)? raw,
}) {
  return searchBook(
    item,
    q,
    onlyChapters: only,
    rawReader: raw ?? (item, i) async => null,
  );
}

void main() {
  group('narrowCandidates：能不能只扫上一次命中的章', () {
    test('加长且同前缀 → 收窄', () {
      final s = narrowCandidates(
        previousQuery: '李',
        previousCandidates: {3, 9},
        previousTruncated: false,
        nextQuery: '李七',
        totalChapters: 100,
      );
      expect(s, {3, 9});
    });

    test('上一轮一个可能都没有 → 返回空集合（连硬盘都不用碰）', () {
      final s = narrowCandidates(
        previousQuery: '李',
        previousCandidates: const {},
        previousTruncated: false,
        nextQuery: '李七',
        totalChapters: 100,
      );
      expect(s, isNotNull);
      expect(s, isEmpty);
    });

    test('删字 / 改词 / 同长 → 不收窄', () {
      Set<int>? call(String prev, String next) => narrowCandidates(
        previousQuery: prev,
        previousCandidates: const {1},
        previousTruncated: false,
        nextQuery: next,
        totalChapters: 100,
      );
      expect(call('李七夜', '李七'), isNull, reason: '删字：长词的章未必含短词');
      expect(call('李七', '王七'), isNull, reason: '改词：完全不沾');
      expect(call('李七', '李七'), isNull, reason: '没有变长');
    });

    test('上一轮被截断不收窄（候选集本身不全）', () {
      final s = narrowCandidates(
        previousQuery: '李',
        previousCandidates: const {1},
        previousTruncated: true,
        nextQuery: '李七',
        totalChapters: 100,
      );
      expect(s, isNull);
    });

    test('候选集等于全书时不收窄（省不下什么，还多付一次构造）', () {
      final s = narrowCandidates(
        previousQuery: '李',
        previousCandidates: const {0, 1, 2},
        previousTruncated: false,
        nextQuery: '李七',
        totalChapters: 3,
      );
      expect(s, isNull);
    });
  });

  group('收窄后的搜索', () {
    test('只扫候选章，没候选就不读盘', () async {
      final item = _book(['甲', '乙', '丙']);
      var reads = 0;
      final r = await _search(
        item,
        '丙',
        only: const {2},
        raw: (item, i) async {
          reads++;
          return ['甲', '乙', '丙'][i];
        },
      );
      expect(reads, 1);
      expect(r.scanned, 1);
      expect(r.narrowed, isTrue);
      expect(r.hits.single.chapterIndex, 2);
      // total 仍是目录章数（界面靠它说「全书多少章」）
      expect(r.total, 3);

      var reads2 = 0;
      final r2 = await _search(
        item,
        '丁',
        only: const {},
        raw: (item, i) async {
          reads2++;
          return '甲';
        },
      );
      expect(reads2, 0);
      expect(r2.scanned, 0);
      expect(r2.hits, isEmpty);
      expect(r2.narrowed, isTrue);
    });

    test('收窄结果与全书搜索结果一致（「李」→「李七」）', () async {
      final body = <String?>[
        '他喊了一声：李七夜。',
        '这里只有李四。',
        '毫不相干的一章。',
        '李七夜站在门口。',
        '小明路过。',
      ];
      final item = _book(body);
      Future<String?> raw(ShelfItem it, int i) async => body[i];

      final first = await _search(item, '李', raw: raw);
      expect(first.candidates, {0, 1, 3});

      final narrow = narrowCandidates(
        previousQuery: '李',
        previousCandidates: first.candidates,
        previousTruncated: first.truncated,
        nextQuery: '李七',
        totalChapters: body.length,
      )!;
      final narrowed = await _search(item, '李七', only: narrow, raw: raw);
      final full = await _search(item, '李七', raw: raw);

      expect(narrowed.hits.length, full.hits.length);
      for (var i = 0; i < full.hits.length; i++) {
        expect(narrowed.hits[i].chapterIndex, full.hits[i].chapterIndex);
        expect(narrowed.hits[i].lineIndex, full.hits[i].lineIndex);
        expect(narrowed.hits[i].charInLine, full.hits[i].charInLine);
      }
      // 只读了候选章：5 章里有 3 章
      expect(narrowed.scanned, 3);
      expect(full.scanned, 5);
    });

    test('繁简混排时收窄也不漏（繁体正文 + 简体词）', () async {
      final body = <String?>[
        '他喊了一聲：李七夜。',
        '這裡只有李四。',
        '毫不相干的一章。',
      ];
      final item = _book(body);
      Future<String?> raw(ShelfItem it, int i) async => body[i];

      final first = await _search(item, '李', raw: raw);
      final narrow = narrowCandidates(
        previousQuery: '李',
        previousCandidates: first.candidates,
        previousTruncated: first.truncated,
        nextQuery: '李七',
        totalChapters: body.length,
      )!;
      final narrowed = await _search(item, '李七', only: narrow, raw: raw);
      final full = await _search(item, '李七', raw: raw);
      expect(narrowed.hits.length, full.hits.length);
      expect(narrowed.hits.first.chapterIndex, 0);
    });

    test('章名命中而正文没有的章也要算候选（否则加字会漏章名）', () async {
      final body = <String?>['正文里没有那个字。', '也没有。'];
      final item = _book(body, names: const ['第1章 李七夜登场', '第2章 无事']);
      Future<String?> raw(ShelfItem it, int i) async => body[i];

      final first = await _search(item, '李', raw: raw);
      expect(first.hits.single.inTitle, isTrue);
      expect(first.candidates, contains(0), reason: '章名命中的章正文里没这个词');

      final narrow = narrowCandidates(
        previousQuery: '李',
        previousCandidates: first.candidates,
        previousTruncated: first.truncated,
        nextQuery: '李七夜',
        totalChapters: body.length,
      )!;
      final narrowed = await _search(item, '李七夜', only: narrow, raw: raw);
      expect(narrowed.hits.single.inTitle, isTrue);
      expect(narrowed.hits.single.chapterIndex, 0);
    });
  });
}
