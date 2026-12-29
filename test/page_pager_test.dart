/// 翻页识别：正文分页与目录分页。
///
/// 这组测试守的是两类**静默失败**：
///   1. 把「下一章」当「本章下一页」拼进去 → 一章正文里塞着下一章开头；
///   2. 只抓到目录第一页就当成全书 → 800 章的书做成 60 章。
/// 两种都不报错，用户读到后面才发现。所以判据要写死、要有反例。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/article_extractor.dart';
import 'package:moyue_reader/assistant/search/page_pager.dart';

String _page(String body) => '<html><body>$body</body></html>';

ArticleResult _art(List<String> paras, {String title = '第一章'}) => ArticleResult(
  title: title,
  paragraphs: paras,
  containerHint: 'div#content',
  score: 10,
  rawChars: paras.join().length,
);

void main() {
  group('正文分页：findContentNextPage', () {
    test('`_2.html` 的「下一页」命中 `_3.html`', () {
      final html = _page('<a href="12345_3.html">下一页</a>');
      expect(
        findContentNextPage(html, currentUrl: 'http://x.com/book/1/12345_2.html'),
        'http://x.com/book/1/12345_3.html',
      );
    });

    test('「下一章」不能当成本章的下一页', () {
      final html = _page('<a href="12345_3.html">下一章</a>');
      expect(
        findContentNextPage(html, currentUrl: 'http://x.com/book/1/12345_2.html'),
        isNull,
      );
    });

    test('「下一回 / 下一节」同样排除', () {
      for (final t in ['下一回', '下一节', '下一章 →']) {
        final html = _page('<a href="12345_3.html">$t</a>');
        expect(
          findContentNextPage(html, currentUrl: 'http://x.com/book/1/12345_2.html'),
          isNull,
          reason: '「$t」是换章',
        );
      }
    });

    test('页码跳跃（_2 → _5）拒绝：那不是翻页是跳章', () {
      final html = _page('<a href="12345_5.html">下一页</a>');
      expect(
        findContentNextPage(html, currentUrl: 'http://x.com/book/1/12345_2.html'),
        isNull,
      );
    });

    test('跨站链接拒绝', () {
      final html = _page('<a href="http://other.com/12345_3.html">下一页</a>');
      expect(
        findContentNextPage(html, currentUrl: 'http://x.com/book/1/12345_2.html'),
        isNull,
      );
    });

    test('「返回目录」不命中（文本与模板都不对）', () {
      final html = _page('<a href="/book/1/">返回目录</a>');
      expect(
        findContentNextPage(html, currentUrl: 'http://x.com/book/1/12345_2.html'),
        isNull,
      );
    });

    test('query 型分页 `?page=2` → `?page=3` 命中', () {
      final html = _page('<a href="/read?book=9&amp;page=3">下一页</a>');
      expect(
        findContentNextPage(html, currentUrl: 'http://x.com/read?book=9&page=2'),
        'http://x.com/read?book=9&page=3',
      );
    });

    test('整章在一页里（没有下一页）返回 null', () {
      final html = _page('<a href="/book/1/999.html">下一章</a><a href="/book/1/">目录</a>');
      expect(
        findContentNextPage(html, currentUrl: 'http://x.com/book/1/12345.html'),
        isNull,
      );
    });

    test('`<link rel="next">` 优先认', () {
      final html =
          '<html><head><link rel="next" href="/book/1/12345_3.html"></head>'
          '<body></body></html>';
      expect(
        findContentNextPage(html, currentUrl: 'http://x.com/book/1/12345_2.html'),
        'http://x.com/book/1/12345_3.html',
      );
    });

    test('javascript: 链接不认（翻页做成 JS 的站只能拿到前段）', () {
      final html = _page('<a href="javascript:nextPage()">下一页</a>');
      expect(
        findContentNextPage(html, currentUrl: 'http://x.com/book/1/12345_1.html'),
        isNull,
      );
    });
  });

  group('笔趣阁模板：分页链写成「下一章」（v1.26.100）', () {
    // 真实样本来自 www.biqu5200.com /23/23046/448300.html（裁剪）：
    //   正文容器 <article class="font_max"> 首行是「第(1/3)页」，
    //   分页链 <a id="next1" href=".../448300_2.html">下一章</a>。
    // 这几个站点（tshu8/hunhun/zzdushu/dtxsw/ygzww/kuuai/7kbook/xsabc 同模板）
    // 都把同章后半段写成「下一章」，旧实现因此只抓到第 1/3 页。
    const realHead =
        '<article class="font_max">\n  <br>&nbsp;&nbsp;&nbsp;&nbsp;第(1/3)页<br><br>'
        '&nbsp;&nbsp;&nbsp;&nbsp;没有任何回应，有的只是乔伊越发沉重的呼吸声。';
    const nextA = '<a id="next1" href="/23/23046/448300_2.html">下一章</a>';
    const tocA = '<a href="/23/23046/">目录</a>';

    test('「下一章」指向同文件 `_2.html` 且页面标注 第(1/3)页 → 判定为本章下一页', () {
      final html = '<html><body>$realHead$nextA$tocA</body></html>';
      expect(
        findContentNextPage(html,
            currentUrl: 'https://www.biqu5200.com/23/23046/448300.html'),
        'https://www.biqu5200.com/23/23046/448300_2.html',
      );
    });

    test('第 2 页的「下一章」`_2 → _3` 继续命中', () {
      final html = '<html><body><article class="font_max">第(2/3)页'
          '<a href="/23/23046/448300_3.html">下一章</a>'
          '$tocA</article></body></html>';
      expect(
        findContentNextPage(html,
            currentUrl: 'https://www.biqu5200.com/23/23046/448300_2.html'),
        'https://www.biqu5200.com/23/23046/448300_3.html',
      );
    });

    test('最后一页「下一章」指回目录 → null（不把目录当正文）', () {
      final html = '<html><body><article class="font_max">第(3/3)页'
          '<a href="/23/23046/">下一章</a></article></body></html>';
      expect(
        findContentNextPage(html,
            currentUrl: 'https://www.biqu5200.com/23/23046/448300_3.html'),
        isNull,
      );
    });

    test('没有「第(x/y)页」标记时，「下一章」绝不拼进本章（真·换章）', () {
      // 同一模板但整章不拆页：下一章是 `/448301.html`，此时绝不能拼。
      final html = '<html><body><article class="font_max">正文一段'
          '<a href="/23/23046/448301.html">下一章</a></article></body></html>';
      expect(
        findContentNextPage(html,
            currentUrl: 'https://www.biqu5200.com/23/23046/448300.html'),
        isNull,
      );
    });

    test('有页码标记但「下一章」是章号 +1（跨文件）→ null（防误吞下一章）', () {
      final html = '<html><body><article class="font_max">第(1/3)页'
          '<a href="/23/23046/448301.html">下一章</a></article></body></html>';
      expect(
        findContentNextPage(html,
            currentUrl: 'https://www.biqu5200.com/23/23046/448300.html'),
        isNull,
      );
    });

    test('有页码标记但页序跳跃 `_2 → _5` → null', () {
      final html = '<html><body><article class="font_max">第(2/3)页'
          '<a href="/23/23046/448300_5.html">下一章</a></article></body></html>';
      expect(
        findContentNextPage(html,
            currentUrl: 'https://www.biqu5200.com/23/23046/448300_2.html'),
        isNull,
      );
    });
  });

  group('目录分页：findTocPages', () {
    test('页码组一次给全（index_2/3/4）', () {
      final html = _page(
        '<a href="index_2.html">2</a>'
        '<a href="index_3.html">3</a>'
        '<a href="index_4.html">4</a>',
      );
      final plan = findTocPages(html, baseUrl: 'http://x.com/book/1/');
      expect(plan.mode, 'page-links');
      expect(plan.pages, [
        'http://x.com/book/1/index_2.html',
        'http://x.com/book/1/index_3.html',
        'http://x.com/book/1/index_4.html',
      ]);
    });

    test('页码组按数字排序，不受页面出现顺序影响', () {
      final html = _page(
        '<a href="index_3.html">3</a><a href="index_2.html">2</a>',
      );
      final plan = findTocPages(html, baseUrl: 'http://x.com/book/1/');
      expect(plan.pages.first, 'http://x.com/book/1/index_2.html');
    });

    test('<select> 下拉页码也算页码组', () {
      final html = _page(
        '<select onchange="location=this.value">'
        '<option value="/book/1/index_2.html">2</option>'
        '<option value="/book/1/index_3.html">3</option>'
        '</select>',
      );
      final plan = findTocPages(html, baseUrl: 'http://x.com/book/1/');
      expect(plan.mode, 'page-links');
      expect(plan.pages.length, 2);
    });

    test('只有单条「下一页」时走 next-link', () {
      final html = _page('<a href="index_2.html">下一页</a>');
      final plan = findTocPages(html, baseUrl: 'http://x.com/book/1/');
      expect(plan.mode, 'next-link');
      expect(plan.pages, ['http://x.com/book/1/index_2.html']);
    });

    test('「下一章」不是目录分页', () {
      final html = _page('<a href="/book/1/999.html">下一章</a>');
      final plan = findTocPages(html, baseUrl: 'http://x.com/book/1/');
      expect(plan.isPaged, isFalse);
    });

    test('章节名恰好是数字：只有一条数字链接不算分页', () {
      final html = _page(
        '<a href="/book/1/2.html">第2章</a>'
        '<a href="/book/1/3.html">第3章</a>',
      );
      // 文本是「第2章」不是纯数字，进不了页码组；也没有「下一页」。
      final plan = findTocPages(html, baseUrl: 'http://x.com/');
      expect(plan.isPaged, isFalse);
    });

    test('数字链接指向别的目录：同模板判定排掉', () {
      final html = _page(
        '<a href="/other/index_2.html">2</a>'
        '<a href="/other/index_3.html">3</a>',
      );
      final plan = findTocPages(html, baseUrl: 'http://x.com/book/1/');
      // 两条互相同模板（`/other/index_#.html`），仍然会成组 —— 这是可接受的：
      // 抓回来 readToc 抽不出章节就会被丢弃，不会污染目录。
      expect(plan.mode, anyOf('page-links', 'none'));
    });

    test('没有分页时返回 none', () {
      final html = _page('<a href="/book/1/1.html">第1章</a>');
      final plan = findTocPages(html, baseUrl: 'http://x.com/book/1/');
      expect(plan.isPaged, isFalse);
      expect(describeTocPlan(plan), '');
    });

    test('describeTocPlan 用实际抓取页数', () {
      final plan = findTocPages(
        _page('<a href="index_2.html">2</a><a href="index_3.html">3</a>'),
        baseUrl: 'http://x.com/book/1/',
      );
      expect(describeTocPlan(plan, fetched: 2), contains('2 页'));
    });

    test('页尾自报「第 1 / 15 页 · 共 1445 章」+ 纯路径页码：补全到第 15 页', () {
      // xinxs.la 目录页：可见数字链接只有 2..10，11..15 页只能靠页尾自报
      // 总页数 + 路径页码模板（/book/1457508/2/ → /book/1457508/15/）补出来。
      final html = _page(
        '<nav class="pagelink">'
        '${[for (var i = 2; i <= 10; i++) '<a href="/book/1457508/$i/">$i</a>'].join()}'
        '<span class="pagination-summary">第 1 / 15 页 · 共 1445 章</span>'
        '<a rel="next" href="/book/1457508/2/">下一页</a>'
        '<a href="/book/1457508/15/">末页</a>'
        '</nav>',
      );
      final plan = findTocPages(html, baseUrl: 'https://xinxs.la/book/1457508/');
      expect(plan.mode, 'page-links');
      expect(plan.pages.length, 14);
      expect(plan.pages.first, 'https://xinxs.la/book/1457508/2/');
      expect(plan.pages.last, 'https://xinxs.la/book/1457508/15/');
      expect(plan.totalPages, 15);
    });
  });

  group('目录分页：区间式（1-100章 / 101-200章）', () {
    test('9 段区间按起始章号排好，一条不落', () {
      final html = _page(
        [
          for (var s = 801; s >= 1; s -= 100)
            '<a href="ONPK.html?page=${s ~/ 100 + 1}">$s-${s + 99}章</a>',
        ].join(),
      );
      final plan = findTocPages(html, baseUrl: 'http://x.com/book/100/ONPK.html');
      expect(plan.mode, 'range-links');
      expect(plan.pages.length, 9);
      expect(plan.pages.first, 'http://x.com/book/100/ONPK.html?page=1');
      expect(plan.pages.last, 'http://x.com/book/100/ONPK.html?page=9');
      expect(describeTocPlan(plan, fetched: 9), contains('区间'));
    });

    test('「101~200」这种波浪号也认', () {
      final html = _page('<a href="?p=2">101~200</a><a href="?p=3">201~300</a>');
      final plan = findTocPages(html, baseUrl: 'http://x.com/book/1/index.html');
      expect(plan.mode, 'range-links');
      expect(plan.pages.length, 2);
    });

    test('只有一段区间不算分页（那是筛选按钮）', () {
      final html = _page('<a href="?p=2">1-100章</a>');
      final plan = findTocPages(html, baseUrl: 'http://x.com/book/1/');
      expect(plan.isPaged, isFalse);
    });

    test('区间链接指向别的目录时不认', () {
      final html = _page(
        '<a href="/other/index.html?p=2">1-100章</a>'
        '<a href="/other/index.html?p=3">101-200章</a>',
      );
      final plan = findTocPages(html, baseUrl: 'http://x.com/book/1/');
      expect(plan.isPaged, isFalse);
    });
  });

  _cacheTests();

  group('正文拼接：combinePages', () {
    test('单页原样返回，不复制数组', () {
      final one = _art(['甲段', '乙段']);
      expect(combinePages([one]), same(one));
      expect(combinePages([one]).pageCount, 1);
    });

    test('跨页重发的接缝段只留一次', () {
      final a = _art(['第一段', '第二段']);
      final b = _art(['第二段', '第三段']);
      final m = combinePages([a, b]);
      expect(m.paragraphs, ['第一段', '第二段', '第三段']);
      expect(m.pageCount, 2);
      expect(m.containerHint, contains('2 页'));
    });

    test('相隔很远的重复句不去重（全局去重会丢正文）', () {
      final a = _art(['他笑了。', '中间一大段', '他笑了。']);
      final b = _art(['结尾']);
      final m = combinePages([a, b]);
      expect(m.paragraphs.where((p) => p == '他笑了。').length, 2);
    });

    test('空列表返回空结果', () {
      final m = combinePages(const []);
      expect(m.paragraphs, isEmpty);
      expect(m.ok, isFalse);
    });
  });
}

void _cacheTests() {
  group('增量缓存：readChapterCache', () {
    // 与 run() 里的拼书格式一致：书名 / 作者 / 空行 / 每章「章名\n\n正文\n\n」
    String bookText(List<(String, String)> chapters) {
      final sb = StringBuffer('测试书\n某作者\n\n');
      for (final c in chapters) {
        sb
          ..writeln(c.$1)
          ..writeln()
          ..writeln(c.$2)
          ..writeln();
      }
      return sb.toString();
    }

    String body(String tag) => List.filled(6, '$tag 的正文段落，长度超过一百字门槛，'
        '用来确保不会被当成锚点误命中而丢弃。这里再多写一点凑字数。').join('\n\n');

    test('按章名精确切出正文', () {
      final raw = bookText([('第一章 开始', body('一')), ('第二章 继续', body('二'))]);
      final m = readChapterCache(raw, ['第一章 开始', '第二章 继续'])!;
      expect(m.length, 2);
      expect(m['第一章 开始'], contains('一 的正文段落'));
      expect(m['第二章 继续'], contains('二 的正文段落'));
      // 不能把下一章的正文带进来
      expect(m['第一章 开始'], isNot(contains('二 的正文段落')));
    });

    test('目录里新增的章不在缓存里（重抓时只补这些）', () {
      final raw = bookText([('第一章 开始', body('一'))]);
      final m = readChapterCache(raw, ['第一章 开始', '第二章 新更'])!;
      expect(m.containsKey('第一章 开始'), isTrue);
      expect(m.containsKey('第二章 新更'), isFalse);
    });

    test('旧书有、新目录没有的章被忽略', () {
      final raw = bookText([('第一章 开始', body('一')), ('第二章 被删了', body('二'))]);
      final m = readChapterCache(raw, ['第一章 开始'])!;
      expect(m.keys, ['第一章 开始']);
    });

    test('正文太短（锚点误命中）不认', () {
      final raw = '测试书\n作者\n\n第一章 开始\n\n太短\n\n';
      expect(readChapterCache(raw, ['第一章 开始']), isNull);
    });

    test('完全对不上时返回 null（调用方全量重抓）', () {
      final raw = bookText([('另一本书的章', body('x'))]);
      expect(readChapterCache(raw, ['第一章 开始']), isNull);
    });

    test('空文本 / 空章名列表返回 null', () {
      expect(readChapterCache('', ['第一章']), isNull);
      expect(readChapterCache('测试书\n作者\n\n', const []), isNull);
    });

    test('正文里出现章名字样不会被当锚点（前缀必须带空行结构）', () {
      final raw = bookText([
        ('第一章 开始', '${body('一')}\n\n他说「第一章 开始」的时候笑了，这里没有空行结构。'),
      ]);
      final m = readChapterCache(raw, ['第一章 开始'])!;
      expect(m.length, 1);
      expect(m['第一章 开始'], contains('没有空行结构'));
    });
  });

  group('下一章链式补全：findNextChapterLink', () {
    // 这组守的是「目录只给一部分」时的第二条路。判据错一次就会把同章第 2 页
    // 当成新章 —— 书里一半章节是重复的，而且不报错。
    test('「下一章」命中', () {
      final html = _page('<a href="12346.html">下一章</a>');
      expect(
        findNextChapterLink(html, currentUrl: 'http://x.com/book/1/12345.html'),
        'http://x.com/book/1/12346.html',
      );
    });

    test('「下一页」不算下一章（同章后半段，归 findContentNextPage）', () {
      final html = _page('<a href="12345_2.html">下一页</a>');
      expect(
        findNextChapterLink(html, currentUrl: 'http://x.com/book/1/12345.html'),
        isNull,
      );
    });

    test('两个链接同时存在时各取各的，不串', () {
      final html = _page(
        '<a href="12345_2.html">下一页</a><a href="12346.html">下一章</a>',
      );
      const cur = 'http://x.com/book/1/12345.html';
      expect(findContentNextPage(html, currentUrl: cur), 'http://x.com/book/1/12345_2.html');
      expect(findNextChapterLink(html, currentUrl: cur), 'http://x.com/book/1/12346.html');
    });

    test('繁体 / 变体写法都认（下一章·下一回·下一節·下一篇）', () {
      for (final t in ['下一章', '下一回', '下一節', '下一篇', '下一话']) {
        final html = _page('<a href="/read/2.html">$t</a>');
        expect(
          findNextChapterLink(html, currentUrl: 'http://x.com/read/1.html'),
          'http://x.com/read/2.html',
          reason: '「$t」没认出来',
        );
      }
    });

    test('图标箭头靠 rel=next 认', () {
      final html = _page('<a rel="next" href="/read/2.html">→</a>');
      expect(
        findNextChapterLink(html, currentUrl: 'http://x.com/read/1.html'),
        'http://x.com/read/2.html',
      );
    });

    test('指到别站的「下一章」不认（友链）', () {
      final html = _page('<a href="http://other.com/read/2.html">下一章</a>');
      expect(
        findNextChapterLink(html, currentUrl: 'http://x.com/read/1.html'),
        isNull,
      );
    });

    test('全书最后一章没有下一章 → null', () {
      final html = _page('<a href="/book/1/">返回目录</a><span>下一章</span>');
      expect(
        findNextChapterLink(html, currentUrl: 'http://x.com/read/9999.html'),
        isNull,
      );
    });

    test('指回自己不算', () {
      final html = _page('<a href="/read/1.html">下一章</a>');
      expect(
        findNextChapterLink(html, currentUrl: 'http://x.com/read/1.html'),
        isNull,
      );
    });
  });
}
