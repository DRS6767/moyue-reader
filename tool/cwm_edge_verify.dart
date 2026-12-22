// 从已登录的 Edge 会话读取 Cookie，验证刺猬猫网页端付费章可读性。
// 用法：
//   1. 独立 Edge 已打开 https://www.ciweimao.com/login 并手动登录
//   2. dart run tool/cwm_edge_verify.dart [章节ID]   （默认 107297359）
//
// 通过 CDP (http://127.0.0.1:9222) 拿 cookies，不落盘任何凭据。
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

const chapterId = '107297359';
const bookId = '100250086';

Future<void> main(List<String> args) async {
  final cid = args.isNotEmpty ? args[0] : chapterId;

  // 1. 从 CDP 拿目标 tab 的 websocket，再用 Runtime.evaluate 读 document.cookie
  final tabs = jsonDecode(
    await http.read(Uri.parse('http://127.0.0.1:9222/json/list')),
  ) as List;
  final tab = tabs.firstWhere(
    (t) => '${t['url']}'.contains('ciweimao.com'),
    orElse: () => throw 'Edge 里没找到刺猬猫页面，请先打开并登录',
  );

  // document.cookie 只能读非 HttpOnly；登录态若有 HttpOnly 需走 Network.getAllCookies
  final wsUrl = '${tab['webSocketDebuggerUrl']}';
  final ws = await WebSocket.connect(wsUrl);
  ws.add(jsonEncode({
    'id': 1,
    'method': 'Network.enable',
  }));
  ws.add(jsonEncode({
    'id': 2,
    'method': 'Network.getAllCookies',
  }));

  String? cookieHeader;
  await for (final msg in ws.timeout(const Duration(seconds: 8))) {
    final m = jsonDecode(msg as String) as Map<String, dynamic>;
    if (m['id'] == 2) {
      final cookies = (m['result'] as Map?)?['cookies'] as List? ?? const [];
      final pairs = cookies
          .where((c) => '${c['domain']}'.contains('ciweimao'))
          .map((c) => '${c['name']}=${c['value']}')
          .join('; ');
      cookieHeader = pairs;
      break;
    }
  }
  await ws.close();
  if (cookieHeader == null || cookieHeader.isEmpty) {
    stdout.writeln('未读到 ciweimao Cookie —— 请确认已在 Edge 里登录成功');
    exit(1);
  }
  stdout.writeln('Cookie 已读取（${cookieHeader.split(';').length} 项）');

  final headers = <String, String>{
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36 Edg/158.0.0.0',
    'Cookie': cookieHeader,
    'Referer': 'https://www.ciweimao.com/chapter/$cid',
    'X-Requested-With': 'XMLHttpRequest',
  };

  // 2. 网页端正文接口：先试 App 站点无关，直接网页章节页
  final chapterUrl = 'https://www.ciweimao.com/chapter/$cid';
  final r = await http.get(Uri.parse(chapterUrl), headers: headers).timeout(
    const Duration(seconds: 20),
  );
  final body = r.body;
  stdout.writeln('章节页 HTTP ${r.statusCode} ${body.length}B');

  // 判断是否登录态 + 是否付费可读
  final hasLogin = !body.contains('登录') || body.contains('退出登录');
  stdout.writeln('登录态标记: $hasLogin');
  final titleMatch = RegExp(r'<title>([^<]*)</title>').firstMatch(body);
  stdout.writeln('页面标题: ${titleMatch?.group(1) ?? '(无)'}');

  for (final kw in ['我家还蛮大的', '订阅', 'VIP', '付费', '本章', '正文']) {
    stdout.writeln('  含「$kw」: ${body.contains(kw)}');
  }

  // 输出可能包含正文的片段供人工确认
  final textMatch = RegExp(r'<div[^>]*class="[^"]*content[^"]*"[^>]*>([\s\S]*?)</div>')
      .firstMatch(body);
  if (textMatch != null) {
    final clean = textMatch.group(1)!.replaceAll(RegExp(r'<[^>]+>'), '').trim();
    stdout.writeln('正文片段(${clean.length}字): ${clean.substring(0, clean.length.clamp(0, 200))}');
  }

  await File('D:/NovelApp/tool/cwm_edge_chapter.html').writeAsString(body);
  stdout.writeln('完整页面已存 tool/cwm_edge_chapter.html');
}
