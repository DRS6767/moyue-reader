/// 在线语音合成客户端（Edge read-aloud 协议）。
///
/// 【为什么有这个文件】
/// 设备自带的 Android TextToSpeech 引擎不是每个 ROM 都有（模拟器/精简 ROM 常见
/// 「0 个可用」）。参考 mikufoxxx/Wenku8_Flutter 的 lib/listening/edge_tts.dart，
/// 它完全不调用系统 TTS：直接连 Edge 的公开朗读 WebSocket，按 SSML 请求一段
/// MP3，再用 just_audio 播放。本项目按同一协议做了精简移植，音色由**服务端**提供，
/// App 不需要内置 100–300 MB 离线模型，也不需要账号 / API key。
///
/// 【必需条件】联网。端点可用性由微软决定，随时可能调整校验算法或封禁第三方客户端；
/// 失败时上层应回退到系统 TTS，并给出可读提示。
///
/// 【许可】Sec-MS-GEC 校验和算法见 edge_protocol.dart（rany2/edge-tts, LGPL-3.0）。
/// 仅供本地个人学习研究，不对外发布。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'edge_protocol.dart';

class EdgeSpeechException implements Exception {
  const EdgeSpeechException(this.message);
  final String message;
  @override
  String toString() => message;
}

class EdgeVoice {
  const EdgeVoice({
    required this.id,
    required this.label,
    required this.locale,
    this.gender = '',
  });
  final String id;
  final String label;
  final String locale;

  /// 服务端 `voices/list` 的 Gender 字段（`Female` / `Male`）。
  /// 跨语种换音色时靠它保持性别连续，空串表示未知。
  final String gender;
}

/// 内置音色：音色列表拉不下来时也能直接用。
///
/// 中文六条 + 英文四条。英文这几条不是凑数——正文里出现整段英语
/// （引进版小说、剧本引用、代码注释）时，用中文音色念是「中文腔读英文」，
/// 换成 en-US 音色才是对的。日文/韩文同理，但中文用户的书里极少整段
/// 出现，留给服务端列表（拉得到就用，拉不到也不至于没有可用音色）。
const kEdgeVoices = <EdgeVoice>[
  EdgeVoice(
    id: 'zh-CN-XiaoxiaoNeural',
    label: '晓晓 · 中文女声',
    locale: 'zh-CN',
    gender: 'Female',
  ),
  EdgeVoice(
    id: 'zh-CN-YunxiNeural',
    label: '云希 · 中文男声',
    locale: 'zh-CN',
    gender: 'Male',
  ),
  EdgeVoice(
    id: 'zh-CN-XiaoyiNeural',
    label: '晓伊 · 中文女声',
    locale: 'zh-CN',
    gender: 'Female',
  ),
  EdgeVoice(
    id: 'zh-CN-YunjianNeural',
    label: '云健 · 中文男声',
    locale: 'zh-CN',
    gender: 'Male',
  ),
  EdgeVoice(
    id: 'zh-HK-HiuMaanNeural',
    label: '曉曼 · 粤语女声',
    locale: 'zh-HK',
    gender: 'Female',
  ),
  EdgeVoice(
    id: 'zh-TW-HsiaoChenNeural',
    label: '曉臻 · 台湾女声',
    locale: 'zh-TW',
    gender: 'Female',
  ),
  EdgeVoice(
    id: 'en-US-AvaNeural',
    label: 'Ava · 英文女声',
    locale: 'en-US',
    gender: 'Female',
  ),
  EdgeVoice(
    id: 'en-US-AndrewNeural',
    label: 'Andrew · 英文男声',
    locale: 'en-US',
    gender: 'Male',
  ),
  EdgeVoice(
    id: 'en-US-EmmaNeural',
    label: 'Emma · 英文女声',
    locale: 'en-US',
    gender: 'Female',
  ),
  EdgeVoice(
    id: 'en-US-BrianNeural',
    label: 'Brian · 英文男声',
    locale: 'en-US',
    gender: 'Male',
  ),
  EdgeVoice(
    id: 'ja-JP-NanamiNeural',
    label: 'Nanami · 日文女声',
    locale: 'ja-JP',
    gender: 'Female',
  ),
  EdgeVoice(
    id: 'ja-JP-KeitaNeural',
    label: 'Keita · 日文男声',
    locale: 'ja-JP',
    gender: 'Male',
  ),
  EdgeVoice(
    id: 'ko-KR-SunHiNeural',
    label: 'SunHi · 韩文女声',
    locale: 'ko-KR',
    gender: 'Female',
  ),
  EdgeVoice(
    id: 'ko-KR-InJoonNeural',
    label: 'InJoon · 韩文男声',
    locale: 'ko-KR',
    gender: 'Male',
  ),
];

const kDefaultEdgeVoice = 'zh-CN-XiaoxiaoNeural';

/// 各语种的默认音色。语言自适应时按「当前音色的语种」在对应语种里挑一条：
/// 用户选的是女声，切到英文也优先女声，听感才连贯。
const kEdgeVoiceByLang = <String, String>{
  'zh': 'zh-CN-XiaoxiaoNeural',
  'en': 'en-US-AvaNeural',
  'ja': 'ja-JP-NanamiNeural',
  'ko': 'ko-KR-SunHiNeural',
};
const kEdgeHost = 'speech.platform.bing.com';
const kEdgeRoute = '/consumer/speech/synthesize/readaloud';
const kEdgeToken = '6A5AA1D4EAFF4E9FB37E23D68491D6F4';

/// 服务端会不断新增音色，没有中文名可用的就按「拼音名 · 语种 + 性别」拼个短标签。
///
/// 以前直接拼 `FriendlyName`，得到的是
/// `Microsoft HuGai Online (Natural) - Chinese (Cantonese Traditional) · 女声`，
/// 在音色横滑列表里必然溢出，一行只能看到一个半。
String _autoLabel(String id, String locale, String gender) {
  final parts = id.split('-');
  var name = parts.length > 2 ? parts[2] : parts.first;
  name = name.replaceAll(RegExp(r'Neural$'), '');
  return '$name · ${_langOf(locale)}$gender';
}

String _langOf(String locale) {
  if (locale.startsWith('zh-HK') || locale.startsWith('zh-MO')) return '粤语';
  if (locale.startsWith('zh-TW')) return '台湾';
  if (locale.startsWith('zh')) return '中文';
  if (locale.startsWith('en')) return '英文';
  if (locale.startsWith('ja')) return '日文';
  if (locale.startsWith('ko')) return '韩文';
  return locale;
}

/// 朗读用得到的语言前缀。语种上只留这四种，地区不限（en-GB / en-AU 也留，
/// 有些用户就爱英音）。
bool _keptLocale(String locale) =>
    locale.startsWith('zh') ||
    locale.startsWith('en') ||
    locale.startsWith('ja') ||
    locale.startsWith('ko');

/// 语种排序权重：中文 0、英文 1、日文 2、韩文 3，其余排最后
int _langRank(String locale) {
  if (locale.startsWith('zh')) return 0;
  if (locale.startsWith('en')) return 1;
  if (locale.startsWith('ja')) return 2;
  if (locale.startsWith('ko')) return 3;
  return 9;
}

/// 音色列表排序：先按语种，再让「普通话 / en-US」这类主流地区靠前，
/// 最后女性音色优先（朗读场景中女声用得更多）。
int _voiceOrder(EdgeVoice a, EdgeVoice b) {
  final la = _langRank(a.locale), lb = _langRank(b.locale);
  if (la != lb) return la.compareTo(lb);
  // 同一语种里，地区码越短越「标准」：zh-CN 排在 zh-CN-liaoning 前，
  // en-US 排在 en-GB / en-AU 前。
  final ra = a.locale.length, rb = b.locale.length;
  if (ra != rb) return ra.compareTo(rb);
  final fa = a.label.contains('女声') ? 0 : 1;
  final fb = b.label.contains('女声') ? 0 : 1;
  if (fa != fb) return fa.compareTo(fb);
  return a.label.compareTo(b.label);
}

class EdgeSpeechClient {
  EdgeSpeechClient();

  Duration _clockSkew = Duration.zero;
  List<EdgeVoice>? _cache;
  DateTime? _loadedAt;

  /// 从已拉到的服务端列表里查某条音色的 Gender；没拉过返回空串。
  String genderOf(String id) {
    for (final v in _cache ?? const <EdgeVoice>[]) {
      if (v.id == id) return v.gender;
    }
    return '';
  }

  static String connectionId() {
    final r = Random.secure();
    return List.generate(
      16,
      (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  static Map<String, String> get _headers => {
    // 必须伪装成 Edge 浏览器；Dart 默认 UA 会让升级请求返回 403
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 Edg/143.0.0.0',
    'Accept-Language': 'en-US,en;q=0.9',
    'Pragma': 'no-cache',
    'Cache-Control': 'no-cache',
    'Origin': 'chrome-extension://jdiccldimpdaibmpdkjnbmckianbfold',
    'Cookie': 'muid=${connectionId().toUpperCase()};',
  };

  static String escapeXml(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');

  static String timestamp(DateTime date) {
    const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    final d = date.toUtc();
    String p(int v) => v.toString().padLeft(2, '0');
    return '${days[d.weekday - 1]} ${months[d.month - 1]} ${p(d.day)} ${d.year} '
        '${p(d.hour)}:${p(d.minute)}:${p(d.second)} GMT+0000 (Coordinated Universal Time)';
  }

  /// 语速 0.5~4.0 → SSML rate 百分比（-50% ~ +300%）；
  /// 音调 0.2~2.2 → Hz 偏移，放大到约 -48 ~ +72Hz（早期只有 -8 ~ +16Hz）。
  ///
  /// 用 Hz 而不是百分比：Edge 后端对 `+NHz` 的支持是既有链路验证过的，
  /// 换成相对百分比会让没做真机验证的在线合成有拒收风险。
  static ({int rate, int pitch, String rateText, String pitchText}) prosody(
    double rate,
    double pitch,
  ) {
    final r = ((rate - 1) * 100).round().clamp(-50, 300);
    final p = ((pitch - 1) * 60).round().clamp(-90, 90);
    return (
      rate: r,
      pitch: p,
      rateText: '${r >= 0 ? '+' : ''}$r%',
      pitchText: '${p >= 0 ? '+' : ''}${p}Hz',
    );
  }

  /// SSML 单独抽出来，方便离线单测（不联网也能验证转义与参数映射）。
  static String buildSsml(
    String text, {
    required String voice,
    required String locale,
    double rate = 1.0,
    double pitch = 1.0,
  }) {
    final p = prosody(rate, pitch);
    return '<speak version="1.0" xmlns="http://www.w3.org/2001/10/synthesis" xml:lang="$locale">'
        '<voice name="$voice"><prosody pitch="${p.pitchText}" rate="${p.rateText}" '
        'volume="+0%">${escapeXml(text)}</prosody></voice></speak>';
  }

  /// 解析服务端二进制帧：2 字节大端 header 长度 + UTF-8 header + 音频数据。
  static ({String path, Uint8List audio}) parseAudioFrame(List<int> data) {
    if (data.length < 2) {
      throw const EdgeSpeechException('在线语音返回了不完整的数据');
    }
    final len = (data[0] << 8) | data[1];
    if (len <= 0 || len + 2 > data.length) {
      throw const EdgeSpeechException('在线语音数据头无效');
    }
    final header = utf8.decode(data.sublist(2, len + 2), allowMalformed: true);
    final path =
        RegExp(r'(?:^|\r\n)Path:([^\r\n]+)').firstMatch(header)?.group(1) ?? '';
    return (path: path, audio: Uint8List.fromList(data.sublist(len + 2)));
  }

  static bool isTurnEndMessage(String event) =>
      RegExp(r'(?:^|\r\n)Path:turn\.end(?:\r\n|$)').hasMatch(event);

  /// 拉在线音色列表（顺带用响应头 Date 校准本机时钟，避免 Sec-MS-GEC 403）。
  Future<List<EdgeVoice>> voices({bool refresh = false}) async {
    if (!refresh &&
        _cache != null &&
        DateTime.now().difference(_loadedAt!) < const Duration(hours: 24)) {
      return _cache!;
    }
    final client = HttpClient()
      ..userAgent = null
      // 必须显式关掉环境代理：Dart 的 HttpClient 默认读 http_proxy/https_proxy，
      // 一旦宿主环境带了代理（VPN、调试器、某些 ROM），音色列表和 WebSocket
      // 升级请求都会失败，表现就是「点在线音色列表一直是空的」。
      ..findProxy = null
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await client.getUrl(
        Uri.https(kEdgeHost, '$kEdgeRoute/voices/list', {
          'trustedclienttoken': kEdgeToken,
        }),
      );
      _headers.forEach(req.headers.set);
      final res = await req.close().timeout(const Duration(seconds: 15));
      final date = res.headers.value(HttpHeaders.dateHeader);
      if (date != null) {
        try {
          _clockSkew = HttpDate.parse(date).difference(DateTime.now().toUtc());
        } catch (_) {}
      }
      if (res.statusCode != 200) {
        throw const EdgeSpeechException('在线音色列表暂不可用，可稍后重试或用内置音色');
      }
      final body = await utf8.decoder
          .bind(res)
          .join()
          .timeout(const Duration(seconds: 20));
      final json = jsonDecode(body);
      if (json is! List) {
        throw const EdgeSpeechException('在线音色列表格式发生变化');
      }
      final out = <EdgeVoice>[];
      for (final item in json) {
        if (item is! Map) continue;
        final id = item['ShortName'] as String? ?? '';
        final locale = item['Locale'] as String? ?? '';
        // 只留朗读用得到的四种语言（中/英/日/韩）的 Neural 音色。
        // 服务端有 318 条音色，全列出来横滑列表就没法用了（阿拉伯语、
        // 印地语、各种地方英语方言一屏一屏地过）。
        if (!id.endsWith('Neural')) continue;
        if (!_keptLocale(locale)) continue;
        EdgeVoice? known;
        for (final v in kEdgeVoices) {
          if (v.id == id) {
            known = v;
            break;
          }
        }
        final genderRaw = item['Gender'] as String? ?? '';
        final gender = genderRaw == 'Female' ? '女声' : '男声';
        out.add(
          EdgeVoice(
            id: id,
            label: known?.label ?? _autoLabel(id, locale, gender),
            locale: locale,
            gender: genderRaw,
          ),
        );
      }
      if (out.isEmpty) throw const EdgeSpeechException('在线音色列表里没有可用音色');
      // 排序：中文在最前（绝大多数书的语种），其余按语种分组，
      // 组内女性音色在前——横滑列表第一屏就能看到常用项。
      out.sort(_voiceOrder);
      _cache = List.unmodifiable(out);
      _loadedAt = DateTime.now();
      return _cache!;
    } on EdgeSpeechException {
      rethrow;
    } catch (_) {
      throw const EdgeSpeechException('在线音色列表连接失败，可继续使用内置音色');
    } finally {
      client.close(force: true);
    }
  }

  /// 合成一段文本，返回完整 MP3 字节。
  ///
  /// 实测端点偶发 `Connection closed while receiving data`（重试一次即恢复），
  /// 所以对网络类抖动自动重试一次，避免用户因为一次断流就以为「又听不了」。
  /// 内容类错误（文本过长、音色无效）不重试。
  Future<Uint8List> synthesize(
    String text, {
    required String voice,
    String locale = 'zh-CN',
    double rate = 1.0,
    double pitch = 1.0,
  }) async {
    try {
      return await _synthesizeOnce(
        text,
        voice: voice,
        locale: locale,
        rate: rate,
        pitch: pitch,
        retryClock: true,
      );
    } on EdgeSpeechException catch (e) {
      if (!_isTransient(e.message)) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 500));
      return _synthesizeOnce(
        text,
        voice: voice,
        locale: locale,
        rate: rate,
        pitch: pitch,
        retryClock: false,
      );
    }
  }

  static bool _isTransient(String message) =>
      message.contains('连接失败') ||
      message.contains('未完成这一段') ||
      message.contains('数据头无效') ||
      message.contains('不完整的数据');

  Future<Uint8List> _synthesizeOnce(
    String text, {
    required String voice,
    String locale = 'zh-CN',
    double rate = 1.0,
    double pitch = 1.0,
    bool retryClock = true,
  }) async {
    final ssml = buildSsml(
      text,
      voice: voice,
      locale: locale,
      rate: rate,
      pitch: pitch,
    );
    if (utf8.encode(escapeXml(text)).length > 3500) {
      throw const EdgeSpeechException('这一段文本过长，无法在线合成');
    }
    final now = DateTime.now().toUtc().add(_clockSkew);
    final uri = Uri(
      scheme: 'wss',
      host: kEdgeHost,
      port: 443,
      path: '$kEdgeRoute/edge/v1',
      queryParameters: {
        'TrustedClientToken': kEdgeToken,
        'ConnectionId': connectionId(),
        'Sec-MS-GEC': EdgeProtocol.timeProof(now),
        'Sec-MS-GEC-Version': EdgeProtocol.version,
      },
    );

    final client = HttpClient()
      ..userAgent = null
      // 必须显式关掉环境代理：Dart 的 HttpClient 默认读 http_proxy/https_proxy，
      // 一旦宿主环境带了代理（VPN、调试器、某些 ROM），音色列表和 WebSocket
      // 升级请求都会失败，表现就是「点在线音色列表一直是空的」。
      ..findProxy = null
      ..connectionTimeout = const Duration(seconds: 10);
    WebSocket? socket;
    try {
      socket = await WebSocket.connect(
        uri.toString(),
        headers: _headers,
        customClient: client,
      ).timeout(const Duration(seconds: 12));

      socket.add(
        'X-Timestamp:${timestamp(now)}\r\n'
        'Content-Type:application/json; charset=utf-8\r\n'
        'Path:speech.config\r\n\r\n'
        '{"context":{"synthesis":{"audio":{"metadataoptions":'
        '{"sentenceBoundaryEnabled":"true","wordBoundaryEnabled":"false"},'
        '"outputFormat":"audio-24khz-48kbitrate-mono-mp3"}}}}\r\n',
      );
      socket.add(
        'X-RequestId:${connectionId()}\r\n'
        'Content-Type:application/ssml+xml\r\n'
        'X-Timestamp:${timestamp(now)}Z\r\n'
        'Path:ssml\r\n\r\n$ssml',
      );

      final audio = BytesBuilder(copy: false);
      var ended = false;
      await for (final event in socket.timeout(const Duration(seconds: 25))) {
        if (event is List<int>) {
          final frame = parseAudioFrame(event);
          if (frame.path == 'audio') {
            audio.add(frame.audio);
            if (audio.length > 8 * 1024 * 1024) {
              throw const EdgeSpeechException('单段语音超过缓存上限');
            }
          }
        } else if (event is String && isTurnEndMessage(event)) {
          ended = true;
          break;
        }
      }
      if (!ended) {
        throw const EdgeSpeechException('在线音源未完成这一段，请检查网络后重试');
      }
      final bytes = audio.takeBytes();
      if (bytes.length < 100) {
        throw const EdgeSpeechException('在线音源未生成这一段的语音');
      }
      return bytes;
    } on EdgeSpeechException {
      rethrow;
    } on WebSocketException catch (e) {
      // 403 通常是本机时间与服务端差了一个 5 分钟窗口；
      // 用 voices/list 的 Date 头校准后重试一次即可。
      if (retryClock && e.message.contains('403')) {
        try {
          await voices(refresh: true);
        } catch (_) {}
        return _synthesizeOnce(
          text,
          voice: voice,
          locale: locale,
          rate: rate,
          pitch: pitch,
          retryClock: false,
        );
      }
      throw const EdgeSpeechException('在线音源连接失败，请检查网络或切换到系统语音');
    } catch (_) {
      throw const EdgeSpeechException('在线音源连接失败，请检查网络或切换到系统语音');
    } finally {
      try {
        await socket?.close().timeout(const Duration(seconds: 2));
      } catch (_) {}
      client.close(force: true);
    }
  }
}
