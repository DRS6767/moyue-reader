// 探针：SF 轻小说的站内搜索接口（给「AI 搜书」补中文源用）。
//
// 用法：dart run tool/sf_search_probe.dart "恶役少爷怎么可能会是圣女"
//
// 只试候选路径，命中哪个打印哪个。签名复用 app 的 sfSign（纯函数）。
import 'dart:convert';
import 'dart:io';

import 'package:moyue_reader/data/sf_app_api.dart';

const _apiHost = 'https://api.sfacg.com';
const _accept = 'application/vnd.sfacg.api+json;version=1';
const _apiUser = 'androiduser';
const _apiPassword = r'1a#$51-yt69;*Acv@qxq';

Future<void> main(List<String> args) async {
  final q = args.isNotEmpty ? args.join(' ') : '恶役少爷怎么可能会是圣女';
  final nonce = _uuid();
  final device = _uuid();
  final ts = DateTime.now().millisecondsSinceEpoch;

  final device2 = SfDevice(id: device);
  final headers = <String, String>{
    'Accept': _accept,
    'Accept-Charset': 'UTF-8',
    'Authorization':
        'Basic ${base64Encode(utf8.encode('$_apiUser:$_apiPassword'))}',
    'User-Agent': device2.userAgent,
    'SFSecurity': 'nonce=${nonce.toUpperCase()}&timestamp=$ts'
        '&devicetoken=${device.toUpperCase()}'
        '&sign=${sfSign(nonce, ts, device)}',
  };

  final q2 = Uri.encodeQueryComponent(q);
  final candidates = <String>[
    for (final k in ['Title', 'novelName', 'novelTitle', 'key', 'q', 'searchKey', 'name'])
      '/novels?$k=$q2&page=0&size=6',
  ];
  for (final path in candidates) {
    final url = '$_apiHost$path';
    try {
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 12);
      final req = await client.openUrl('GET', Uri.parse(url));
      headers.forEach(req.headers.set);
      final resp = await req.close().timeout(const Duration(seconds: 20));
      final body = await utf8.decoder.bind(resp).join();
      stdout.writeln('[${resp.statusCode}] ${path.split('?').first}  ${body.length}B');
      if (resp.statusCode == 200 && body.contains('恶役')) {
        stdout.writeln(body.length > 600 ? body.substring(0, 600) : body);
      } else {
        stdout.writeln(body.length > 200 ? body.substring(0, 200) : body);
      }
    } catch (e) {
      stdout.writeln('[ERR] ${path.split('?').first}  $e');
    }
  }
}

String _uuid() {
  final r = DateTime.now().microsecondsSinceEpoch;
  final h = r.toRadixString(16).padLeft(32, '0');
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-4${h.substring(13, 16)}-'
      'a${h.substring(17, 20)}-${h.substring(20, 32)}';
}
