// 「逐章核对 → 不合适就回详情页定位 → 再核对」这条链的离线契约测试。
//
// 全部离线：假 HTML + 纯函数（`extractArticle` / `readToc` / `looksLikeIndexPage`
// / `looksLikeChapterIndex` / `verifyChapter` / `pickChapterUrl`），不发任何请求。
//
// 复现的正是用户实测的故障：页脚「下一章」跨卷时指向**下一卷的索引页**，
// 那一页没有正文 —— 旧代码却因为「≥60 字」把它当成功写进书里。

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/article_extractor.dart';
import 'package:moyue_reader/assistant/search/chapter_verify.dart';
import 'package:moyue_reader/assistant/search/toc_reader.dart';

/// 一页正常正文：12 段，每段 60 字左右（**每段内容必须不同**，抽取器会把完全
/// 重复的段落当水印剃掉）。
String chapterHtml(String title) {
  final paras = [
    for (var i = 0; i < 12; i++)
      '<p>第$i段：${List.filled(6, '他抬头看了看窗外，天已经黑了，可他还是没有要走的意思。').join()}</p>',
  ].join();
  return '''
<html><head><title>$title - 某某小说网</title></head><body>
<div class="bookname"><h1>$title</h1></div>
<div id="content">$paras</div>
<div class="bottem">
  <a href="/book/123/index.html">目录</a>
  <a href="/book/123/2.html">下一章</a>
</div>
</body></html>''';
}

/// 一页「下一卷索引」：几十条章节链接，没有任何正文段落。
String indexPageHtml() {
  final links = [
    for (var i = 1; i <= 30; i++) '<dd><a href="/book/123/${i + 200}.html">第 ${i + 200} 章 假面$i</a></dd>',
  ].join();
  return '''
<html><head><title>第二卷 章节列表</title></head><body>
<h1>第二卷 假面</h1>
<div id="list"><dl>$links</dl></div>
<div class="bottem"><a href="/book/123/${231}.html">下一章</a></div>
</body></html>''';
}

/// 详情页 / 完整目录：章节按序号排，`/book/123/<n>.html`。
String detailHtml() {
  final links = [
    for (var i = 1; i <= 40; i++) '<dd><a href="/book/123/${i + 199}.html">第 ${i + 199} 章 标题$i</a></dd>',
  ].join();
  return '''
<html><head><title>《测试书》最新章节列表</title></head><body>
<div id="list"><dl>$links</dl></div>
</body></html>''';
}

void main() {
  group('正常章：抽出来 → 核对合格', () {
    test('12 段正文 → verifyChapter 合格，字数 ≥ 800', () {
      final art = extractArticle(chapterHtml('第 200 章 假面'), titleHint: '第 200 章 假面');
      expect(art.ok, isTrue);
      final v = verifyChapter(art.text, titleHint: '第 200 章 假面');
      expect(v.ok, isTrue, reason: v.reason);
      expect(v.chars, greaterThanOrEqualTo(800));
    });
  });

  group('跨卷索引页：识别 → 判不合格 → 回详情页定位', () {
    test('looksLikeIndexPage 认得出「几十条章节链接」的索引页', () {
      expect(looksLikeIndexPage(indexPageHtml()), isTrue);
    });

    test('正常正文页不会被误判成索引页', () {
      expect(looksLikeIndexPage(chapterHtml('第 200 章')), isFalse);
    });

    test('索引页抽出来的正文：verifyChapter 判不合格', () {
      final art = extractArticle(indexPageHtml(), titleHint: '第 200 章');
      final v = verifyChapter(art.text, titleHint: '第 200 章');
      expect(v.ok, isFalse, reason: '索引页不该被判成完整的一章');
    });

    test('索引页里只有卷名被抽出来（不足 60 字）也判不合格', () {
      // 真站反例：索引页的正文区里没有被抽取器认可的段落，只捞到一个「第二卷 假面」。
      // 抽取器自己判 `ok=false`，核对这一关同样过不去 —— 两条路都指向「补抓」。
      final art = extractArticle(indexPageHtml(), titleHint: '第 200 章');
      expect(art.ok, isFalse);
      expect(verifyChapter(art.text).ok, isFalse);
    });

    test('「成片第N章条目」当正文抽出来时，looksLikeChapterIndex 也认得出', () {
      // 有的站的索引页条目会被抽取器捞进正文容器（几十条短行）。
      final lines = [for (var i = 1; i <= 12; i++) '第 $i 章 假面$i'].join('\n\n');
      expect(looksLikeChapterIndex(lines), isTrue);
      expect(verifyChapter(lines).ok, isFalse);
    });

    test('回详情页按章序号重新定位：拿到的是章节页、不是索引页', () {
      final entries = readToc(detailHtml(), baseUrl: 'http://x.com/book/123/index.html');
      expect(entries.length, 40);
      final picked = pickChapterUrl(
        [for (final e in entries) TocPick(e.title, e.url)],
        index: 0,
        titleHint: '第 200 章 标题1',
      );
      expect(picked, isNotNull);
      expect(picked, contains('200.html'));
      expect(picked, isNot(contains('index')));
    });

    test('整条链：索引页不合格 → 重定位后的地址抓正文 → 合格', () {
      // ① 目录里第 1 条（index 0）指向的是**索引页**（旧代码在这里就骗过了）。
      final badArt = extractArticle(indexPageHtml(), titleHint: '第 200 章');
      expect(verifyChapter(badArt.text).ok, isFalse);
      // ② 回详情页重新读目录，按序号取到真正的正文地址。
      final entries = readToc(detailHtml(), baseUrl: 'http://x.com/book/123/index.html');
      final url = pickChapterUrl(
        [for (final e in entries) TocPick(e.title, e.url)],
        index: 0,
        titleHint: '第 200 章 标题1',
      );
      expect(url, 'http://x.com/book/123/200.html');
      // ③ 那个地址上取到的正文能过核对。
      final good = extractArticle(chapterHtml('第 200 章 假面'), titleHint: '第 200 章 假面');
      final v = verifyChapter(good.text, titleHint: '第 200 章 假面');
      expect(v.ok, isTrue, reason: v.reason);
      expect(v.chars, greaterThan(900));
    });

    test('详情页目录里找不到这一章 → null（判失败，不硬塞索引页）', () {
      final entries = readToc(detailHtml(), baseUrl: 'http://x.com/book/123/index.html');
      final picked = pickChapterUrl(
        [for (final e in entries) TocPick(e.title, e.url)],
        index: 99,
        titleHint: '第 999 章 不存在',
      );
      expect(picked, isNull);
    });
  });
}