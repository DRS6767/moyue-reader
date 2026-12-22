import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/page_reader.dart';

const String _html = '''
<html><head>
<meta charset="utf-8">
<title> 搜索 "剑来" 的结果 — 某小说网 </title>
<script>var t = "不该出现";</script>
<style>.a{color:#000}</style>
</head><body>
<h1>搜索结果</h1>
<p>共找到 2 本相关书籍&nbsp;。</p>
<form action="/search.html" method="get">
  <input name="keyword" value="">
  <input name="page" value="1">
  <input type="submit" value="搜索">
  <select name="type"><option value="1">书名</option></select>
</form>
<ul>
  <li><a href="/book/1/">剑来</a></li>
  <li><a href="/book/2/">雪中悍刀行</a></li>
  <li><a href="/book/1/">剑来</a></li>
  <li><a href="/book/3/"><img src="x.png"></a></li>
  <li><a href="javascript:void(0)">收藏</a></li>
</ul>
<footer><a href="https://other.com/about">关于本站</a></footer>
</body></html>
''';

void main() {
  group('digestHtml 页面抽取', () {
    test('标题与正文：脚本样式不进文本，实体正确还原', () {
      final d = digestHtml(_html, baseUrl: 'http://novel.test/search?k=x');
      expect(d.title, '搜索 "剑来" 的结果 — 某小说网');
      expect(d.charset, 'utf-8');
      expect(d.text, contains('共找到 2 本相关书籍'));
      expect(d.text, isNot(contains('不该出现')));
      expect(d.text, isNot(contains('color:#000')));
      expect(d.text, isNot(contains('\u00a0')));
    });

    test('搜索表单：action 绝对化，字段名齐、submit 排除', () {
      final d = digestHtml(_html, baseUrl: 'http://novel.test/search?k=x');
      expect(d.forms.length, 1);
      final f = d.forms.first;
      expect(f.action, 'http://novel.test/search.html');
      expect(f.method, 'GET');
      // 空值字段也要留着 —— 那正是留给关键词的
      expect(f.fields.containsKey('keyword'), isTrue);
      expect(f.fields['keyword'], '');
      expect(f.fields.containsKey('page'), isTrue);
      expect(f.fields.containsKey('type'), isTrue);
      expect(f.fields.containsKey(''), isFalse);
    });

    test('链接：相对地址补全、重复去重、无文字与 javascript 跳过', () {
      final d = digestHtml(_html, baseUrl: 'http://novel.test/search?k=x');
      final urls = d.links.map((l) => l.url).toList();
      expect(urls, contains('http://novel.test/book/1/'));
      expect(urls, contains('http://novel.test/book/2/'));
      expect(urls, contains('https://other.com/about'));
      // 同一地址只留一条
      expect(urls.where((u) => u.endsWith('/book/1/')).length, 1);
      // 纯图标链接没有文字，对 AI 没信息量
      expect(urls.any((u) => u.contains('/book/3/')), isFalse);
      expect(urls.any((u) => u.startsWith('javascript:')), isFalse);
      expect(d.links.firstWhere((l) => l.url.endsWith('/book/1/')).text, '剑来');
    });

    test('文本超预算时头尾都保留（表单常压在页脚）', () {
      final long = StringBuffer('<html><body>');
      long.write('<p>开头的那一段关键信息</p>');
      for (var i = 0; i < 400; i++) {
        long.write('<p>第 $i 行填充内容，用来把预算吃满。</p>');
      }
      long.write('<p>结尾的搜索框说明</p></body></html>');
      final d = digestHtml(long.toString(), baseUrl: 'http://x.com', maxChars: 600);
      expect(d.truncated, isTrue);
      expect(d.text, contains('开头的那一段'));
      expect(d.text, contains('结尾的搜索框'));
      expect(d.text.length, lessThan(900));
    });

    test('相对地址解析对非法输入不抛异常', () {
      expect(resolveUrl('http://a.com/x/', 'y/z'), 'http://a.com/x/y/z');
      expect(resolveUrl('http://a.com/', ''), 'http://a.com/');
      expect(() => resolveUrl('::::', 'x'), returnsNormally);
    });

    test('空 HTML 不炸', () {
      final d = digestHtml('', baseUrl: 'http://x.com');
      expect(d.text, isEmpty);
      expect(d.links, isEmpty);
      expect(d.forms, isEmpty);
    });
  });
}
