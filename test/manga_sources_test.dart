/// 站点混淆表达式求值 + 自定义图源规则解析的离线回归。
///
/// 腾讯动漫每次请求都会随机换 nonce 里的 JS 写法，这里把实测见过的
/// 全部列出来，避免以后改回「硬编码几个字符串」又立刻失效。
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/manga/sources/js_expr.dart';
import 'package:moyue_reader/manga/sources/qq_comic_source.dart'
    show extractNonces;
import 'package:moyue_reader/manga/sources/rule_comic_source.dart';

void main() {
  group('JsExpr：站点实测过的混淆表达式', () {
    test('早期固定算式', () {
      expect(JsExpr('5-1+1').eval(), 5);
      expect(JsExpr('9 * 0').eval(), 0);
      expect(JsExpr('!!1*5').eval(), 5);
      expect(JsExpr('parseInt(7/3)').eval(), 2);
      expect(JsExpr("'123'.substring(2)").eval(), '3');
      expect(JsExpr('1 - !!document.children').eval(), 0);
    });

    test('2026-11 新出现的一批', () {
      expect(JsExpr("'1'.charCodeAt() - 45").eval(), 4);
      expect(JsExpr("!!document.getElementsByTagName('html')").eval(), 1);
      expect(JsExpr('!!1+!1+!!2+!!2+1').eval(), 4);
      expect(JsExpr('0<=3?2:1').eval(), 2);
      expect(JsExpr('2+3').eval(), 5);
      expect(JsExpr('!!1').eval(), 1);
      expect(JsExpr('4 * 1 / 4').eval(), 1);
    });

    test('小数、Math.*、~~', () {
      expect(JsExpr('Math.round(.5) + ~~1.5').eval(), 2);
      expect(JsExpr('Math.floor(2.9)').eval(), 2);
      expect(JsExpr('Math.ceil(2.1)').eval(), 3);
      expect(JsExpr('Math.max(3, 7, 2)').eval(), 7);
      expect(JsExpr('~~1.9').eval(), 1);
    });

    test('JS 字符串拼接与布尔语义', () {
      expect(JsExpr("'a' + 1 + 2").eval(), 'a12');
      expect(JsExpr('1 + 2').eval(), 3);
      expect(JsExpr('!0').eval(), 1);
      expect(JsExpr('!!0').eval(), 0);
      expect(JsExpr("'abc'.length").eval(), 3);
      expect(JsExpr('1 < 2 ? 10 : 20').eval(), 10);
      expect(JsExpr('1 > 2 ? 10 : 20').eval(), 20);
    });
  });

  group('QQ 图源 nonce 提取', () {
    test('能把随机 eval 表达式拼成完整 nonce', () {
      const html = '''
        <script>
        window["no" + "nce"] = '' + 'aaaa1111bbbb2222cccc3333dddd';
        window["non"+"ce"] = "9a72" + (+eval("0<=3?2:1")).toString()
          + "4ba1" + (+eval("'1'.charCodeAt() - 45")).toString()
          + "7d" + (+eval("Math.round(.5) + ~~1.5")).toString() + "e91c";
        </script>''';
      final list = extractNonces(html);
      expect(list, contains('9a7224ba147d2e91c'));
      // 后出现的真 nonce 优先，干扰项排后面
      expect(list.first, '9a7224ba147d2e91c');
    });
  });

  group('自定义 JSON 图源规则', () {
    const ruleJson = <String, dynamic>{
      'id': 'demo',
      'name': '示例图源',
      'baseUrl': 'https://example.com',
      'searchUrl': 'https://example.com/search?kw={keyword}',
      'searchItem': '.book-item',
      'searchTitle': '.title',
      'searchCover': 'img@data-src|src',
      'searchLink': 'a@href',
      'detailIntro': '.intro',
      'detailAuthor': '.author',
      'detailCover': 'img.cover@src',
      'chapterItem': '.chapter-list a',
      'pageImage': '#viewer img@data-src|src',
    };

    test('规则字段与合法性', () {
      final r = MangaSourceRule.fromJson(ruleJson);
      expect(r.valid, isTrue);
      expect(r.toJson()['id'], 'demo');
      expect(MangaSourceRule.fromJson(<String, dynamic>{'id': 'x'}).valid,
          isFalse);
    });

    test('搜索结果解析（属性回退 + 绝对地址）', () {
      final r = MangaSourceRule.fromJson(ruleJson);
      const html = '''
        <div class="book-item">
          <a href="/comic/12"><span class="title">测试漫画</span></a>
          <img data-original="x" data-src="//cdn.example.com/a.jpg">
        </div>
        <div class="book-item">
          <a href="https://example.com/comic/13"><span class="title">第二部</span></a>
          <img src="/cover/b.jpg">
        </div>''';
      final list = parseSearchHtml(html, r);
      expect(list.length, 2);
      expect(list[0].title, '测试漫画');
      expect(list[0].url, 'https://example.com/comic/12');
      expect(list[0].cover, 'https://cdn.example.com/a.jpg');
      expect(list[1].cover, 'https://example.com/cover/b.jpg');
      expect(list[0].sourceId, 'demo');
    });

    test('详情与虚拟章节地址', () {
      final r = MangaSourceRule.fromJson(ruleJson);
      const html = '''
        <img class="cover" src="/c.jpg">
        <div class="intro">这是<b>简介</b></div><div class="author">作者甲</div>
        <div class="chapter-list">
          <a href="/read/1.html">第1话</a><a href="/read/2.html">第2话</a>
        </div>''';
      final brief = parseSearchHtml(
        '<div class="book-item"><a href="/comic/12">'
        '<span class="title">测试漫画</span></a><img src="/a.jpg"></div>',
        r,
      ).first;
      final d = parseDetailHtml(html, r, brief);
      expect(d.intro, '这是简介');
      expect(d.author, '作者甲');
      expect(d.chapters.length, 2);
      expect(d.chapters.first.name, '第1话');
      // 虚拟地址必须是 4 段，cid 不能把冒号带进来
      expect(d.chapters.first.url.split(':').length, 4);
      expect(decodeLink(d.chapters.first.id), 'https://example.com/read/1.html');
    });

    test('章节图片解析与去重', () {
      final r = MangaSourceRule.fromJson(ruleJson);
      const html = '''
        <div id="viewer">
          <img data-src="/p/1.jpg" width="800" height="1200">
          <img data-src="/p/2.jpg">
          <img data-src="/p/1.jpg">
        </div>''';
      final pages = parsePageHtml(html, r, 'https://example.com/read/1.html');
      expect(pages.length, 2);
      expect(pages.first.url, 'https://example.com/p/1.jpg');
      expect(pages.first.width, 800);
    });

    test('链接编解码不破坏虚拟地址', () {
      const link = 'https://example.com/a/b?x=1&y=2#frag';
      final id = encodeLink(link);
      expect(id.contains(':'), isFalse);
      expect(decodeLink(id), link);
    });
  });
}
