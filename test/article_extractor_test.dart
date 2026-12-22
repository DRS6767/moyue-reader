import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/article_extractor.dart';
import 'package:moyue_reader/assistant/search/article_quality.dart';

/// 典型盗版站章节页：导航 + 推荐位 + 正文里掺水印 + 章尾「本章未完」。
String _page({
  String body = '',
  String extra = '',
}) =>
    '''
<html><head><title>第一章 测试_笔趣阁</title>
<script>var ad = "请不要抓我";</script>
<style>.x{color:red}</style>
</head>
<body>
<header><a href="/">首页</a><a href="/top">排行榜</a></header>
<nav class="menu"><a href="/a">玄幻</a><a href="/b">都市</a></nav>
<div class="ad">本站最新网址 www.fake-novel.com 请记住</div>
<div id="content" class="read-content">
$body
<div class="ad">请记住本站域名 novel-fake.com，一秒记住本站</div>
<p>本章未完，请点击下一页继续阅读</p>
</div>
<div class="recommend"><a href="/x">推荐：《另一本书》</a></div>
$extra
<footer>Copyright © 2026 fake-novel.com</footer>
</body></html>
''';

String _longBody() {
  final lines = <String>[];
  for (var i = 0; i < 6; i++) {
    lines.add(
      '<p>　　“这一章是第 $i 段正文，主角站在山顶上看着远处的云海，'
      '心里想着该怎么把这句话说完。”他说完便转过身，继续往前走。</p>',
    );
  }
  return lines.join('\n');
}

void main() {
  group('extractArticle 正文识别', () {
    test('从噪声页面里选中 #content，导航与推荐位不进正文', () {
      final r = extractArticle(_page(body: _longBody()));
      expect(r.ok, isTrue);
      expect(r.containerHint, contains('#content'));
      expect(r.text, contains('主角站在山顶上'));
      // 导航 / 页头页脚 / 推荐位：一个字都不该出现
      expect(r.text, isNot(contains('排行榜')));
      expect(r.text, isNot(contains('推荐：《另一本书》')));
      expect(r.text, isNot(contains('Copyright')));
      // script / style 更不该出现
      expect(r.text, isNot(contains('请不要抓我')));
      expect(r.text, isNot(contains('color:red')));
    });

    test('剃掉正文内部的广告行与「本章未完」', () {
      final r = extractArticle(_page(body: _longBody()));
      expect(r.text, isNot(contains('最新网址')));
      expect(r.text, isNot(contains('一秒记住本站')));
      expect(r.text, isNot(contains('本章未完')));
      expect(r.text, isNot(contains('点击下一页')));
    });

    test('长句里提到站名不算广告（只在短行上剃）', () {
      final body =
          '<p>“那本书我记得是在笔趣阁看的，”他把杯子放下，'
          '“后来那个站就再也打不开了，连作者自己都找不到旧稿。”</p>'
          '${_longBody()}';
      final r = extractArticle(_page(body: body));
      expect(r.text, contains('笔趣阁'));
    });

    test('没有 <p> 的老式 <br> 排版也能切段', () {
      // 真实页面不会 8 段一模一样 —— 相同行会被去重逻辑吃掉（这是对的）。
      final flat = [
        for (var i = 0; i < 8; i++) '这一段是老式排版第 $i 行，用 br 换行的正文内容，长度够以便通过门槛。',
      ].join('<br>');
      final r = extractArticle(_page(body: flat));
      expect(r.ok, isTrue);
      expect(r.paragraphs.length, greaterThanOrEqualTo(6));
      expect(r.text, contains('老式排版'));
    });

    test('正文太短时回退整页，不返回空', () {
      final r = extractArticle(
        '<html><body><div class="content">就一句话。</div>'
        '<div>${'另一块内容' * 200}</div></body></html>',
      );
      expect(r.ok, isTrue);
      expect(r.chars, greaterThan(200));
    });

    test('重复发送的整段只保留一次', () {
      final dup = '<p>${'重复的一段正文内容，长度足够长。' * 3}</p>';
      final r = extractArticle(_page(body: '$dup$dup$dup'));
      final count = r.paragraphs.where((p) => p.contains('重复的一段')).length;
      expect(count, 1);
    });

    test('空 HTML 不炸，返回 ok=false', () {
      final r = extractArticle('<html></html>');
      expect(r.ok, isFalse);
      expect(r.text, isEmpty);
    });
  });

  group('cleanBodyLines', () {
    test('书源正文片段走同一套剃广告规则', () {
      final lines = cleanBodyLines(
        '　　他把门推开，屋里没有人。<br><br>'
        '请记住本站域名 www.x.com<br>'
        '本章未完，请点击下一页继续阅读<br>'
        '　　窗外的风把窗帘吹起来，又被压下去。',
      );
      expect(lines.join('|'), contains('他把门推开'));
      expect(lines.join('|'), contains('窗帘'));
      expect(lines.join('|'), isNot(contains('请记住本站')));
      expect(lines.join('|'), isNot(contains('本章未完')));
    });
  });
  _fallbackTests();
}


/// 【v1.26.89】实测反例：`mcxs.la` 的 `div.content_read` 里前六十来段是
/// 「字体 颜色 字号 滚屏速度 背景色 宽度 翻页」的阅读设置条 + 推荐位，
/// 真正的正文被压在后面另一个容器里。抽取器以前按文本量选了控件条。
String _toolbarPage() {
  final ctrl = [
    for (final w in const ['字体', '颜色', '字号', '滚屏速度', '背景色', '宽度', '翻页', '护眼'])
      '<p>$w</p>',
    '<p>热门推荐：沧元图、叶辰、孙怡、夏若雪、赵玖、岳飞</p>',
    '<p>加入书架</p>',
    '<p>投推荐票</p>',
  ].join();
  return '''
<html><head><title>第一章 教廷的反应_某小说网</title></head>
<body>
<div class="content_read">
$ctrl$ctrl$ctrl$ctrl$ctrl$ctrl
</div>
<div id="chaptercontent" class="text">
${_longBody()}
</div>
</body></html>
''';
}

void _fallbackTests() {
  group('抽到控件条时自动换候选容器（v1.26.89）', () {
    test('首选是 .content_read，但自动换到真正文', () {
      final r = extractArticle(_toolbarPage());
      expect(r.ok, isTrue);
      expect(r.containersTried, greaterThan(1), reason: '试了不止一个容器');
      expect(r.quality.score, greaterThanOrEqualTo(70), reason: '换完之后是干净正文');
      expect(r.text, contains('这一章是第 0 段正文'));
      expect(
        RegExp(r'^(字体|字号|滚屏速度|背景色)$', multiLine: true).hasMatch(r.text),
        isFalse,
        reason: '控件词不该留在正文里',
      );
    });

    test('质检把「一堆控件词」判成抽错容器', () {
      final q = judgeArticle(const ['字体', '颜色', '字号', '滚屏速度', '背景色', '宽度']);
      expect(q.score, lessThan(60));
      expect(q.issues.any((i) => i.contains('阅读设置')), isTrue);
    });

    test('嵌套的同文容器只试一次（修复 triedText 去重从未生效的 bug）', () {
      final ctrl = [
        for (final w in const ['字体', '颜色', '字号', '滚屏速度', '背景色', '宽度', '翻页', '护眼'])
          '<p>$w</p>',
        '<p>热门推荐：沧元图、叶辰、孙怡、夏若雪、赵玖、岳飞</p>',
        '<p>加入书架</p>',
        '<p>投推荐票</p>',
      ].join();
      final html = '''
<html><head><title>第一章 教廷的反应_某小说网</title></head>
<body>
<div class="wrapper"><div class="content">${ctrl * 6}</div></div>
<div id="chaptercontent" class="text">${_longBody()}</div>
</body></html>
''';
      final r = extractArticle(html, titleHint: '第一章 教廷的反应');
      expect(r.ok, isTrue);
      expect(r.containerHint, contains('#chaptercontent'));
      // 旧实现里外两层文本相同却各试了一次，containersTried 会是 3。
      expect(r.containersTried, 2, reason: '外层同文容器应被去重跳过');
    });

    test('大量噪声候选下子树统计与旧遍历结果一致', () {
      final sb = StringBuffer();
      sb.write('<html><head><title>第一章 测试_小说站</title></head><body>');
      sb.write('<div id="content" class="article-content">');
      for (var i = 0; i < 30; i++) {
        sb.write('<p>第$i段正文，夜色渐深，窗外的风声拂过树梢，远处传来隐约的钟声，他抬头望向窗外，一句话也没有说。</p>');
      }
      sb.write('</div>');
      for (var s = 0; s < 80; s++) {
        sb.write('<div class="item c$s"><a href="/book/$s">推荐书名$s</a>');
        sb.write('<p>这是书籍简介内容，用来制造噪声候选与链接密度。</p></div>');
      }
      sb.write('</body></html>');
      final r = extractArticle(sb.toString(), titleHint: '第一章 测试');
      expect(r.containerHint, contains('#content'));
      expect(r.paragraphs.length, 30);
      expect(r.paragraphs.first, contains('第0段正文'));
      expect(r.text, isNot(contains('推荐书名')));
    });

    test('链接墙删除后重算子树统计，rawChars 不再计入已删链接墙', () {
      final links = List.generate(
        8,
        (i) => '<a href="/b/$i">推荐书名$i</a>',
      ).join('、');
      String paraText(int i) =>
          '第$i段正文内容，夜色渐深，窗外的风声拂过树梢，远处传来隐约的钟声。';
      final paras = [
        for (var i = 0; i < 8; i++) '<p>${paraText(i)}</p>',
      ].join();
      final expectedRaw = [
        for (var i = 0; i < 8; i++) paraText(i),
      ].join().length;
      final html = '<html><head><title>第一章 测试_小说站</title></head><body>'
          '<div class="content_read"><div class="lm">热门推荐：$links</div>'
          '<div id="content">$paras</div></div></body></html>';
      final r = extractArticle(html, titleHint: '第一章 测试');
      expect(r.ok, isTrue);
      expect(r.text, isNot(contains('推荐书名')));
      expect(r.text, isNot(contains('热门推荐')));
      expect(r.paragraphs.length, 8);
      expect(r.rawChars, expectedRaw, reason: '祖先候选的 raw 不能还算已删链接墙');
    });

    test('链接墙先删再打分，推荐书名不混进正文', () {
      final links = List.generate(
        8,
        (i) => '<a href="/b/$i">推荐书名$i</a>',
      ).join('、');
      final paras = List.generate(
        8,
        (i) => '<p>第$i段正文，夜色渐深，窗外的风声拂过树梢，远处传来隐约的钟声，他抬头望向窗外，一句话也没有说。</p>',
      ).join();
      final html = '<html><head><title>第一章 测试_小说站</title></head><body>'
          '<div class="content_read"><div class="lm">热门推荐：$links</div>'
          '<div id="content">$paras</div></div></body></html>';
      final r = extractArticle(html, titleHint: '第一章 测试');
      expect(r.ok, isTrue);
      expect(r.paragraphs.length, 8);
      expect(r.text, isNot(contains('推荐书名')));
      expect(r.text, isNot(contains('热门推荐')));
    });
  });
}
