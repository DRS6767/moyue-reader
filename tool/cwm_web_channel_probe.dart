// 在已登录的 Edge 页面上下文里，实测 go 源刺猬猫网页通道的接口返回。
// 前提：Edge 带 --remote-debugging-port=9222 且已登录 www.ciweimao.com。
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
  Future<String> eval(String expr) async {
    final myId = ++id;
    final c = Completer<String>();
    pending[myId] = c;
    ws.add(jsonEncode({
      'id': myId,
      'method': 'Runtime.evaluate',
      'params': {'expression': expr, 'awaitPromise': true, 'returnByValue': true},
    }));
    return c.future.timeout(const Duration(seconds: 20), onTimeout: () => '<timeout>');
  }

  Future<String> post(String path, String body) => eval('''
(async () => {
  const r = await fetch('$path', {
    method:'POST',
    headers:{'Content-Type':'application/x-www-form-urlencoded','X-Requested-With':'XMLHttpRequest'},
    body: '$body'
  });
  return await r.text();
})()
''');

  final sessionRaw = await post('/chapter/ajax_get_session_code', 'chapter_id=$cid');
  stdout.writeln('=== ajax_get_session_code ===');
  stdout.writeln(sessionRaw.substring(0, sessionRaw.length.clamp(0, 600)));

  String accessKey = '';
  try {
    final j = jsonDecode(sessionRaw) as Map;
    accessKey = '${j['chapter_access_key'] ?? ''}';
  } catch (_) {}
  stdout.writeln('accessKey=$accessKey');

  if (accessKey.isNotEmpty) {
    final detailRaw = await post(
      '/chapter/get_book_chapter_detail_info',
      'chapter_id=$cid&chapter_access_key=${Uri.encodeQueryComponent(accessKey)}',
    );
    stdout.writeln('=== get_book_chapter_detail_info ===');
    stdout.writeln(detailRaw.substring(0, detailRaw.length.clamp(0, 2000)));
  }

  final imgRaw = await post('/chapter/ajax_get_image_session_code', 'chapter_id=$cid');
  stdout.writeln('=== ajax_get_image_session_code ===');
  stdout.writeln(imgRaw.substring(0, imgRaw.length.clamp(0, 1500)));

  await ws.close();
}
