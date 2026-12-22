// 验证：登录态下直接用 Cookie 调图片化链路，能否拿到正文 PNG 并拼出全文。
// 关键：image_code 带 + / = 必须 urlencode；height 决定切片数。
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
  Future<String> eval(String expr, {int sec = 30}) async {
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

  // 1) 图片会话码
  final sess = await eval('''
(async () => {
  const r = await fetch('/chapter/ajax_get_image_session_code', {method:'POST',
    headers:{'Content-Type':'application/x-www-form-urlencoded','X-Requested-With':'XMLHttpRequest'},
    body:'chapter_id=$cid'});
  return await r.text();
})()
''');
  stdout.writeln('session: ${sess.substring(0, sess.length.clamp(0, 200))}');
  final j = jsonDecode(sess) as Map;
  final imageCode = '${j['image_code']}';

  // 2) 图片高度
  final target = 'chapter_id=$cid&area_width=871&font_size=14'
      '&bg_color_name=default&text_color_name=default';
  final h = await eval('''
(async () => {
  const r = await fetch('/chapter/get_book_chapter_image_height?$target');
  return (await r.text());
})()
''');
  stdout.writeln('height raw: ${h.substring(0, h.length.clamp(0, 200))}');

  // 3) 下载 PNG，看响应大小与前 8 字节
  final pngInfo = await eval('''
(async () => {
  const u = '/chapter/book_chapter_image?$target&image_code=' + encodeURIComponent('$imageCode');
  const r = await fetch(u);
  const b = await r.arrayBuffer();
  const u8 = new Uint8Array(b);
  return JSON.stringify({status:r.status, type:r.headers.get('content-type'), len:u8.length,
    head:Array.from(u8.slice(0,8))});
})()
''');
  stdout.writeln('png: $pngInfo');

  await ws.close();
}