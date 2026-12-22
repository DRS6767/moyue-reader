// 用浏览器里的真实 Cookie（含 HttpOnly login_token）直连 App API，
// 检验「网页登录票据能否直接当 App 票据用」。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../lib/data/ciweimao_api.dart';

Future<void> main() async {
  // 1) 取全部 Cookie（含 HttpOnly）
  final client = HttpClient();
  final req = await client.getUrl(
      Uri.parse('http://127.0.0.1:9222/json/list'));
  final resp = await req.close();
  final tabs = jsonDecode(await resp.transform(utf8.decoder).join()) as List;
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
  final cookiesRaw = await c.future.timeout(const Duration(seconds: 15),
      onTimeout: () => '{}');
  await ws.close();

  final ck = jsonDecode(cookiesRaw) as Map;
  final list = (ck['cookies'] as List?) ?? const [];
  String token = '';
  String account = '';
  String readerId = '';
  for (final e in list) {
    final m = e as Map;
    final name = '${m['name']}';
    if (name == 'login_token') token = '${m['value']}';
    if (name == 'user_id' || name == 'reader_id') readerId = '${m['value']}';
  }
  stdout.writeln('cookie 条数=${list.length}');
  stdout.writeln('login_token=$token  reader_id=$readerId  account=$account');

  if (token.isEmpty) {
    stdout.writeln('没拿到 login_token');
    return;
  }

  // 2) 用这个 token 直接打 App 正文接口（account 先试 reader_id 与书客号）
  for (final acct in <String>['书客8713785', readerId]) {
    if (acct.isEmpty) continue;
    final api = CwmApi.instance;
    try {
      final s = await api.importSession(manualToken: token, manualAccount: acct);
      stdout.writeln('\n[$acct] 注入成功 token=${s.loginToken}');
      final paras = await api.chapter('107297359', title: '我家还蛮大的');
      stdout.writeln('  正文段数=${paras.length}');
      if (paras.isNotEmpty) {
        stdout.writeln('  首段: ${paras.first.substring(0, paras.first.length.clamp(0, 60))}');
      }
    } catch (e) {
      stdout.writeln('\n[$acct] 失败: $e');
    }
  }
}