import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/models.dart';

/// 回归保护：`state.json` 里**不能**再出现章节表。
///
/// 之前整张表跟着书架一起序列化，20 本 × 2000 章就是 3.86MB，
/// 书架每滚一下都要重写一遍（实测 156ms），滚动必然掉帧。
/// 现在章节表单独存 `toc/<bookKey>.json`，书架元数据只有几十 KB。
void main() {
  Chapter ch(int i) => Chapter(
    name: '第${i + 1}章 风起于青萍之末的那一年',
    url: 'https://example.com/book/1/read_${i + 1}.html?from=toc',
  );

  Book book(int b) => Book(
    name: '测试书$b',
    bookUrl: 'https://example.com/book/$b/',
    sourceUrl: 'https://example.com',
    sourceName: '测试源',
  );

  test('书架条目序列化后不含章节表，体积与书数线性', () {
    final items = List<ShelfItem>.generate(
      20,
      (b) => ShelfItem(
        book: book(b),
        chapters: List<Chapter>.generate(2000, ch),
        chapterIndex: 120,
        updatedAt: 1763000000000,
      ),
    );

    final encoded = jsonEncode(items.map((e) => e.toJson()).toList());

    expect(encoded, isNot(contains('read_1.html')));
    // 20 本书的元数据加在一起也要远小于 64KB
    expect(encoded.length, lessThan(64 * 1024));
  });

  test('章节总数在列表未加载时依然可读', () {
    final item = ShelfItem(
      book: book(0),
      chapters: List<Chapter>.generate(1800, ch),
    );
    final restored = ShelfItem.fromJson(item.toJson());

    expect(restored.chapters, isEmpty);
    expect(restored.chapterCount, 1800);
    expect(restored.totalChapters, 1800);
    expect(restored.progress, closeTo(0, 1e-9));
  });

  test('旧格式（章节表内联）仍能读出总数并迁移', () {
    final legacy = <String, dynamic>{
      'book': book(1).toJson(),
      'chapters': List<Chapter>.generate(30, ch).map((c) => c.toJson()).toList(),
      'chapterIndex': 7,
    };

    final item = ShelfItem.fromJson(legacy);
    expect(item.chapters, isEmpty, reason: '内存里不再自动展开');
    expect(item.chapterCount, 30);
    expect(item.chapterIndex, 7);
    // 迁移用：能拿回原表
    expect(ShelfItem.legacyChapters(legacy).length, 30);
  });
}
