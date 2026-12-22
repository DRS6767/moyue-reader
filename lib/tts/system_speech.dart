/// 系统语音引擎的 Dart 侧门面。
///
/// 与参考项目 Wenku8_Flutter 一致：**不调用 flutter_tts.speak()**，而是让原生
/// Android TextToSpeech 把一段文字 `synthesizeToFile` 成 WAV，再交给播放器。
/// 好处是能明确拿到「引擎没装 / 语音数据缺失 / 合成失败」的错误码，而不是静默无声；
/// 而且文件可以缓存、可以提前合成，段落之间不再有引擎重新准备的停顿。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'edge_speech.dart' show EdgeSpeechClient;
import 'serial_queue.dart';

class SystemSpeechException implements Exception {
  const SystemSpeechException(this.code, this.message);
  final String code;
  final String message;
  @override
  String toString() => message;
}

typedef SystemEngine = ({String id, String name});
typedef SystemVoice = ({
  String id,
  String locale,
  String label,
  bool installed,
});

class SystemSpeechClient {
  static const MethodChannel _channel = MethodChannel(
    'com.writer.assistant/system_speech',
  );

  /// 原生 TextToSpeech 是单任务引擎：并发 synthesize 会被打成 TTS_BUSY，
  /// 上层重试退避（300/900/1800ms）就是可闻的停顿。所有原生调用在这里排队。
  final SerialTaskQueue _nativeQueue = SerialTaskQueue();

  /// 30 秒还没合成完就放弃：国产 ROM 上引擎偶尔会卡住不回调。
  static const _timeout = Duration(seconds: 35);

  /// 设备上已安装的语音引擎。空列表 = 需要引导用户去系统设置安装。
  Future<List<SystemEngine>> engines() async {
    try {
      final raw = await _nativeQueue.run(
        () => _channel.invokeListMethod<Map<dynamic, dynamic>>('engines'),
      );
      return [
        for (final e in raw ?? const [])
          (id: '${e['id'] ?? ''}', name: '${e['name'] ?? ''}'),
      ];
    } on PlatformException catch (e) {
      throw SystemSpeechException(e.code, e.message ?? '读取语音引擎失败');
    }
  }

  /// 某个引擎下的音色列表。`@default` = 跟随系统默认引擎。
  Future<List<SystemVoice>> voices(String engine) async {
    try {
      final raw = await _nativeQueue.run(
        () => _channel.invokeListMethod<Map<dynamic, dynamic>>('voices', {
          'engine': engine,
        }),
      );
      final out = <SystemVoice>[];
      for (final v in raw ?? const []) {
        final id = '${v['id'] ?? ''}';
        final locale = '${v['locale'] ?? ''}';
        if (id.isEmpty) continue;
        final features =
            (v['features'] as List?)?.cast<String>() ?? const <String>[];
        final installed =
            !features.contains('notInstalled') &&
            !features.contains('KEY_FEATURE_NOT_INSTALLED');
        out.add((
          id: id,
          locale: locale,
          label: _label(id, locale),
          installed: installed,
        ));
      }
      out.sort((a, b) {
        final az = a.locale.startsWith('zh') ? 0 : 1;
        final bz = b.locale.startsWith('zh') ? 0 : 1;
        if (az != bz) return az - bz;
        return a.label.compareTo(b.label);
      });
      return out;
    } on PlatformException catch (e) {
      throw SystemSpeechException(e.code, e.message ?? '读取音色失败');
    }
  }

  static String _label(String id, String locale) {
    final region = locale.split('-').skip(1).join('-');
    final cn = {'CN': '大陆', 'HK': '香港', 'TW': '台湾', 'SG': '新加坡'}[region];
    return [
      if (locale.startsWith('zh')) '中文' else locale,
      if (cn != null) cn,
      if (id.length <= 24) id else '${id.substring(0, 22)}…',
    ].join(' · ');
  }

  /// 打开系统「文字转语音」设置页（安装引擎 / 中文语音包）。
  Future<void> openSettings() async {
    try {
      await _channel.invokeMethod<void>('settings');
    } on PlatformException catch (_) {
      // 少数 ROM 没有这个页面，由上层给出文字引导即可
    }
  }

  /// 把一段文字合成成 WAV 文件并返回它。
  ///
  /// [engine] 传 `@default` 跟随系统默认；[voice] 传 `@default` 时由原生侧
  /// 按 [locale] 调 `setLanguage()`，否则按音色调 `setVoice()`。
  Future<File> synthesize(
    String text, {
    String engine = '@default',
    String voice = '@default',
    String locale = 'zh-CN',
  }) async {
    final base = await getTemporaryDirectory();
    final dir = Directory('${base.path}/moyue_system_tts');
    if (!await dir.exists()) await dir.create(recursive: true);

    // 文件键必须包含引擎/音色/语种：同样一段文字换音色重合成时，
    // 只按文本哈希会导致两次写出共用同一个 .part / .wav，后一次
    // 覆盖前一次的中间产物，甚至把两个音色的结果串在一起。
    final key = crypto.sha256
        .convert(utf8.encode('$engine\u0000$voice\u0000$locale\u0000$text'))
        .toString();
    final part = File('${dir.path}/$key.wav.part');
    final requestId = EdgeSpeechClient.connectionId();
    try {
      final path = await _nativeQueue.run(
        () => _channel
            .invokeMethod<String>('synthesize', {
              'text': text,
              'engine': engine,
              'voice': voice,
              'locale': locale,
              'path': part.path,
              'requestId': requestId,
            })
            .timeout(
              _timeout,
              onTimeout: () async {
                // 先等原生取消落地再让任务失败：SerialTaskQueue 只有在
                // 外层 Future 完成后才放行下一段，否则下一段会撞上还
                // 占着引擎的旧任务（TTS_BUSY），或复用同名临时文件。
                await cancel(
                  requestId,
                ).timeout(const Duration(seconds: 3), onTimeout: () {});
                throw const SystemSpeechException(
                  'TTS_TIMEOUT',
                  '系统语音合成超时，请到系统设置检查语音数据是否安装完整',
                );
              },
            ),
      );
      final src = File(path ?? part.path);
      final out = File('${dir.path}/$key.wav');
      if (await out.exists()) await out.delete();
      await src.rename(out.path);
      return out;
    } on PlatformException catch (e) {
      throw SystemSpeechException(e.code, e.message ?? '系统语音合成失败，请确认已安装中文语音包');
    } on SystemSpeechException {
      rethrow;
    } catch (e) {
      throw SystemSpeechException('TTS_SYNTH', '系统语音合成失败：$e');
    }
  }

  /// 取消一次尚未完成的合成。
  Future<void> cancel(String requestId) async {
    try {
      await _channel.invokeMethod<void>('cancel', {'requestId': requestId});
    } catch (_) {}
  }
}
