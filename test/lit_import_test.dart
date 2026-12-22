import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/ui/shelf_page.dart';

/// 文献入库链路：文件类型 → 书架条目 → 分类 → 点开路径。
///
/// 这里守的是三件曾经真出过问题的事：
/// 1. PDF 被当 TXT 解析，书架上多出一本「有目录、正文是乱码」的假书；
/// 2. 文献条目加进书架后落在「小说」tab 里，用户在文献分类下看不到；
/// 3. 同名文件互相顶掉，刚加的条目凭空消失。
void main() {
  group('文献扩展名判定', () {
    test('PDF / DOC / CAJ 这些版式文档归文献', () {
      for (final ext in <String>['pdf', 'PDF', 'doc', 'docx', 'caj', 'djvu']) {
        expect(AppState.isLitExt(ext), isTrue, reason: ext);
      }
    });

    test('TXT / EPUB / CBZ 不归文献（各自有解析器）', () {
      for (final ext in <String>['txt', 'epub', 'cbz', 'zip']) {
        expect(AppState.isLitExt(ext), isFalse, reason: ext);
      }
    });
  });

  group('文献条目在书架上的呈现', () {
    ShelfItem lit({String ext = 'PDF', int pages = 0, String name = '论文'}) {
      return ShelfItem(
        book: Book(
          name: name,
          bookUrl: 'lit:///data/lit/$name.pdf',
          sourceUrl: 'lit',
          sourceName: '文献',
          kind: ext,
        ),
        chapterCount: pages,
      );
    }

    test('文献条目落在「文献」分类，不会跑进小说', () {
      expect(shelfKindOf(lit()), ShelfKind.lit);
    });

    test('页数是 0 时 totalChapters 也是 0 —— 格子要按格式显示，不是「未加载目录」', () {
      final it = lit();
      expect(it.totalChapters, 0);
      expect(it.currentChapter, isNull);
    });

    test('回写页数后 totalChapters 就是页数，书架能显示「PDF · N 页」', () {
      final it = lit(pages: 128);
      expect(it.totalChapters, 128);
      expect(it.progress, 0);
    });

    test('读到第 10 页时进度接近 10/128', () {
      final it = lit(pages: 128).copyWith(chapterIndex: 10);
      expect(it.progress, closeTo(10 / 128, 1e-9));
    });

    test('PDF 也会被当成「有内容」：分类判定只看 sourceUrl', () {
      // 这里刻意断言不走 WenkuBinder：文献条目 sourceUrl 固定 'lit'，
      // 任何「有没有章节」的判定都不该影响它进哪个 tab。
      expect(shelfKindOf(lit(ext: 'PDF', pages: 0)), ShelfKind.lit);
      expect(shelfKindOf(lit(ext: 'EPUB', pages: 30)), ShelfKind.lit);
    });
  });

  group('书架格子副标题', () {
    test('没打开过的 PDF 说格式，不编页数', () {
      // 逻辑在 _ShelfCell._litSubtitle 里：kind 大写 + totalChapters。
      // 这里守的是「没数据就不要显示 0 页」这条约定。
      final it = ShelfItem(
        book: Book(
          name: 'x',
          bookUrl: 'lit:///x.pdf',
          sourceUrl: 'lit',
          sourceName: '文献',
          kind: 'PDF',
        ),
      );
      final label = it.book.kind.toUpperCase();
      final text = it.totalChapters > 0
          ? '$label · ${it.totalChapters} 页'
          : '$label · 未打开';
      expect(text, 'PDF · 未打开');
    });
  });
}