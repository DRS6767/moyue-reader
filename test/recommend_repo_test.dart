import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/manga/manga_repository.dart';
import 'package:moyue_reader/recommend/recommend_repo.dart';

Book _book(int i) => Book(
  name: '书$i',
  bookUrl: 'https://m.qidian.com/book/$i',
  // v1.28.0：RecommendRepository 现在对注入的池子也过一遍「正规平台 + 成人
  // 内容」闸，夹具必须用白名单里的源，否则整批被滤空，这组用例测的东西
  // （24 本上限 / 换批去重）就落空了。
  coverUrl: 'https://img.example/$i.jpg',
  sourceUrl: 'https://m.qidian.com',
  sourceName: '起点',
);

void main() {
  test('小说刷新最多保留 24 本，不动漫画', () async {
    final repo = RecommendRepository(
      mangaRepo: MangaRepository(),
      loadNovels: () async => [for (var i = 0; i < 32; i++) _book(i)],
    );
    await repo.refreshNovels();
    expect(repo.novels.length, RecommendRepository.sectionSize);
    expect(repo.manga, isEmpty);
  });

  test('单独刷新小说时只亮小说的转圈', () async {
    final gate = Completer<List<Book>>();
    final repo = RecommendRepository(
      mangaRepo: MangaRepository(),
      loadNovels: () => gate.future,
    );
    final running = repo.refreshNovels();
    await Future<void>.delayed(Duration.zero);
    expect(repo.loadingNovels, isTrue);
    expect(repo.loadingManga, isFalse);
    gate.complete([_book(0)]);
    await running;
    expect(repo.loadingNovels, isFalse);
    expect(repo.novels.single.title, '书0');
  });

  test('连续刷新换掉整批 24 本，不是原样重排', () async {
    final repo = RecommendRepository(
      mangaRepo: MangaRepository(),
      loadNovels: () async => [for (var i = 0; i < 56; i++) _book(i)],
    );
    await repo.refreshNovels();
    final first = repo.novels.map((c) => c.identity).toSet();
    await repo.refreshNovels();
    final second = repo.novels.map((c) => c.identity).toSet();
    expect(second.length, 24);
    expect(first.intersection(second), isEmpty);
  });
}
