/// 批 181 回归：历史记录回到源详情页、漫画下载可单独删除、下载页不再叫缓存。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/app_state.dart';

void main() {
  group('历史记录只做入口：先回源详情页', () {
    final src = File('lib/ui/history_page.dart').readAsStringSync();

    test('小说 / 文献 / 漫画分别打开详情页，不再直接进阅读页', () {
      expect(src, contains('DetailPage(book: book)'));
      expect(src, contains('LitDetailPage('));
      expect(src, contains('MangaDetailPage('));
      expect(src, isNot(contains('ReaderPage(')));
      expect(src, isNot(contains('ComicPage(')));
    });

    test('漫画详情从章节 url 反推图源 / 本子 id，并以 ensureToc 读取目录', () {
      expect(src, contains('MangaRepository.parseChapterUrl('));
      expect(src, contains('await app.ensureToc(item)'));
      expect(src, contains("sourceId: sourceId"));
      expect(src, contains('url: book.bookUrl'));
    });
  });

  group('下载管理：漫画可单独删除，不再出现缓存文案', () {
    late Directory root;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('batch181_dl_');
    });

    tearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });

    test('clearComicCacheAt 可删单话；删光后清掉空书目录', () async {
      final app = AppState();
      await app.init(root);
      await app.prepareComicCache();
      final base = '${app.comicRoot!.path}/bookKey';
      final f0 = File('$base/0/0')..createSync(recursive: true);
      f0.writeAsBytesSync([1, 2, 3]);
      final f1 = File('$base/1/0')..createSync(recursive: true);
      f1.writeAsBytesSync([1, 2, 3]);

      await app.clearComicCacheAt('bookKey', 0);
      expect(Directory('$base/0').existsSync(), isFalse);
      expect(Directory('$base/1').existsSync(), isTrue);
      expect(Directory(base).existsSync(), isTrue, reason: '还有一话时保留书目录');

      await app.clearComicCacheAt('bookKey', 1);
      expect(Directory(base).existsSync(), isFalse, reason: '删光后清掉空目录');
    });

    test('下载页包含漫画分区和单话删除；可见文案用「下载」不用「缓存」', () {
      final page = File('lib/ui/download_page.dart').readAsStringSync();
      expect(page, contains("'漫画'"));
      expect(page, contains("emptyText: '还没有下载的漫画'"));
      expect(page, contains('app.clearComicCacheAt(g.bookKey, index)'));
      expect(page, isNot(contains('先加回书架再删单话')));
      expect(page, isNot(contains('清理顺手缓存')));
      expect(page, isNot(contains('清顺手缓存')));
      expect(page, isNot(contains('顺手缓存')));

      final comic = File('lib/ui/comic_page.dart').readAsStringSync();
      expect(comic, contains('下载整本漫画'));
      expect(comic, contains('本话已下载'));
      expect(comic, isNot(contains('缓存整本漫画')));
      expect(comic, isNot(contains('本话已缓存')));
    });
  });
}
