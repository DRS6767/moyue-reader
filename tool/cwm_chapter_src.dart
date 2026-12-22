// 从浏览器上下文抓章节页源码，找图片化渲染的 JS 逻辑。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

const cid = '107297359';

Future<void> main() async {
  final tabs = jsonDecode(
    await http.read(Uri.parse('http://127.0.0.1:9222/json/list')),
  ) as List;
  final tab = tabs.firstWhere((t) => '${t['url']}'.contains('ciweimao.com'));
  final ws = await WebSocket.connect('${tab['webSocketDebuggerUrl']}');
  final pending = <int, Completer<String>>{};
  var id = 0;
  ws.listen((msg) {
    final m = jsonDecode(msg as String) as Map<String, dynamic>;
    final mid = m['id'];
    if (mid is int && pending.containsKey(mid)) {
      final r = m['result'] as Map?;
      final val = r?['result'] as Map?;
      pending.remove(mid)!.complete('${val?['value'] ?? val?['description'] ?? m}');
    }
  });
  Future<String> ev(String e, {int s = 30}) async {
    final i = ++id;
    final c = Completer<String>();
    pending[i] = c;
    ws.add(jsonEncode({
      'id': i,
      'method': 'Runtime.evaluate',
      'params': {'expression': e, 'awaitPromise': true, 'returnByValue': true},
    }));
    return c.future.timeout(Duration(seconds: s), onTimeout: () => '<timeout>');
  }

  final html = await ev('''
(async () => {
  const r = await fetch('/chapter/$cid', {credentials:'include'});
  const t = await r.text();
  return t;
})()
''', s: 40);
  final f = File('tool/cwm_chapter_live.html');
  await f.writeAsString(html);
  stdout.writeln('saved ${await f.length()} bytes');

  // 找关键词附近
  for (final kw in <String>['book_chapter_image', 'image_code', 'area_height', 'need_image']) {
    var i = -1;
    var n = 0;
    while (n < 2) {
      i = html.indexOf(kw, i + 1);
      if (i < 0) break;
      stdout.writeln('\n--- $kw @$i ---');
      stdout.writeln(html.substring((i - 260).clamp(0, 1 << 30), (i + 320).clamp(0, html.length)));
      n++;
    }
  }
  await ws.close();
}