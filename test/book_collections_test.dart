import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/book_collections.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/search_filter.dart';

Book _book(String name) => Book(
  sourceName: '人人书库',
  sourceUrl: 'https://v1.renrenapi.com',
  bookUrl: 'https://v1.renrenapi.com/v1/book/$name',
  name: name,
  author: '作者',
  coverUrl: 'https://img/c.jpg',
);

void main() {
  test('book collections: create, add, dedupe, reload and remove', () async {
    final dir = Directory.systemTemp.createTempSync('col_');
    final svc = BookCollections.instance;
    await svc.init(dir);
    final c = await svc.create('待读', initial: [_book('甲')]);
    expect(c.count, 1);
    expect(await svc.addBook(c.id, _book('甲')), isFalse); // 不重复
    expect(await svc.addBook(c.id, _book('乙')), isTrue);
    expect(svc.containing(_book('乙')).map((e) => e.id), [c.id]);
    await svc.rename(c.id, '神作');
    expect(svc.byId(c.id)!.name, '神作');

    // 重新读盘
    svc.resetForTest();
    await svc.init(dir);
    expect(svc.all.length, 1);
    expect(svc.all.first.name, '神作');
    expect(svc.all.first.count, 2);

    await svc.removeBook(c.id, _book('乙').id);
    expect(svc.byId(c.id)!.count, 1);
    await svc.remove(c.id);
    expect(svc.all, isEmpty);
    dir.deleteSync(recursive: true);
  });

  test('search filter maps to renren type', () {
    expect(renrenSearchType(SearchFilter.all), 'all');
    expect(renrenSearchType(SearchFilter.title), 'title');
    expect(renrenSearchType(SearchFilter.author), 'author');
  });
}
