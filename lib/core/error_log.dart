/// 运行时错误环形日志（给 AI 助手做「诊断找 bug」用）。
///
/// 【为什么需要】
/// 用户说「最近老是闪退 / 某个功能一按就没反应」，AI 以前完全看不到线索：
/// Flutter 的运行时异常默认只打在 logcat 里，用户截不到、也读不懂。这里把
/// **未捕获异常**（框架错误 + 异步错误）与**手动上报的错误**收进一个小的
/// 内存环形缓冲 + 落盘，AI 通过 `app_diagnostics` 工具就能读到最近发生了什么。
///
/// 【设计取舍】
/// - 只留最近 [capacity] 条，避免无限增长吃内存；
/// - **不记录正常日志**（debugPrint 之类的噪音），只记「出错了」这件事；
/// - 落盘是尽力而为（写失败绝不影响主流程），冷启动后老记录还能被 AI 读到；
/// - 每条截断超长堆栈的前若干行，够定位调用点，又不至于撑爆上下文。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'atomic_io.dart';

/// 一条错误记录。
@immutable
class ErrorRecord {
  /// 发生时刻。
  final DateTime at;

  /// 归类：「框架」/「异步」/「手动」/ 业务自定义标签（如「书源」「下载」）。
  final String source;

  /// 一句话错误信息。
  final String message;

  /// 堆栈前几行（已截断）。可能为空。
  final String stack;

  const ErrorRecord({
    required this.at,
    required this.source,
    required this.message,
    this.stack = '',
  });

  Map<String, dynamic> toJson() => {
    'at': at.toIso8601String(),
    'source': source,
    'message': message,
    if (stack.isNotEmpty) 'stack': stack,
  };

  @override
  String toString() {
    final ts = at.toIso8601String();
    return '[$ts][$source] $message${stack.isNotEmpty ? '\n$stack' : ''}';
  }
}

/// 进程级环形错误日志。
class ErrorLog {
  ErrorLog._();
  static final ErrorLog instance = ErrorLog._();

  static const int capacity = 200;

  final List<ErrorRecord> _records = [];
  File? _file;
  Timer? _saveTimer;

  /// 会话内累计错误数（含被环形淘汰的），用于「一共多少次」。
  int _total = 0;
  int get total => _total;

  /// 未读错误数（AI/用户上次查看之后又新增的）。
  int _unseen = 0;
  int get unseen => _unseen;

  /// 挂上落盘文件并尝试把上次的记录读回来（冷启动后仍能诊断）。
  Future<void> init(Directory baseDir) async {
    try {
      _file = File('${baseDir.path}/runtime-errors.json');
      if (await _file!.exists()) {
        final raw = await _file!.readAsString();
        final list = jsonDecode(raw);
        if (list is List) {
          for (final e in list) {
            if (e is! Map) continue;
            final at = DateTime.tryParse(e['at']?.toString() ?? '');
            final msg = e['message']?.toString() ?? '';
            if (at == null || msg.isEmpty) continue;
            _records.add(
              ErrorRecord(
                at: at,
                source: e['source']?.toString() ?? '未知',
                message: msg,
                stack: e['stack']?.toString() ?? '',
              ),
            );
          }
        }
      }
    } catch (_) {
      // 读不回来就从空开始，不影响功能。
    }
  }

  /// 装全局未捕获异常钩子。必须在 `runApp` 之前调用一次。
  void installGlobalHandlers() {
    final prevOnError = FlutterError.onError;
    FlutterError.onError = (details) {
      record(
        source: '框架',
        message: details.exceptionAsString(),
        stack: details.stack?.toString() ?? '',
      );
      // 仍然走原来的输出（logcat 里保留，方便开发者看）。
      prevOnError?.call(details);
    };
    // 未捕获的异步错误（没有 await 的 Future、zone 外的回调）。
    PlatformDispatcher.instance.onError = (error, stack) {
      record(source: '异步', message: '$error', stack: stack.toString());
      return false; // 保持默认行为（打印出来）
    };
  }

  /// 记一条错误。业务代码也可以主动调用（如某个网络/解析失败想上报）。
  void record({
    required String message,
    String source = '手动',
    String stack = '',
  }) {
    final msg = message.trim();
    if (msg.isEmpty) return;
    _total++;
    _unseen++;
    _records.add(
      ErrorRecord(
        at: DateTime.now(),
        source: source,
        message: msg.length > 800 ? '${msg.substring(0, 800)}…' : msg,
        stack: _clipStack(stack),
      ),
    );
    while (_records.length > capacity) {
      _records.removeAt(0);
    }
    _scheduleSave();
  }

  /// 最近 N 条（新的在前）。
  List<ErrorRecord> recent({int limit = 30}) {
    final list = _records.reversed.take(limit).toList();
    return list;
  }

  /// 全部记录（新的在前）。
  List<ErrorRecord> all() => _records.reversed.toList();

  /// 标记「已看过」，把未读数清零。
  void markSeen() => _unseen = 0;

  /// 清空（用户说「清掉错误记录」时）。
  Future<void> clear() async {
    _records.clear();
    _total = 0;
    _unseen = 0;
    try {
      await _file?.delete();
    } catch (_) {}
  }

  static String _clipStack(String stack) {
    if (stack.trim().isEmpty) return '';
    final lines = stack.split('\n').where((l) => l.trim().isNotEmpty).toList();
    // 前 6 行够看出调用点了（异常信息 + 最近 5 帧）。
    return lines.take(6).join('\n');
  }

  void _scheduleSave() {
    final f = _file;
    if (f == null) return;
    _saveTimer?.cancel();
    // 节流：错误可能成批出现，攒一下再写盘。
    _saveTimer = Timer(const Duration(seconds: 2), () => _save(f));
  }

  Future<void> _save(File f) async {
    _saveTimer = null;
    try {
      await atomicWriteString(
        f,
        jsonEncode([for (final r in _records) r.toJson()]),
      );
    } catch (_) {
      // 写盘失败忽略。
    }
  }

  @visibleForTesting
  void resetForTest() {
    _records.clear();
    _total = 0;
    _unseen = 0;
    _saveTimer?.cancel();
    _file = null;
  }
}
