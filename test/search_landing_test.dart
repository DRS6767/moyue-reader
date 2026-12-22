/// 「搜索命中就跳到书页」的兜底：131 个能搜到目标书的源里，115 个死在这一步
/// —— 单本命中时站方不回结果列表，直接 302 到那本书的详情页，`bookList`
/// 永远匹配不到东西，于是被当成「搜不到」。
library;

import 'package:flutter_test/flutter_test.dart';

import '../lib/data/models.dart';
import '../lib/data/net.dart';
import '../lib/data/source_repo.dart';

BookSource _src() => BookSource.fromJson({
      'bookSourceName': '测试源',
      'bookSourceUrl': 'https://a.com',
      'bookSourceType': 0,
      'searchUrl': 'https://a.com/modules/article/search.php?searchkey={{keyGBK}}',
    });

/// 杰奇系书页：h1 书名 + #info 里「作 者：X」+ #list 目录。
const String _bookPage = '''
<html><head><title>恶役少爷怎么可能会是圣女？_漢唐歸來_最新章节</title></head>
<body>
<div class="con_top"><a href="/">某站</a> &gt; <a href="/x/">玄幻</a> &gt; 恶役少爷</div>
<div id="info">
  <h1>恶役少爷怎么可能会是圣女？</h1>
  <p>作&nbsp;&nbsp;者：漢唐歸來</p>
  <p>状&nbsp;&nbsp;态：连载</p>
</div>
<div id="fmimg"><img src="/cover/8.jpg"></div>
<div id="intro">踌躇满志向暗恋多年的青梅竹马公主表白的文尼……</div>
<div id="list"><dl>
  <dd><a href="/0_8/1.html">序章~撞大运的倒霉蛋</a></dd>
  <dd><a href="/0_8/2.html">1~德行？血脉觉醒？？</a></dd>
  <dd><a href="/0_8/3.html">2~本少爷有洁癖！</a></dd>
</dl></div>
</body></html>
''';

void main() {
  test('跳转到书页 → 拼出一本书（书名取 h1，作者取 #info）', () async {
    final repo = SourceRepo();
    final book = await repo.landingBook(
      _src(),
      '恶役少爷',
      'https://a.com/modules/article/search.php?searchkey=%B6%F1',
      FetchResult(_bookPage, 'https://a.com/0_8/', 200),
    );
    expect(book, isNotNull);
    expect(book!.name, '恶役少爷怎么可能会是圣女？');
    expect(book.author, '漢唐歸來');
    expect(book.bookUrl, 'https://a.com/0_8/');
    expect(book.coverUrl, 'https://a.com/cover/8.jpg');
  });

  test('地址没变、页面也不是书页 → 老实返回 null（不硬凑）', () async {
    final repo = SourceRepo();
    final book = await repo.landingBook(
      _src(),
      '恶役少爷',
      'https://a.com/search?q=x',
      FetchResult(
        '<html><body><p>没有找到相关结果，换个关键词试试</p></body></html>',
        'https://a.com/search?q=x',
        200,
      ),
    );
    expect(book, isNull);
  });

  test('同地址就地渲染书页（有目录容器 + h1）→ 也认', () async {
    final repo = SourceRepo();
    final book = await repo.landingBook(
      _src(),
      '恶役少爷',
      'https://a.com/search.php?searchkey=x',
      FetchResult(_bookPage, 'https://a.com/search.php?searchkey=x', 200),
    );
    expect(book, isNotNull);
    expect(book!.name, '恶役少爷怎么可能会是圣女？');
  });

  test('搜不到被 302 回首页 → 不认（别把站点门脸当书）', () async {
    final repo = SourceRepo();
    final book = await repo.landingBook(
      _src(),
      '不存在的书名',
      'https://a.com/modules/article/search.php?searchkey=x',
      FetchResult(
        '<html><head><title>某小说网 - 免费小说阅读</title></head><body>'
        '<h1>某小说网</h1><p>作者专区</p><p>全部目录</p>'
        '<ul><li><a href="/x/1/">玄幻小说</a></li></ul></body></html>',
        'https://a.com/',
        200,
      ),
    );
    expect(book, isNull);
  });

  test('同地址但没有目录容器（只有「作者」两字）→ 不认，避免把结果页当书', () async {
    final repo = SourceRepo();
    final book = await repo.landingBook(
      _src(),
      '恶役少爷',
      'https://a.com/search.php?searchkey=x',
      FetchResult(
        '<html><body><h2>搜索结果</h2><p>作者：某某</p></body></html>',
        'https://a.com/search.php?searchkey=x',
        200,
      ),
    );
    expect(book, isNull);
  });
}
