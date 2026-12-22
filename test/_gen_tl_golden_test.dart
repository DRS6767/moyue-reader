import 'dart:convert';
import 'dart:io';
import 'dart:math' show Random;
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/content_cleaner.dart';
import 'package:moyue_reader/data/rule_engine.dart';

/// 生成「RuleEngine.parseContent 最终段落列表」golden，供 Rust 端到端对齐。
/// 每条样本带 cleanTag / cleanTxt 参数与实际期望的 lines。
void main() {
  final rnd = Random(2024);
  const pool = '的一是在不了有和人这中大为上个国我以要他时来用们生到作地于出就分对成会可主发年动同工也能下过子说产种面而方后多定行学法所民得经十三之进着等部度家电力里如水化高自二理起小物现实加量都两体制机当使点从业本去把性好应开它合还因由其些然前外天政四日那社义事平形相全表间样与关各重新线内数正心反你明看原又么利比或但质气第向道命此变条只没结解问意建月公无系军很情者最立代想已通并提直题党程展五果料象员革位入常文总次品式活设及管特件长求老头基资边流路级少图山统接知较将组见计别她手角期根论运农指几九区强放决西被干做必战先回则任取据处队南给色光门即保治北造百规热领七海口东导器压志世金增争济阶油思术极交受联什认六共权收证改清己美再采转更单风切打白教速花带安场身车例真务具万每目至达走积示议声报斗完类八离华名确才科张信马节话米整空元况今集温传土许步群广石记需段研界拉林律叫且究观越织装影算低持音众书布复容儿须际商非验连断深难近矿千周委素技备半办青省列习响约支般史感劳便团往酸历市克何除消构府称太准精值号率族维划选标写存候毛亲快效斯院查江型眼王按格养易置派层片始却专状育厂京识适属圆包火住调满县局照参红细引听该铁价严龙飞';
  String para(int n) => List.generate(n, (_) => pool[rnd.nextInt(pool.length)]).join();

  final samples = <Map<String, dynamic>>[];
  void add(String name, String html,
      {String cleanTag = '', String cleanTxt = '', List<String> userRules = const []}) {
    ContentCleaner.applyUserRules(userRules);
    final lines = RuleEngine.parseContent(html, null, cleanTag: cleanTag, cleanTxt: cleanTxt);
    ContentCleaner.applyUserRules(const []);
    samples.add({
      'name': name,
      'html': html,
      'cleanTag': cleanTag,
      'cleanTxt': cleanTxt,
      if (userRules.isNotEmpty) 'userRules': userRules,
      'expect': lines,
    });
  }

  add('plain-ps', '<div>${List.generate(6,(i)=>'<p>${para(50)}</p>').join()}</div>');
  add('unclosed-p', '<div><p>${para(40)}<p>${para(40)}<p>${para(40)}</div>');
  add('mixed-inline', '<div><p>${para(30)}<span>${para(20)}</span>${para(30)}</p><br>${para(30)}</div>');
  add('ad-script', '<div><script>var x=1;</script><p>${para(40)}</p><div class="ad">广告 ${para(10)}</div><p>${para(40)}</p></div>');
  add('entity', '<p>${para(20)}&nbsp;&amp;&lt;&gt;&quot;&#39;&#20013;${para(20)}</p>');
  add('nested-div', '<div><div><div><p>${para(40)}</p></div></div></div>');
  add('br-only', '<div>${para(30)}<br>${para(30)}<br/>${para(30)}</div>');
  add('whitespace', '<div>  \n\t <p> ${para(30)} </p>  <p>${para(30)}</p> </div>');
  add('fullwidth-space', '<p>${para(20)}\u3000\u3000${para(20)}</p>');
  // 带 cleanTag 的：删广告 div / script / aside
  add('cleantag-ad', '<div><div class="ad-top">${para(20)}</div><p>${para(40)}</p><aside>${para(20)}</aside><p>${para(40)}</p></div>',
      cleanTag: 'div.ad-top, aside, script');
  // 带 cleanTxt 的：删网址正则
  add('cleantxt-url', '<p>${para(20)}www.abc.com${para(20)}</p><p>${para(40)}</p>',
      cleanTxt: r'www\.\w+\.com');
  // 批 42：Dart/ECMAScript 与 Rust 正则语义差异样本（\w/\d/\s/\b/ASCII、点号行终止符）
  add('cleantxt-word-ascii', '<p>广告abc结束</p><p>广告中文结束</p>', cleanTxt: r'广告\w+结束');
  add('cleantxt-digit-ascii', '<p>第12章</p><p>第１２章</p>', cleanTxt: r'第\d+章');
  add('cleantxt-space-set', '<p>a\uFEFFb</p><p>a\u0085b</p>', cleanTxt: r'a\sb');
  add('cleantxt-dot-term', '<p>a\u2028b</p><p>aXb</p>', cleanTxt: r'a.b');
  add('cleantxt-word-boundary', '<p>abc广告def</p>', cleanTxt: r'\b广告\b');
  add('userrule-word-boundary', '<p>abc广告def</p><p>正常正文</p>', userRules: [r'\b广告\b']);
  // 推广行：应被 ContentCleaner.isPromoLine 剔除
  add('promo-line', '<p>${para(40)}</p><p>一秒记住本站域名</p><p>${para(40)}</p><p>本章未完，请点击下一页继续阅读</p>');
  // 批 47：7 类推广行逐条覆盖（含前置空格、全/半角括号、超 40 字不误删）
  add('promo-all',
      '<p>${para(40)}</p>'
      '<p>  请记住本站域名【笔趣阁】 </p>'
      '<p>手机用户请浏览 m.abc.com 阅读</p>'
      '<p>本章尚未完，请点击下一页继续阅读</p>'
      '<p>（本章完）</p>'
      '<p>(本章完结)</p>'
      '<p>【本章完】</p>'
      '<p>百度搜索 书名 最新章节</p>'
      '<p>求收藏求月票</p>'
      '<p>投推荐票</p>'
      '<p>双击屏幕</p>'
      '<p>最新章节地址</p>'
      '<p>txt下载地址：m.abc.com</p>'
      '<p>${para(50)}本章未完成为了凑字数后面还有很大一段正常剧情不能被当推广删掉</p>'
      '<p>${para(40)}</p>');
  // 批 47：行内网址 / 裸域名 / 连续空白 / 悬挂标点组合
  add('urls-and-ws',
      '<p>请看：www.abc.com</p>'
      '<p>  甲\u00a0\u3000\t乙  https://example.com/a?b=1&amp;c=2 丙 </p>'
      '<p>测试 b.net/path 后文</p>'
      '<p>第一行<br>第二行<BR>第三行<br/>第四行</p>'
      '<p><SPAN class="x">跨越</SPAN><span>两边</span>的<span class="ad">广告</span>正文</p>',
      cleanTag: 'span.ad');
  // 批 47：cleanTag 在本页一个节点都没删（走 remove_tags 的 Borrowed 短路）
  add('cleantag-no-match',
      '<div><p>${para(30)}</p><p>${para(30)}</p></div>',
      cleanTag: 'div.not-here, aside.foo');
  // 批 47：多条用户规则叠加（含锚点与中文）与繁体正文
  add('userrules-multi',
      '<p>广告开头正常正文</p>'
      '<p>正常正文</p>'
      '<p>末尾有广告词</p>'
      '<p>${para(20)}</p>',
      userRules: [r'^广告', r'广告词$', r'求月票']);
  for (var k = 0; k < 6; k++) {
    final b = StringBuffer('<div id="c">');
    b.write('<script>ad=$k</script>');
    for (var i = 0; i < 20; i++) { b.write('<p>${para(60)}</p>'); if (i%5==0) b.write('<div class="ad">${para(15)}</div>'); }
    b.write('</div>');
    add('big-$k', b.toString());
  }

  File('tool/hanmap_rs/tl_golden.json').writeAsStringSync(
    const JsonEncoder.withIndent(' ').convert(samples));
  print('wrote ${samples.length} samples, totalLines=${samples.fold<int>(0,(a,s)=>a+(s['expect'] as List).length)}');
}
