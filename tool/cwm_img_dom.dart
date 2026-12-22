// 读页面上正文图的 img 元素实际状态（naturalWidth/complete/src）。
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

  stdout.writeln(await ev('''
(() => {
  const imgs = Array.from(document.querySelectorAll('img')).map(i => ({
    src: (i.currentSrc||i.src||'').slice(-60),
    nw: i.naturalWidth, nh: i.naturalHeight, dw: i.width, dh: i.height,
    cls: i.className, id: i.id
  })).filter(o => o.src && !/avatar-default|empty\\.gif/.test(o.src));
  return JSON.stringify(imgs, null, 1);
})()
'''));
  stdout.writeln('--- 正文区 HTML ---');
  stdout.writeln(await ev('''
(() => {
  const c = document.querySelector('.content');
  return c ? c.innerHTML.replace(/\\s+/g,' ').slice(0, 900) : 'no .content';
})()
'''));
  await ws.close();
}