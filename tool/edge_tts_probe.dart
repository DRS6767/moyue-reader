/// 在线语音（Edge read-aloud 协议）连通性探针。
///
/// 纯 Dart，不依赖 Flutter / 模拟器，用来确认「不调用设备 TTS 引擎」的方案
/// 在本机网络是否真的能合成出中文 MP3：
///   dart run tool/edge_tts_probe.dart
///   dart run tool/edge_tts_probe.dart --proxy   # 走环境代理（默认直连）
///
/// 输出：音色列表条数、中文音色、合成音频字节数与 MP3 头，
/// 并把样例写到 .probe/edge_tts_sample.mp3 供试听。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:moyue_reader/tts/edge_protocol.dart';

const _host = 'speech.platform.bing.com';
const _route = '/consumer/speech/synthesize/readaloud';
const _token = '6A5AA1D4EAFF4E9FB37E23D68491D6F4';
const _voice = 'zh-CN-XiaoxiaoNeural';
const _locale = 'zh-CN';

String _connectionId() {
  final r = Random.secure();
  return List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
}

Map<String, String> get _headers => {
  'User-Agent':
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 Edg/143.0.0.0',
  'Accept-Language': 'en-US,en;q=0.9',
  'Pragma': 'no-cache',
  'Cache-Control': 'no-cache',
  'Origin': 'chrome-extension://jdiccldimpdaibmpdkjnbmckianbfold',
  'Cookie': 'muid=${_connectionId().toUpperCase()};',
};

String _timestamp(DateTime d) {
  const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  final u = d.toUtc();
  String p(int v) => v.toString().padLeft(2, '0');
  return '${days[u.weekday - 1]} ${months[u.month - 1]} ${p(u.day)} ${u.year} '
      '${p(u.hour)}:${p(u.minute)}:${p(u.second)} GMT+0000 (Coordinated Universal Time)';
}

String _xml(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&apos;');

Future<void> main(List<String> args) async {
  final useProxy = args.contains('--proxy');
  stdout.writeln('模式: ${useProxy ? '环境代理' : '直连'}');

  // ---- 1. 音色列表（同时用响应头 Date 校准时钟） ----
  Duration skew = Duration.zero;
  final http = HttpClient()..userAgent = null;
  if (!useProxy) http.findProxy = null;
  try {
    final req = await http.getUrl(Uri.https(_host, '$_route/voices/list', {
      'trustedclienttoken': _token,
    }));
    _headers.forEach(req.headers.set);
    final res = await req.close().timeout(const Duration(seconds: 15));
    final date = res.headers.value(HttpHeaders.dateHeader);
    if (date != null) {
      try {
        skew = HttpDate.parse(date).difference(DateTime.now().toUtc());
      } catch (_) {}
    }
    final body = await utf8.decoder.bind(res).join();
    final list = jsonDecode(body) as List;
    final zh = list
        .where((v) => v is Map && (v['Locale'] as String? ?? '').startsWith('zh'))
        .map((v) => v['ShortName'] as String)
        .toList();
    stdout.writeln('音色列表: HTTP ${res.statusCode}, 共 ${list.length} 个，中文 ${zh.length} 个');
    stdout.writeln('中文示例: ${zh.take(6).join(', ')}');
    stdout.writeln('时钟偏移: ${skew.inSeconds}s');
  } catch (e) {
    stdout.writeln('音色列表失败: $e');
    return;
  } finally {
    http.close(force: true);
  }

  // ---- 2. WebSocket 合成一句中文 ----
  const text = '墨阅在线朗读测试。这一句不经过设备的语音引擎，直接由在线语音合成。';
  final now = DateTime.now().toUtc().add(skew);
  final uri = Uri(
    scheme: 'wss',
    host: _host,
    port: 443,
    path: '$_route/edge/v1',
    queryParameters: {
      'TrustedClientToken': _token,
      'ConnectionId': _connectionId(),
      'Sec-MS-GEC': EdgeProtocol.timeProof(now),
      'Sec-MS-GEC-Version': EdgeProtocol.version,
    },
  );

  final client = HttpClient()..userAgent = null;
  if (!useProxy) client.findProxy = null;
  WebSocket? socket;
  try {
    socket = await WebSocket.connect(uri.toString(), headers: _headers, customClient: client)
        .timeout(const Duration(seconds: 12));
    stdout.writeln('WebSocket 握手成功');
    socket.add(
      'X-Timestamp:${_timestamp(now)}\r\nContent-Type:application/json; charset=utf-8\r\nPath:speech.config\r\n\r\n'
      '{"context":{"synthesis":{"audio":{"metadataoptions":{"sentenceBoundaryEnabled":"true","wordBoundaryEnabled":"false"},'
      '"outputFormat":"audio-24khz-48kbitrate-mono-mp3"}}}}\r\n',
    );
    final ssml = '<speak version="1.0" xmlns="http://www.w3.org/2001/10/synthesis" xml:lang="$_locale">'
        '<voice name="$_voice"><prosody pitch="+0Hz" rate="+0%" volume="+0%">${_xml(text)}</prosody></voice></speak>';
    socket.add('X-RequestId:${_connectionId()}\r\nContent-Type:application/ssml+xml\r\n'
        'X-Timestamp:${_timestamp(now)}Z\r\nPath:ssml\r\n\r\n$ssml');

    final audio = BytesBuilder(copy: false);
    var ended = false;
    await for (final event in socket.timeout(const Duration(seconds: 25))) {
      if (event is List<int>) {
        if (event.length < 2) continue;
        final len = (event[0] << 8) | event[1];
        if (len <= 0 || len + 2 > event.length) continue;
        final header = utf8.decode(event.sublist(2, len + 2));
        final path = RegExp(r'(?:^|\r\n)Path:([^\r\n]+)').firstMatch(header)?.group(1) ?? '';
        if (path == 'audio') audio.add(event.sublist(len + 2));
      } else if (event is String && RegExp(r'(?:^|\r\n)Path:turn\.end(?:\r\n|$)').hasMatch(event)) {
        ended = true;
        break;
      }
    }
    final bytes = audio.takeBytes();
    stdout.writeln('turn.end=$ended, 音频 ${bytes.length} 字节');
    if (bytes.length > 100) {
      final head = bytes.sublist(0, min(4, bytes.length));
      stdout.writeln('前 4 字节: ${head.map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ')} '
          '(ff fb / ff f3 / ID3 = MP3)');
      final f = File('.probe/edge_tts_sample.mp3');
      await f.writeAsBytes(bytes);
      stdout.writeln('已写入 ${f.path}，可直接试听');
      stdout.writeln('全部环节通过：本机可在不安装任何语音引擎的情况下合成中文语音。');
    }
  } catch (e) {
    stdout.writeln('合成失败: $e');
  } finally {
    try {
      await socket?.close().timeout(const Duration(seconds: 2));
    } catch (_) {}
    client.close(force: true);
  }
}
