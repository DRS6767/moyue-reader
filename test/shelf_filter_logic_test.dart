import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/tools/shelf_filter_logic.dart';
import 'package:moyue_reader/data/models.dart';

ShelfItem _item({
  String name = '书',
  String cover = '',
  MediaKind kind = MediaKind.novel,
  String sourceUrl = 'local',
  int chapters = 100,
  int index = 0,
}) => ShelfItem(
  book: Book(
    name: name,
    coverUrl: cover,
    // 【为什么 bookUrl 跟着 sourceUrl 走】`Book.isLocal` 现在优先看
    // `bookUrl.startsWith('local://')`，其次才看 sourceUrl 白名单。
    // 远端书（http 源）的详情页地址一定是 http，不会是 `local://<key>`；
    // 夹具按真实形状传参，否则「远端源 + 本地目录」这种组合会被判成本地书。
    bookUrl: sourceUrl == 'local' ? 'local://k' : 'https://s.com/b/1',
    sourceUrl: sourceUrl,
    sourceName: '本站',
    mediaType: kind,
  ),
  chapterCount: chapters,
  chapterIndex: index,
);

void main() {
  group('书架状态筛选', () {
    test('没封面：coverUrl 空才算，file:// 和 http 都算有', () {
      expect(shelfMatchesFilter(_item(cover: ''), 'no_cover'), isTrue);
      expect(shelfMatchesFilter(_item(cover: 'file:///a.img'), 'no_cover'), isFalse);
      expect(shelfMatchesFilter(_item(cover: 'https://a/b.jpg'), 'no_cover'), isFalse);
      expect(shelfMatchesFilter(_item(cover: ''), '无封面'), isTrue);
    });

    test('漫画 / 小说 / 本地书', () {
      final comic = _item(kind: MediaKind.comic, sourceUrl: 'http://s');
      final novel = _item(kind: MediaKind.novel, sourceUrl: 'http://s');
      final local = _item(kind: MediaKind.novel, sourceUrl: 'local');
      expect(shelfMatchesFilter(comic, 'comic'), isTrue);
      expect(shelfMatchesFilter(novel, 'comic'), isFalse);
      expect(shelfMatchesFilter(novel, 'novel'), isTrue);
      expect(shelfMatchesFilter(local, 'novel'), isFalse); // 本地书不算小说源书
      expect(shelfMatchesFilter(local, 'local'), isTrue);
    });

    test('已读完 / 在读 / 没翻过', () {
      final finished = _item(chapters: 100, index: 99);
      final reading = _item(chapters: 100, index: 30);
      final unread = _item(chapters: 100, index: 0);
      expect(shelfMatchesFilter(finished, 'finished'), isTrue);
      expect(shelfMatchesFilter(reading, 'finished'), isFalse);
      expect(shelfMatchesFilter(reading, 'reading'), isTrue);
      expect(shelfMatchesFilter(unread, 'reading'), isFalse);
      expect(shelfMatchesFilter(unread, 'unread'), isTrue);
      expect(shelfMatchesFilter(unread, '没翻过'), isTrue);
    });

    test('目录缺失时：翻过就算在读，没翻算没读', () {
      expect(
        shelfMatchesFilter(_item(chapters: 0, index: 3), 'reading'),
        isTrue,
      );
      expect(shelfMatchesFilter(_item(chapters: 0, index: 0), 'unread'), isTrue);
      // 没有目录不当「已读完」
      expect(shelfMatchesFilter(_item(chapters: 0, index: 0), 'finished'), isFalse);
    });

    test('不认识的筛选词返回 null（调用方据此报错）', () {
      expect(shelfMatchesFilter(_item(), 'xxx'), isNull);
      expect(shelfFilterLabel('xxx'), isNull);
      expect(shelfFilterLabel('无封面'), '没有封面');
      expect(shelfFilterLabel('FINISHED'), '已读完');
    });
  });

  group('阅读纸张', () {
    test('中英文别名都认', () {
      expect(paperThemeIndexOf('纸白'), 0);
      expect(paperThemeIndexOf('sepia'), 1);
      expect(paperThemeIndexOf('夜间'), 2);
      expect(paperThemeIndexOf('纯黑'), 3);
      expect(paperThemeIndexOf('dark'), 3);
      expect(paperThemeIndexOf('乱写'), isNull);
    });

    test('索引 → 名字', () {
      expect(paperThemeLabel(0), '纸白');
      expect(paperThemeLabel(3), '纯黑');
    });
  });
}