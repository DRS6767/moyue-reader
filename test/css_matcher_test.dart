import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:moyue_reader/data/css_matcher.dart';

void main() {
  group('CssMatcher 热路径优化一致性', () {
    final doc = html_parser.parse(
      '<html><body>'
      '<div id="box" class="foo bar">'
      '<ul class="list"><li class="item first" data-x="1">一</li>'
      '<li class="item" data-x="2">二</li></ul>'
      '<a class="foo" data-x="1" href="/a">A</a>'
      '<span class="foobar">S</span>'
      '</div></body></html>',
    );

    test('selectAll 与 package:html 常见选择器结果一致', () {
      for (final sel in [
        'div',
        '.foo',
        '#box',
        'div.foo',
        '[class]',
        '[data-x]',
        '[data-x="1"]',
        '[class~="bar"]',
        'div > ul',
        'div ul',
        'ul > li',
        'a.foo',
      ]) {
        final mine = CssMatcher.selectAll(doc, sel);
        final ref = doc.querySelectorAll(sel);
        expect(mine.length, ref.length, reason: sel);
        for (var i = 0; i < mine.length; i++) {
          expect(identical(mine[i], ref[i]), isTrue, reason: '$sel#$i');
        }
        expect(identical(CssMatcher.selectFirst(doc, sel), ref.first), isTrue,
            reason: sel);
      }
      expect(CssMatcher.selectFirst(doc, 'nope'), isNull);
      expect(CssMatcher.selectAll(doc, ''), isEmpty);
    });

    test('hasClass 独立 token 与空白边界', () {
      final e = doc.querySelector('#box')!;
      expect(CssMatcher.hasClass(e, 'foo'), isTrue);
      expect(CssMatcher.hasClass(e, 'bar'), isTrue);
      expect(CssMatcher.hasClass(e, 'fo'), isFalse);
      expect(CssMatcher.hasClass(e, 'foobar'), isFalse);
      expect(CssMatcher.hasClass(e, ''), isFalse);
      expect(CssMatcher.hasClass(e, 'foo bar'), isFalse);

      final raw = html_parser.parseFragment(
        '<div class="a\nb\tc\u00a0d  ee"></div>',
      ).querySelector('div')!;
      for (final t in ['a', 'b', 'c', 'd', 'ee']) {
        expect(CssMatcher.hasClass(raw, t), isTrue, reason: t);
      }
      expect(CssMatcher.hasClass(raw, 'e'), isFalse);
      expect(CssMatcher.hasClass(doc.querySelector('span')!, 'foo'), isFalse);
    });
  });
}