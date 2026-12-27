import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/web_http_error.dart';

void main() {
  test('网页抓取失败分类：429/403/404/502/503 给出不同下一步建议', () {
    expect(webHttpErrorHint(429, url: 'https://a.test/1'), contains('限流'));
    expect(webHttpErrorHint(429, url: 'https://a.test/1'), contains('停止连续重试'));
    expect(webHttpErrorHint(403, url: 'https://a.test/1'), contains('风控'));
    expect(webHttpErrorHint(401, url: 'https://a.test/1'), contains('登录'));
    expect(webHttpErrorHint(404, url: 'https://a.test/1'), contains('不存在'));
    expect(webHttpErrorHint(410, url: 'https://a.test/1'), contains('已删除'));
    expect(webHttpErrorHint(502, url: 'https://a.test/1'), contains('回源'));
    expect(webHttpErrorHint(503, url: 'https://a.test/1'), contains('临时不可用'));
    expect(webHttpErrorHint(500, url: 'https://a.test/1'), contains('服务端出错'));
    expect(webHttpErrorHint(418, url: 'https://a.test/1'), contains('被站点拒绝'));
    expect(
      webHttpErrorHint(200, url: 'https://a.test/1', body: 'Forbidden By WAF'),
      contains('风控'),
    );
    expect(webHttpErrorHint(429), contains('HTTP 429'));
  });

  test('web_fetch / web_article / scrape_book 都使用统一失败提示', () {
    final web = File('lib/assistant/tools/web_tools.dart').readAsStringSync();
    expect('webHttpErrorHint'.allMatches(web).length, greaterThanOrEqualTo(2));
    expect(web, isNot(contains("HTTP \${res.status}（\$url）。这个地址可能已经失效或被拦了。")));
    final scrape = File('lib/assistant/tools/scrape_tools.dart').readAsStringSync();
    expect(scrape, contains('webHttpErrorHint(tocRes.status'));
  });
}