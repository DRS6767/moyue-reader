// 读已登录账号下这章的真实状态（是否已购、正文区结构）。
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

  stdout.writeln('--- 页面正文区文本 ---');
  stdout.writeln(await ev('''
(() => {
  const t = document.body.innerText.replace(/\\s+/g,' ');
  const i = t.indexOf('第七十三章');
  return t.slice(Math.max(0,i-60), i+300);
})()
'''));
  stdout.writeln('--- 关键词命中 ---');
  stdout.writeln(await ev('''
(() => {
  const t = document.body.innerText;
  const hits = ['订阅','购买','已购','未购买','余额','书币','VIP','余额不足','章节需'];
  return JSON.stringify(hits.map(h => h + ':' + t.includes(h)));
})()
'''));
  stdout.writeln('--- 正文容器 class ---');
  stdout.writeln(await ev('''
(() => {
  const ids = ['chapter-content','J_ChapterContent','chapterContent','content'];
  const out = {};
  ids.forEach(k => { const e = document.getElementById(k); if (e) out[k] = e.className + ' | ' + e.innerHTML.slice(0,120); });
  const el = document.querySelector('[class*=chapter]');
  return JSON.stringify({ids: out, firstChapterClass: el ? el.className : null});
})()
'''));
  await ws.close();
}