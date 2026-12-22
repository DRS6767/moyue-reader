// unlock 章正文为什么是空的：检查页面 JS 变量与正文容器。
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

  // 页面里的 JS 关键变量
  stdout.writeln('vars: ' + await ev('''
(() => {
  const keys = ['chapter_id','book_id','need_jian','is_vip','chapter_info','image_code','area_width'];
  const o = {};
  keys.forEach(k => { try { if (typeof window[k] !== 'undefined') o[k] = JSON.stringify(window[k]).slice(0,80); } catch(e){} });
  return JSON.stringify(o);
})()
'''));

  // 正文容器每个候选的 html 长度
  stdout.writeln('nodes: ' + await ev('''
(() => {
  const sel = ['#J_ChapterContent','.chapter-content','#chapterContent','.txt-content',
    '#J_BookChapterContent','.chapter_content','#htmlContent','.content'];
  const o = {};
  sel.forEach(s => { const e = document.querySelector(s);
    if (e) o[s] = e.innerHTML.length + ' | ' + e.innerHTML.slice(0,100).replace(/\\s+/g,' '); });
  return JSON.stringify(o);
})()
'''));

  // 页面是否请求过 book_chapter_image（性能记录）
  stdout.writeln('perf: ' + await ev('''
(() => {
  const e = performance.getEntriesByType('resource')
    .filter(r => /image|chapter/.test(r.name))
    .map(r => r.name.slice(0,130) + ' => ' + Math.round(r.transferSize||0));
  return JSON.stringify(e.slice(-10));
})()
'''));

  await ws.close();
}