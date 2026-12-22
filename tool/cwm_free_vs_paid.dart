// 对照：免费章 vs 付费章，在网页登录态下分别要文本和图片，比字节数。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

Future<void> main(List<String> args) async {
  final cids = args.isNotEmpty ? args : <String>['107297359', '107297360'];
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

  for (final cid in cids) {
    stdout.writeln('\n========== chapter $cid ==========');
    // 1) 文本接口
    final sess = await ev('''
(async () => {
  const r = await fetch('/chapter/ajax_get_session_code', {method:'POST',
    headers:{'Content-Type':'application/x-www-form-urlencoded','X-Requested-With':'XMLHttpRequest'},
    body:'chapter_id=$cid'});
  return await r.text();
})()
''');
    String ak = '';
    try { ak = '${(jsonDecode(sess) as Map)['chapter_access_key'] ?? ''}'; } catch (_) {}
    stdout.writeln('sessionCode: ${sess.substring(0, sess.length.clamp(0, 120))}');

    final detail = await ev('''
(async () => {
  const r = await fetch('/chapter/get_book_chapter_detail_info', {method:'POST',
    headers:{'Content-Type':'application/x-www-form-urlencoded','X-Requested-With':'XMLHttpRequest'},
    body:'chapter_id=$cid&chapter_access_key=${Uri.encodeQueryComponent(ak)}'});
  const t = await r.text();
  return t.slice(0, 260);
})()
''');
    stdout.writeln('detail: $detail');

    // 2) 图片链路字节数
    final img = await ev('''
(async () => {
  const s = await (await fetch('/chapter/ajax_get_image_session_code', {method:'POST',
    headers:{'Content-Type':'application/x-www-form-urlencoded','X-Requested-With':'XMLHttpRequest'},
    body:'chapter_id=$cid'})).text();
  let code = '';
  try { code = JSON.parse(s).image_code || ''; } catch(e) {}
  if (!code) return 'no image_code: ' + s.slice(0,120);
  const u = '/chapter/book_chapter_image?chapter_id=$cid&area_width=871&font_size=14'
    + '&bg_color_name=default&text_color_name=default&image_code=' + encodeURIComponent(code);
  const r = await fetch(u);
  const b = await r.arrayBuffer();
  return 'status=' + r.status + ' bytes=' + b.byteLength;
})()
''');
    stdout.writeln('image: $img');
  }

  await ws.close();
}