/// 文库解析器的离线单测。
///
/// 为什么必须离线测：wenku8 在国内部分网络下完全连不上（本次开发环境的
/// 所有镜像域名都在 TCP 层超时），无法做真实请求。这些用例用**按站点真实结构
/// 手工构造的 HTML** 验证解析逻辑，保证站点可访问时能正确工作。
///
/// 如果站点改版，先改 `lib/wenku/wenku_rules.dart` 里的正则，再回来跑这组用例。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/wenku/wenku_binder.dart';
import 'package:moyue_reader/wenku/wenku_parser.dart';
import 'package:moyue_reader/wenku/wenku_session.dart';

// ---------------------------------------------------------------------- //
// 样本：结构与站点实际输出一致（含站点特有的坑）
// ---------------------------------------------------------------------- //

/// 搜索结果页：结果装在 caption 之后的同一张表里，
/// 另外故意在表外放一个侧边栏链接，验证不会把推荐位算进结果。
const _searchHtml = '''
<html><body>
<div class="sidebar"><a href="book/999.htm">侧边栏推荐</a></div>
<table width="100%" border="0" cellspacing="0">
<caption>轻小说搜索结果</caption>
<tr>
<td width="80"><a href="book/1234.htm"><img src="/image/1/1234/1234s.jpg" border="0"></a></td>
<td><a href="book/1234.htm">刀剑神域</a></td>
</tr>
<tr>
<td width="80"><a href="book/5678.htm"><img src="http://img.wenku8.com/image/1/5678/5678s.jpg" border="0"></a></td>
<td><a href="book/5678.htm">关于我转生变成史莱姆这档事</a></td>
</tr>
<tr><td><a href="book/1234.htm">我要阅读</a></td></tr>
</table>
</body></html>
''';

/// 详情页：书名在 <title> 里带站点后缀；信息是「标签：值」形式的单元格
const _detailHtml = '''
<html><head><title>刀剑神域 - 轻小说文库</title></head><body>
<table><tr>
<td class="hottext">文库分类：</td><td>电击文库</td>
<td class="hottext">小说作者：</td><td>川原砾</td>
</tr><tr>
<td class="hottext">文章状态：</td><td>已完成</td>
<td class="hottext">最后更新：</td><td>2024-05-01</td>
</tr><tr>
<td class="hottext">全文长度：</td><td>1234567字</td>
</tr></table>
<img src="http://img.wenku8.com/image/1/1234/1234s.jpg" border="0">
<span class="hottext">内容简介：</span><br /><span id="content">
第一段简介。<br /><br />第二段简介。
</span>
<b>作品Tags：</b><a href="tags.php?t=穿越">穿越</a> <a href="tags.php?t=战斗">战斗</a><br />
<a href="/novel/99/1234/index.htm">点击阅读</a>
</body></html>
''';

/// 目录页：卷标题 vcss、章节 ccss
const _tocHtml = '''
<html><body>
<table>
<tr><td class="vcss">第一卷 艾恩葛朗特</td></tr>
<tr><td class="ccss"><a href="/novel/99/1234/1001.htm">第一章 起始之日</a></td></tr>
<tr><td class="ccss"><a href="/novel/99/1234/1002.htm">第二章 攻略会议</a></td></tr>
<tr><td class="vcss">第二卷 幽灵子弹</td></tr>
<tr><td class="ccss"><a href="/novel/99/1234/2001.htm">第一章 枪与钢</a></td></tr>
</table>
</body></html>
''';

/// 章节页：正文在 <div id="content"> 里，前面有水印 ul，
/// 中间有插图 div（嵌套 div，用来验证不会截断），结尾有 footlink
const _chapterHtml = '''
<html><body>
<div id="title">第一章 起始之日</div>
<div id="content">
<ul id="contentdp"><li>轻小说文库 www.wenku8.com</li></ul>
第一段正文。<br /><br />
第二段正文，包含\u3000全角空格。
<div class="divimage"><img src="http://img.wenku8.com/image/1/1234/1234_1.jpg" border="0"></div>
第三段正文。</p>
</div>
<div id="footlink"><a href="index.htm">返回目录</a></div>
</body></html>
''';

const _shelfHtml = '''
<html><body><table>
<tr><td><a href="readbookcase.php?aid=1&bid=1234">刀剑神域</a></td></tr>
<tr><td><a href="readbookcase.php?aid=1&bid=1234&cid=2001">第一章 枪与钢</a></td></tr>
<tr><td><a href="readbookcase.php?aid=1&amp;bid=5678">史莱姆</a></td></tr>
</table></body></html>
''';

void main() {
  group('搜索结果', () {
    test('只取结果表内的书，忽略侧边栏与「我要阅读」', () {
      final list = WenkuParser.parseSearchResults(_searchHtml);
      expect(list.length, 2);
      expect(list[0].id, 1234);
      expect(list[0].name, '刀剑神域');
      expect(list[1].name, '关于我转生变成史莱姆这档事');
      // 侧边栏的 999 不能出现
      expect(list.any((b) => b.id == 999), isFalse);
    });

    test('封面相对路径补成 img 域名，http 升级为 https', () {
      final list = WenkuParser.parseSearchResults(_searchHtml);
      expect(list[0].cover, 'https://img.wenku8.com/image/1/1234/1234s.jpg');
      expect(list[1].cover, 'https://img.wenku8.com/image/1/5678/5678s.jpg');
    });

    test('没有结果表时退化为整页取链接（精确命中会 302 到列表/详情页）', () {
      const html = '<a href="/book/4321.htm" title="完整书名">截断的书…</a>';
      final list = WenkuParser.parseSearchResults(html);
      expect(list.single.id, 4321);
      // 书名优先取 title 属性，因为链接文本可能被截断
      expect(list.single.name, '完整书名');
    });
  });

  group('详情页', () {
    test('书名去掉站点后缀，作者/状态/字数都取到', () {
      final b = WenkuParser.parseBookInfo(_detailHtml, 1234);
      expect(b.name, '刀剑神域');
      expect(b.author, '川原砾');
      expect(b.category, '电击文库');
      expect(b.status, '已完成');
      expect(b.wordCount, '1234567字');
      expect(b.lastUpdate, '2024-05-01');
    });

    test('简介按 br 分段并去掉空行', () {
      final b = WenkuParser.parseBookInfo(_detailHtml, 1234);
      expect(b.intro, contains('第一段简介'));
      expect(b.intro, contains('第二段简介'));
      expect(b.intro.contains('\n\n'), isFalse);
    });

    test('从目录链接反推 groupId（与 bookId 不同）', () {
      final b = WenkuParser.parseBookInfo(_detailHtml, 1234);
      expect(b.groupId, 99);
    });

    test('Tags 剥掉 a 标签后按空白拆分', () {
      final b = WenkuParser.parseBookInfo(_detailHtml, 1234);
      expect(b.tags, containsAll(['穿越', '战斗']));
    });

    test('封面 http 升级 https', () {
      final b = WenkuParser.parseBookInfo(_detailHtml, 1234);
      expect(b.cover, 'https://img.wenku8.com/image/1/1234/1234s.jpg');
    });
  });

  group('目录', () {
    test('按卷分组，章节 id 从 href 提取', () {
      final vols = WenkuParser.parseToc(_tocHtml);
      expect(vols.length, 2);
      expect(vols[0].name, '第一卷 艾恩葛朗特');
      expect(vols[0].chapters.length, 2);
      expect(vols[0].chapters[0].id, 1001);
      expect(vols[0].chapters[0].name, '第一章 起始之日');
      expect(vols[0].chapters[0].volume, '第一卷 艾恩葛朗特');
      expect(vols[1].chapters.single.id, 2001);
    });

    test('摊平后顺序正确', () {
      final flat = WenkuParser.flattenToc(WenkuParser.parseToc(_tocHtml));
      expect(flat.map((c) => c.id).toList(), [1001, 1002, 2001]);
    });

    test('无分卷标记时全部落在空卷名的一组里', () {
      const html =
          '<td class="ccss"><a href="/novel/1/2/3.htm">只有一章</a></td>';
      final vols = WenkuParser.parseToc(html);
      expect(vols.single.chapters.single.id, 3);
      expect(vols.single.name, '');
    });
  });

  group('章节正文', () {
    test('去掉水印、br 转换行、嵌套 div 不会截断正文', () {
      final c = WenkuParser.parseChapter(_chapterHtml);
      expect(c.title, '第一章 起始之日');
      expect(c.text, contains('第一段正文'));
      // 关键：插图 div 之后的正文必须还在（用 indexOf 定位才不会丢）
      expect(c.text, contains('第三段正文'));
      expect(c.text.contains('轻小说文库'), isFalse);
      expect(c.text.contains('<'), isFalse);
    });

    test('全角空格转换为两个半角空格', () {
      final c = WenkuParser.parseChapter(_chapterHtml);
      expect(c.text.contains('\u3000'), isFalse);
      expect(c.text, contains('全角空格'));
    });

    test('插图地址被提取且升级为 https', () {
      final c = WenkuParser.parseChapter(_chapterHtml);
      expect(c.images.length, 1);
      expect(c.images.first, 'https://img.wenku8.com/image/1/1234/1234_1.jpg');
    });

    test('插图在正文里的位置被保留成 image:// 占位行', () {
      final c = WenkuParser.parseChapter(_chapterHtml);
      final lines = c.text.split('\n');
      // 占位行必须落在「第二段」和「第三段」中间 —— 这就是以前丢掉的
      // 信息：图在哪一段之后。位置错了图就会跑到章末去。
      final at = lines.indexWhere((l) => l.startsWith('image://img:'));
      final second = lines.indexWhere((l) => l.contains('第二段'));
      final third = lines.indexWhere((l) => l.contains('第三段'));
      expect(at, greaterThan(second));
      expect(at, lessThan(third));
      expect(lines[at], 'image://img:0');
    });

    test('多张插图按出现顺序编号，单引号与 data-src 也认', () {
      const html = '''
<div id="title">第三章 图集</div>
<div id="content">
开头。<br />
<img src='/image/1/9/a.jpg' />
中间。<br />
<img data-src="//img.wenku8.com/image/1/9/b.jpg" />
结尾。
</div>
<div id="footlink"></div>''';
      final c = WenkuParser.parseChapter(html);
      expect(c.images, [
        'https://img.wenku8.com/image/1/9/a.jpg',
        'https://img.wenku8.com/image/1/9/b.jpg',
      ]);
      final marks = c.text
          .split('\n')
          .where((l) => l.startsWith('image://'))
          .toList();
      expect(marks, ['image://img:0', 'image://img:1']);
    });

    test('data: 内联图不当作插图（没有可下载的地址）', () {
      const html = '''
<div id="content">文字<img src="data:image/gif;base64,R0lGOD" />更多文字</div>''';
      final c = WenkuParser.parseChapter(html);
      expect(c.images, isEmpty);
      expect(c.text.contains('image://'), isFalse);
      expect(c.text, contains('文字'));
    });

    test('图片行两侧的多余空行被收掉', () {
      const html = '''
<div id="content">
甲<br /><br /><br />
<div class="divimage"><img src="http://img.wenku8.com/image/1/9/c.jpg" /></div>
<br /><br />
乙
</div>''';
      final c = WenkuParser.parseChapter(html);
      final lines = c.text.split('\n');
      final at = lines.indexWhere((l) => l.startsWith('image://'));
      expect(lines[at - 1], '甲');
      expect(lines[at + 1], '乙');
    });

    test('没有 content 容器时返回空正文而不是抛异常', () {
      final c = WenkuParser.parseChapter('<html><body>无正文</body></html>');
      expect(c.text, isEmpty);
    });
  });

  group('在线书架', () {
    test('同一本书的「书名」与「最新章节」合并成一条', () {
      final list = WenkuParser.parseShelf(_shelfHtml);
      expect(list.length, 2, reason: 'bid=1234 出现两次应合并');
      final first = list.firstWhere((e) => e.bid == 1234);
      expect(first.name, '刀剑神域');
      expect(first.latestChapter, '第一章 枪与钢');
    });

    test('href 里的 &amp; 会被反转义，否则整页书架解析为空', () {
      final list = WenkuParser.parseShelf(_shelfHtml);
      expect(list.any((e) => e.bid == 5678), isTrue);
    });
  });

  group('GBK 表单编码', () {
    test('中文按 GBK 百分号编码，不是 UTF-8', () {
      final s = gbkFormEncode({'username': 'abc', 'password': '中文'});
      expect(s, startsWith('username=abc&password='));
      // GBK 的「中」是 D6 D0
      expect(s.toUpperCase(), contains('%D6%D0'));
      // UTF-8 的「中」是 E4 B8 AD，不应出现
      expect(s.toUpperCase().contains('%E4%B8%AD'), isFalse);
    });

    test('ASCII 保持原样', () {
      expect(gbkFormEncode({'a': 'x1'}), 'a=x1');
    });
  });

  group('书架绑定', () {
    test('文库书转成书架条目时带上 wenku 源与三段式章节地址', () {
      final b = WenkuParser.parseBookInfo(_detailHtml, 1234);
      final chapters = WenkuParser.flattenToc(
        WenkuParser.parseToc(_tocHtml),
      );
      final bound = WenkuBinder.toShelf(b, chapters);
      expect(bound.book.sourceUrl, 'wenku');
      expect(bound.book.name, '刀剑神域');
      expect(bound.chapters.length, 3);
      expect(bound.chapters.first.url, 'wenku:1234:99:1001');
      expect(WenkuBinder.isWenku(bound.book), isTrue);
    });

    test('章节地址可反解出 bid/gid/cid', () {
      final ref = WenkuBinder.parseChapterUrl('wenku:1234:99:1001');
      expect(ref!.bookId, 1234);
      expect(ref.groupId, 99);
      expect(ref.chapterId, 1001);
    });

    test('非法地址返回 null 而不是抛异常', () {
      expect(WenkuBinder.parseChapterUrl('local://0'), isNull);
      expect(WenkuBinder.parseChapterUrl('wenku:1:2'), isNull);
      expect(WenkuBinder.parseChapterUrl('wenku:a:b:c'), isNull);
    });

    test('groupId 缺失时仍能反查出 bookId（gid 走 id~/1000 兜底）', () {
      final b = WenkuParser.parseBookInfo('<title>无目录链接 - 文库</title>', 88);
      final bound = WenkuBinder.toShelf(b, const []);
      expect(bound.book.sourceUrl, 'wenku');
      expect(WenkuBinder.bookIdOf(bound.book), 88);
    });
  });
}
