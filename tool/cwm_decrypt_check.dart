// 解密对照：章 74 返回 100000 的内容到底是完整正文还是预览。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../lib/data/fanqie_crypto.dart';

Future<void> main(List<String> args) async {
  final cid = args.isNotEmpty ? args[0] : '107297360';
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

  final sess = await ev('''
(async () => {
  const r = await fetch('/chapter/ajax_get_session_code', {method:'POST',
    headers:{'Content-Type':'application/x-www-form-urlencoded','X-Requested-With':'XMLHttpRequest'},
    body:'chapter_id=$cid'});
  return await r.text();
})()
''');
  final ak = '${(jsonDecode(sess) as Map)['chapter_access_key'] ?? ''}';
  final detail = await ev('''
(async () => {
  const r = await fetch('/chapter/get_book_chapter_detail_info', {method:'POST',
    headers:{'Content-Type':'application/x-www-form-urlencoded','X-Requested-With':'XMLHttpRequest'},
    body:'chapter_id=$cid&chapter_access_key=${Uri.encodeQueryComponent(ak)}'});
  return await r.text();
})()
''', s: 40);
  await ws.close();

  if (detail.startsWith('<')) {
    stdout.writeln('响应异常: ${detail.substring(0, 200)}');
    return;
  }
  final j = jsonDecode(detail) as Map;
  stdout.writeln('code=${j['code']} tip=${j['tip']} rad=${j['rad']}');
  final content = '${j['chapter_content'] ?? j['content'] ?? ''}';
  final keys = j['encryt_keys'] ?? j['encrypt_keys'];
  stdout.writeln('密文长度=${content.length} keys=${(keys as List?)?.length ?? 0}');

  String text = content;
  if (keys is List && keys.isNotEmpty && ak.isNotEmpty) {
    final picks = <int>[
      ak.codeUnitAt(ak.length - 1) % keys.length,
      ak.codeUnitAt(0) % keys.length,
    ];
    for (final idx in picks) {
      final raw = base64Decode(text);
      final key = base64Decode('${keys[idx]}');
      final plain = FqBytes.aesCbcDecrypt(raw.sublist(16), key, raw.sublist(0, 16));
      text = utf8.decode(plain, allowMalformed: true);
    }
  }
  stdout.writeln('明文长度=${text.length}');
  stdout.writeln('前 300 字:\n${text.replaceAll(RegExp(r'<[^>]+>'), '').substring(0, text.replaceAll(RegExp(r'<[^>]+>'), '').length.clamp(0, 300))}');
  stdout.writeln('尾部 120 字:\n${text.replaceAll(RegExp(r'<[^>]+>'), '')}'.substring(
      (text.replaceAll(RegExp(r'<[^>]+>'), '').length - 120).clamp(0, 1 << 30)));
}