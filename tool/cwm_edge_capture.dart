// 通过 CDP 监听页面网络请求，抓网页版获取正文的真实接口。
// 先运行本工具开始监听，然后在 Edge 里刷新章节页。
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

  ws.add(jsonEncode({
    'id': 1,
    'method': 'Network.enable',
  }));
  // 导航到目标章节页，触发正文请求
  ws.add(jsonEncode({
    'id': 2,
    'method': 'Page.navigate',
    'params': {'url': 'https://www.ciweimao.com/chapter/107297359'},
  }));

  stdout.writeln('监听 12 秒，捕获正文相关请求...');
  final sw = Stopwatch()..start();
  await for (final msg in ws.timeout(const Duration(seconds: 14))) {
    final m = jsonDecode(msg as String) as Map<String, dynamic>;
    if (m['method'] == 'Network.requestWillBeSent') {
      final req = (m['params'] as Map)?['request'] as Map?;
      final url = '${req?['url'] ?? ''}';
      if (url.contains('ciweimao') &&
          (url.contains('chapter') ||
              url.contains('content') ||
              url.contains('cpt') ||
              url.contains('ajax') ||
              req?['method'] == 'POST')) {
        stdout.writeln('[${req?['method']}] $url');
        final post = req?['postData'];
        if (post != null) stdout.writeln('    POST: ${'$post'.substring(0, '${'$post'}'.length.clamp(0, 200))}');
      }
    }
    if (sw.elapsed.inSeconds >= 12) break;
  }
  await ws.close();
}
