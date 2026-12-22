// 查已登录账号的余额 / 已购记录 / 这本书的订阅状态。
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
  Future<String> ev(String e, {int s = 20}) async {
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

  // 首页右上角通常有书币余额
  for (final u in <String>[
    'https://www.ciweimao.com/',
    'https://www.ciweimao.com/book/100250086',
  ]) {
    final r = await ev('''
(async () => {
  const r = await fetch('$u', {credentials:'include'});
  const t = await r.text();
  const m = t.match(/(书币|余额|已订阅|订阅)[^<]{0,40}/g);
  return JSON.stringify({status:r.status, hits: m ? m.slice(0,8) : []});
})()
''');
    stdout.writeln('[${u.split('/').last}] $r');
  }

  // 这本书的目录页：付费章有没有「已购」标记
  final toc = await ev('''
(async () => {
  const r = await fetch('/chapter-list/100250086/book_detail', {credentials:'include'});
  const t = await r.text();
  const idx = t.indexOf('我家还蛮大的');
  return JSON.stringify({status:r.status, len:t.length,
    near: idx<0 ? null : t.slice(Math.max(0,idx-300), idx+120).replace(/\\s+/g,' ')});
})()
''');
  stdout.writeln('TOC: ${toc.substring(0, toc.length.clamp(0, 900))}');

  await ws.close();
}