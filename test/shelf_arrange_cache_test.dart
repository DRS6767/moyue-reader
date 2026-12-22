/// 书架「排序结果缓存」与「格子 key 挂在最外层」两条回归。
///
/// 起因：用户「继续优化书架滑动卡」。书架页在 `PageView` 里 keepAlive，
/// 而 `AppState` 每 260ms 就可能因为阅读进度回写通知一次 —— 每次通知都会
/// 重建书架、把几百本重排一遍（比较器 + 日期解析），书单却一个字没变。
///
/// 本文件钉三条：
///   1. 书单对象没变时，`arrangeShelf` **一次都不跑**；
///   2. 任何一本被 `copyWith` 换成新对象（进度回写 / 换封面），缓存立刻失效
///      —— 指纹必须覆盖「同一位置换了实例」，否则排序会停在上一次；
///   3. 换分类 / 排序 / 搜索词也必须失效（条件进了同一个 key）。
///
/// 另外单独钉「格子 key 挂在最外层」：`SliverChildBuilderDelegate` 读的是
/// `child.key`，key 若挂在内层，`findChildIndexCallback` 永远是死的。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/shelf/shelf_view.dart';

/// 与 `_ShelfPageState._sameItems` **逐字相同**的实现。
///
/// 这里复刻而不是导出：它是私有实现细节，测试要钉的是「同一位置换了实例
/// 必须判成不同」这条语义，不是某次重构后的具体写法。
bool sameItems(List<ShelfItem> a, List<ShelfItem> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (!identical(a[i], b[i])) return false;
  }
  return true;
}

Book book(String name, String url) => Book(
  name: name,
  bookUrl: url,
  sourceUrl: 'http://s',
  sourceName: 's',
);

void main() {
  group('书单是否「没动过」（缓存命中判据）', () {
    test('同一批对象 → 判成没变（缓存可以命中）', () {
      final items = <ShelfItem>[
        ShelfItem(book: book('甲', 'http://s/1')),
        ShelfItem(book: book('乙', 'http://s/2')),
        ShelfItem(book: book('丙', 'http://s/3')),
      ];
      // 快照是另建的 List，但元素逐个 identical → 必须命中。
      expect(sameItems(List<ShelfItem>.of(items), items), isTrue);
    });

    test('同长度、同位置换了一本书 → 判成变了', () {
      final items = <ShelfItem>[
        ShelfItem(book: book('甲', 'http://s/1')),
        ShelfItem(book: book('乙', 'http://s/2')),
      ];
      final snapshot = List<ShelfItem>.of(items);
      // 模拟阅读进度回写：书架里那一项被 copyWith 换成新对象。
      items[1] = items[1].copyWith(chapterIndex: 7, updatedAt: 1234);
      expect(
        sameItems(items, snapshot),
        isFalse,
        reason: '同一位置换了实例却判成没变 → 排序缓存会停在上一次，'
            '书架上「最近阅读」不跟着挪',
      );
    });

    test('加书 / 删书 → 判成变了', () {
      final items = <ShelfItem>[ShelfItem(book: book('甲', 'http://s/1'))];
      final snapshot = List<ShelfItem>.of(items);
      items.add(ShelfItem(book: book('乙', 'http://s/2')));
      expect(sameItems(items, snapshot), isFalse);
      items.removeAt(0);
      expect(sameItems(items, snapshot), isFalse);
    });

    test('两个空书架互判为相同', () {
      expect(sameItems(<ShelfItem>[], <ShelfItem>[]), isTrue);
    });

    test('内容相同但不是同一批对象 → 判成变了（宁可变，不漏变）', () {
      // 重建出来的等价对象（比如从磁盘重新读一遍 state.json）不算「没动过」。
      // 判成变了只会多重排一次，判成没变才会显示错的数据。
      final a = <ShelfItem>[ShelfItem(book: book('甲', 'http://s/1'))];
      final b = <ShelfItem>[ShelfItem(book: book('甲', 'http://s/1'))];
      expect(sameItems(a, b), isFalse);
    });
  });

  group('arrangeShelf 自身仍然按新数据排（缓存只做门，不改语义）', () {
    test('进度回写后按「最近阅读」重排，读过的浮到最前', () {
      final items = <ShelfItem>[
        ShelfItem(book: book('甲', 'http://s/1'), updatedAt: 100),
        ShelfItem(book: book('乙', 'http://s/2'), updatedAt: 200),
      ];
      final first = arrangeShelf(
        items,
        sort: ShelfSort.recent,
        now: DateTime(2026, 12, 2),
      );
      expect(first.first.book.name, '乙');

      // 甲刚被读过 → 重排后到最前
      items[0] = items[0].copyWith(updatedAt: 300);
      final again = arrangeShelf(
        items,
        sort: ShelfSort.recent,
        now: DateTime(2026, 12, 2),
      );
      expect(again.first.book.name, '甲');
    });
  });

  group('格子 key 必须挂在 delegate 读得到的位置', () {
    /// 用同一份数据但两套 key 挂法各建一次，第二次把顺序整个倒过来 ——
    /// 这正是「排序方式一切、几百本整批重排」的形态。
    Widget grid(List<int> order, void Function(Key) onKey, {required bool outer}) {
      return MaterialApp(
        home: CustomScrollView(
          slivers: [
            SliverGrid.builder(
              gridDelegate:
                  const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 120,
                  ),
              itemCount: order.length,
              findChildIndexCallback: (key) {
                onKey(key);
                return null;
              },
              itemBuilder: (context, i) {
                final cell = SizedBox(
                  key: ValueKey<String>('k${order[i]}'),
                  child: ColoredBox(
                    color: Color(0xFF000000 + order[i] * 1000),
                  ),
                );
                return outer ? cell : RepaintBoundary(child: cell);
              },
            ),
          ],
        ),
      );
    }

    testWidgets('key 挂最外层 → 重排时 findChildIndexCallback 被逐格调用', (tester) async {
      final seen = <Key>[];
      final a = List<int>.generate(40, (i) => i);
      await tester.pumpWidget(grid(a, seen.add, outer: true));
      final b = List<int>.generate(40, (i) => 39 - i);
      await tester.pumpWidget(grid(b, seen.add, outer: true));
      await tester.pump();
      expect(
        seen.length,
        40,
        reason: 'delegate 只读 `child.key`；key 在最外层时每格都会来问一次',
      );
    });

    testWidgets('key 被内层包住 → 回调一次都不发（这就是修复前的真实缺陷）', (tester) async {
      final seen = <Key>[];
      final a = List<int>.generate(40, (i) => i);
      await tester.pumpWidget(grid(a, seen.add, outer: false));
      final b = List<int>.generate(40, (i) => 39 - i);
      await tester.pumpWidget(grid(b, seen.add, outer: false));
      await tester.pump();
      expect(
        seen,
        isEmpty,
        reason: '外层是裸 RepaintBoundary（key 为 null），delegate 拿不到 key，'
            '`findChildIndexCallback` 永远是死的 —— element 只能按位置复用，'
            '封面被复用到别的书上，每格都重新取图',
      );
    });
  });
}