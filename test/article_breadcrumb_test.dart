/// 正文清洗的两个「每章都犯一次」的毛病：
///   1. 面包屑被一起框进来，于是每章第一句都是「站名 > 分类 > 书名 > 卷名」；
///   2. 正文容器把 `<h1>章名</h1>` 也算一段，阅读页顶上已有章名，重复一遍。
library;

import 'package:flutter_test/flutter_test.dart';

import '../lib/assistant/search/article_extractor.dart';

String _page(String inner, {String title = '第三章 试炼'}) =>
    '<html><head><title>$title - 某小说网</title></head><body>'
    '<div class="content_read">$inner</div></body></html>';

void main() {
  test('面包屑「站名 > 分类 > 书名 > 卷名」被剃掉', () {
    final html = _page(
      '<h1>第一卷 序章~撞大运的倒霉蛋</h1>'
      '<p>千白羽的小说站 &gt; 玄幻小说 &gt; 恶役少爷怎么可能会是圣女？ &gt; 第一卷 序章~</p>'
      '<p>十一月初的榆城，寒意骤降。街上的行人把领口竖得老高，脚步匆匆。</p>'
      '<p>文尼站在王宫的长阶下，手里握着一支玫瑰，指尖冻得发白。</p>'
      '<p>他等了三个时辰，等的那个少女终于出现了。</p>',
      title: '第一卷 序章~撞大运的倒霉蛋',
    );
    final art = extractArticle(html, titleHint: '第一卷 序章~撞大运的倒霉蛋');
    final text = art.paragraphs.join('\n');
    expect(text.contains('千白羽'), isFalse, reason: '面包屑不该出现在正文里');
    expect(text.contains('&gt;'), isFalse);
    expect(text.contains('十一月初的榆城'), isTrue);
    expect(art.paragraphs.length, 3, reason: 'h1 与面包屑各去掉一条');
  });

  test('开头与章名重复的那一段被去掉，正文本身不丢', () {
    final html = _page(
      '<h1>第三章 试炼</h1>'
      '<p>第三章 试炼</p>'
      '<p>擂台四周挤满了人，空气里全是汗味与铁锈味。</p>'
      '<p>裁判举起手，示意双方就位。</p>'
      '<p>文尼抬头看了一眼对面的少年。</p>',
    );
    final art = extractArticle(html, titleHint: '第三章 试炼');
    expect(art.paragraphs.first, contains('擂台四周'));
    expect(art.paragraphs.where((p) => p == '第三章 试炼').length, 0);
  });

  test('正文里正常出现的「>」不会被误杀', () {
    final html = _page(
      '<p>他把箭头画成 a &gt; b 的样子，又在旁边补了一句：这就是术式的流向。</p>'
      '<p>老魔法师看了半天，忽然笑出声来，说这东西他教了三十年也没见过。</p>'
      '<p>窗外的雨越下越大，敲在石阶上像有人在数数。</p>',
      title: '第四章 术式',
    );
    final art = extractArticle(html, titleHint: '第四章 术式');
    expect(art.paragraphs.length, 3);
    expect(art.paragraphs.first, contains('术式的流向'));
  });
}
