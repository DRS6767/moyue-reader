/// 搜索页结果聚合 / 去重 / 排序逻辑。
///
/// 被测对象是 `lib/ui/search_merge.dart`（纯逻辑，只依赖 models / book_query），
/// 因此本测试不会拉起搜索页那条重依赖链（assistant 服务等），跑得稳、跑得快。
///
/// 起因：几十上百个书源并发搜索，同一本书会在多个源出现，且不同源的书名
/// 常有细微差异（全半角标点、作者名后缀）。以前用原始「书名|作者」做 key，
/// 会把同一本书拆成好几张卡——用户看到「同一本书重复出现」。
///
/// 锁住 [mergeSearchBooks] 的口径：
///  · 归一化书名 + 归一化作者相同的书 → 同一张卡；
///  · 同一张卡里同源只留一条，留正文更全的一条（bookRichness 更高）；
///  · 卡内按书源权重降序（番茄打头），同权重保持到达顺序。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/ui/search_merge.dart';

Book book(
  String name, {
  String author = '',
  String sourceUrl = 'src-a',
  String sourceName = 'A源',
  String lastChapter = '',
  String wordCount = '',
}) => Book(
  name: name,
  author: author,
  bookUrl: 'https://x/$name',
  sourceUrl: sourceUrl,
  sourceName: sourceName,
  lastChapter: lastChapter,
  wordCount: wordCount,
);

const kFanqie = 'https://fanqienovel.com';
const kQimao = 'https://www.qimao.com';

// 与 SourceRepo.weightOfBook 同口径：番茄 1000、七猫 900、其它 0。
int weight(Book b) => b.sourceUrl == kFanqie
    ? 1000
    : b.sourceUrl == kQimao
    ? 900
    : 0;

void main() {
  group('搜索页结果去重合并', () {
    test('同书名同作者、不同源 → 合成一张卡，保留多个源', () {
      final groups = <String, BookGroup>{};
      mergeSearchBooks(
        groups,
        [
          book('诡秘之主', author: '爱潜水的乌贼', sourceUrl: 'src-a'),
          book('诡秘之主', author: '爱潜水的乌贼', sourceUrl: 'src-b'),
        ],
        weight: weight,
      );
      expect(groups.length, 1, reason: '同一本书只应有一张卡');
      expect(groups.values.first.items.length, 2, reason: '两个源都应留在这张卡的换源列表里');
    });

    test('归一化后相同（全角标点差异）也合成一张卡', () {
      final groups = <String, BookGroup>{};
      mergeSearchBooks(
        groups,
        [
          book('诡秘之主', author: '爱潜水的乌贼'),
          book('诡秘之主·', author: '爱潜水的乌贼'), // 多一个中圆点，归一化后被丢弃
        ],
        weight: weight,
      );
      expect(groups.length, 1);
    });

    test('同源重复 → 只留一条，留正文更全的（bookRichness 更高）', () {
      final groups = <String, BookGroup>{};
      mergeSearchBooks(
        groups,
        [
          book('大奉打更人', author: '卖报小郎君', sourceUrl: 'src-a', lastChapter: ''),
          book(
            '大奉打更人',
            author: '卖报小郎君',
            sourceUrl: 'src-a',
            lastChapter: '第 1000 章 大结局',
            wordCount: '500万字',
          ),
        ],
        weight: weight,
      );
      expect(groups.length, 1);
      final items = groups.values.first.items;
      expect(items.length, 1, reason: '同源只留一条');
      expect(items.first.lastChapter, '第 1000 章 大结局', reason: '留正文更全的那条');
    });

    test('卡内按书源权重降序：番茄 > 七猫 > 其它', () {
      final groups = <String, BookGroup>{};
      mergeSearchBooks(
        groups,
        [
          book('夜的命名术', author: '会说话的肘子', sourceUrl: 'ordinary', sourceName: '普通源'),
          book('夜的命名术', author: '会说话的肘子', sourceUrl: kQimao, sourceName: '七猫'),
          book('夜的命名术', author: '会说话的肘子', sourceUrl: kFanqie, sourceName: '番茄'),
        ],
        weight: weight,
      );
      final order = groups.values.first.items.map((b) => b.sourceUrl).toList();
      expect(order, [kFanqie, kQimao, 'ordinary'], reason: '番茄打头，七猫次之');
    });

    test('作者不同视为不同的书（不同卡）', () {
      final groups = <String, BookGroup>{};
      mergeSearchBooks(
        groups,
        [
          book('长生', author: '作者甲'),
          book('长生', author: '作者乙'),
        ],
        weight: weight,
      );
      expect(groups.length, 2);
    });

    test('mergeSearchBooks 返回是否新增了卡', () {
      final groups = <String, BookGroup>{};
      expect(
        mergeSearchBooks(groups, [book('书一', author: '甲')], weight: weight),
        isTrue,
      );
      // 再并一本完全相同的（不同源）→ 没新增卡
      expect(
        mergeSearchBooks(
          groups,
          [book('书一', author: '甲', sourceUrl: 'src-b')],
          weight: weight,
        ),
        isFalse,
      );
    });

    test('空批不影响已有结果', () {
      final groups = <String, BookGroup>{};
      mergeSearchBooks(groups, [book('书一', author: '甲')], weight: weight);
      final added = mergeSearchBooks(groups, const [], weight: weight);
      expect(added, isFalse);
      expect(groups.length, 1);
    });
  });
}
