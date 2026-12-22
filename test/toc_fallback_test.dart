import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/toc_reader.dart';
import 'package:moyue_reader/assistant/search/toc_sanity.dart';

/// 造一段「#list 里一堆 <dd><a>」的目录 HTML（笔趣阁最经典的结构）。
String _listPage(List<String> titles, {String containerId = 'list'}) {
  final items = [
    for (var i = 0; i < titles.length; i++)
      '<dd><a href="/book/1/${1000 + i}.html">${titles[i]}</a></dd>',
  ].join('\n');
  return '<html><body><div id="$containerId"><dl>$items</dl></div></body></html>';
}

void main() {
  tearDown(() => tocFallbackEnabled = true);

  group('兜底选择器：selectorFallbackToc 单测', () {
    test('`#list dd a` 结构能被兜底选中（离线片段）', () {
      final html = _listPage(const [
        '第一章 开端',
        '第二章 来客',
        '第三章 雨夜',
        '第四章 旧事',
        '第五章 相遇',
        '第六章 出发',
      ]);
      final r = selectorFallbackToc(html, baseUrl: 'http://x.com/book/1/');
      expect(r, isNotNull);
      expect(r!.entries.length, 6);
      expect(r.entries.first.title, '第一章 开端');
      expect(r.usedFallback, isTrue);
      expect(r.trusted, isTrue);
    });

    test('`.listmain dd a` 变体也能命中', () {
      final html = '''
<html><body><div class="listmain"><dl>
<dd><a href="/b/9/1.html">第1章 一</a></dd>
<dd><a href="/b/9/2.html">第2章 二</a></dd>
<dd><a href="/b/9/3.html">第3章 三</a></dd>
<dd><a href="/b/9/4.html">第4章 四</a></dd>
</dl></div></body></html>''';
      final r = selectorFallbackToc(html, baseUrl: 'http://x.com/b/9/');
      expect(r, isNotNull);
      expect(r!.entries.length, 4);
    });

    test('外站链接不被兜底收进来', () {
      final html = '${_listPage(const ['第1章 a', '第2章 b', '第3章 c'])}'
          '<a href="http://other.com/x/1.html">第4章 外站</a>';
      final r = selectorFallbackToc(html, baseUrl: 'http://x.com/book/1/');
      expect(r!.entries.every((e) => !e.url.contains('other.com')), isTrue);
    });

    test('开关关掉 → 直接返回 null（行为同旧版本）', () {
      tocFallbackEnabled = false;
      final html = _listPage(const ['第1章 a', '第2章 b', '第3章 c', '第4章 d']);
      expect(selectorFallbackToc(html, baseUrl: 'http://x.com/book/1/'), isNull);
    });

    test('候选不足 3 条 → 不采用', () {
      final html = _listPage(const ['第1章 a', '第2章 b']);
      expect(selectorFallbackToc(html, baseUrl: 'http://x.com/book/1/'), isNull);
    });

    test('详情页侧栏「推荐书」块（书名不像章、URL 是 /book/）→ 不采用', () {
      // 实测 xxsy.net 的 dl dd a 圈到的就是这种「别的书」块，20 条书名。
      final items = [
        for (var i = 1; i <= 20; i++)
          '<dd><a href="/book/${1000 + i}">推荐书名$i</a></dd>',
      ].join('\n');
      final html = '<html><body><dl>$items</dl></body></html>';
      expect(selectorFallbackToc(html, baseUrl: 'http://x.com/book/1/'), isNull);
    });

    test('书名不像章但 URL 是 /chapter/ → 仍采用（补旁证）', () {
      final items = [
        for (var i = 1; i <= 6; i++)
          '<dd><a href="/chapter/9/$i">开端$i</a></dd>',
      ].join('\n');
      final html = '<html><body><dl>$items</dl></body></html>';
      final r = selectorFallbackToc(html, baseUrl: 'http://x.com/book/9/');
      expect(r, isNotNull);
      expect(r!.entries.length, 6);
    });
  });

  group('兜底合理性校验：fallbackTitlesLookSane', () {
    test('正常章节名 → 通过', () {
      expect(
        fallbackTitlesLookSane(const ['第1章 开端', '第2章 来客', '第3章 雨夜']),
        isTrue,
      );
    });

    test('一半以上是导航词 → 拒绝', () {
      expect(
        fallbackTitlesLookSane(const ['上一页', '下一页', '目录', '第1章 开端']),
        isFalse,
      );
    });

    test('「第 1 条是末章、后面还有第 1 章」的预览块 → 拒绝', () {
      // 详情页顶部「最新章节」倒序块：第 100 章打头，后面居然还有第 1 章。
      final titles = [
        for (var i = 1; i <= 10; i++) '第${100 + i}章 x',
        '第1章 开端',
        '第2章 来客',
        '第3章 雨夜',
        '第4章 旧事',
        '第5章 相遇',
        '第6章 出发',
        '第7章 夜行',
        '第8章 分别',
        '第9章 重逢',
        '第10章 结局',
      ];
      expect(fallbackTitlesLookSane(titles), isFalse);
    });

    test('少于 3 条 → 拒绝', () {
      expect(fallbackTitlesLookSane(const ['第1章 a', '第2章 b']), isFalse);
    });
  });

  group('readTocFull 集成：不改变原有成功路径', () {
    test('规则/启发已抓到时，不触发兜底', () {
      // 这个页面强特征充足，通用启发自己就能认出 5 章。
      final html = _listPage(const [
        '第1章 开端',
        '第2章 来客',
        '第3章 雨夜',
        '第4章 旧事',
        '第5章 相遇',
      ]);
      final full = readTocFull(html, baseUrl: 'http://x.com/book/1/');
      expect(full.entries.length, 5);
      expect(full.usedFallback, isFalse);
    });

    test('通用启发抓空时，兜底补上（readTocFull 全链路）', () {
      // 章名毫无「第X章」特征，且分散在多个目录，_byPrefix 凑不够过半 → 空。
      // 但 #list dd a 结构在，兜底应当把这一串捞回来。
      final html = '<html><body><div id="list"><dl>'
          '<dd><a href="/a/1.html">开端</a></dd>'
          '<dd><a href="/b/2.html">拜师</a></dd>'
          '<dd><a href="/c/3.html">下山</a></dd>'
          '<dd><a href="/d/4.html">初战</a></dd>'
          '<dd><a href="/e/5.html">成名</a></dd>'
          '<dd><a href="/f/6.html">封神</a></dd>'
          '</dl></div></body></html>';
      final full = readTocFull(html, baseUrl: 'http://x.com/book/1/');
      expect(full.entries.length, 6);
      expect(full.usedFallback, isTrue);
    });
  });
}
