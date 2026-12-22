// 抓网页 VIP 章图片化链路的完整请求 URL / postData / 响应首字节。
// 前提：Edge 带 --remote-debugging-port=9222 且已登录。
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

Future<void> main() async {
  final tabs = jsonDecode(
    await http.read(Uri.parse('http://127.0.0.1:9222/json/list')),
  ) as List;
  final tab = tabs.firstWhere(
    (t) => '${t['url']}'.contains('ciweimao.com'),
    orElse: () => throw '没找到刺猬猫页面',
  );
  final ws = await WebSocket.connect('${tab['webSocketDebuggerUrl']}');
  final reqId = <String, String>{};
  ws.listen((msg) {
    final m = jsonDecode(msg as String) as Map<String, dynamic>;
    if (m['method'] == 'Network.requestWillBeSent') {
      final p = m['params'] as Map?;
      final req = p?['request'] as Map?;
      final url = '${req?['url'] ?? ''}';
      if (url.contains('chapter') &&
          (url.contains('image') || url.contains('height') || url.contains('session'))) {
        reqId['${p?['requestId']}'] = url;
        stdout.writeln('[REQ ${req?['method']}] $url');
        final post = req?['postData'];
        if (post != null) stdout.writeln('  POST: $post');
      }
    }
    if (m['method'] == 'Network.responseReceived') {
      final p = m['params'] as Map?;
      final rid = '${p?['requestId']}';
      if (reqId.containsKey(rid)) {
        final resp = p?['response'] as Map?;
        stdout.writeln('  RESP ${resp?['status']} ${resp?['mimeType']} ${reqId[rid]}');
      }
    }
  });
  ws.add(jsonEncode({'id': 1, 'method': 'Network.enable'}));
  ws.add(jsonEncode({
    'id': 2,
    'method': 'Page.reload',
    'params': {'ignoreCache': true},
  }));
  stdout.writeln('监听 15 秒...');
  await Future<void>.delayed(const Duration(seconds: 15));
  await ws.close();
}
