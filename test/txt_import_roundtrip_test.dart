/// `fetch_txt_book` 网页下载入库的**端到端**回归：下完必须能读、能导出。
///
/// 【钉住的是什么 bug】用户实测《恶役少爷怎么可能会是圣女？》用
/// `fetch_txt_book(url=...xiaoxiaoshuo8...)` 下载入库，工具回「769 章 ·
/// 约 360 万字」，但 `book_health` 报 `words_total=0`、前 20 章全 missing，
/// `export_book(txt)` 只导出 94 字节，`read_book_text(第 1 章)` 说
/// 「书源已被删除」。
///
/// 根因不在下载也不在解析（正文完整写在 `files/books/<key>/<i>.txt` 里，
/// 那个 360 万字是真的），而在 `Book.isLocal`：它只认 `local / lit / manual`
/// 三个 sourceUrl，不认 `importParsed(sourceUrl: 'web')`，于是这本书被判成
/// **远端书** → 所有读取路径都去 `sourceByUrl('web')` 查书源 → 查不到就抛
/// 「书源已被删除」。判据一错，读正文 / 导出 / 体检 / 核对章数全部跟着错。
///
/// 这份测试分两层：
///  · 纯判据（不落盘）：`isLocal` 该认什么、不该认什么；
///  · 端到端（真落盘）：`importParsed(sourceUrl:'web')` 走完后，
///    `readChapterRaw` 必须读回写进去的正文 —— 这一条才是真正钉住问题的，
///    前一层只能证明判据本身对不对。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/models.dart';

Book _book({required String sourceUrl, String bookUrl = 'local://k1'}) => Book(
  name: '测试书',
  bookUrl: bookUrl,
  sourceUrl: sourceUrl,
  sourceName: 's',
);

void main() {
  group('Book.isLocal：正文在设备上 = 不许去查远端书源', () {
    // ---------------------------------------------------------------
    // 核心用例：本次 bug 的正身
    // ---------------------------------------------------------------
    test('web：fetch_txt_book 网页直链下载的书，正文落在 local://<key>', () {
      expect(
        Book(
          name: 'x',
          bookUrl: 'local://abc',
          sourceUrl: 'web',
          sourceName: '网页下载',
        ).isLocal,
        isTrue,
        reason: '漏判会让阅读器去 sourceByUrl("web") 查书源，抛「书源已被删除」；'
            '正文其实在 files/books/abc/ 里好端端躺着',
      );
    });

    // ---------------------------------------------------------------
    // 防回归：原有三个入口仍然算本地
    // ---------------------------------------------------------------
    test('local / lit / manual 仍然为 true（防回归）', () {
      for (final s in <String>['local', 'lit', 'manual']) {
        expect(_book(sourceUrl: s).isLocal, isTrue, reason: s);
      }
      // 即便 bookUrl 不规范（老数据），sourceUrl 白名单也要兜住
      expect(
        _book(sourceUrl: 'manual', bookUrl: '').isLocal,
        isTrue,
        reason: 'bookUrl 不规范的老数据不能因为前缀不匹配就退化成远端书',
      );
    });

    // ---------------------------------------------------------------
    // 反例：真正远端书不许被误判成本地
    // ---------------------------------------------------------------
    test('真远端书必须为 false', () {
      expect(
        _book(
          sourceUrl: 'https://www.example.com',
          bookUrl: 'https://www.example.com/book/1',
        ).isLocal,
        isFalse,
      );
      expect(
        _book(sourceUrl: 'fanqie', bookUrl: 'fanqie://book/123').isLocal,
        isFalse,
      );
      // 文库书（wenku）走自己的章节地址，不是本地目录
      expect(
        _book(sourceUrl: 'wenku', bookUrl: 'https://w/1').isLocal,
        isFalse,
      );
    });

    // ---------------------------------------------------------------
    // 直接判据：bookUrl 是 local:// 就算本地，不管入口叫什么
    // ---------------------------------------------------------------
    test('任何新入口只要落在 local:// 目录里，都自动算本地', () {
      for (final s in <String>['web', 'some_future_source', '']) {
        expect(
          _book(sourceUrl: s, bookUrl: 'local://xyz').isLocal,
          isTrue,
          reason: 'bookUrl 前缀是正文位置的直接证据：$s',
        );
      }
    });
  });

  // -------------------------------------------------------------------
  // 端到端：真落盘 → 真读回
  // -------------------------------------------------------------------
  group('importParsed(sourceUrl: web) 入库后能读回正文', () {
    late Directory dir;
    late AppState app;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('moyue_txt_roundtrip_');
      app = AppState();
      await app.init(dir);
      await app.prepareLocalBooks();
    });

    tearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    test('书在书架上，readChapterRaw 读回的正文等于写进去的内容', () async {
      const body1 = '第一章正文内容，这里是用来验证读回路径的一整段文字。';
      const body2 = '第二章正文内容，第二段也必须有。';

      final book = await app.importParsed(
        title: '网页下载的测试书',
        author: '某作者',
        intro: '',
        chapterNames: const ['第一章 开端', '第二章 承接'],
        chapterBodies: const [body1, body2],
        sourceUrl: 'web',
        sourceName: '网页下载',
      );

      // 1) 判据：正文在设备上
      expect(book.isLocal, isTrue, reason: '这是本次 bug 的直接断言');
      expect(book.bookUrl.startsWith('local://'), isTrue);

      // 2) 书确实在书架上（importParsed 的提交语义）
      final item = app.find(book);
      expect(item, isNotNull, reason: '入库了就必须在书架上，否则用户看不到');
      expect(item!.chapters.length, 2);

      // 3) 正文真的读得回来 —— 以前这里会走远端分支，返回空/报错
      final raw0 = await app.readChapterRaw(item, 0);
      expect(raw0, isNotNull);
      expect(raw0!.trim(), body1);

      final lines1 = await app.readLocalChapter(
        AppState.localKeyOf(book.bookUrl),
        1,
      );
      expect(lines1.join('\n').trim(), body2);

      // 4) 「已下载」的判定也要跟着对（导出/进度条靠它）
      final cached = await app.cachedIndexSet(item);
      expect(cached, containsAll(<int>[0, 1]));
    });
  });
}