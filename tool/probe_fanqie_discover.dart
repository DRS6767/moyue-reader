// ignore_for_file: avoid_print
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:moyue_reader/data/fanqie_client.dart';
import 'package:moyue_reader/data/fanqie_crypto.dart';
import 'package:moyue_reader/data/fanqie_sign.dart';

const String kAid = '1967';
const origins = <String>[
  'https://api5-normal-sinfonlinea.fqnovel.com',
  'https://api5-normal-sinfonlinec.fqnovel.com',
];

Future<String> signedGet({
  required Map<String, dynamic> profile,
  required String path,
  required List<List<String>> extraPairs,
}) async {
  final identity = <String, dynamic>{
    'deviceId': profile['deviceId'] ?? '',
    'installId': profile['installId'] ?? '',
    'cdid': profile['cdid'] ?? '',
    'openudid': profile['openudid'] ?? '',
    'device': profile['device'],
  };
  final ticket = DateTime.now().millisecondsSinceEpoch;
  final pairs = <List<String>>[...FqDevice.queryPairs(identity), ...extraPairs];
  final signed = FqSign.signRequest(
    path: path,
    pairs: pairs,
    nowMillis: ticket,
    deviceId: '${profile['deviceId']}',
    versionName: kFanqieVersionName,
  );
  final cookieParts = <String>[];
  void add(String k, String v) {
    if (v.isNotEmpty) cookieParts.add('$k=$v');
  }

  add('store-region', '${profile['storeRegion'] ?? ''}');
  add('store-region-src', '${profile['storeRegionSrc'] ?? ''}');
  add('install_id', '${profile['installId'] ?? ''}');
  add('ttreq', '${profile['ttreq'] ?? ''}');
  final headers = <String, String>{
    'User-Agent': FqDevice.userAgent(identity),
    'x-ss-dp': kAid,
    'lc': '101',
    'Cookie': cookieParts.join('; '),
    'Accept-Encoding': 'gzip',
    ...signed.headers,
    'x-reading-request': FqDevice.readingRequestId(
      ticket,
      DateTime.now().microsecondsSinceEpoch & 0x7fffffff,
    ),
  }..removeWhere((_, v) => v.isEmpty);
  Object? last;
  for (final origin in origins) {
    final url = '$origin$path?${signed.query}';
    try {
      final req = http.Request('GET', Uri.parse(url));
      req.headers.addAll(headers);
      final streamed = await http.Client().send(req).timeout(const Duration(seconds: 15));
      final resp = await http.Response.fromStream(streamed);
      var bytes = resp.bodyBytes;
      if (bytes.length >= 2 && bytes[0] == 0x1f && bytes[1] == 0x8b) {
        bytes = FqBytes.gzipDecode(Uint8List.fromList(bytes));
      }
      final text = utf8.decode(bytes, allowMalformed: true).trim();
      if (text.isEmpty) return '$origin: EMPTY(${resp.statusCode})';
      return '$origin: ${resp.statusCode} $text';
    } catch (e) {
      last = '$origin: ERR $e';
    }
  }
  return '$last';
}

Future<void> main() async {
  final dir = await Directory.systemTemp.createTemp('fq_probe_');
  final client = FanqieClient();
  await client.init(dir);
  try {
    await client.ensureGuest();
  } catch (e) {
    print('ensureGuest failed: $e');
  }
  final profileFile = File('${dir.path}/fanqie_profile.json');
  final profile = (jsonDecode(await profileFile.readAsString()) as Map).cast<String, dynamic>();
  print('deviceId=${profile['deviceId']} installId=${profile['installId']}');

  final arg = Platform.environment['FQ_PROBE_CASES'];
  final cases = arg != null && arg.isNotEmpty
      ? (jsonDecode(arg) as List).cast<Map<String, dynamic>>()
      : <Map<String, dynamic>>[];
  for (final c in cases) {
    final path = '${c['path']}';
    final dynamic raw = c['pairs'] ?? const [];
    final pairs = <List<String>>[];
    if (raw is List) {
      for (final p in raw) {
        if (p is List && p.length == 2) {
          pairs.add(<String>['${p[0]}', '${p[1]}']);
        }
      }
    } else if (raw is Map) {
      for (final e in raw.entries) {
        pairs.add(<String>['${e.key}', '${e.value}']);
      }
    }
    print('### $path ${jsonEncode(pairs)}');
    final res = await signedGet(profile: profile, path: path, extraPairs: pairs);
    final out = Platform.environment['FQ_OUT'];
    if (out != null && out.isNotEmpty) {
      File(out).writeAsStringSync('$path ${jsonEncode(pairs)}\n$res\n\n', mode: FileMode.append);
    }
    final cut = int.tryParse(Platform.environment['FQ_SHOW'] ?? '') ?? 600;
    print(res.length > cut ? '${res.substring(0, cut)}...[len=${res.length}]' : res);
  }
}