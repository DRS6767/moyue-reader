// 探测刺猬猫 App API 当前可用的 app_version / UA / 参数组合。
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../lib/data/fanqie_crypto.dart';

const host = 'https://app.hbooker.com';
const defaultKey = 'zG2nSeEfSHfvTCHy5LCcqtBbQehKNLXn';
final zeroIv = List<int>.filled(16, 0);

Future<String> fetch(String path, Map<String, String> params, String ua) async {
  final r = await http.post(
    Uri.parse('$host$path'),
    body: params,
    headers: {'User-Agent': ua, 'Content-Type': 'application/x-www-form-urlencoded'},
  ).timeout(const Duration(seconds: 15));
  if (r.statusCode != 200) return 'HTTP ${r.statusCode}';
  if (!RegExp(r'^[A-Za-z0-9+/=\s]+$').hasMatch(r.body.trim())) {
    return 'PLAINTEXT: ${r.body.substring(0, r.body.length.clamp(0, 200))}';
  }
  final raw = base64.decode(r.body.trim());
  final key = sha256.convert(utf8.encode(defaultKey)).bytes;
  final plain = FqBytes.aesCbcDecrypt(raw, key, zeroIv);
  return utf8.decode(plain, allowMalformed: true);
}

void main() async {
  final versions = <String>{
    '2.9.319',
    '2.9.293',
    '2.9.290',
    '2.9.400',
    '2.9.999',
    '3.0.0',
    '2.6.011',
  };
  // 反复取版本接口，收集服务器实际下发过的所有版本号。
  for (var i = 0; i < 6; i++) {
    try {
      final txt = await fetch('/setting/get_version', {}, 'Android');
      final m = jsonDecode(txt) as Map;
      final v = '${(m['data'] as Map?)?['android_version'] ?? ''}';
      if (v.isNotEmpty) versions.add(v);
    } catch (_) {}
  }
  stdout.writeln('versions to try: ${versions.toList()..sort()}');

  for (final v in versions) {
    final ua = 'Android com.kuangxiangciweimao.novel $v,Pixel,6A,32';
    final base = <String, String>{
      'device_token': 'ciweimao_000000000000001',
      'app_version': v,
    };
    for (final withAuth in [true, false]) {
      final p = <String, String>{...base};
      if (withAuth) {
        p['account'] = '';
        p['login_token'] = '';
      }
      try {
        final txt = await fetch('/book/get_division_list', {
          ...p,
          'book_id': '100502028',
        }, ua);
        final m = jsonDecode(txt) as Map;
        final code = '${m['code']}';
        final tip = '${m['tip'] ?? ''}';
        final n = ((m['data'] as Map?)?['division_list'] as List?)?.length ?? -1;
        stdout.writeln('$v auth=$withAuth -> code=$code divisions=$n tip=${tip.substring(0, tip.length.clamp(0, 30))}');
      } catch (e) {
        stdout.writeln('$v auth=$withAuth -> ERR $e');
      }
    }
  }
}
