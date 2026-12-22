import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/chapter_compare.dart';
import 'package:moyue_reader/assistant/search/toc_reader.dart';

TocEntry _e(String title) => TocEntry(title: title, url: 'https://a.com/$title', index: 0);

AuthorityToc _auth(int n, String Function(int i) name) => AuthorityToc(
  sourceName: '番茄',
  bookName: '某书',
  count: n,
  titles: [for (var i = 0; i < n; i++) name(i)],
);

void main() {
  group('标题比对', () {
    test('序号和标点不同也算同一章', () {
      expect(Compare.titleMatch('第12章 教廷的反应', '第十二章 教廷的反应'), isTrue);
      expect(Compare.titleMatch('3~德行？血脉觉醒', '第3章 德行？血脉觉醒'), isTrue);
      expect(Compare.titleMatch('序章~倒霉蛋', '序章 倒霉蛋'), isTrue);
    });

    test('完全不同的两章不算对上', () {
      expect(Compare.titleMatch('第一章 出发', '第1章 归来'), isFalse);
      expect(Compare.titleMatch('教廷的反应', '王都的夜'), isFalse);
    });

    test('太短的标题不靠字面重合判', () {
      // 「上架感言」和「上架公告」去掉标点后都只有 4 字，不能因为重了 3 个字就说对
      expect(Compare.titleMatch('上架感言', '上架公告'), isFalse);
    });
  });

  group('决策', () {
    test('章数只有权威源的两成、但标题都对得上 → 只提醒，不拦', () {
      // 【v1.30.5 政策变更】章数比不再是一票否决。盗版 200 章 / 正版 700 章
      // 是「更新慢 + 分卷拆节」的常态，硬拦会把能读的源判死；只有标题
      // 大面积错位（挂错书）才该拦。
      final auth = _auth(700, (i) => '第${i + 1}章 标题$i');
      final mine = [for (var i = 0; i < 200; i++) _e('第${i + 1}章 标题$i')];
      final v = CompareVerdict(
        authority: auth,
        scrapedCount: mine.length,
        samples: Compare.sample(mine, auth),
      );
      expect(v.ratio, lessThan(0.7));
      expect(v.blocked, isFalse);
      expect(v.short, isTrue, reason: '仍要提示这站更新慢');
    });

    test('章数 88% → 只提醒，不拦', () {
      final auth = _auth(700, (i) => '第${i + 1}章 标题$i');
      final mine = [for (var i = 0; i < 616; i++) _e('第${i + 1}章 标题$i')];
      final v = CompareVerdict(
        authority: auth,
        scrapedCount: mine.length,
        samples: Compare.sample(mine, auth),
      );
      expect(v.blocked, isFalse);
      expect(v.short, isTrue);
    });

    test('章数 95% → 连提醒都不用（正常更新延迟）', () {
      final auth = _auth(700, (i) => '第${i + 1}章 标题$i');
      final mine = [for (var i = 0; i < 665; i++) _e('第${i + 1}章 标题$i')];
      final v = CompareVerdict(
        authority: auth,
        scrapedCount: mine.length,
        samples: Compare.sample(mine, auth),
      );
      expect(v.blocked, isFalse);
      expect(v.short, isFalse);
    });

    test('章数够但标题全错 → 拦（挂错了书）', () {
      final auth = _auth(300, (i) => '第${i + 1}章 原站标题');
      final mine = [for (var i = 0; i < 300; i++) _e('第${i + 1}章 完全无关的另一本书')];
      final v = CompareVerdict(
        authority: auth,
        scrapedCount: mine.length,
        samples: Compare.sample(mine, auth),
      );
      expect(v.samples.length, 5);
      expect(v.hitCount, 0);
      expect(v.blocked, isTrue);
    });

    test('抽查 5 处都命中 → 不拦', () {
      final auth = _auth(300, (i) => '第${i + 1}章 同一个标题');
      final mine = [for (var i = 0; i < 300; i++) _e('第${i + 1}章 同一个标题')];
      final v = CompareVerdict(
        authority: auth,
        scrapedCount: mine.length,
        samples: Compare.sample(mine, auth),
      );
      expect(v.hitCount, 5);
      expect(v.blocked, isFalse);
    });

    test('允许一章的错位（原站多放了抢先章）', () {
      final auth = _auth(300, (i) => '第${i + 1}章 标题$i');
      // 本站比原站少第 1 章，所有内容整体错位一格
      final mine = [for (var i = 1; i < 300; i++) _e('第${i + 1}章 标题$i')];
      final v = CompareVerdict(
        authority: auth,
        scrapedCount: mine.length,
        samples: Compare.sample(mine, auth),
      );
      expect(v.hitCount, greaterThanOrEqualTo(4));
    });

    test('权威章数太少（不足 30）时不当判据', () {
      final auth = _auth(20, (i) => '第${i + 1}章');
      final v = CompareVerdict(
        authority: auth,
        scrapedCount: 3,
        samples: Compare.sample([_e('第1章'), _e('第2章'), _e('第3章')], auth),
      );
      expect(v.blocked, isFalse);
    });

    test('找不到权威源 → 不拦，并说明跳过', () {
      const v = CompareVerdict(authority: null, scrapedCount: 12);
      expect(v.blocked, isFalse);
      expect(v.summary, contains('跳过'));
    });
  });
}
