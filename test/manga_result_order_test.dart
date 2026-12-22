/// A1：漫画结果网格的排序缓存、稳定键与滚动锚点。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/manga/manga_models.dart';
import 'package:moyue_reader/ui/manga/manga_result_order.dart';
import 'package:moyue_reader/ui/search_sort.dart';

MangaBrief _b(String source, String id, [String title = '', int updateAt = 0]) =>
    MangaBrief(
      id: id,
      title: title,
      cover: '',
      sourceId: source,
      url: 'https://example.com/$source/$id',
      updateAt: updateAt,
    );

int? _timeOf(MangaBrief b) => b.updateAt <= 0 ? null : b.updateAt;

List<MangaBrief> _thirty() => [
  for (var i = 0; i < 30; i++) _b('s', '$i', '书 $i'),
];

void main() {
  group('MangaResultOrder', () {
    test('同一个列表实例不重排，换实例或换排序模式才重排', () {
      final order = MangaResultOrder();
      final list = _thirty();
      order.update(list, SearchSortMode.timeAsc, _timeOf);
      final first = order.sorted;

      order.update(list, SearchSortMode.timeAsc, _timeOf);
      expect(identical(order.sorted, first), isTrue);

      order.update(List<MangaBrief>.of(list), SearchSortMode.timeAsc, _timeOf);
      expect(identical(order.sorted, first), isFalse);

      final withTime = [
        _b('s', 'a', '旧书', 1000),
        _b('s', 'b', '新书', 9000),
      ];
      order.update(withTime, SearchSortMode.timeAsc, _timeOf);
      expect([for (final b in order.sorted) b.id], ['a', 'b']);
      final asc = order.sorted;
      order.update(withTime, SearchSortMode.timeDesc, _timeOf);
      expect(identical(order.sorted, asc), isFalse);
      expect([for (final b in order.sorted) b.id], ['b', 'a']);
    });

    test('键唯一：同一轮里出现重复的 图源:id 时给后面的加序号', () {
      final order = MangaResultOrder();
      final list = [_b('s', 'a'), _b('s', 'a'), _b('t', 'a'), _b('s', 'b')];
      order.update(list, SearchSortMode.timeAsc, _timeOf);
      expect(order.keys, const [
        ValueKey<String>('s:a'),
        ValueKey<String>('s:a#1'),
        ValueKey<String>('t:a'),
        ValueKey<String>('s:b'),
      ]);
      expect(order.keys.toSet().length, order.keys.length);
      expect(order.indexOf(const ValueKey<String>('s:a#1')), 1);
      expect(order.indexOf(const ValueKey<String>('nope')), isNull);
      expect(order.indexOf(null), isNull);
    });
  });

  group('MangaGridAnchor', () {
    final gridKey = GlobalKey();
    final order = MangaResultOrder();
    final anchor = MangaGridAnchor();

    Widget host(List<MangaBrief> items) => MaterialApp(
      home: Scaffold(
        body: CustomScrollView(
          slivers: [
            const SliverToBoxAdapter(child: SizedBox(height: 80)),
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              sliver: SliverGrid(
                key: gridKey,
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 3,
                  mainAxisSpacing: 14,
                  crossAxisSpacing: 12,
                  childAspectRatio: 0.52,
                ),
                delegate: SliverChildBuilderDelegate(
                  (_, i) => SizedBox(
                    key: order.keys[i],
                    child: Text(items[i].title),
                  ),
                  childCount: items.length,
                  findChildIndexCallback: (k) => order.indexByKey[k],
                ),
              ),
            ),
          ],
        ),
      ),
    );

    Future<ScrollPosition> pumpAt(WidgetTester tester, List<MangaBrief> items) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      order.update(items, SearchSortMode.timeAsc, _timeOf);
      await tester.pumpWidget(host(items));
      await tester.pumpAndSettle();
      return tester.state<ScrollableState>(find.byType(Scrollable)).position;
    }

    testWidgets('停在顶部时不校正：新到的结果就该出现在眼前', (tester) async {
      final items = _thirty();
      final pos = await pumpAt(tester, items);
      expect(pos.pixels, 0);

      anchor.capture(gridKey, order);
      final grown = [_b('s', 'new1', '新书 1'), _b('s', 'new2', '新书 2'), ...items];
      order.update(grown, SearchSortMode.timeAsc, _timeOf);
      anchor.restore(gridKey, order);
      expect(pos.pixels, 0);
      await tester.pumpWidget(host(grown));
      await tester.pumpAndSettle();
      expect(find.text('新书 1'), findsOneWidget);
    });

    testWidgets('滚下去之后前面插了结果，正在看的那一本留在原来的像素位置', (tester) async {
      final items = _thirty();
      final pos = await pumpAt(tester, items);

      await tester.drag(find.byType(CustomScrollView), const Offset(0, -520));
      await tester.pumpAndSettle();
      expect(pos.pixels, greaterThan(100));
      final before = tester.getTopLeft(find.byKey(const ValueKey<String>('s:9')));

      // 前面插进一整行（3 本）
      anchor.capture(gridKey, order);
      final grown = [
        _b('s', 'new1', '新书 1'),
        _b('s', 'new2', '新书 2'),
        _b('s', 'new3', '新书 3'),
        ...items,
      ];
      order.update(grown, SearchSortMode.timeAsc, _timeOf);
      anchor.restore(gridKey, order);
      await tester.pumpWidget(host(grown));
      await tester.pumpAndSettle();

      expect(tester.getTopLeft(find.byKey(const ValueKey<String>('s:9'))), before);
      expect(find.text('书 9'), findsOneWidget);
    });

    testWidgets('网格还没建起来（第一次出结果）时什么都不做', (tester) async {
      final items = _thirty();
      await pumpAt(tester, items);
      // 用一个没挂到树上的 key：拿不到网格，不能抛
      final orphan = GlobalKey();
      anchor.capture(orphan, order);
      order.update([_b('s', 'n', '新书'), ...items], SearchSortMode.timeAsc, _timeOf);
      anchor.restore(orphan, order);
      expect(tester.takeException(), isNull);
    });
  });
}
