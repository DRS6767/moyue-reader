/// 探测 Edge read-aloud 端点对「多语言 / 内嵌 <lang> 标签」的真实行为。
///
/// 要回答的问题（决定 TTS 语言自适应怎么实现）：
///   1. 中文音色念纯英文文本，会不会跳过 / 报错？
///   2. SSML 里塞 `<lang xml:lang="en-US">…</lang>`，端点是否接受？音频是否真的变了？
///   3. `*MultilingualNeural` 音色能否一段里中英混读？
///
/// 判定手段：用 MP3 帧数算时长。同一句话「包 lang」与「不包 lang」若时长完全一致，
/// 说明标签被忽略（微软只对 Multilingual 音色做内嵌切换）。
///
/// 运行：dart run tool/voice_lang_probe.dart
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:moyue_reader/tts/edge_protocol.dart';

const _host = 'speech.platform.bing.com';
const _route = '/consumer/speech/synthesize/readaloud';
const _token = '6A5AA1D4EAFF4E9FB37E23D68491D6F4';

String _cid() {
  final r = Random.secure();
  return List.generate(
    16,
    (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

Map<String, String> get _headers => {
  'User-Agent':
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
          '(KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 Edg/143.0.0.0',
  'Accept-Language': 'en-US,en;q=0.9',
  'Pragma': 'no-cache',
  'Cache-Control': 'no-cache',
  'Origin': 'chrome-extension://jdiccldimpdaibmpdkjnbmckianbfold',
  'Cookie': 'muid=${_cid().toUpperCase()};',
};

String _ts(DateTime d) {
  const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  const months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];
  final u = d.toUtc();
  String p(int v) => v.toString().padLeft(2, '0');
  return '${days[u.weekday - 1]} ${months[u.month - 1]} ${p(u.day)} ${u.year} '
      '${p(u.hour)}:${p(u.minute)}:${p(u.second)} GMT+0000 (Coordinated Universal Time)';
}

String? _lastServerNote;

String _xml(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&apos;');

/// MP3 时长（毫秒）：扫帧头，累加每帧时长。CBR 24kHz/48kbps 下每帧 24ms。
int _mp3Ms(List<int> b) {
  var i = 0;
  // 跳过 ID3v2
  if (b.length > 10 && b[0] == 0x49 && b[1] == 0x44 && b[2] == 0x33) {
    final size =
        ((b[6] & 0x7F) << 21) |
        ((b[7] & 0x7F) << 14) |
        ((b[8] & 0x7F) << 7) |
        (b[9] & 0x7F);
    i = 10 + size;
  }
  var frames = 0;
  while (i + 4 <= b.length) {
    if (b[i] != 0xFF || (b[i + 1] & 0xE0) != 0xE0) {
      i++;
      continue;
    }
    final verBits = (b[i + 1] >> 3) & 0x03; // 3=MPEG1, 2=MPEG2, 0=MPEG2.5
    final layerBits = (b[i + 1] >> 1) & 0x03; // 1=LayerIII
    if (verBits == 1 || layerBits == 0) {
      i++;
      continue;
    }
    final brIdx = (b[i + 2] >> 4) & 0x0F;
    final srIdx = (b[i + 2] >> 2) & 0x03;
    if (brIdx == 0 || brIdx == 15 || srIdx == 3) {
      i++;
      continue;
    }
    // MPEG2/2.5 LayerIII: 576 采样/帧；MPEG1 LayerIII: 1152
    const srTable = {3: [44100, 48000, 32000], 2: [22050, 24000, 16000], 0: [11025, 12000, 8000]};
    const brMPEG2L3 = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160];
    const brMPEG1L3 = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320];
    final sr = srTable[verBits]?[srIdx];
    if (sr == null) {
      i++;
      continue;
    }
    final kbps = verBits == 3 ? brMPEG1L3[brIdx] : brMPEG2L3[brIdx];
    if (kbps == 0) {
      i++;
      continue;
    }
    final pad = (b[i + 2] >> 1) & 0x01;
    final samples = verBits == 3 ? 1152 : 576;
    final len = (samples ~/ 8) * kbps * 1000 ~/ sr + pad;
    if (len <= 4) {
      i++;
      continue;
    }
    frames++;
    i += len;
  }
  return frames * 24; // 24kHz 下每帧 576 采样 = 24ms
}

Future<Uint8List?> synth(
  String ssmlBody, {
  required String voice,
  required String locale,
  required Duration skew,
}) async {
  final body =
      '<speak version="1.0" xmlns="http://www.w3.org/2001/10/synthesis" xml:lang="$locale">'
      '<voice name="$voice"><prosody pitch="+0Hz" rate="+0%" volume="+0%">'
      '$ssmlBody</prosody></voice></speak>';
  final now = DateTime.now().toUtc().add(skew);
  final uri = Uri(
    scheme: 'wss',
    host: _host,
    port: 443,
    path: '$_route/edge/v1',
    queryParameters: {
      'TrustedClientToken': _token,
      'ConnectionId': _cid(),
      'Sec-MS-GEC': EdgeProtocol.timeProof(now),
      'Sec-MS-GEC-Version': EdgeProtocol.version,
    },
  );
  // findProxy = null 是关键：宿主环境里若带 http_proxy，Dart 会拿它去连
  // WebSocket，升级请求直接 403。探针必须显式直连。
  final client = HttpClient()
    ..userAgent = null
    ..findProxy = null
    ..connectionTimeout = const Duration(seconds: 10);
  WebSocket? ws;
  try {
    ws = await WebSocket.connect(
      uri.toString(),
      headers: _headers,
      customClient: client,
    ).timeout(const Duration(seconds: 12));
    ws.add(
      'X-Timestamp:${_ts(now)}\r\n'
      'Content-Type:application/json; charset=utf-8\r\n'
      'Path:speech.config\r\n\r\n'
      '{"context":{"synthesis":{"audio":{"metadataoptions":'
      '{"sentenceBoundaryEnabled":"false","wordBoundaryEnabled":"false"},'
      '"outputFormat":"audio-24khz-48kbitrate-mono-mp3"}}}}\r\n',
    );
    ws.add(
      'X-RequestId:${_cid()}\r\n'
      'Content-Type:application/ssml+xml\r\n'
      'X-Timestamp:${_ts(now)}Z\r\n'
      'Path:ssml\r\n\r\n$body',
    );
    final audio = BytesBuilder(copy: false);
    var ended = false;
    await for (final ev in ws.timeout(const Duration(seconds: 30))) {
      if (ev is List<int>) {
        if (ev.length < 2) continue;
        final len = (ev[0] << 8) | ev[1];
        if (len <= 0 || len + 2 > ev.length) continue;
        final header = utf8.decode(ev.sublist(2, len + 2), allowMalformed: true);
        if (RegExp(r'(?:^|\r\n)Path:audio(?:\r\n|$)').hasMatch(header)) {
          audio.add(ev.sublist(len + 2));
        } else {
          // 非 audio 帧：多半是服务端拒收的说明（SSML 不合法时会走这里）
          final txt = utf8.decode(ev.sublist(len + 2), allowMalformed: true);
          if (txt.trim().isNotEmpty) {
            _lastServerNote = txt.replaceAll(RegExp(r'\s+'), ' ').trim();
          }
        }
      } else if (ev is String &&
          RegExp(r'(?:^|\r\n)Path:turn\.end(?:\r\n|$)').hasMatch(ev)) {
        ended = true;
        break;
      }
    }
    if (!ended) {
      stdout.writeln('      ! 未收到 turn.end${_lastServerNote == null ? '' : '；server: $_lastServerNote'}');
      _lastServerNote = null;
      return null;
    }
    final bytes = audio.takeBytes();
    if (bytes.isEmpty) {
      stdout.writeln('      ! 有 turn.end 但没有音频${_lastServerNote == null ? '' : '；server: $_lastServerNote'}');
      _lastServerNote = null;
      return null;
    }
    return bytes;
  } catch (e, st) {
    stdout.writeln('    ! $e');
    if (e is WebSocketException) {
      stdout.writeln('      status=${e.message}');
    }
    return null;
  } finally {
    try {
      await ws?.close();
    } catch (_) {}
    client.close(force: true);
  }
}

const _zh = 'zh-CN-XiaoxiaoNeural';
const _en = 'en-US-AvaNeural';
const _ml = 'en-US-AvaMultilingualNeural';

Future<void> main() async {
  // 先拉音色列表：顺带用响应头 Date 校准时钟。不校准的话
  // Sec-MS-GEC 落在错误的 5 分钟窗口里，握手必 403。
  var skew = Duration.zero;
  {
    final http = HttpClient()
      ..userAgent = null
      ..findProxy = null;
    try {
      final req = await http.getUrl(Uri.https(_host, '$_route/voices/list', {
        'trustedclienttoken': _token,
      }));
      _headers.forEach(req.headers.set);
      final res = await req.close().timeout(const Duration(seconds: 15));
      final date = res.headers.value(HttpHeaders.dateHeader);
      if (date != null) {
        skew = HttpDate.parse(date).difference(DateTime.now().toUtc());
      }
      await res.drain<void>();
      stdout.writeln('时钟偏移: ${skew.inMilliseconds} ms');
    } catch (e) {
      stdout.writeln('音色列表失败: $e');
    } finally {
      http.close(force: true);
    }
  }

  final cases = <(String, String, String, String)>[
    // 标签, voice, locale, ssml body
    ('zh/纯中文', _zh, 'zh-CN', _xml('他推开门，看见雨还在下。')),
    ('zh/纯英文-无标签', _zh, 'zh-CN', _xml('She opened the door and looked outside.')),
    ('zh/英文-lang在voice外', _zh, 'zh-CN', _xml('placeholder')),
    ('zh/英文-ssml子元素', _zh, 'zh-CN',
        '<s>${_xml('She opened the door')}</s><break time="200ms"/><s>${_xml('and looked outside.')}</s>'),
    ('zh/中英混-无标签', _zh, 'zh-CN', _xml('他说 this is a test 然后就走了。')),
    ('zh/中英混-带lang', _zh, 'zh-CN',
        '${_xml('他说 ')}<lang xml:lang="en-US">${_xml('this is a test')}</lang>${_xml(' 然后就走了。')}'),
    ('en/纯英文', _en, 'en-US', _xml('She opened the door and looked outside.')),
    ('en/纯中文-不包lang', _en, 'en-US', _xml('他推开门，看见雨还在下。')),
    ('en/纯中文-包lang', _en, 'en-US',
        '<lang xml:lang="zh-CN">${_xml('他推开门，看见雨还在下。')}</lang>'),
    ('ml/中英混', _ml, 'en-US', _xml('他说 this is a test 然后就走了。')),
    ('ml/纯中文', _ml, 'en-US', _xml('他推开门，看见雨还在下。')),
  ];

  final out = Directory('.probe/voice_lang');
  if (!out.existsSync()) out.createSync(recursive: true);

  for (final (label, voice, locale, body) in cases) {
    final bytes = await synth(body, voice: voice, locale: locale, skew: skew);
    if (bytes == null) {
      stdout.writeln('${label.padRight(22)} 失败');
      continue;
    }
    final ms = _mp3Ms(bytes);
    final name = label.replaceAll('/', '_');
    File('${out.path}/$name.mp3').writeAsBytesSync(bytes);
    stdout.writeln(
      '${label.padRight(22)} ${bytes.length.toString().padLeft(7)} B  '
      '${ms.toString().padLeft(6)} ms  ${(bytes.length * 8 / max(ms, 1) / 1000).toStringAsFixed(1)} kbps',
    );
    await Future<void>.delayed(const Duration(milliseconds: 400));
  }
  stdout.writeln('\n样例目录: ${out.path}');
}