import 'package:flutter_test/flutter_test.dart';
import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:moyue_reader/data/legado_rule.dart';

/// Legado / 异次元 规则语法的回归测试。
///
/// 这些用例全部来自真实书源（276个书源.json / 图源.txt），
/// 改解析器时先跑这个文件，避免「能解析」变成「解析成空串」。
void main() {
  Document doc(String body) => html_parser.parse('<html><body>$body</body></html>');

  group('Legado class/id/tag 前缀', () {
    test('class.x@tag.y 取列表', () {
      final d = doc('''
        <ul class="list_ul"><li>一</li><li>二</li></ul>
        <ul class="other"><li>三</li></ul>''');
      final nodes = LegadoRule.selectNodes('class.list_ul@tag.li', d);
      expect(nodes.map((e) => e.text), ['一', '二']);
    });

    test('id.x@dl.1@dd 索引下钻', () {
      final d = doc('''
        <div id="list">
          <dl><dd>a</dd></dl>
          <dl><dd>b1</dd><dd>b2</dd></dl>
        </div>''');
      final nodes = LegadoRule.selectNodes('id.list@dl.1@dd', d);
      expect(nodes.map((e) => e.text), ['b1', 'b2']);
    });

    test('.p1@a.0@text 取首个子节点文本', () {
      final d = doc('<div class="p1"><a>第一本</a><a>第二本</a></div>');
      expect(LegadoRule.extract('.p1@a.0@text', d, ''), '第一本');
    });

    test('tag.h1.0@text 带索引的标签', () {
      final d = doc('<div><h1>甲</h1><h1>乙</h1></div>');
      expect(LegadoRule.extract('tag.h1.0@text', d, ''), '甲');
    });

    test('tag.a@href 取属性', () {
      final d = doc('<div><a href="/book/1">书</a></div>');
      expect(LegadoRule.extract('tag.a@href', d, ''), '/book/1');
    });

    test('class.a b 多类名同时匹配', () {
      final d = doc('''
        <div class="pure-u-1-1 pure-u-xl-1-3 novel_cell">命中</div>
        <div class="pure-u-1-1">不命中</div>''');
      final nodes = LegadoRule.selectNodes(
        'class.pure-u-1-1 pure-u-xl-1-3 novel_cell',
        d,
      );
      expect(nodes.length, 1);
      expect(nodes.first.text, '命中');
    });
  });

  group('普通 CSS 与提取器', () {
    test('复合选择器 + text', () {
      final d = doc('<div class="content"><p>第一段</p><p>第二段</p></div>');
      expect(
        LegadoRule.extract('class.content@p@textNodes', d, ''),
        '第一段 第二段',
      );
    });

    test('#content@html 保留标签', () {
      final d = doc('<div id="content"><p>正文</p></div>');
      expect(LegadoRule.extract('#content@html', d, ''), '<p>正文</p>');
    });

    test('空选择器只给属性名时作用于当前节点', () {
      final d = doc('<a href="/x">t</a>');
      final a = d.querySelector('a')!;
      expect(LegadoRule.extract('text', a, ''), 't');
      expect(LegadoRule.extract('href', a, ''), '/x');
    });

    test('没有 @ 的纯选择器取首个文本', () {
      final d = doc('<div class="title">书名</div>');
      expect(LegadoRule.extract('.title', d, ''), '书名');
    });

    test('向后兼容 so-novel 风格 td.even > a@text', () {
      final d = doc('''
        <table><tbody><tr>
          <td class="even"><a href="/b/1">书名</a></td>
          <td class="odd"><a>最新章节</a></td>
        </tr></tbody></table>''');
      final tr = d.querySelector('tr')!;
      expect(LegadoRule.extract('td.even > a@text', tr, ''), '书名');
      expect(LegadoRule.extract('td.even > a@href', tr, ''), '/b/1');
    });
  });

  group('异次元语法', () {
    test('!0 索引 + 层级下钻', () {
      final d = doc('''
        <div class="l-box"><div class="pure-g">
          <div class="comics-chapters"><a href="/c/1">第1话</a></div>
          <div class="comics-chapters"><a href="/c/2">第2话</a></div>
        </div></div>''');
      final nodes = LegadoRule.selectNodes(
        '.l-box@.pure-g!0@.comics-chapters',
        d,
      );
      expect(nodes.length, 2);
    });

    test('|| 备选：第一支为空时用第二支', () {
      final d = doc('''
        <div class="pure-g">
          <div class="comics-chapters"><a>第1话</a></div>
        </div>''');
      final nodes = LegadoRule.selectNodes(
        '.l-box@.pure-g!0@.comics-chapters||.pure-g@.comics-chapters',
        d,
      );
      expect(nodes.length, 1);
      expect(nodes.first.text, '第1话');
    });

    test('amp-img@data-src 自定义标签 + 属性', () {
      final d = doc('<div><amp-img data-src="https://img/1.jpg"></amp-img></div>');
      expect(LegadoRule.extract('amp-img@data-src', d, ''), 'https://img/1.jpg');
    });

    test('多图：selectNodes 拿到全部 amp-img 再逐个取属性', () {
      final d = doc('''
        <div class="viewer">
          <amp-img data-src="https://img/1.jpg"></amp-img>
          <amp-img data-src="https://img/2.jpg"></amp-img>
          <amp-img src="https://img/3.jpg"></amp-img>
        </div>''');
      final nodes = LegadoRule.selectNodes('class.viewer@amp-img', d);
      expect(nodes.length, 3);
      final urls = nodes
          .map((e) => LegadoRule.extract('data-src', e, ''))
          .where((e) => e.isNotEmpty)
          .toList();
      expect(urls, ['https://img/1.jpg', 'https://img/2.jpg']);
    });
  });

  group('净化和组合', () {
    test('## 正则净化可链式', () {
      final d = doc('<div id="content">正文 广告 www.abc.com 结束</div>');
      final v = LegadoRule.extract('#content@text##广告|www\\.[a-z.]+', d, '');
      expect(v.replaceAll(RegExp(r'\s+'), ' '), '正文 结束');
    });

    test('&& 合并多段', () {
      final d = doc('<div><span class="a">甲</span><span class="b">乙</span></div>');
      final v = LegadoRule.extract('.a@text&&.b@text', d, '');
      expect(v, '甲\n乙');
    });

    test('|| 取第一个非空', () {
      final d = doc('<div><span class="b">乙</span></div>');
      expect(LegadoRule.extract('.a@text||.b@text', d, ''), '乙');
    });
  });

  group('异次元特有写法', () {
    test('单井号净化：@ 之后的 # 才是净化分隔符', () {
      final d = doc('<span class="update-time">更新至 第12话</span>');
      final v = LegadoRule.extract(
        r'class.update-time@text#^.*?更新至\s*',
        d,
        '',
      );
      expect(v, '第12话');
    });

    test('#content 里的井号是 id 选择器，不能被当净化', () {
      final d = doc('<div id="content">正文</div>');
      expect(LegadoRule.extract('#content@text', d, ''), '正文');
    });

    test('自定义属性名 data-hreflink', () {
      final d = doc('<div><a data-hreflink="/c/9.html">第9话</a></div>');
      expect(LegadoRule.extract('tag.a@data-hreflink', d, ''), '/c/9.html');
    });

    test('@ 后的 HTML 标签名仍按下级选择器处理', () {
      final d = doc('<li class="head-info-title"><h1>书名</h1></li>');
      expect(LegadoRule.extract('li.head-info-title@h1@text', d, ''), '书名');
    });

    test('加密规则 :_H006_ 判为不支持', () {
      expect(
        LegadoRule.unsupported(':_H006_26JyXc3p+4xEp5r/MFi48ADANjX9ATKX'),
        isTrue,
      );
    });

    test('裸 JS 片段判为不支持', () {
      expect(
        LegadoRule.unsupported(r'var text = result.match(/^.*>(.*?)<\/a>/)[1];'),
        isTrue,
      );
    });

    test('整条规则只有一个自定义属性名（追书神器 data-href）', () {
      final d = doc('<div class="book" data-href="/b/9">书名</div>');
      final n = d.querySelector('.book')!;
      expect(LegadoRule.extract('data-href', n, ''), '/b/9');
    });

    test('单段标签名仍按选择器处理，不会被当属性', () {
      final d = doc('<div><span>文字</span></div>');
      expect(LegadoRule.extract('span', d, ''), '文字');
      expect(LegadoRule.extract('a', d, ''), '');
    });
  });

  group('净化替换与 URL 模板', () {
    test('净化替换支持 \$1 / \$2 组引用', () {
      final d = doc('<span>https://x.org/book/12345.html</span>');
      final v = LegadoRule.extract(
        r'text##\D+((\d+)\d{3})\D*##https://img/$2/$1.jpg',
        d,
        '',
      );
      expect(v, 'https://img/12/12345.jpg');
    });

    test('搜索模板的可选段 <,&p={{page}}> 只去掉尖括号', () {
      expect(
        LegadoRule.fillTemplate(
          '/search.php?q={{key}}<,&p={{page}}>',
          key: '书',
        ),
        '/search.php?q=%E4%B9%A6,&p=1',
      );
    });

    test('搜索模板里的 JS 表达式占位符被剔除，不写坏 URL', () {
      expect(
        LegadoRule.fillTemplate(
          'https://a.com/s?d={{Date.now()}}&k={{key}}',
          key: 'x',
        ),
        'https://a.com/s?d=&k=x',
      );
    });

    test('baseUrl / host 占位符', () {
      expect(
        LegadoRule.fillTemplate(
          '{{baseUrl}}/search?k={{key}}',
          key: 'a',
          baseUrl: 'https://b.com/',
        ),
        'https://b.com/search?k=a',
      );
    });
  });

  group('不支持的规则要显式报出来', () {
    test('@js: 前缀', () {
      expect(LegadoRule.unsupported('@js: result'), isTrue);
      expect(LegadoRule.extract('@js: result', doc('<p>x</p>'), ''),
          '');
      expect(
        LegadoRule.evaluate('@js: result', doc('<p>x</p>'), '').status,
        RuleStatus.unsupported,
      );
    });

    test('<js> 包裹', () {
      expect(LegadoRule.unsupported('<js>\nresult\n</js>'), isTrue);
    });

    test('JSONPath', () {
      expect(LegadoRule.unsupported('\$.data.list'), isTrue);
      expect(LegadoRule.selectNodes('\$.data.list', doc('<p>x</p>')), isEmpty);
    });

    test('@XPath:', () {
      expect(LegadoRule.unsupported('@XPath://div'), isTrue);
    });

    test('中段混入 @js: 时按不支持处理，不返回半截结果', () {
      const rule = 'a@text\n@js:\nresult + "x"';
      expect(LegadoRule.unsupported(rule), isTrue);
    });

    test('合法规则不会误判为不支持', () {
      expect(LegadoRule.unsupported('#content@html'), isFalse);
      expect(LegadoRule.unsupported('class.list@tag.li'), isFalse);
      expect(LegadoRule.unsupported('.a@text&&.b@text'), isFalse);
    });
  });

  group('Header 尾缀（异次元解密后大量出现）', () {
    test('stripHeader 去掉 @Header:{...}，保留选择器', () {
      expect(
        LegadoRule.stripHeader(
          'class.item@tag.img@data-src@Header:{Referer:"http://zcymh.com/"}',
        ),
        'class.item@tag.img@data-src',
      );
    });

    test('没有 Header 的规则原样返回', () {
      expect(LegadoRule.stripHeader('class.lazy@data-original'),
          'class.lazy@data-original');
    });

    test('带 Header 的规则仍能取到值', () {
      final d = doc('<div class="item"><img data-src="https://x.org/1.jpg"></div>');
      final v = LegadoRule.extract(
        'class.item@tag.img@data-src@Header:{Referer:"http://zcymh.com/"}',
        d,
        'http://zcymh.com',
      );
      expect(v, 'https://x.org/1.jpg');
    });

    test('headersOf 解析字面量 Referer', () {
      final h = LegadoRule.headersOf(
        'class.item@img@src@Header:{Referer:"http://zcymh.com/"}',
        baseUrl: 'http://zcymh.com',
      );
      expect(h['Referer'], 'http://zcymh.com/');
    });

    test('headersOf 把 host 占位换成站点域名', () {
      final h = LegadoRule.headersOf(
        'class.lazy@data-original@Header:{Referer:host}',
        baseUrl: 'https://www.roumh.com',
      );
      expect(h['Referer'], 'www.roumh.com');
    });

    test('多个头用逗号分隔', () {
      final h = LegadoRule.headersOf(
        'tag.img@src@Header:{Referer:host, "User-Agent":"custom"}',
        baseUrl: 'https://a.com',
      );
      expect(h['Referer'], 'a.com');
      expect(h['User-Agent'], 'custom');
    });

    test('Header 里的内容不会被判成不支持', () {
      expect(
        LegadoRule.unsupported('tag.img@src@Header:{Referer:host}'),
        isFalse,
      );
    });
  });

  group('单竖线或分支（异次元写法）', () {
    test('第一支为空时回退到第二支', () {
      final d = doc('<ul class="touxiang_list"><li>A</li><li>B</li></ul>');
      final nodes = LegadoRule.selectNodes(
        'class.item masonry_brick|class.touxiang_list@tag.li',
        d,
      );
      expect(nodes.map((e) => e.text), ['A', 'B']);
    });

    test('取值规则也能回退', () {
      final d = doc(
        '<div class="imgcont"><p><img src="https://x.org/2.jpg"></p></div>',
      );
      final v = LegadoRule.extract(
        'id.big-pic@tag.img@src|class.imgcont@tag.p.@tag.img@src',
        d,
        '',
      );
      expect(v, 'https://x.org/2.jpg');
    });

    test('|| 不会被单竖线拆坏', () {
      final d = doc('<div class="b">B</div>');
      expect(LegadoRule.extract('class.a@text||class.b@text', d, ''), 'B');
    });
  });
}
