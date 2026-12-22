/// 回归：分类 / 标签书单、作者页、书单页的封面网格。
///
/// 这三页此前共用一个算错的封面高度公式
/// `h = (c.maxWidth - 24) / 3 * 1.42`：`c.maxWidth` 已经是单格宽度，再除一次
/// 列数后封面只剩约 30dp 高，被横向压成一条。这里钉死 3:4 封面高度、
/// 3:4 的网格行高，以及点封面进详情页的 Hero 双向配对与点击预解。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _pages = <String>[
  'lib/ui/browse_books_page.dart',
  'lib/ui/author_page.dart',
  'lib/ui/collections_page.dart',
];

void main() {
  test('分类/作者/书单网格的封面回到 3:4，不再被压成横条', () {
    for (final path in _pages) {
      final src = File(path).readAsStringSync();
      expect(
        src,
        isNot(contains('(c.maxWidth - 24) / 3 * 1.42')),
        reason: '$path 仍带旧的压扁公式',
      );
      expect(
        src,
        contains('c.maxWidth * 4 / 3'),
        reason: '$path 封面高度应为 3:4',
      );
      expect(
        src,
        isNot(contains('mainAxisExtent: cell * 1.42 + 40')),
        reason: '$path 网格行高仍按旧比例',
      );
      expect(
        src,
        contains('mainAxisExtent: cell * 4 / 3 + 40'),
        reason: '$path 网格行高应为 3:4 + 两行书名',
      );
    }
  });

  test('分类/作者/书单/同类热门封面都挂 Hero，点击前预解详情档位', () {
    for (final path in _pages) {
      final src = File(path).readAsStringSync();
      expect(
        src,
        contains('flightShuttleBuilder: heroFlightCover'),
        reason: '$path 缺少 Hero 飞行器',
      );
      expect(
        src,
        contains("tag = 'book-cover:\${book.id}'"),
        reason: '$path 的 Hero tag 必须与详情页默认 tag 一致',
      );
      expect(
        src,
        contains('prefetchHeroCover(context, book.coverUrl, kBookDetailCoverWidth)'),
        reason: '$path 点击封面进入详情前应预解目标档位',
      );
      expect(
        src,
        contains('Hero('),
        reason: '$path 没有把封面包进 Hero',
      );
    }
    final strip = File('lib/ui/book_recommend_strip.dart').readAsStringSync();
    expect(strip, contains('flightShuttleBuilder: heroFlightCover'));
    expect(strip, contains("tag: 'book-cover:\${book.id}'"));
    expect(strip, contains('prefetchHeroCover(context, book.coverUrl, kBookDetailCoverWidth)'));
    expect(strip, contains('height: 128'), reason: '同类热门 96 宽封面应为 3:4');
  });
}