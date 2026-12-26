/// AI 助手 · 语音输入 与 朗读
///
/// 两条独立链路：
///
///  1. **语音输入**：`speech_to_text` 走系统识别（离线优先，不烧云端 key）。
///     录音时把系统给的音量档位（约 -2~10）映射成柱状频谱，参考
///     `deepseek-ai/chat-demo` 的「录音时输入区首行动态频谱」。
///  2. **朗读**：直接复用工程已有的原生通道 `moyue/tts`（MainActivity 里
///     TextToSpeech 的 init/speak/stop），不碰阅读页那套 audio_service 前台服务，
///     两者互不干扰：朗读 AI 回答不会打断正在听的书，反之亦然。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

/// 朗读 AI 回答（走 `moyue/tts` 原生通道）
class AssistantSpeaker {
  AssistantSpeaker._();
  static final AssistantSpeaker instance = AssistantSpeaker._();

  static const _ch = MethodChannel('moyue/tts');
  bool _inited = false;
  bool _ready = false;
  Future<bool>? _initFuture;

  /// 有内容正在朗读（用于在气泡旁显示发声动画 / 切换成「停止」图标）
  final ValueNotifier<bool> speaking = ValueNotifier(false);
  Timer? _poll;
  int _op = 0;

  Future<bool> _ensureInit() {
    if (_inited) return Future<bool>.value(_ready);
    // 并发调用（连点两次朗读）共享同一次 init，别让第二个调用在 await 期间
    // 读到默认的 _ready=false 直接返回失败。
    return _initFuture ??= _initOnce();
  }

  Future<bool> _initOnce() async {
    try {
      final ok = await _ch.invokeMethod<bool>('init');
      _ready = ok ?? false;
    } catch (_) {
      _ready = false;
    } finally {
      _inited = true;
    }
    return _ready;
  }

  /// 朗读一段文本；再调一次会先停掉上一段（flush）。
  Future<bool> speak(String text) async {
    final t = text.trim();
    if (t.isEmpty) return false;
    final op = ++_op;
    if (!await _ensureInit()) return false;
    // init 等待期间用户已经点了停止/又发起了另一段：这次不要再开声。
    if (op != _op) return false;
    try {
      final ok = await _ch.invokeMethod<bool>('speak', {
        'text': t,
        'id': '${DateTime.now().millisecondsSinceEpoch}',
        'flush': true,
      });
      // 调用期间被 stop 或新的 speak 顶掉：不要把过期的结果写回状态。
      if (op != _op) return false;
      if (ok == true) {
        speaking.value = true;
        _startPoll();
      }
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> stop() async {
    ++_op;
    _poll?.cancel();
    _poll = null;
    try {
      await _ch.invokeMethod<bool>('stop');
    } catch (_) {}
    speaking.value = false;
  }

  /// 原生 TTS 不带完成回调，用 500ms 轮询 isSpeaking 收敛状态。
  void _startPoll() {
    _poll?.cancel();
    late final Timer timer;
    timer = Timer.periodic(const Duration(milliseconds: 500), (_) async {
      try {
        final on = await _ch.invokeMethod<bool>('isSpeaking') ?? false;
        // 旧定时器的一次慢查询回来时，可能新一轮朗读已经启动了，别误关它。
        if (!identical(_poll, timer)) return;
        if (!on) {
          speaking.value = false;
          timer.cancel();
          _poll = null;
        }
      } catch (_) {
        if (!identical(_poll, timer)) return;
        speaking.value = false;
        timer.cancel();
        _poll = null;
      }
    });
    _poll = timer;
  }
}

/// 语音输入（系统识别）
class AssistantMic {
  AssistantMic._();
  static final AssistantMic instance = AssistantMic._();

  final SpeechToText _stt = SpeechToText();
  bool _available = false;
  bool _checked = false;
  Future<bool>? _initFuture;
  int _op = 0;
  int _startOp = 0;

  /// 正在录音
  final ValueNotifier<bool> listening = ValueNotifier(false);

  /// 音量档位（已归一化到 0~1），驱动频谱柱高
  final ValueNotifier<double> level = ValueNotifier(0);

  /// 识别中的临时文本（实时上屏用）
  final ValueNotifier<String> partial = ValueNotifier('');

  String? _error;

  /// 上一次失败原因（给 UI 一句人话）
  String? get error => _error;

  Future<bool> ensureReady() {
    if (_checked) return Future<bool>.value(_available);
    // 首次初始化要等系统服务返回；并发调用共享同一个 Future，避免第二次
    // start 在 _available 还没置真时直接返回 false。
    return _initFuture ??= _initOnce();
  }

  Future<bool> _initOnce() async {
    try {
      _available = await _stt.initialize(
        onStatus: (s) {
          if (s == 'done' || s == 'notListening') {
            listening.value = false;
            level.value = 0;
          }
        },
        onError: (SpeechRecognitionError e) {
          _error = _humanize(e.errorMsg);
          listening.value = false;
          level.value = 0;
        },
      );
      if (!_available) _error = '这台设备没有可用的语音识别服务（可在系统设置里装一个）。';
    } catch (e) {
      _available = false;
      _error = '语音识别初始化失败：$e';
    } finally {
      _checked = true;
    }
    return _available;
  }

  /// 开始录音。[onFinal] 拿到最终文本（可能多次回调，取最后一次最完整）。
  Future<void> start({
    required void Function(String text, bool isFinal) onResult,
  }) async {
    _error = null;
    final op = ++_op;
    _startOp = op;
    if (!await ensureReady()) return;
    // 初始化期间用户已经取消/又发起了新一轮，不要再开麦。
    if (op != _op) return;
    partial.value = '';
    try {
      await _stt.listen(
        onResult: (SpeechRecognitionResult r) {
          // stop() 后系统仍可能回传最终结果（应保留）；但新一轮 start 或
          // cancel 之后，旧录音的回调不能再改当前状态。
          if (_startOp != op) return;
          partial.value = r.recognizedWords;
          onResult(r.recognizedWords, r.finalResult);
          if (r.finalResult) {
            listening.value = false;
            level.value = 0;
          }
        },
        onSoundLevelChange: (double lv) {
          if (_startOp != op || !listening.value) return;
          // 系统给的大致是 -2~10，映射到 0~1；再做个平滑，柱子不跳。
          final n = ((lv + 2) / 12).clamp(0.0, 1.0);
          level.value = level.value * 0.55 + n * 0.45;
        },
        listenOptions: SpeechListenOptions(
          listenMode: ListenMode.dictation,
          partialResults: true,
          cancelOnError: true,
          autoPunctuation: true,
          listenFor: const Duration(seconds: 60),
          pauseFor: const Duration(seconds: 4),
          localeId: 'zh_CN',
        ),
      );
      // listen() 等待期间用户点了 stop：把刚起来的录音收掉，别让麦克风继续开。
      if (op != _op) {
        if (_startOp == op) {
          try {
            await _stt.stop();
          } catch (_) {}
        }
        return;
      }
      listening.value = true;
    } catch (e) {
      if (op != _op) return;
      _error = '无法开始录音：$e';
      listening.value = false;
    }
  }

  Future<void> stop() async {
    // 保留 _startOp：stop 之后系统可能还会回传最终识别结果。
    ++_op;
    try {
      await _stt.stop();
    } catch (_) {}
    listening.value = false;
    level.value = 0;
  }

  Future<void> cancel() async {
    ++_op;
    _startOp = _op;
    try {
      await _stt.cancel();
    } catch (_) {}
    listening.value = false;
    level.value = 0;
    partial.value = '';
  }

  static String _humanize(String code) {
    switch (code) {
      case 'error_no_match':
        return '没听清，再说一次？';
      case 'error_speech_timeout':
        return '没有听到声音，检查一下麦克风。';
      case 'error_network':
        return '语音识别需要网络。';
      case 'error_permission':
      case 'error_insufficient_permissions':
        return '没有麦克风权限，请在系统设置里允许录音。';
      case 'error_busy':
        return '识别服务忙，稍等一下再试。';
      default:
        return '语音识别出错：$code';
    }
  }
}
