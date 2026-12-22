import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/toc_reader.dart';

String _page(List<String> chapters, {String extra = ''}) {
  final items = [
    for (var i = 0; i < chapters.length; i++)
      '<dd><a href="/book/123/${1000 + i}.html">${chapters[i]}</a></dd>',
  ].join('\n');
  return '''
<html><head><title>《测试书》最新章节列表_笔趣阁</title></head>
<body>
<nav><a href="/">首页</a><a href="/top">排行榜</a></nav>
<div id="list"><dl>$items</dl></div>
<div class="tuijian"><a href="/book/999/1.html">推荐：《完全无关的书》</a></div>
$extra
</body></html>
''';
}

void main() {
  group('readToc 章节识别', () {
    test('`dl dd a` 目录按出现顺序全认出来', () {
      final names = [for (var i = 1; i <= 20; i++) '第 $i 章 标题$i'];
      final toc = readToc(_page(names), baseUrl: 'http://x.com/book/123/');
      expect(toc.length, 20);
      expect(toc.first.title, '第 1 章 标题1');
      expect(toc.last.title, '第 20 章 标题20');
      expect(toc.first.url, 'http://x.com/book/123/1000.html');
      // 顺序按页面出现顺序，不按 URL 字典序
      expect(toc.map((e) => e.index), List.generate(20, (i) => i));
    });

    test('同站但不同书籍目录的「推荐位」被排除', () {
      final names = [for (var i = 1; i <= 6; i++) '第 $i 章 内容'];
      final toc = readToc(_page(names), baseUrl: 'http://x.com/book/123/');
      expect(toc.any((e) => e.url.contains('/book/999/')), isFalse);
      expect(toc.length, 6);
    });

    test('跨站链接一律不收', () {
      final html = _page(['第1章 a', '第2章 b', '第3章 c']) +
          '<a href="http://other.com/book/1/2.html">第4章 外站</a>';
      final toc = readToc(html, baseUrl: 'http://x.com/book/123/');
      expect(toc.any((e) => e.url.contains('other.com')), isFalse);
    });

    test('指定 selector 只在该容器里找', () {
      final html = _page(['第1章 a', '第2章 b', '第3章 c'],
          extra: '<div class="other"><a href="/luan/1.html">第99章 假的</a></div>');
      final toc = readToc(html, baseUrl: 'http://x.com/book/123/', selector: '#list a');
      expect(toc.length, 3);
      expect(toc.any((e) => e.url.contains('/luan/')), isFalse);
    });

    test('没有「第X章」特征时退回同前缀链接（英文站也能用）', () {
      final items = [
        for (var i = 0; i < 12; i++)
          '<li><a href="/novel/42/chapter-$i">Chapter $i</a></li>',
      ].join();
      final html = '<html><body><ul>$items</ul>'
          '<a href="/novel/7/chapter-1">其他书</a></body></html>';
      final toc = readToc(html, baseUrl: 'http://en.com/novel/42/');
      expect(toc.length, 12);
      expect(toc.first.title, 'Chapter 0');
    });

    test('章名尾巴的站名水印被清掉', () {
      final toc = readToc(
        '<html><body><dl>'
        '<dd><a href="/b/1/2.html">第1章 开始_笔趣阁</a></dd>'
        '<dd><a href="/b/1/3.html">第2章 继续_笔趣阁</a></dd>'
        '<dd><a href="/b/1/4.html">第3章 结束_笔趣阁</a></dd>'
        '</dl></body></html>',
        baseUrl: 'http://x.com/b/1/',
      );
      expect(toc.length, 3);
      expect(toc.first.title, '第1章 开始');
    });

    test('章名里的 NBSP/全角空格/换行折叠成单空格，内部 U+0085 保持原口径', () {
      final toc = readToc(
        '<html><body><dl>'
        '<dd><a href="/b/1/2.html">\u3000第1章\u00a0\u00a0开始\n\t测试 </a></dd>'
        '<dd><a href="/b/1/3.html">第2章 甲\u0085乙</a></dd>'
        '<dd><a href="/b/1/4.html">第3章 结束</a></dd>'
        '</dl></body></html>',
        baseUrl: 'http://x.com/b/1/',
      );
      expect(toc.length, 3);
      expect(toc.first.title, '第1章 开始 测试');
      expect(toc[1].title, '第2章 甲\u0085乙');
    });

    test('超长章名截断不把代理对切成孤立高代理', () {
      final longTitle = '第1章 ${'a' * 75}😀尾';
      final toc = readToc(
        '<html><body><dl>'
        '<dd><a href="/b/1/2.html">$longTitle</a></dd>'
        '<dd><a href="/b/1/3.html">第2章 短</a></dd>'
        '<dd><a href="/b/1/4.html">第3章 短</a></dd>'
        '</dl></body></html>',
        baseUrl: 'http://x.com/b/1/',
      );
      expect(toc.length, 3);
      expect(toc.first.title.length, 79);
      expect(toc.first.title.runes.length, 79);
    });

    test('空页面返回空列表，不抛', () {
      expect(readToc('<html><body></body></html>', baseUrl: 'http://x.com'), isEmpty);
    });

    test('目录自身被排掉（href 指向当前页）', () {
      final toc = readToc(
        '<html><body>'
        '<a href="/book/123/">第1章 目录自己</a>'
        '<a href="/book/123/1.html">第1章 真章</a>'
        '<a href="/book/123/2.html">第2章 真章</a>'
        '<a href="/book/123/3.html">第3章 真章</a>'
        '</body></html>',
        baseUrl: 'http://x.com/book/123/',
      );
      expect(toc.length, 3);
    });

    test('「序号~标题」格式（SF 这类站）也认', () {
      final items = [
        for (var i = 1; i <= 8; i++)
          '<a href="/Novel/730611/966273/${8861440 + i}/">'
              '\n                                $i~标题$i' '</a>',
      ].join();
      final html = '<html><body><div class="mulu">$items</div></body></html>';
      final toc = readToc(html, baseUrl: 'https://book.sfacg.com/Novel/730611/MainIndex/');
      expect(toc.length, 8);
      expect(toc.first.title, '1~标题1');
    });

    test('本书只渲染出几章、其余是整站推荐 → 返回空，不拿整站链接凑数', () {
      final book = [
        for (var i = 1; i <= 5; i++)
          '<a href="/Novel/730611/966273/${100 + i}/">第 $i 章</a>',
      ].join();
      final others = [
        for (var i = 1; i <= 40; i++)
          '<a href="/Novel/${500 + i}/">别的书 $i 的新章节</a>',
      ].join();
      final toc = readToc(
        '<html><body>$book<div class="hot">$others</div></body></html>',
        baseUrl: 'https://book.sfacg.com/Novel/730611/MainIndex/',
      );
      // 强特征（第 N 章）命中 5 条 ≥3，只留这 5 条 —— 别的书一条都不该进来
      expect(toc.length, 5);
      expect(toc.every((e) => e.url.contains('/966273/')), isTrue);
    });

    test('没有任何章特征、同前缀又不过半 → 空（提示调用方给选择器）', () {
      final book = [
        for (var i = 1; i <= 5; i++) '<a href="/b/7/p$i">Part $i</a>',
      ].join();
      final others = [
        for (var i = 1; i <= 40; i++) '<a href="/b/${90 + i}/p1">Other $i</a>',
      ].join();
      final toc = readToc(
        '<html><body>$book<div>$others</div></body></html>',
        baseUrl: 'http://x.com/b/7/',
      );
      expect(toc, isEmpty);
    });
  });

  _orderTests();
}

void _orderTests() {
  group('目录方向纠正：normalizeTocOrder', () {
    List<TocEntry> entries(List<String> titles) => [
      for (var i = 0; i < titles.length; i++)
        TocEntry(title: titles[i], url: 'http://x.com/b/$i.html', index: i),
    ];

    test('倒序目录（新章在上）被翻正，且 index 重排', () {
      final toc = entries(const [
        '第10章 结局',
        '第9章 重逢',
        '第8章 分别',
        '第7章 夜行',
        '第6章 出发',
        '第5章 相遇',
        '第4章 旧事',
        '第3章 雨夜',
        '第2章 来客',
        '第1章 开端',
      ]);
      final out = normalizeTocOrder(toc);
      expect(out.first.title, '第1章 开端');
      expect(out.last.title, '第10章 结局');
      expect(out[0].index, 0);
      expect(out[9].index, 9);
    });

    test('中文数字的倒序也能认出来', () {
      final toc = entries(const [
        '第一百章 终局',
        '第九十九章 前夜',
        '第九十八章 合流',
        '第九十七章 断桥',
        '第九十六章 雪落',
      ]);
      expect(normalizeTocOrder(toc).first.title, '第九十六章 雪落');
    });

    test('正序目录不动', () {
      final toc = entries(const [
        '第1章 开端',
        '第2章 来客',
        '第3章 雨夜',
        '第4章 旧事',
      ]);
      final out = normalizeTocOrder(toc);
      expect(out.first.title, '第1章 开端');
      expect(out.map((e) => e.title).toList(), [for (final e in toc) e.title]);
    });

    test('正序夹着番外（无序章）不会被误翻', () {
      final toc = entries(const [
        '第1章 开端',
        '第2章 来客',
        '番外 那年夏天',
        '第3章 雨夜',
        '第4章 旧事',
      ]);
      expect(normalizeTocOrder(toc).first.title, '第1章 开端');
    });

    test('序号覆盖率不足（章节名不是「第X章」）→ 原样返回', () {
      final toc = entries(const [
        '开局',
        '拜师',
        '下山',
        '初战',
        '成名',
      ]);
      expect(normalizeTocOrder(toc).map((e) => e.title).toList(),
          ['开局', '拜师', '下山', '初战', '成名']);
    });

    test('少于三章不做判断（样本太小，翻不翻都一样）', () {
      final toc = entries(const ['第2章 二', '第1章 一']);
      expect(normalizeTocOrder(toc).first.title, '第2章 二');
    });

    test('SF 那种「3~术魂契合度」的倒序也认', () {
      final toc = entries(const [
        '6~雪原上的约定',
        '5~第二个契约者',
        '4~血月的证明',
        '3~术魂契合度',
        '2~学院的第一天',
        '1~撞大运的倒霉蛋',
      ]);
      expect(normalizeTocOrder(toc).first.title, '1~撞大运的倒霉蛋');
    });
  });

  group('卷名判定：isVolumeTitle', () {
    test('真卷名', () {
      expect(isVolumeTitle('第一卷'), isTrue);
      expect(isVolumeTitle('第 2 卷 风起'), isTrue);
      expect(isVolumeTitle('卷三'), isTrue);
      expect(isVolumeTitle('Volume 1'), isTrue);
    });

    test('章名不是卷名', () {
      expect(isVolumeTitle('第一章 开端'), isFalse);
      // 卷章混排的标题照样算卷：展开它更安全 —— 抓回来若是空的，
      // 调用方会按「卷展开没多出章节」回退，不会损失什么。
      expect(isVolumeTitle('第三卷 第三章 相遇'), isTrue);
      expect(isVolumeTitle('第一卷 完'), isTrue); // 带后缀仍算卷
      expect(isVolumeTitle('番外 那年夏天'), isFalse);
      expect(isVolumeTitle('开局'), isFalse);
    });
  });

  group('章序号解析：chapterOrdinal', () {
    test('阿拉伯 / 全角 / 中文 / 纯数字', () {
      expect(chapterOrdinal('第12章 相遇'), 12);
      expect(chapterOrdinal('第 １２ 回 相遇'), 12);
      expect(chapterOrdinal('第一百三十章 终局'), 130);
      expect(chapterOrdinal('第两百零五节 断桥'), 205);
      expect(chapterOrdinal('第10话 出发'), 10);
      expect(chapterOrdinal('7~夜行'), 7);
      expect(chapterOrdinal('开局'), isNull);
    });

    test('中文数字进位', () {
      expect(chineseToInt('十'), 10);
      expect(chineseToInt('十五'), 15);
      expect(chineseToInt('二十'), 20);
      expect(chineseToInt('一百'), 100);
      expect(chineseToInt('一百零五'), 105);
      expect(chineseToInt('一千零一'), 1001);
      expect(chineseToInt('一万'), 10000);
    });
  });

  group('章节页识别：readChapterPage', () {
    const base = 'http://x.com/book/123/456.html';

    test('典型章节页（上一章 / 下一章 + 返回目录）', () {
      const html = '''
<html><head><title>第237章 雨夜_笔趣阁</title></head><body>
<a href="/book/123/455.html">上一章</a>
<a href="/book/123/">返回目录</a>
<a href="/book/123/457.html">下一章</a>
<div id="content"><p>正文……</p></div>
</body></html>''';
      final h = readChapterPage(html, baseUrl: base);
      expect(h.isChapterPage, isTrue);
      expect(h.tocUrl, 'http://x.com/book/123/');
      expect(h.hasWayBack, isTrue);
    });

    test('目录页不是章节页（只有上一页 / 下一页）', () {
      const html = '''
<html><head><title>《测试书》目录</title></head><body>
<a href="/book/123/">上一页</a>
<a href="/book/123/index_3.html">下一页</a>
<a href="/book/123/1.html">第1章 开端</a>
</body></html>''';
      expect(readChapterPage(html, baseUrl: 'http://x.com/book/123/index_2.html').isChapterPage, isFalse);
    });

    test('没有「上一章」但标题是章名 + 有目录入口 → 仍判为章节页', () {
      const html = '''
<html><head><title>第 12 章 相遇_某某网</title></head><body>
<a href="/book/9/">目录</a>
<div class="text">正文……</div>
</body></html>''';
      final h = readChapterPage(html, baseUrl: 'http://x.com/book/9/12.html');
      expect(h.isChapterPage, isTrue);
      expect(h.tocUrl, 'http://x.com/book/9/');
    });

    test('详情页的「开始阅读」被认出（但没有上一章，不算章节页）', () {
      const html = '''
<html><head><title>《测试书》简介</title></head><body>
<a href="/book/123/1.html">开始阅读</a>
<a href="/book/123/index.html">查看完整目录</a>
</body></html>''';
      final h = readChapterPage(html, baseUrl: 'http://x.com/book/123/');
      expect(h.isChapterPage, isFalse);
      expect(h.firstUrl, 'http://x.com/book/123/1.html');
    });

    test('外站的目录链接不算（广告坞）', () {
      const html = '''
<html><head><title>第3章 雨夜</title></head><body>
<a href="/book/1/2.html">上一章</a>
<a href="http://other.com/catalog">目录</a>
</body></html>''';
      final h = readChapterPage(html, baseUrl: 'http://x.com/book/1/3.html');
      expect(h.isChapterPage, isTrue);
      expect(h.tocUrl, isNull);
    });
  });

  group('找目录入口：findTocEntryLink', () {
    const base = 'http://x.com/novel/730611/';

    test('详情页里的「查看完整目录」被找到', () {
      const html = '''
<html><body>
<div class="latest"><h3>最新章节</h3>
  <a href="/novel/730611/9001.html">第809章 终局</a>
  <a href="/novel/730611/9000.html">第808章 前夜</a>
</div>
<a href="/novel/730611/index.html">查看完整目录</a>
</body></html>''';
      expect(findTocEntryLink(html, baseUrl: base), 'http://x.com/novel/730611/index.html');
    });

    test('只有「目录」二字的也认', () {
      const html = '<html><body><a href="/catalog/1/">目录</a></body></html>';
      expect(findTocEntryLink(html, baseUrl: base), 'http://x.com/catalog/1/');
    });

    test('外站链接与自指链接都不算', () {
      const html = '''
<html><body>
<a href="http://other.com/catalog">完整目录</a>
<a href="/novel/730611/">目录</a>
</body></html>''';
      expect(findTocEntryLink(html, baseUrl: base), isNull);
    });

    test('没有目录入口时返回 null', () {
      const html = '<html><body><a href="/a.html">第1章 开端</a></body></html>';
      expect(findTocEntryLink(html, baseUrl: base), isNull);
    });
  });
}
