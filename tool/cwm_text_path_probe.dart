// 在已登录的 Edge 上下文里批量探测：付费章是否有任何「文本」通路。
// 已知：get_book_chapter_detail_info 返回 400002 此章节需图片化。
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
    return c.future.timeout(const Duration(seconds: 15), onTimeout: () => '<timeout>');
  }

  Future<String> probe(String path, String body, {bool get = false}) => eval('''
(async () => {
  try {
    const r = await fetch('$path'${get ? '' : ", {method:'POST', headers:{'Content-Type':'application/x-www-form-urlencoded','X-Requested-With':'XMLHttpRequest'}, body:'$body'}"});
    const t = await r.text();
    return r.status + ' | ' + t.slice(0, 300);
  } catch (e) { return 'ERR ' + e; }
})()
''');

  const paths = <String>[
    '/chapter/get_book_chapter_detail_info',
    '/chapter/get_book_chapter_txt',
    '/chapter/get_chapter_txt',
    '/chapter/book_chapter_txt',
    '/chapter/get_book_chapter_content',
    '/chapter/get_chapter_content',
    '/book/get_chapter_content',
    '/chapter/get_book_chapter_image_height',
  ];
  for (final p in paths) {
    final r = await probe(p, 'chapter_id=$cid');
    stdout.writeln('$p -> $r');
  }

  // get_book_chapter_image_height 返回高度；看下它到底给什么。
  final h = await eval('''
(async () => {
  const r = await fetch('/chapter/get_book_chapter_image_height?chapter_id=$cid&area_width=871&font_size=14&bg_color_name=default&text_color_name=default');
  return r.status + ' | ' + (await r.text()).slice(0,600);
})()
''');
  stdout.writeln('height -> $h');

  await ws.close();
}