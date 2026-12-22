import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/ui/shelf_page.dart';
import 'package:moyue_reader/wenku/wenku_binder.dart';

/// 书架分类只认两件事：漫画标记、文库来源。
///
/// 这两个判断是「小说 / 轻小说 / 漫画」三个 tab 的唯一依据，
/// 一旦 WenkuBinder.sourceUrl 改了而这里没跟着改，轻小说会整类消失。
ShelfItem _item({MediaKind media = MediaKind.novel, String source = 's1'}) {
  return ShelfItem(
    book: Book(
      name: '测试书',
      bookUrl: 'https://a.com/1',
      sourceUrl: source,
      sourceName: 's',
      mediaType: media,
    ),
  );
}

void main() {
  group('书架分类', () {
    test('普通书源是小说', () {
      expect(shelfKindOf(_item()), ShelfKind.novel);
    });

    test('文库来源是轻小说', () {
      expect(
        shelfKindOf(_item(source: WenkuBinder.sourceUrl)),
        ShelfKind.light,
      );
    });

    test('漫画优先于文库判定', () {
      // 漫画图源不会走文库，但万一字段同时成立，显式约定漫画优先：
      // 漫画阅读器与小说阅读器是两套页面，错了会直接崩。
      expect(
        shelfKindOf(
          _item(media: MediaKind.comic, source: WenkuBinder.sourceUrl),
        ),
        ShelfKind.comic,
      );
    });

    test('本地导入的书算小说', () {
      expect(shelfKindOf(_item(source: 'local')), ShelfKind.novel);
    });

    test('文献库加进来的书单独一类', () {
      expect(shelfKindOf(_item(source: 'lit')), ShelfKind.lit);
    });

    test('文献即便没有正文（PDF/CAJ）也仍然算文献', () {
      final it = ShelfItem(
        book: Book(
          name: 'Attention Is All You Need',
          bookUrl: 'lit:///data/lit/attention_abc123.pdf',
          sourceUrl: 'lit',
          sourceName: '文献',
          kind: 'PDF',
        ),
      );
      expect(shelfKindOf(it), ShelfKind.lit);
      // 没有章节表 → 书架点开走详情页，不是阅读器
      expect(it.totalChapters, 0);
    });
  });
}
