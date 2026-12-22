// 对比章 73（需图片化）与章 74（可直接给文本）的权限差异。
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

  for (final cid in <String>['107297359', '107297360']) {
    stdout.writeln('\n===== $cid 页面实际文本 =====');
    final r = await ev('''
(async () => {
  const r = await fetch('/chapter/$cid', {credentials:'include'});
  const t = await r.text();
  const m = t.match(/字数：(\\d+)/);
  const buy = t.includes('购买本章');
  const sub = t.includes('订阅');
  const len = (t.match(/chapter_content|txt_content|J_ChapterContent/g) || []).length;
  return JSON.stringify({chars: m?m[1]:'?', hasBuyBtn: buy, hasSub: sub, contentMarkers: len, size: t.length});
})()
''');
    stdout.writeln(r);
  }
  await ws.close();
}