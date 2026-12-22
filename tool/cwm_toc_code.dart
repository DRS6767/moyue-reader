// 关联：目录图标(lock/unlock) × 文本接口返回码 × 字数，抽出规律。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

Future<void> main(List<String> args) async {
  final bookId = args.isNotEmpty ? args[0] : '100250086';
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
  Future<String> ev(String e, {int s = 60}) async {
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

  final r = await ev('''
(async () => {
  const t = await (await fetch('/chapter-list/$bookId/book_detail', {credentials:'include'})).text();
  const items = [...t.matchAll(/<i class='icon-([a-z-]+)'><\\/i>([^<]{0,50})<\\/a>/g)]
    .map(m => ({icon: m[1], name: m[2].trim()}));
  // 从前 5 章 + 中间 3 章 + 末尾 2 章取样
  const toc = [...t.matchAll(/href="https:\\/\\/www\\.ciweimao\\.com\\/chapter\\/(\\d+)"/g)]
    .map(m => m[1]);
  const picked = [...new Set([...toc.slice(0,5), ...toc.slice(70,76), ...toc.slice(-3)])];
  const rows = [];
  for (const cid of picked) {
    const s = await (await fetch('/chapter/ajax_get_session_code', {method:'POST',
      headers:{'Content-Type':'application/x-www-form-urlencoded','X-Requested-With':'XMLHttpRequest'},
      body:'chapter_id=' + cid})).text();
    let ak = ''; try { ak = JSON.parse(s).chapter_access_key || ''; } catch(e){}
    const d = await (await fetch('/chapter/get_book_chapter_detail_info', {method:'POST',
      headers:{'Content-Type':'application/x-www-form-urlencoded','X-Requested-With':'XMLHttpRequest'},
      body:'chapter_id=' + cid + '&chapter_access_key=' + encodeURIComponent(ak)})).text();
    let dj = {}; try { dj = JSON.parse(d); } catch(e){}
    rows.push({cid, code: dj.code, tip: dj.tip || '', clen: (dj.chapter_content||'').length});
  }
  return JSON.stringify({icons: items.slice(0,6), total: items.length, rows}, null, 1);
})()
''', s: 90);
  stdout.writeln(r);
  await ws.close();
}