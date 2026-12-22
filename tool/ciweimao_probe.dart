// 刺猬猫 App API 协议探针（纯 Dart，实网）。
// 用法：dart run tool/ciweimao_probe.dart [bookId] [chapterId]
//
// 验证四件事：
//   1. 匿名能否取到分卷列表与章节列表
//   2. 正文接口 /chapter/get_chapter_cmd + /chapter/get_cpt_ifm 的字段
//   3. 响应外层 base64→AES(SHA256(defaultKey)) 能否解开
//   4. 正文内层 base64→AES(SHA256(command)) 能否解开
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../lib/data/fanqie_crypto.dart';

const host = 'https://app.hbooker.com';
const defaultKey = 'zG2nSeEfSHfvTCHy5LCcqtBbQehKNLXn';
String appVersion = '2.9.319'; // 当前服务端要求的最新版本；get_version 有时下发旧值 2.9.293
const deviceToken = 'ciweimao_000000000000001';
const ua = 'Android com.kuangxiangciweimao.novel 2.9.290,Pixel,6A,32';

final zeroIv = List<int>.filled(16, 0);

String decryptEnvelope(String body) {
  final raw = base64.decode(body.trim());
  final key = sha256.convert(utf8.encode(defaultKey)).bytes;
  final plain = FqBytes.aesCbcDecrypt(raw, key, zeroIv);
  return utf8.decode(plain, allowMalformed: true);
}

String decryptContent(String body, String command) {
  final raw = base64.decode(body.trim());
  final key = sha256.convert(utf8.encode(command)).bytes;
  final plain = FqBytes.aesCbcDecrypt(raw, key, zeroIv);
  return utf8.decode(plain, allowMalformed: true);
}

Future<Map<String, dynamic>?> call(
  String path,
  Map<String, String> params, {
  String method = 'POST',
  String loginToken = '',
  String account = '',
}) async {
  final all = <String, String>{
    'account': account,
    'device_token': deviceToken,
    'app_version': appVersion,
    'login_token': loginToken,
    ...params,
  };
  final uri = Uri.parse('$host$path');
  late http.Response r;
  if (method == 'POST') {
    r = await http.post(
      uri,
      body: all,
      headers: {'User-Agent': ua, 'Content-Type': 'application/x-www-form-urlencoded'},
    );
  } else {
    r = await http.get(
      uri.replace(queryParameters: all),
      headers: {'User-Agent': ua},
    );
  }
  stdout.writeln('  HTTP ${r.statusCode} ${r.body.length}B');
  if (r.statusCode != 200) return null;
  final txt = decryptEnvelope(r.body);
  stdout.writeln('  DECRYPT ${txt.length}B ${txt.substring(0, txt.length.clamp(0, 160))}');
  try {
    return jsonDecode(txt) as Map<String, dynamic>;
  } catch (e) {
    stdout.writeln('  JSON ERR $e');
    return null;
  }
}

void main(List<String> args) async {
  final bookId = args.isNotEmpty ? args[0] : '100502028';
  final chapId = args.length > 1 ? args[1] : '';

  stdout.writeln('=== /setting/get_version');
  try {
    final v = await call('/setting/get_version', {});
    stdout.writeln('  RAW ${jsonEncode(v)}');
  final latest = '${(v?['data'] as Map?)?['android_version'] ?? ''}';
  if (latest.isNotEmpty) {
    appVersion = latest;
    stdout.writeln('  USE app_version=$appVersion');
  }
  } catch (e) {
    stdout.writeln('  ERR $e');
  }

  for (final method in ['POST', 'GET']) {
    stdout.writeln('\n=== $method /book/get_division_list book_id=$bookId');
    try {
      final r = await call('/book/get_division_list', {'book_id': bookId}, method: method);
      if (r == null) continue;
      stdout.writeln('  code=${r['code']} tip=${r['tip']}');
      final list = (r['data'] as Map?)?['division_list'] as List? ?? const [];
      stdout.writeln('  divisions=${list.length}');
      for (final d in list.take(4)) {
        stdout.writeln('    ${d['division_id']} | ${d['division_title']} | ${d['chapter_amount']}');
      }
      if (list.isEmpty) continue;

      final did = '${list.first['division_id']}';
      stdout.writeln('=== $method /chapter/get_updated_chapter_by_division_id $did');
      final cr = await call(
        '/chapter/get_updated_chapter_by_division_id',
        {'division_id': did},
        method: method,
      );
      if (cr == null) continue;
      final chapters = (cr['data'] as Map?)?['chapter_list'] as List? ?? const [];
      stdout.writeln('  code=${cr['code']} chapters=${chapters.length}');
      for (final c in chapters.take(3)) {
        stdout.writeln('    ${c['chapter_id']} | ${c['chapter_title']} | paid=${c['is_paid']} valid=${c['is_valid']} auth=${c['auth_access']}');
      }
      final target = chapId.isNotEmpty
          ? chapId
          : (chapters.isNotEmpty ? '${chapters.first['chapter_id']}' : '');
      if (target.isEmpty) continue;

      stdout.writeln('=== $method /chapter/get_chapter_cmd $target');
      final cmd = await call('/chapter/get_chapter_cmd', {'chapter_id': target}, method: method);
      if (cmd == null) continue;
      final command = '${(cmd['data'] as Map?)?['command'] ?? ''}';
      stdout.writeln('  code=${cmd['code']} command=${command.substring(0, command.length.clamp(0, 40))}');
      if (command.isEmpty) continue;

      stdout.writeln('=== $method /chapter/get_cpt_ifm $target');
      final info = await call(
        '/chapter/get_cpt_ifm',
        {'chapter_id': target, 'chapter_command': command},
        method: method,
      );
      if (info == null) continue;
      final ci = (info['data'] as Map?)?['chapter_info'] as Map? ?? const {};
      stdout.writeln('  code=${info['code']} title=${ci['chapter_title']} is_paid=${ci['is_paid']} auth=${ci['auth_access']} words=${ci['word_count']}');
      final txt = '${ci['txt_content'] ?? ''}';
      stdout.writeln('  txt_content ${txt.length}B');
      if (txt.isNotEmpty) {
        try {
          final plain = decryptContent(txt, command);
          stdout.writeln('  CONTENT ${plain.length}B: ${plain.substring(0, plain.length.clamp(0, 200))}');
        } catch (e) {
          stdout.writeln('  CONTENT DECRYPT ERR $e');
        }
      }
      break; // POST 成功就不再试 GET
    } catch (e) {
      stdout.writeln('  ERR ${e.runtimeType}: $e');
    }
  }
}
