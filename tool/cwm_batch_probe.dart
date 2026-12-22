// 批量对照：多章文本接口 + 图片接口（补 area_height 参数）。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

Future<void> main(List<String> args) async {
  final cids = args.isNotEmpty
      ? args
      : <String>['107297359', '107297360', '107297361', '107297362', '100000001'];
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
    final out = await ev('''
(async () => {
  const R = {};
  // 文本接口
  const s = await (await fetch('/chapter/ajax_get_session_code', {method:'POST',
    headers:{'Content-Type':'application/x-www-form-urlencoded','X-Requested-With':'XMLHttpRequest'},
    body:'chapter_id=$cid'})).text();
  let ak = '';
  try { ak = JSON.parse(s).chapter_access_key || ''; } catch(e){}
  const d = await (await fetch('/chapter/get_book_chapter_detail_info', {method:'POST',
    headers:{'Content-Type':'application/x-www-form-urlencoded','X-Requested-With':'XMLHttpRequest'},
    body:'chapter_id=$cid&chapter_access_key=' + encodeURIComponent(ak)})).text();
  let dj = {};
  try { dj = JSON.parse(d); } catch(e){ R.detailRaw = d.slice(0,80); }
  R.textCode = dj.code; R.textTip = dj.tip || ''; R.rad = dj.rad || 0;
  R.clen = (dj.chapter_content || '').length;
  // 图片接口（带 height）
  const hs = await (await fetch('/chapter/get_book_chapter_image_height?chapter_id=$cid&area_width=871&font_size=14&bg_color_name=default&text_color_name=default')).text();
  R.height = hs.trim().slice(0,20);
  const is = await (await fetch('/chapter/ajax_get_image_session_code', {method:'POST',
    headers:{'Content-Type':'application/x-www-form-urlencoded','X-Requested-With':'XMLHttpRequest'},
    body:'chapter_id=$cid'})).text();
  let ic = '';
  try { ic = JSON.parse(is).image_code || ''; } catch(e){}
  if (ic) {
    const u = '/chapter/book_chapter_image?chapter_id=$cid&area_width=871&area_height=' + (R.height||871)
      + '&font_size=14&bg_color_name=default&text_color_name=default&image_code=' + encodeURIComponent(ic);
    const b = await (await fetch(u)).arrayBuffer();
    R.imgBytes = b.byteLength;
  }
  return JSON.stringify(R);
})()
''', s: 40);
    stdout.writeln('$cid -> $out');
  }
  await ws.close();
}