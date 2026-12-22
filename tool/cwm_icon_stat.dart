// 统计目录里各图标类的数量，判断 icon-unlock 是「已解锁」还是「未解锁」。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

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
  Future<String> ev(String e, {int s = 25}) async {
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

  stdout.writeln(await ev('''
(async () => {
  const r = await fetch('/chapter-list/100250086/book_detail', {credentials:'include'});
  const t = await r.text();
  const icons = {};
  for (const m of t.matchAll(/icon-([a-z-]+)/g)) icons[m[1]] = (icons[m[1]]||0)+1;
  // 前 40 章各自图标
  const items = [...t.matchAll(/<i class='icon-([a-z-]+)'><\\/i>([^<]{0,40})/g)]
    .slice(0, 30).map(m => m[1] + ' | ' + m[2].trim());
  // 免费章（前几章）通常无锁
  return JSON.stringify({icons, sample: items.slice(0,12)});
})()
'''));
  await ws.close();
}