/// AI 助手 · 任务结果通知（完成 / 失败 / 可能卡住）。
///
/// 只在应用处于后台时发系统通知，不打断正在前台看结果的人；文案固定，
/// 不带对话正文或模型输出（锁屏上也不泄露会话内容）。原生通道见
/// `Native.notifyAiResult` / `AiTaskService.notifyResult`。
library;

import 'package:flutter/widgets.dart';

import '../../core/native.dart';
import '../config/ui_prefs.dart';

enum AiAlertKind {
  /// 一轮正常完成。
  done,

  /// 一轮失败且没有可自动续跑的余地。
  failed,

  /// 长时间没有任何新进展，或停在半路等用户点「继续」。
  stuck,
}

class AiTaskAlerts {
  AiTaskAlerts._();

  /// 连续多久没有任何事件就认为「可能卡住」。
  static const Duration stallAfter = Duration(seconds: 120);

  static bool _appInForeground = true;
  static bool _hooked = false;

  /// 测试用：强制前后台状态 / 通知开关 / 替换发送通道。
  @visibleForTesting
  static bool? debugForeground;

  @visibleForTesting
  static bool? debugTaskNotifications;

  @visibleForTesting
  static Future<bool> Function({
    required String title,
    required String text,
    required String sessionId,
    required int tag,
  })?
  debugSend;

  static bool get appInForeground => debugForeground ?? _appInForeground;

  /// 挂一次生命周期观察者，记录 App 是否在前台。可重复调用。
  static void ensureLifecycleHooked() {
    if (_hooked) return;
    _hooked = true;
    final binding = WidgetsBinding.instance;
    final state = binding.lifecycleState;
    if (state != null) _appInForeground = state == AppLifecycleState.resumed;
    binding.addObserver(_LifecycleObserver());
  }

  static void handleLifecycle(AppLifecycleState state) {
    _appInForeground = state == AppLifecycleState.resumed;
  }

  /// 固定文案：不把会话标题、回复正文或报错原文放上锁屏。
  static ({String title, String text}) compose(
    AiAlertKind kind, {
    int stallSeconds = 120,
  }) {
    switch (kind) {
      case AiAlertKind.done:
        return (title: 'AI 助手 · 已完成', text: '一轮对话已完成，点开查看结果。');
      case AiAlertKind.failed:
        return (title: 'AI 助手 · 出错了', text: '一轮对话未能完成，点开查看原因。');
      case AiAlertKind.stuck:
        return (
          title: 'AI 助手 · 可能卡住了',
          text: '超过 $stallSeconds 秒没有新进展，点开决定继续还是停止。',
        );
    }
  }

  /// 发一条结果通知。前台 / 开关关闭 / 无会话 id 时返回 false（静默跳过）。
  static Future<bool> emit(
    AiAlertKind kind, {
    required String sessionId,
    int stallSeconds = 120,
  }) async {
    final sid = sessionId.trim();
    if (sid.isEmpty) return false;
    if (appInForeground) return false;
    final enabled =
        debugTaskNotifications ?? AssistantPrefs.instance.taskNotifications;
    if (!enabled) return false;
    final msg = compose(kind, stallSeconds: stallSeconds);
    final tag = kind.index;
    final debug = debugSend;
    if (debug != null) {
      return debug(
        title: msg.title,
        text: msg.text,
        sessionId: sid,
        tag: tag,
      );
    }
    return Native.notifyAiResult(
      title: msg.title,
      text: msg.text,
      sessionId: sid,
      tag: tag,
    );
  }

  @visibleForTesting
  static void resetForTest() {
    _appInForeground = true;
    debugForeground = null;
    debugTaskNotifications = null;
    debugSend = null;
  }
}

class _LifecycleObserver with WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    AiTaskAlerts.handleLifecycle(state);
  }
}