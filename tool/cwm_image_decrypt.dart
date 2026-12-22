// 1) 用 myDecrypt 解出 image_code 再取图，看是否为正文大图
// 2) 直接在 WAP 域名下打开章节页，读正文是否文本
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../lib/data/fanqie_crypto.dart';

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
  Future<String> ev(String e, {int s = 40}) async {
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

  // ---- 1) 解密 image_code ----
  final sess = await ev('''
(async () => {
  const r = await fetch('/chapter/ajax_get_image_session_code', {method:'POST',
    headers:{'Content-Type':'application/x-www-form-urlencoded','X-Requested-With':'XMLHttpRequest'},
    body:'chapter_id=$cid'});
  return await r.text();
})()
''');
  final j = jsonDecode(sess) as Map;
  final keys = (j['encryt_keys'] as List?) ?? const [];
  final ak = '${j['access_key'] ?? ''}';
  final encCode = '${j['image_code'] ?? ''}';
  stdout.writeln('keys=${keys.length} accessKey=$ak encCode.len=${encCode.length}');

  // myDecrypt: 两轮 AES-CBC，key 取 accessKey 首/尾字符对 keys.length 取模
  String dec = encCode;
  final picks = <int>[
    ak.codeUnitAt(ak.length - 1) % keys.length,
    ak.codeUnitAt(0) % keys.length,
  ];
  for (final idx in picks) {
    final raw = base64Decode(dec);
    final key = base64Decode('${keys[idx]}');
    final plain = FqBytes.aesCbcDecrypt(raw.sublist(16), key, raw.sublist(0, 16));
    dec = utf8.decode(plain, allowMalformed: true);
  }
  stdout.writeln('解密后 image_code = $dec');

  // ---- 2) 用解密后的 code 取图 ----
  final info = await ev('''
(async () => {
  const u = '/chapter/book_chapter_image?chapter_id=$cid&area_width=871&font=undefined'
    + '&font_size=14&image_code=' + encodeURIComponent('${dec.replaceAll("'", "\\'")}')
    + '&bg_color_name=default&text_color_name=default';
  const r = await fetch(u);
  const ab = await r.arrayBuffer();
  const u8 = new Uint8Array(ab);
  let bin=''; for (let i=0;i<u8.length;i++) bin+=String.fromCharCode(u8[i]);
  return JSON.stringify({status:r.status, type:r.headers.get('content-type'),
    len:ab.byteLength, b64: ab.byteLength > 200000 ? '' : btoa(bin)});
})()
''');
  final ij = jsonDecode(info) as Map;
  stdout.writeln('图片: status=${ij['status']} type=${ij['type']} bytes=${ij['len']}');
  final b64 = '${ij['b64']}';
  if (b64.isNotEmpty && ij['len'] is int && (ij['len'] as int) > 1000) {
    final f = File('tool/cwm_paid_real.png');
    await f.writeAsBytes(base64Decode(b64));
    stdout.writeln('已存 ${f.path}');
  }

  await ws.close();
}