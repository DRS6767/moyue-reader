import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:moyue_reader/data/go_site_adapters.dart';

void main() {
  group('go 站点适配器公共辅助', () {
    test('goClean 折叠空白、去 nbsp 与 \\r、丢空行', () {
      expect(
        goClean('  第一行\u00a0\u00a0内容 \r\n\t\n  第二行\t  another   '),
        '第一行 内容\n第二行 another',
      );
      expect(goClean(''), '');
      expect(goClean(' \r\n\u00a0\n\t '), '');
      expect(goClean('单行 无换行'), '单行 无换行');
      // Dart trim 含 U+0085/U+FEFF，但 ECMAScript \s 不含 U+0085（行内必须保留）。
      expect(goClean('a\u0085b'), 'a\u0085b');
      expect(goClean('a \u0085  b'), 'a \u0085 b');
      expect(goClean('\u0085\ufeff a \u3000\t b \u0085 '), 'a b');
      expect(goClean('a\rb\r\nc'), 'ab\nc');
      expect(goClean('a\u00a0\u00a0b\n\u00a0\n c '), 'a b\nc');
    });

    test('goHasClass 只认独立 class token，不认子串', () {
      final e = html_parser.parseFragment('<div class="foo\tbar  baz"></div>')
          .querySelector('div')!;
      expect(goHasClass(e, 'foo'), isTrue);
      expect(goHasClass(e, 'bar'), isTrue);
      expect(goHasClass(e, 'baz'), isTrue);
      expect(goHasClass(e, 'ba'), isFalse);
      expect(goHasClass(e, 'foobar'), isFalse);

      final none = html_parser.parseFragment('<div></div>').querySelector('div')!;
      expect(goHasClass(none, 'foo'), isFalse);

      final ws = html_parser.parseFragment(
        '<div class=" a\nb\tc\u00a0d  foo-bar "></div>',
      ).querySelector('div')!;
      expect(goHasClass(ws, 'b'), isTrue);
      expect(goHasClass(ws, 'c'), isTrue);
      expect(goHasClass(ws, 'd'), isTrue);
      expect(goHasClass(ws, 'foo-bar'), isTrue);
      expect(goHasClass(ws, 'foo'), isFalse);
      expect(goHasClass(ws, ''), isFalse);
      expect(goHasClass(ws, 'a b'), isFalse);
    });

    test('goFirst / goAll / goById / goMeta 基本行为', () {
      final doc = html_parser.parse(
        '<html><head><meta property="og:title" content=" 书名 "></head>'
        '<body><div id="box"><p class="a b">正文</p></div></body></html>',
      );
      expect(goAll(doc, 'p'), hasLength(1));
      expect(goFirst(doc, 'p')?.text, '正文');
      expect(goFirst(doc, 'span'), isNull);
      expect(goById(doc, 'box'), isNotNull);
      expect(goById(doc, 'none'), isNull);
      expect(goMeta(doc, 'OG:TITLE'), '书名');
      expect(goTextClean(goFirst(doc, 'p')), '正文');
    });

    test('goAll/goFirst 与 package:html 结果一致；goById 取文档序首个', () {
      final doc = html_parser.parse(
        '<html><head><meta name="author" content="A"><meta property="og:x" content="X"></head>'
        '<body><div id="a" class="box x"><span id="b" class="box">B</span></div>'
        '<div id="c" class="box"><a href="/x" id="d">D</a></div></body></html>',
      );
      for (final sel in ['[class]', '[id]', 'meta[name]', 'meta[property]', '*', 'div', 'span', 'a']) {
        final a = goAll(doc, sel);
        final b = doc.querySelectorAll(sel);
        expect(a.length, b.length, reason: sel);
        for (var i = 0; i < a.length; i++) {
          expect(identical(a[i], b[i]), isTrue, reason: '$sel#$i');
        }
        expect(identical(goFirst(doc, sel), b.first), isTrue, reason: sel);
      }
      expect(goFirst(doc, 'nope'), isNull);
      expect(goById(doc, 'a')?.localName, 'div');
      expect(goById(doc, 'b')?.text, 'B');
      expect(goById(doc, 'd')?.localName, 'a');
      expect(goById(doc, 'none'), isNull);
      // 根自身带 id 不算后代（与 querySelectorAll 语义一致）。
      final box = doc.querySelector('#a')!;
      expect(goById(box, 'a'), isNull);
      expect(goById(box, 'b')?.text, 'B');
    });

    test('goText 跳过 script/style，br 可选保留换行', () {
      final doc = html_parser.parse(
        '<div id="x">a<script>bad</script><style>css</style><br>b<span>c</span></div>',
      );
      final node = goById(doc, 'x')!;
      expect(goText(node), 'abc');
      expect(goText(node, br: true), 'a\nbc');
      expect(goText(null), '');
    });
  });
}