// Base URL 缓存的行为回归：缓存命中/非法 URL 回落/重复解析结果一致。
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/rule_engine.dart';
import 'package:moyue_reader/data/url_util.dart';

void main() {
  test('parseBaseUriCached 缓存合法与非法 base', () {
    final a = parseBaseUriCached('https://a.com/x/');
    final b = parseBaseUriCached('https://a.com/x/');
    expect(identical(a, b), isTrue);
    expect(parseBaseUriCached('::::'), isNull);
    expect(parseBaseUriCached('::::'), isNull);
  });

  test('RuleEngine.resolveUrl 多次调用结果与 Uri.resolve 一致', () {
    const base = 'https://a.com/dir/sub/page.html?x=1';
    const hrefs = ['next.html', '/root', '//cdn.x/y', '../up', '#frag', '', '?q=2'];
    for (final h in hrefs) {
      final expected = h.isEmpty
          ? Uri.parse(base).toString()
          : Uri.parse(base).resolve(h).toString();
      expect(RuleEngine.resolveUrl(base, h), expected);
      expect(RuleEngine.resolveUrl(base, h), expected);
    }
    // 非法 base 与 page_reader_test 的契约一致：不抛，返回原 href
    expect(RuleEngine.resolveUrl('::::', 'x'), 'x');
  });
}