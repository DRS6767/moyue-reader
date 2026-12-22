/// 跨书链接过滤的单测：「点不进去详情页的站点，不要顺着它去探索推荐页」。
///
/// 【用户原话】「站点，还在但目录一条也没抓到，反正点不进去详情页的就不要
/// 进去探索推荐页了，就是 sf 的不要进去推荐页」。
///
/// 这里的判据（[BookUrlScope]）就是那段话的代码化：
///   1. 只认「这本书自己的」host（含同一本书的镜像域）；
///   2. 只认从这本书的目录页 / 章节页学到的路径形状；
///   3. 路径里「[书 ID 词]/[数字]」的同一个词，后面写了**别的**数 → 别的书。
///
/// 被测的是纯函数，不联网、不碰界面 —— 所以能离线跑。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:moyue_reader/assistant/search/toc_reader.dart';
import 'package:moyue_reader/assistant/tools/book_url_scope.dart';

TocEntry _e(String title, String url) => TocEntry(title: title, url: url);

void main() {
  group('BookUrlScope · 这本书自己的页面', () {
    // 真站形态（SF / 菠萝包）：目录 `/i/730611/`，章节 `/c/<章ID>/` —— 章 ID
    // 每章都不同，但都在同一个站、同一个 `c/#/` 形状里。
    const tocUrl = 'https://m.sfacg.com/i/730611/';
    final chapters = [
      _e('序章~撞大运的倒霉蛋', 'https://m.sfacg.com/c/8857908/'),
      _e('1~德行？血脉觉醒？？', 'https://m.sfacg.com/c/8859699/'),
      _e('2~本少爷有洁癖！', 'https://m.sfacg.com/c/8859781/'),
      _e('3~术魂契合度', 'https://m.sfacg.com/c/8861442/'),
      _e('4~昉晖女神', 'https://m.sfacg.com/c/8861516/'),
    ];

    test('自己书的章节 / 目录 / 详情 全部放行', () {
      final scope = BookUrlScope.forBook(
        tocUrl: tocUrl,
        chapterUrls: [for (final e in chapters) e.url],
      );
      for (final e in chapters) {
        expect(scope.accepts(e.url), isTrue, reason: '自己的章节被拦了：${e.url}');
      }
      // 详情页 `/b/730611/` —— 同一本书，同一个 host。
      expect(scope.accepts('https://m.sfacg.com/b/730611/'), isTrue);
      // 目录页本身。
      expect(scope.accepts(tocUrl), isTrue);
      // 同一本书的镜像域（book.sfacg.com ↔ m.sfacg.com）算同一本。
      expect(scope.accepts('https://book.sfacg.com/Novel/730611/'), isTrue);
    });

    test('指向别的书的链接全部拦下（推荐位 / 别书简介 / 广告）', () {
      final scope = BookUrlScope.forBook(
        tocUrl: tocUrl,
        chapterUrls: [for (final e in chapters) e.url],
      );
      // 详情页侧栏的「同类好书」实测：全是 `/b/<别的书id>/`。
      for (final u in [
        'https://m.sfacg.com/b/666497/',
        'https://m.sfacg.com/b/786074/',
        'https://m.sfacg.com/b/783833/',
      ]) {
        expect(scope.accepts(u), isFalse, reason: '别书详情页没拦住：$u');
      }
      // 别的书的章节目录（书 ID 变了）。
      expect(scope.accepts('https://m.sfacg.com/i/999999/'), isFalse);
      // 外站（不是这本书的 host）。
      expect(scope.accepts('https://www.qidian.com/book/123456/'), isFalse);
    });

    test('SF 卷目录：765 章里每一章的地址都被认成本书（真站反例）', () {
      // 真站反例：SF 的目录是 6 个 `ul.mulu_list`，章节地址 `/c/<章ID>/` 每章
      // 都不同 —— 通用「同目录才算同一本书」的判据会丢掉整卷（实测 765 只剩 648，
      // 第四卷、第六卷全没了）。这里证明 bookUrlScope 不会犯这个错。
      final all = [
        for (var i = 0; i < 765; i++)
          _e('第 $i 章', 'https://m.sfacg.com/c/${8857908 + i * 13}/'),
      ];
      final scope = BookUrlScope.forBook(
        tocUrl: tocUrl,
        chapterUrls: [for (final e in all) e.url],
      );
      final accepted = all.where((e) => scope.accepts(e.url)).length;
      expect(accepted, all.length, reason: '整卷章节被当成噪声丢了');
    });
  });

  group('OffBookGuard · skippedOffBook 计数', () {
    test('跨书链接被丢弃并计数，自己的链接不计数', () {
      final scope = BookUrlScope.forBook(
        tocUrl: 'https://m.sfacg.com/i/730611/',
        chapterUrls: [
          'https://m.sfacg.com/c/8857908/',
          'https://m.sfacg.com/c/8859699/',
          'https://m.sfacg.com/c/8859781/',
        ],
      );
      final guard = OffBookGuard(scope);
      expect(guard.allows('https://m.sfacg.com/c/8857908/'), isTrue);
      expect(guard.skipped, 0);

      // 塞进来的跨书链接：全是别书的详情页 / 别的书目录。
      final offBook = [
        'https://m.sfacg.com/b/666497/',
        'https://m.sfacg.com/b/786074/',
        'https://m.sfacg.com/b/783833/',
        'https://m.sfacg.com/i/999999/',
        'https://www.qidian.com/book/123456/',
      ];
      for (final u in offBook) {
        expect(guard.allows(u), isFalse, reason: '跨书链接没被丢弃：$u');
      }
      expect(guard.skipped, offBook.length, reason: 'skippedOffBook 计数不对');
      // 样例最多留 3 条（报给用户看就够）。
      expect(guard.samples.length, 3);

      // 再放行一条自己的，计数不该动。
      expect(guard.allows('https://m.sfacg.com/c/8859699/'), isTrue);
      expect(guard.skipped, offBook.length);
    });

    test('章节表里混入跨书 URL：过滤后只剩这本书的章', () {
      // 用户的原话：「反正点不进去详情页的就不要进去探索推荐页了」。
      // 复刻一次「目录里塞了几条指向别的书的 URL」，跑过滤逻辑。
      final toc = <TocEntry>[
        _e('序章~撞大运的倒霉蛋', 'https://m.sfacg.com/c/8857908/'),
        _e('1~德行？血脉觉醒？？', 'https://m.sfacg.com/c/8859699/'),
        _e('推荐：某本好书', 'https://m.sfacg.com/b/666497/'),
        _e('2~本少爷有洁癖！', 'https://m.sfacg.com/c/8859781/'),
        _e('猜你喜欢', 'https://m.sfacg.com/i/999999/'),
        _e('3~术魂契合度', 'https://m.sfacg.com/c/8861442/'),
        _e('广告位', 'https://www.qidian.com/book/123456/'),
      ];
      final scope = BookUrlScope.forBook(
        tocUrl: 'https://m.sfacg.com/i/730611/',
        chapterUrls: [
          'https://m.sfacg.com/c/8857908/',
          'https://m.sfacg.com/c/8859699/',
          'https://m.sfacg.com/c/8859781/',
          'https://m.sfacg.com/c/8861442/',
        ],
      );
      final guard = OffBookGuard(scope);
      final kept = [for (final e in toc) if (guard.allows(e.url)) e];

      expect([for (final e in kept) e.title], [
        '序章~撞大运的倒霉蛋',
        '1~德行？血脉觉醒？？',
        '2~本少爷有洁癖！',
        '3~术魂契合度',
      ]);
      expect(guard.skipped, 3, reason: '3 条跨书链接应被丢弃');
    });
  });

  group('SF 目录解析 · 站方给的卷结构', () {
    test('div.mulu + ul.mulu_list 里的章节全部收下（不丢卷）', () {
      // 迷你复刻真站 DOM：3 卷，每卷 2 章，章节地址 `/c/<章ID>/` 各不相同。
      const html = '''
<html><body>
<div class="mulu">第一卷</div>
<div class="Content_Frame"><ul class="mulu_list">
<a href="/c/8857908/"><li>序章~撞大运的倒霉蛋</li></a>
<a href="/c/8859699/"><li>1~德行？血脉觉醒？？</li></a>
</ul></div>
<div class="mulu">第二卷</div>
<div class="Content_Frame"><ul class="mulu_list">
<a href="/c/9274483/"><li>序章</li></a>
<a href="/c/9274484/"><li>1~闹别扭的诗蔻黛尔</li></a>
</ul></div>
<div class="mulu">第三卷</div>
<div class="Content_Frame"><ul class="mulu_list">
<a href="/c/9546119/"><li>序章（4600字）</li></a>
<a href="/c/9547763/"><li>1~修罗场？！</li></a>
</ul></div>
</body></html>
''';
      final entries = sfTocEntries(html, baseUrl: 'https://m.sfacg.com/i/730611/');
      expect(entries.length, 6, reason: '有卷被整卷丢掉了');
      expect(entries.first.title, '序章~撞大运的倒霉蛋');
      expect(entries.last.title, '1~修罗场？！');
      expect(entries[2].title, '序章', reason: '第二卷的章节没接上');
    });
  });
}