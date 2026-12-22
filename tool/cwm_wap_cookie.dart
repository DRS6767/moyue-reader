// 用 Edge 的完整登录 Cookie（含 HttpOnly）直连 WAP 站章节页，看已购章是否为文本。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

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
      pending.remove(mid)!.complete(jsonEncode(r));
    }
  });
  final i = ++id;
  final c = Completer<String>();
  pending[i] = c;
  ws.add(jsonEncode({'id': i, 'method': 'Network.getAllCookies'}));
  final raw = await c.future.timeout(const Duration(seconds: 15),
      onTimeout: () => '{"cookies":[]}');
  await ws.close();

  final list = ((jsonDecode(raw) as Map)['cookies'] as List?) ?? const [];
  final ck = <String>[];
  for (final e in list) {
    final m = e as Map;
    final name = '${m['name']}';
    final domain = '${m['domain']}';
    if (domain.contains('ciweimao')) ck.add('$name=${m['value']}');
  }
  final cookieHeader = ck.join('; ');
  stdout.writeln('cookie 条数=${ck.length}');

  final client = http.Client();
  const ua = 'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36';
  for (final u in <String>[
    'https://wap.ciweimao.com/chapter/$cid',
    'https://www.ciweimao.com/chapter/$cid',
  ]) {
    try {
      final r = await client.get(
        Uri.parse(u),
        headers: {'User-Agent': ua, 'Cookie': cookieHeader},
      ).timeout(const Duration(seconds: 25));
      final body = utf8.decode(r.bodyBytes, allowMalformed: true);
      final hasCh = body.contains('往生堂') || body.contains('派蒙');
      stdout.writeln('\n[${u.split('/')[2]}] HTTP ${r.statusCode} len=${body.length} '
          '正文命中=$hasCh');
      final m = RegExp(r'<div[^>]*(content|chapter)[^>]*>').firstMatch(body);
      stdout.writeln('  容器: ${m?.group(0) ?? '无'}');
      if (hasCh) {
        final k = body.indexOf('往生堂');
        stdout.writeln('  片段: ${body.substring((k - 80).clamp(0, 1 << 30), k + 200).replaceAll(RegExp(r'\s+'), ' ')}');
      }
    } catch (e) {
      stdout.writeln('\n[$u] 失败: $e');
    }
  }
  client.close();
}