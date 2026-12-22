// 严格复刻页面自己的图片请求（含 font=undefined），看能否拿到真正的正文图。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

Future<void> main(List<String> args) async {
  final cid = args.isNotEmpty ? args[0] : '107297359';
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
  Future<String> ev(String e, {int s = 35}) async {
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
  const out = {};
  const s = await (await fetch('/chapter/ajax_get_image_session_code', {method:'POST',
    headers:{'Content-Type':'application/x-www-form-urlencoded','X-Requested-With':'XMLHttpRequest'},
    body:'chapter_id=$cid'})).text();
  let j = {}; try { j = JSON.parse(s); } catch(e){}
  out.imageCode = (j.image_code||'').slice(0,20);
  out.accessKey = j.access_key || '';
  out.keyCount = (j.encryt_keys||[]).length;

  const bases = [
    '/chapter/book_chapter_image?chapter_id=$cid&area_width=871&font=undefined&font_size=14',
    '/chapter/book_chapter_image?chapter_id=$cid&area_width=871&font_size=14',
    '/chapter/book_chapter_image?chapter_id=$cid&area_width=871&area_height=1875&font_size=14',
  ];
  for (const b of bases) {
    for (const extra of ['&bg_color_name=default&text_color_name=default', '']) {
      const u = b + extra + '&image_code=' + encodeURIComponent(j.image_code || '');
      try {
        const rr = await fetch(u);
        const ab = await rr.arrayBuffer();
        out[u.slice(40, 90) + extra.slice(0, 8)] = rr.status + ':' + ab.byteLength
          + ':' + rr.headers.get('content-type');
      } catch(e) { out['ERR ' + b.slice(0,40)] = '' + e; }
    }
  }
  return JSON.stringify(out, null, 1);
})()
''', s: 60);
  stdout.writeln(r);
  await ws.close();
}