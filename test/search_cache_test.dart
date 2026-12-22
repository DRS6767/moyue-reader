import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/book_search.dart';
import 'package:moyue_reader/data/models.dart';

ShelfItem _book(int n, {String sourceUrl = 'local'}) {
  return ShelfItem(
    book: Book(
      name: '测试书',
      // 【为什么 bookUrl 要跟着 sourceUrl 变】`Book.isLocal` 现在优先看
      // `bookUrl.startsWith('local://')`（正文位置的直接证据），其次才是
      // sourceUrl 白名单。远端书的详情页地址一定是 http，不会落进
      // `local://<key>` 目录 —— 这里按真实形状传参，否则「远端源 + 本地
      // 目录」这种现实不存在的组合会被判成本地书。
      bookUrl: sourceUrl == 'local' ? 'local://t' : 'https://example.com/b/1',
      sourceUrl: sourceUrl,
      sourceName: '本地',
    ),
    chapters: [
      for (var i = 0; i < n; i++)
        Chapter(name: '第${i + 1}章 标题', url: 'u$i'),
    ],
  );
}

void main() {
  group('SearchTextCache', () {
    test('装得下就全留着，按字符数记账', () {
      final c = SearchTextCache(maxChars: 100);
      c.put(0, 'aaaa');
      c.put(1, 'bbbb');
      expect(c.length, 2);
      expect(c.chars, 8);
      expect(c[0], 'aaaa');
      expect(c.isFull, isFalse);
    });

    test('装不下就不再放，已经缓存的不会被挤出去', () {
      final c = SearchTextCache(maxChars: 10);
      c.put(0, 'aaaa'); // 4
      c.put(1, 'bbbb'); // 8
      c.put(2, 'cccc'); // 8 + 4 > 10 → 这一章不进
      expect(c[0], 'aaaa');
      expect(c[1], 'bbbb');
      expect(c[2], isNull);
      expect(c.length, 2);
      expect(c.chars, 8);
      expect(c.isFull, isFalse);
    });

    test('刚好装满算 full；单章就超上限的一律不进', () {
      final c = SearchTextCache(maxChars: 8);
      c.put(0, 'aaaa');
      c.put(1, 'bbbb');
      expect(c.isFull, isTrue);
      c.put(2, 'c');
      expect(c[2], isNull, reason: '满了之后连一个字的章也不进');
      final d = SearchTextCache(maxChars: 3);
      d.put(0, 'aaaa');
      expect(d[0], isNull, reason: '放进去就超上限，不如不放');
    });

    test('同一章重复放入只更新，不重复记账', () {
      final c = SearchTextCache(maxChars: 100);
      c.put(0, 'aaaa');
      c.put(0, 'aa');
      expect(c[0], 'aa');
      expect(c.chars, 2);
      expect(c.length, 1);
    });

    test('clear 复位', () {
      final c = SearchTextCache(maxChars: 100);
      c.put(0, 'aaaa');
      c.clear();
      expect(c.length, 0);
      expect(c.chars, 0);
      expect(c.isFull, isFalse);
      expect(c[0], isNull);
    });
  });

  group('全书搜索：原文接缝', () {
    test('不给行、只给原文也能搜到，行号对得上', () async {
      final item = _book(2);
      final raw = {
        0: '第一段\n第二段\n他在这里出现了',
        1: '毫不相干的一章',
      };
      final r = await searchBook(
        item,
        '出现',
        rawReader: (item, i) async => raw[i],
      );
      expect(r.hits.length, 1);
      expect(r.hits.first.chapterIndex, 0);
      expect(r.hits.first.lineIndex, 2);
      expect(r.hits.first.charInLine, 4);
      expect(r.cached, 2);
    });

    test('本地书按「滤掉空行」编号（与阅读页一致）', () async {
      final item = _book(1);
      // 第 0 段空行、第 1 段是词所在段。阅读页读本地书会滤掉空行，
      // 所以这里的行号必须是 0 而不是 1，否则跳过去会落在上一段。
      final r = await searchBook(
        item,
        '目标词',
        rawReader: (item, i) async => '\n  \n目标词在这里\n尾巴',
      );
      expect(r.hits.single.lineIndex, 0);
    });

    test('书源书保留空行编号（与 readCached 一致）', () async {
      final item = _book(1, sourceUrl: 'https://example.com');
      final r = await searchBook(
        item,
        '目标词',
        rawReader: (item, i) async => '\n\n目标词在这里',
      );
      expect(r.hits.single.lineIndex, 2);
    });

    test('原文为空白或读不出来时不计入 cached', () async {
      final item = _book(2);
      final r = await searchBook(
        item,
        '词',
        rawReader: (item, i) async => i == 0 ? '   \n ' : null,
      );
      expect(r.cached, 0);
      expect(r.scanned, 2);
      expect(r.hits, isEmpty);
    });

    test('原文接缝抛异常只算这一章没内容，不连累整次搜索', () async {
      final item = _book(2);
      final r = await searchBook(
        item,
        '词',
        rawReader: (item, i) async {
          if (i == 0) throw StateError('读坏了');
          return '这章里有词';
        },
      );
      expect(r.cached, 1);
      expect(r.hits.single.chapterIndex, 1);
    });
  });

  group('全书搜索：会话缓存', () {
    test('改词重搜不再读盘', () async {
      final item = _book(3);
      final raws = ['甲的正文', '乙的正文', '丙的正文'];
      var reads = 0;
      Future<String?> read(ShelfItem item, int i) async {
        reads++;
        return raws[i];
      }

      final cache = SearchTextCache();
      final r1 = await searchBook(item, '丙', rawReader: read, cache: cache);
      expect(r1.hits.single.chapterIndex, 2);
      expect(reads, 3);

      final r2 = await searchBook(item, '乙', rawReader: read, cache: cache);
      expect(r2.hits.single.chapterIndex, 1);
      // 第二遍一次都不该读 —— 这就是「边打边搜」不变慢的原因
      expect(reads, 3);
      expect(cache.length, 3);
    });

    test('缓存能省下的只是同一次会话：新面板重新读', () async {
      final item = _book(2);
      var reads = 0;
      Future<String?> read(ShelfItem item, int i) async {
        reads++;
        return '正文$i';
      }

      await searchBook(item, '正文', rawReader: read, cache: SearchTextCache());
      expect(reads, 2);
      await searchBook(item, '正文', rawReader: read, cache: SearchTextCache());
      expect(reads, 4);
    });

    test('超上限淘汰后仍能给出正确结果（读盘兜底）', () async {
      final item = _book(3);
      var reads = 0;
      Future<String?> read(ShelfItem item, int i) async {
        reads++;
        return '这是第$i本 很长的正文很长的正文';
      }

      // 上限只够留一章：后面的章不进缓存，结果不能错
      final cache = SearchTextCache(maxChars: 20);
      final r = await searchBook(item, '第2本', rawReader: read, cache: cache);
      expect(r.hits.single.chapterIndex, 2);
      expect(reads, 3);
      expect(cache.length, 1);
    });
  });
}
