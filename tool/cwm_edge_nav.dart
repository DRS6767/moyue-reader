// 通过 CDP 检查/导航 Edge 里的刺猬猫页面。
// dart run tool/cwm_edge_nav.dart [url]   （不传 url 则只检查当前状态）
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

Future<void> main(List<String> args) async {
  final tabs = jsonDecode(
    await http.read(Uri.parse('http://127.0.0.1:9222/json/list')),
  ) as List;
  final tab = tabs.firstWhere(
    (t) => '${t['url']}'.contains('ciweimao'),
    orElse: () => throw 'Edge 里没找到刺猬猫页面',
  );
  final ws = await WebSocket.connect('${tab['webSocketDebuggerUrl']}');

  int id = 0;
  Future<Map<String, dynamic>> eval(String expr) async {
    final myId = ++id;
    ws.add(jsonEncode({
      'id': myId,
      'method': 'Runtime.evaluate',
      'params': <String, dynamic>{
        'expression': expr,
        'returnByValue': true,
        'awaitPromise': true,
      },
    }));
    await for (final msg in ws.timeout(const Duration(seconds: 8))) {
      final m = jsonDecode(msg as String) as Map<String, dynamic>;
      if (m['id'] == myId) return m;
    }
    return <String, dynamic>{'error': 'timeout'};
  }

  if (args.isNotEmpty) {
    final url = args[0];
    ws.add(jsonEncode({
      'id': 999,
      'method': 'Page.navigate',
      'params': <String, String>{'url': url},
    }));
    stdout.writeln('导航到 $url');
    await Future<void>.delayed(const Duration(seconds: 3));
  }

  final r = await eval(
    'JSON.stringify({url:location.href,title:document.title,'
    'text:document.body?document.body.innerText.substring(0,300):"",'
    'login:!!document.querySelector("#dosubmmit"),'
    'cookies:document.cookie.substring(0,200)})',
  );
  stdout.writeln(jsonEncode(r['result']?['result']?['value'] ?? r));
  await ws.close();
}
