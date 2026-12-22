/// 单点调试：抓一页，打印 content 规则各变体求值结果 + 字数。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../lib/data/net.dart';
import '../lib/data/rule_engine.dart';
import '../lib/data/rule_eval.dart';

class _Direct extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..findProxy = ((_) => 'DIRECT')
        ..connectionTimeout = const Duration(seconds: 15);
}

Future<void> dump(String url, List<String> rules, {String? referer}) async {
  final res = await Net.get(url, referer: referer);
  // ignore: avoid_print
  print('URL=$url status? bodyLen=${res.body.length} finalUrl=${res.finalUrl}');
  final doc = RuleDoc(raw: res.body, baseUrl: res.finalUrl.isEmpty ? url : res.finalUrl);
  for (final r in rules) {
    final raw = await RuleEval.strOfDoc(r, doc);
    final paras = RuleEngine.parseContent(raw, doc.doc);
    final chars = paras.fold<int>(0, (a, p) => a + p.length);
    // ignore: avoid_print
    print('  rule="$r" rawLen=${raw.length} paras=${paras.length} chars=$chars');
    if (paras.isNotEmpty) {
      // ignore: avoid_print
      print('    first2=${paras.take(2).toList()}');
    }
  }
}

void main() {
  HttpOverrides.global = _Direct();
  test('debug content', () async {
    // 2kxs.me
    await dump('http://2kxs.me/bqg/302/999.html', [
      '#content@html',
      '#content@html##<script[\\s\\S]*?</script>##',
      '#content@text',
    ], referer: 'http://2kxs.me/bqg/302/');
    // shuquzw
    await dump('http://shuquzw.la/0/9/9881/3087728.html', [
      '#content@html##<script[\\s\\S]*?</script>##',
    ], referer: 'http://shuquzw.la/0/9/9881/');
    // shuquzw 第一节 (first real)
    await dump('http://shuquzw.la/0/9/9881/3080978.html', [
      '#content@html##<script[\\s\\S]*?</script>##',
    ], referer: 'http://shuquzw.la/0/9/9881/');
  }, timeout: const Timeout(Duration(minutes: 3)));
}
