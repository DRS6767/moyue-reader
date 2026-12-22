// 通用刺猬猫 App API 调用探针：POST 表单 → 解外层 AES → 打印 JSON。
// dart run tool/cwm_api_call.dart /signup/send_verify_code key=value ...
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../lib/data/ciweimao_api.dart';

Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    stderr.writeln('用法: dart run tool/cwm_api_call.dart /path k=v [k=v ...]');
    exit(2);
  }
  final form = <String, String>{
    'app_version': kCwmFallbackVersion,
    'device_token': 'ciweimao_000000000000001',
  };
  for (final a in args.skip(1)) {
    final i = a.indexOf('=');
    if (i > 0) form[a.substring(0, i)] = a.substring(i + 1);
  }
  final r = await http
      .post(
        Uri.parse('$kCwmHost${args[0]}'),
        body: form,
        headers: <String, String>{
          'User-Agent':
              'Android com.kuangxiangciweimao.novel $kCwmFallbackVersion,Pixel,6A,32',
          'Content-Type': 'application/x-www-form-urlencoded',
        },
      )
      .timeout(const Duration(seconds: 20));
  stdout.writeln('HTTP ${r.statusCode} ${r.body.length}B');
  try {
    final j = jsonDecode(cwmDecryptEnvelope(r.body));
    stdout.writeln(jsonEncode(j));
  } catch (e) {
    stdout.writeln('RAW ${r.body.substring(0, r.body.length.clamp(0, 200))}');
    stdout.writeln('ERR $e');
  }
}
