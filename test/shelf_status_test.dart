import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/shelf/shelf_view.dart';

ShelfItem _it(
  String name, {
  String status = '',
  String updateTime = '',
  String wordCount = '',
  int chapterCount = 0,
  int chapterIndex = 0,
  int freshAt = 0,
  int addedAt = 0,
  int updatedAt = 0,
}) => ShelfItem(
  book: Book(
    name: name,
    bookUrl: 'http://x/$name',
    sourceUrl: 'http://src',
    sourceName: '测试源',
    status: status,
    updateTime: updateTime,
    wordCount: wordCount,
  ),
  chapterCount: chapterCount,
  chapterIndex: chapterIndex,
  freshAt: freshAt,
  addedAt: addedAt,
  updatedAt: updatedAt,
);

void main() {
  final now = DateTime(2026, 11, 29);

  group('未读章数', () {
    test('当前章算读过，剩下的是未读', () {
      final it = _it('a', chapterCount: 100, chapterIndex: 10);
      expect(it.unreadChapters, 89);
    });

    test('读到最后一章就是 0', () {
      final it = _it('a', chapterCount: 100, chapterIndex: 99);
      expect(it.unreadChapters, 0);
      expect(it.hasFresh, isFalse);
    });

    test('章节索引越界不返回负数', () {
      final it = _it('a', chapterCount: 5, chapterIndex: 99);
      expect(it.unreadChapters, 0);
    });

    test('没有目录就是 0，不编未读数', () {
      expect(_it('a').unreadChapters, 0);
    });

    test('有「新」但已读完：角标不挂', () {
      final it = _it('a', chapterCount: 10, chapterIndex: 9, freshAt: 123);
      expect(it.hasFresh, isFalse);
    });

    test('有「新」且没读完：角标挂着', () {
      final it = _it('a', chapterCount: 10, chapterIndex: 3, freshAt: 123);
      expect(it.hasFresh, isTrue);
    });
  });

  group('日期解析', () {
    test('标准日期', () {
      expect(parseShelfDate('2026-11-28'), DateTime(2026, 11, 28));
      expect(parseShelfDate('2026/1/3'), DateTime(2026, 1, 3));
      expect(parseShelfDate('2026年11月28日'), DateTime(2026, 11, 28));
    });

    test('相对时间按 now 回推', () {
      expect(
        parseShelfDate('3天前', now: now),
        now.subtract(const Duration(days: 3)),
      );
      expect(
        parseShelfDate('昨天', now: now),
        now.subtract(const Duration(days: 1)),
      );
      expect(
        parseShelfDate('2小时前', now: now),
        now.subtract(const Duration(hours: 2)),
      );
    });

    test('解析不出来返回 null', () {
      expect(parseShelfDate(''), isNull);
      expect(parseShelfDate('不详'), isNull);
    });
  });

  group('日期解析缓存', () {
    // 缓存是按「原始字符串」做键的。绝对日期可以原样复用，但相对时间
    // （3天前 / 昨天）只缓存了「往前推多少」，绝不能把算出来的绝对时间
    // 也缓存进去 —— 否则页面开着过一夜，「昨天」还是昨天的昨天。
    test('同一相对字符串，换了 now 必须跟着变', () {
      final a = parseShelfDate('3天前', now: DateTime(2026, 11, 29, 10));
      final b = parseShelfDate('3天前', now: DateTime(2026, 12, 10, 10));
      expect(a, DateTime(2026, 11, 26, 10));
      expect(b, DateTime(2026, 12, 7, 10));
      expect(a == b, isFalse);
    });

    test('绝对日期重复解析结果稳定（缓存命中不改变语义）', () {
      for (var i = 0; i < 3; i++) {
        expect(parseShelfDate('2026-11-28'), DateTime(2026, 11, 28));
      }
    });

    test('解析失败也被缓存，仍返回 null 而不抛', () {
      for (var i = 0; i < 3; i++) {
        expect(parseShelfDate('不详'), isNull);
      }
    });

    test('夹在长串里的日期照样能取到（与缓存无关的老行为）', () {
      expect(parseShelfDate('更新于 2026-11-28'), DateTime(2026, 11, 28));
    });

    test('按更新排序：相对时间用 now 现算，同屏共享一个 now 不串味', () {
      final at = DateTime(2026, 11, 29, 10);
      final items = [
        _it('今', updateTime: '今天'),
        _it('昨', updateTime: '昨天'),
        _it('旧', updateTime: '2026-01-01'),
      ];
      final sorted = arrangeShelf(items, sort: ShelfSort.updated, now: at);
      expect(sorted.map((e) => e.book.name).toList(), ['今', '昨', '旧']);
    });
  });

  group('连载状态', () {
    test('书源写完结就是完结，日期再老也不改判', () {
      final it = _it('a', status: '完结', updateTime: '2020-01-01');
      expect(shelfRunStatusOf(it, now: now), ShelfRunStatus.finished);
    });

    test('连载中且日期新 → 连载', () {
      final it = _it('a', status: '连载中', updateTime: '2026-11-28');
      expect(shelfRunStatusOf(it, now: now), ShelfRunStatus.ongoing);
    });

    test('超过 30 天没更新 → 断更', () {
      final it = _it('a', status: '连载中', updateTime: '2026-09-01');
      expect(shelfRunStatusOf(it, now: now), ShelfRunStatus.stalled);
    });

    test('什么都没有 → 不标', () {
      expect(shelfRunStatusOf(_it('a'), now: now), isNull);
    });
  });

  group('字数解析', () {
    test('万字', () {
      expect(shelfWordWan('120万字'), 120);
      expect(shelfWordWan('12.5万字'), 12.5);
      // 没写「字」但有「万」也是万字
      expect(shelfWordWan('12.5万'), 12.5);
      expect(shelfWordWan('15万'), 15);
    });

    test('书源原样给的纯字符数也要认（用户报的「字数筛选没起作用」）', () {
      expect(shelfWordWan('1200000字'), 120);
      expect(shelfWordWan('150724'), closeTo(15.07, 0.01));
      expect(shelfWordWan('1,234,567'), closeTo(123.46, 0.01));
      // 短写法「15」按 15 万理解，总比筛不出来强
      expect(shelfWordWan('15'), 15);
    });

    test('漫画话数不算字数', () {
      expect(shelfWordWan('123 话'), isNull);
      expect(shelfWordWan('12卷'), isNull);
      expect(shelfWordWan(''), isNull);
      expect(shelfWordWan('连载中'), isNull);
    });
  });

  group('筛选', () {
    test('全部为空时一切命中', () {
      expect(ShelfFilter.none.active, isFalse);
      expect(ShelfFilter.none.hit(_it('a'), now: now), isTrue);
    });

    test('按连载状态', () {
      final f = const ShelfFilter(status: ShelfRunStatus.finished);
      expect(f.hit(_it('a', status: '完结'), now: now), isTrue);
      expect(f.hit(_it('b', status: '连载中'), now: now), isFalse);
    });

    test('按 N 天无更新', () {
      final f = const ShelfFilter(staleDays: 90);
      expect(f.hit(_it('old', updateTime: '2026-06-01'), now: now), isTrue);
      expect(f.hit(_it('new', updateTime: '2026-11-28'), now: now), isFalse);
      // 没有更新日期的书，无法证明「无更新」，不入选
      expect(f.hit(_it('none'), now: now), isFalse);
    });

    test('按字数档位（半开区间，边界不重复）', () {
      final f = const ShelfFilter(wordBucket: 7); // 20万以下
      expect(f.hit(_it('a', wordCount: '10万字'), now: now), isTrue);
      expect(f.hit(_it('b', wordCount: '20万字'), now: now), isFalse);
      expect(f.hit(_it('c', wordCount: '200万字'), now: now), isFalse);

      final g = const ShelfFilter(wordBucket: 4); // 100-200万
      expect(g.hit(_it('a', wordCount: '100万字'), now: now), isTrue);
      expect(g.hit(_it('b', wordCount: '200万字'), now: now), isFalse);
    });

    test('书源没写字数时用已下载章节的估算兜底', () {
      const f = ShelfFilter(wordBucket: 7); // 20万以下
      final it = _it('a'); // wordCount 为空
      expect(f.hit(it, now: now), isFalse); // 两处都没有 → 不入选
      expect(f.hit(it, now: now, fallbackWan: 8.5), isTrue);
      expect(f.hit(it, now: now, fallbackWan: 35), isFalse);
    });

    test('按加入书架时间：老数据没记录时宁可多显示', () {
      final f = const ShelfFilter(addedDays: 30);
      final old = DateTime(2026, 1, 1).millisecondsSinceEpoch;
      final fresh = DateTime(2026, 11, 20).millisecondsSinceEpoch;
      expect(f.hit(_it('old', addedAt: old), now: now), isTrue);
      expect(f.hit(_it('fresh', addedAt: fresh), now: now), isFalse);
      expect(f.hit(_it('legacy'), now: now), isTrue);
    });

    // v1.23.94 把这一分支从 `DateTime.fromMillisecondsSinceEpoch` +
    // `difference().inDays` 换成了毫秒整数相减。整数 `~/` 与 `inDays` 都是
    // 向零截断，但跨越时区/夏令时的边界行为只有这几个用例能钉住。
    test('加入书架天数：恰好 N 天命中，N-1 天筛掉', () {
      const f = ShelfFilter(addedDays: 30);
      final at = DateTime(2026, 11, 29, 12);
      int ago(int days) =>
          at.subtract(Duration(days: days)).millisecondsSinceEpoch;

      expect(f.hit(_it('exact', addedAt: ago(30)), now: at), isTrue);
      expect(f.hit(_it('more', addedAt: ago(31)), now: at), isTrue);
      expect(f.hit(_it('less', addedAt: ago(29)), now: at), isFalse);
      expect(f.hit(_it('zero-days', addedAt: ago(0)), now: at), isFalse);
    });

    test('加入书架天数：不足 24 小时的零头不凑整（61 天 23 小时仍算 61 天）', () {
      const f = ShelfFilter(addedDays: 62);
      final at = DateTime(2026, 11, 29, 12);
      final almost = at
          .subtract(const Duration(days: 61, hours: 23))
          .millisecondsSinceEpoch;
      final over = at
          .subtract(const Duration(days: 62, minutes: 1))
          .millisecondsSinceEpoch;
      expect(f.hit(_it('almost', addedAt: almost), now: at), isFalse);
      expect(f.hit(_it('over', addedAt: over), now: at), isTrue);
    });

    test('加入书架天数：addedAt == 0 的老数据无条件保留', () {
      // 任何 N 都不能把 addedAt==0 的书筛掉，否则用户会以为书丢了。
      for (final n in [1, 30, 365, 100000]) {
        final f = ShelfFilter(addedDays: n);
        expect(f.hit(_it('legacy'), now: now), isTrue, reason: 'addedDays=$n');
      }
    });

    test('加入书架天数：未来时间（钟被往前拨）也当新书筛掉，不出现负数入选', () {
      const f = ShelfFilter(addedDays: 30);
      final future = now.add(const Duration(days: 5)).millisecondsSinceEpoch;
      expect(f.hit(_it('future', addedAt: future), now: now), isFalse);
    });

    test('生效维度计数', () {
      const f = ShelfFilter(
        status: ShelfRunStatus.ongoing,
        staleDays: 7,
        wordBucket: 0,
        addedDays: 365,
      );
      expect(f.activeCount, 4);
    });
  });

  group('按更新排序', () {
    test('更新日期越新越靠前，没有日期的沉底', () {
      final list = [
        _it('旧', updateTime: '2026-01-01'),
        _it('新', updateTime: '2026-11-28'),
        _it('无'),
        _it('中', updateTime: '2026-06-01'),
      ];
      final r = arrangeShelf(
        list,
        sort: ShelfSort.updated,
      ).map((e) => e.book.name);
      expect(r.toList(), ['新', '中', '旧', '无']);
    });

    test('同一天按打开时间再排', () {
      final list = [
        _it('A', updateTime: '2026-11-28', updatedAt: 100),
        _it('B', updateTime: '2026-11-28', updatedAt: 200),
      ];
      final r = arrangeShelf(
        list,
        sort: ShelfSort.updated,
      ).map((e) => e.book.name);
      expect(r.toList(), ['B', 'A']);
    });
  });
}
