// 纯 Dart 复现网页图片化链路（不用浏览器）：
// 1) 章节页取 Cookie → 2) ajax_get_image_session_code → 3) myDecrypt 解 image_code
// 4) book_chapter_image 取 PNG → 落盘
// 先验证匿名/登录两种状态下的表现。
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../lib/data/fanqie_crypto.dart';

const cid = '107297359';

Future<void> main(List<String> args) async {
  final cookie = args.isNotEmpty ? args[0] : '';
  final client = http.Client();
  final headers = <String, String>{
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) '
            'Chrome/120.0 Safari/537.36',
    'Referer': 'https://www.ciweimao.com/chapter/$cid',
    'X-Requested-With': 'XMLHttpRequest',
    'Content-Type': 'application/x-www-form-urlencoded',
  };
  if (cookie.isNotEmpty) headers['Cookie'] = cookie;

  // 先打开章节页拿会话 Cookie
  final page = await client.get(
    Uri.parse('https://www.ciweimao.com/chapter/$cid'),
    headers: headers,
  ).timeout(const Duration(seconds: 25));
  stdout.writeln('章节页 HTTP ${page.statusCode} len=${page.bodyBytes.length}');
  final setCookies = page.headers['set-cookie'] ?? '';
  stdout.writeln('set-cookie: ${setCookies.substring(0, setCookies.length.clamp(0, 200))}');

  final jar = <String, String>{};
  for (final m in RegExp(r'([A-Za-z0-9_]+)=([^;,\s]+)').allMatches(setCookies)) {
    jar[m.group(1)!] = m.group(2)!;
  }
  if (cookie.isNotEmpty) {
    for (final m in RegExp(r'([A-Za-z0-9_]+)=([^;,\s]+)').allMatches(cookie)) {
      jar[m.group(1)!] = m.group(2)!;
    }
  }
  final ck = jar.entries.map((e) => '${e.key}=${e.value}').join('; ');
  stdout.writeln('cookie: ${ck.substring(0, ck.length.clamp(0, 200))}');

  // 1) 图片会话码
  final r1 = await client.post(
    Uri.parse('https://www.ciweimao.com/chapter/ajax_get_image_session_code'),
    headers: {...headers, if (ck.isNotEmpty) 'Cookie': ck},
    body: {'chapter_id': cid},
  ).timeout(const Duration(seconds: 25));
  final j1 = jsonDecode(r1.body) as Map;
  stdout.writeln('session code=${j1['code']}');
  if ('${j1['code']}' != '100000') {
    stdout.writeln('取会话失败: ${r1.body.substring(0, 200)}');
    return;
  }
  final keys = (j1['encryt_keys'] as List?) ?? const [];
  final ak = '${j1['access_key'] ?? ''}';
  final enc = '${j1['image_code'] ?? ''}';
  stdout.writeln('keys=${keys.length} ak=$ak enc.len=${enc.length}');

  // 2) myDecrypt 两轮
  var cur = enc;
  final picks = <int>[
    ak.codeUnitAt(ak.length - 1) % keys.length,
    ak.codeUnitAt(0) % keys.length,
  ];
  for (final idx in picks) {
    final raw = base64Decode(cur);
    final key = base64Decode('${keys[idx]}');
    final plain = FqBytes.aesCbcDecrypt(raw.sublist(16), key, raw.sublist(0, 16));
    cur = utf8.decode(plain, allowMalformed: true);
  }
  stdout.writeln('解密 image_code = $cur');

  // 3) 取图
  final url = Uri.parse(
    'https://www.ciweimao.com/chapter/book_chapter_image'
    '?chapter_id=$cid&area_width=871&font=undefined&font_size=14'
    '&image_code=${Uri.encodeQueryComponent(cur)}'
    '&bg_color_name=default&text_color_name=default',
  );
  final r2 = await client.get(url, headers: {...headers, if (ck.isNotEmpty) 'Cookie': ck})
      .timeout(const Duration(seconds: 30));
  stdout.writeln('图片 HTTP ${r2.statusCode} bytes=${r2.bodyBytes.length} type=${r2.headers['content-type']}');
  if (r2.bodyBytes.length > 1000) {
    final f = File('tool/cwm_pure_dart.png');
    await f.writeAsBytes(r2.bodyBytes);
    stdout.writeln('已存 ${f.path}');
  }
  client.close();
}