import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/shelf/shelf_view.dart';

Book _book(String name) =>
    Book(name: name, bookUrl: 'u:$name', sourceUrl: 's', sourceName: 's');

ShelfItem _item(
  String name, {
  int updated = 0,
  bool pinned = false,
  String group = '',
}) => ShelfItem(
  book: _book(name),
  updatedAt: updated,
  pinned: pinned,
  group: group,
);

void main() {
  test('置顶的书排在最前，置顶内部仍按最近阅读', () {
    final list = [
      _item('A', updated: 300),
      _item('B', updated: 100, pinned: true),
      _item('C', updated: 200, pinned: true),
    ];
    final out = arrangeShelf(list, sort: ShelfSort.recent);
    expect(out.map((e) => e.book.name).toList(), ['C', 'B', 'A']);
  });

  test('没有置顶时排序结果与原来一致', () {
    final list = [_item('A', updated: 10), _item('B', updated: 30)];
    final out = arrangeShelf(list, sort: ShelfSort.recent);
    expect(out.map((e) => e.book.name).toList(), ['B', 'A']);
  });

  test('置顶与分组能落盘再读回；老 JSON 默认未置顶、未分组', () {
    final it = _item('D', pinned: true, group: '睡前');
    final back = ShelfItem.fromJson(it.toJson());
    expect(back.pinned, isTrue);
    expect(back.group, '睡前');
    final legacy = Map<String, dynamic>.of(it.toJson())
      ..remove('pinned')
      ..remove('group');
    final old = ShelfItem.fromJson(legacy);
    expect(old.pinned, isFalse);
    expect(old.group, '');
  });
}