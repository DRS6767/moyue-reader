// 保存网页图片化链路返回的 PNG，判断它到底是正文图还是提示图。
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

  final sess = await eval('''
(async () => {
  const r = await fetch('/chapter/ajax_get_image_session_code', {method:'POST',
    headers:{'Content-Type':'application/x-www-form-urlencoded','X-Requested-With':'XMLHttpRequest'},
    body:'chapter_id=$cid'});
  return await r.text();
})()
''');
  final imageCode = '${(jsonDecode(sess) as Map)['image_code']}';

  for (final w in <int>[871, 375]) {
    final target = 'chapter_id=$cid&area_width=$w&font_size=14'
        '&bg_color_name=default&text_color_name=default';
    final b64 = await eval('''
(async () => {
  const u = '/chapter/book_chapter_image?$target&image_code=' + encodeURIComponent('$imageCode');
  const r = await fetch(u);
  const b = await r.arrayBuffer();
  let bin = '';
  const u8 = new Uint8Array(b);
  for (let i=0;i<u8.length;i++) bin += String.fromCharCode(u8[i]);
  return btoa(bin);
})()
''');
    if (b64.startsWith('<')) {
      stdout.writeln('w=$w 取图失败: ${b64.substring(0, 100)}');
      continue;
    }
    final file = File('tool/cwm_paid_$w.png');
    await file.writeAsBytes(base64Decode(b64));
    stdout.writeln('w=$w -> ${file.path} (${await file.length()} bytes)');
  }

  // 顺带打印页面里正文区的实际 DOM 结构（图片数、img src 形态）
  final dom = await eval('''
(() => {
  const imgs = Array.from(document.querySelectorAll('img')).map(i => (i.src||'').slice(0,110));
  return JSON.stringify({count: imgs.length, imgs: imgs.slice(0,6),
    bodyText: (document.body.innerText||'').slice(0,200)});
})()
''');
  stdout.writeln('dom: $dom');

  await ws.close();
}