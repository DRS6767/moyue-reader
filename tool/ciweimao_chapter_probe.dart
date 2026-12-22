// 匿名验证刺猬猫「取章节口令 → 取正文 → 内层 AES 解密」这条链路。
// 用法：dart run tool/ciweimao_chapter_probe.dart [chapterId]
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../lib/data/ciweimao_api.dart';

const host = 'https://app.hbooker.com';
const version = '2.9.319';

Future<Map<String, dynamic>?> call(String path, Map<String, String> form) async {
  final r = await http.post(
    Uri.parse('$host$path'),
    body: {
      'app_version': version,
      'device_token': 'ciweimao_000000000000001',
      ...form,
    },
    headers: {
      'User-Agent': 'Android com.kuangxiangciweimao.novel $version,Pixel,6A,32',
      'Content-Type': 'application/x-www-form-urlencoded',
    },
  ).timeout(const Duration(seconds: 20));
  stdout.writeln('  $path HTTP ${r.statusCode} ${r.body.length}B');
  final j = jsonDecode(cwmDecryptEnvelope(r.body)) as Map<String, dynamic>;
  stdout.writeln('  code=${j['code']} tip=${j['tip'] ?? ''}');
  return j;
}

void main(List<String> args) async {
  final cid = args.isNotEmpty ? args[0] : '115234639';
  final cmd = await call('/chapter/get_chapter_cmd', {'chapter_id': cid});
  if (cmd == null || '${cmd['code']}' != '100000') return;
  final command = '${(cmd['data'] as Map?)?['command'] ?? ''}'.trim();
  stdout.writeln('  command=${command.substring(0, command.length.clamp(0, 40))}');
  if (command.isEmpty) return;

  final info = await call('/chapter/get_cpt_ifm', {
    'chapter_id': cid,
    'chapter_command': command,
  });
  if (info == null || '${info['code']}' != '100000') return;
  final ci = (info['data'] as Map?)?['chapter_info'] as Map? ?? const {};
  stdout.writeln('  title=${ci['chapter_title']} paid=${ci['is_paid']} words=${ci['word_count']}');
  final raw = '${ci['txt_content'] ?? ''}'.trim();
  stdout.writeln('  txt ${raw.length}B');
  if (raw.isEmpty) return;
  try {
    final text = cwmDecryptContent(raw, command);
    stdout.writeln('  PLAIN ${text.length}B: ${text.substring(0, text.length.clamp(0, 300))}');
  } catch (e) {
    stdout.writeln('  DECRYPT ERR $e');
  }
}
