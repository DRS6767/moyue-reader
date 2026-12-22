// 探测 WAP 站付费章是否是文本（登录态下）。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

const cid = '107297359';

Future<void> main() async {
  final tabs = jsonDecode(
    await http.read(Uri.parse('http://127.0.0.1:9222/json/list')),
  ) as List;
  final tab = tabs.firstWhere(
    (t) => '${t['url']}'.contains('ciweimao.com'),
    orElse: () => throw '没找到刺猬猫页面',
  );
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
  Future<String> eval(String expr, {int sec = 25}) async {
    final myId = ++id;
    final c = Completer<String>();
    pending[myId] = c;
    ws.add(jsonEncode({
      'id': myId,
      'method': 'Runtime.evaluate',
      'params': {'expression': expr, 'awaitPromise': true, 'returnByValue': true},
    }));
    return c.future.timeout(Duration(seconds: sec), onTimeout: () => '<timeout>');
  }

  // 用已登录域下的 cookie 去请求 wap（同站 cookie 会在 fetch 里带上）。
  for (final u in <String>[
    'https://wap.ciweimao.com/chapter/$cid',
    'https://wap.ciweimao.com/book/100250086',
  ]) {
    final r = await eval('''
(async () => {
  try {
    const r = await fetch('$u', {credentials:'include'});
    const t = await r.text();
    return r.status + ' len=' + t.length + ' || ' + t.slice(0, 250).replace(/\\s+/g,' ');
  } catch(e) { return 'ERR ' + e; }
})()
''');
    stdout.writeln('[WAP] $u\n  $r\n');
  }

  await ws.close();
}