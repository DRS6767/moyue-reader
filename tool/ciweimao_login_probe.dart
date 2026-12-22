// 刺猬猫登录接口探针：确认 /signup/login 的参数与返回，不需要真账号也能看出接口是否通。
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../lib/data/fanqie_crypto.dart';

const host = 'https://app.hbooker.com';
const key = 'zG2nSeEfSHfvTCHy5LCcqtBbQehKNLXn';
final iv = List<int>.filled(16, 0);

Future<void> main(List<String> args) async {
  final name = args.isNotEmpty ? args[0] : 'probe_nonexistent_user_001';
  final pass = args.length > 1 ? args[1] : 'wrongpassword001';
  final version = args.length > 2 ? args[2] : '2.9.319';

  final r = await http.post(
    Uri.parse('$host/signup/login'),
    body: {
      'login_name': name,
      'passwd': pass,
      'device_token': 'ciweimao_000000000000001',
      'app_version': version,
    },
    headers: {
      'User-Agent': 'Android com.kuangxiangciweimao.novel $version,Pixel,6A,32',
      'Content-Type': 'application/x-www-form-urlencoded',
    },
  ).timeout(const Duration(seconds: 20));
  stdout.writeln('HTTP ${r.statusCode} ${r.body.length}B');
  final raw = base64.decode(r.body.trim());
  final aesKey = sha256.convert(utf8.encode(key)).bytes;
  final plain = FqBytes.aesCbcDecrypt(raw, aesKey, iv);
  final txt = utf8.decode(plain, allowMalformed: true);
  stdout.writeln('DECRYPT: $txt');
}
