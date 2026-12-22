import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/recommend_page.dart';

void main() {
  test('一列 2 本，24 本分成 12 列', () {
    expect(recommendColumnCount(24), 12);
    expect(recommendColumnCount(23), 12);
    expect(recommendColumnCount(3), 2);
    expect(recommendColumnCount(0), 1);
  });

  test('第 0 列是 1、2，第 1 列是 3、4', () {
    expect(recommendColumnIndices(0, 24), [0, 1]);
    expect(recommendColumnIndices(1, 24), [2, 3]);
    expect(recommendColumnIndices(11, 24), [22, 23]);
  });

  test('末尾不足 2 本时只返回存在的下标', () {
    expect(recommendColumnIndices(1, 3), [2]);
    expect(recommendColumnIndices(2, 5), [4]);
    expect(recommendColumnIndices(9, 24), [18, 19]);
  });

  test('所有列拼起来正好 24 个不重复的格子', () {
    final seen = <int>[];
    for (var c = 0; c < recommendColumnCount(24); c++) {
      seen.addAll(recommendColumnIndices(c, 24));
    }
    expect(seen.toSet().length, 24);
    expect(seen.length, 24);
  });
}
