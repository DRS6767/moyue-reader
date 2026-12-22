// 同一 device_token 上「发码 → 登录」的完整流程探针。
// dart run tool/cwm_sms_login_probe.dart 手机号 密码 [验证码]
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:http/http.dart' as http;

import '../lib/data/ciweimao_api.dart';

final _rng = Random();

String device() =>
    'ciweimao_${_rng.nextInt(300000).toString().padLeft(6, '0')}'
    '${_rng.nextInt(1000000000).toString().padLeft(9, '0')}';

Future<Map<String, dynamic>> call(
  http.Client c,
  String deviceToken,
  String path,
  Map<String, String> form,
) async {
  final r = await c.post(
    Uri.parse('$kCwmHost$path'),
    body: <String, String>{
      'app_version': kCwmFallbackVersion,
      'device_token': deviceToken,
      ...form,
    },
    headers: <String, String>{
      'User-Agent': 'Android com.kuangxiangciweimao.novel $kCwmFallbackVersion,Pixel,6A,32',
      'Content-Type': 'application/x-www-form-urlencoded',
    },
  ).timeout(const Duration(seconds: 15));
  try {
    return jsonDecode(cwmDecryptEnvelope(r.body)) as Map<String, dynamic>;
  } catch (_) {
    return <String, dynamic>{'code': 'HTTP${r.statusCode}', 'tip': r.body};
  }
}

Future<void> main(List<String> args) async {
  final phone = args.isNotEmpty ? args[0] : '';
  final pass = args.length > 1 ? args[1] : '';
  final code = args.length > 2 ? args[2] : '';
  final dev = device();
  final c = http.Client();
  stdout.writeln('device=$dev');

  final use = await call(c, dev, '/signup/use_geetest', {'login_name': phone});
  stdout.writeln('use_geetest=${jsonEncode(use)}');

  for (final form in <Map<String, String>>[
    {'phone_num': phone, 'verify_type': '8'},
    {'account': phone, 'verify_type': '8'},
    {'phone_num': phone, 'type': '1'},
    {'tel_num': phone, 'verify_type': '8'},
    {'login_name': phone, 'verify_type': '8'},
  ]) {
    final r = await call(c, dev, '/signup/send_verify_code', form);
    stdout.writeln('send ${jsonEncode(form)} => code=${r['code']} tip=${r['tip']}');
    if ('${r['code']}' == '100000') break;
  }

  if (code.isNotEmpty) {
    final r = await call(c, dev, '/signup/login', {
      'login_name': phone,
      'passwd': pass,
      'verify_code': code,
      'code': code,
    });
    stdout.writeln('login with $code => ${jsonEncode(r)}');
  } else {
    stdout.writeln('（未传验证码，跳过登录）');
  }
  c.close();
}
