/// AI 长任务的前台保活桥。
///
/// 只在真的开始扒书 / 批量抓页时拉起 Android 前台服务（[Native.startAiTask]），
/// 任务结束、停止或异常退出时把服务收掉；同一时间多个会话并行跑时按任务数
/// 合并成一条通知（「2 个任务 · 正在扒第 12 章」）。
///
/// 普通闲聊不启动服务，避免每问一句都在通知栏闪一下。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/native.dart';

class AiTaskForeground {
  AiTaskForeground._();

  static const String title = 'AI 助手正在执行';

  /// 进度刷新最小间隔：扒书一章可能几十毫秒就推一次进度，没必要每次都
  /// 跨平台通道刷新通知。
  static const Duration minProgressInterval = Duration(milliseconds: 1200);

  static final Map<String, String> _active = <String, String>{};
  static Future<void> _chain = Future<void>.value();
  static DateTime _lastProgressAt = DateTime.fromMillisecondsSinceEpoch(0);
  static bool _started = false;

  /// 测试用：替换原生通道并固定时钟；生产环境为 null / 真实时间。
  @visibleForTesting
  static Future<void> Function(String kind, String title, String text)?
  debugPush;
  @visibleForTesting
  static DateTime Function() debugNow = DateTime.now;

  static String _clean(String text) {
    final oneLine = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (oneLine.isEmpty) return '后台运行中';
    return oneLine.length > 90 ? '${oneLine.substring(0, 89)}…' : oneLine;
  }

  /// 把当前所有活跃任务的文字合成一条通知正文。
  static String composeText(Map<String, String> active) {
    if (active.isEmpty) return '';
    final values = active.values.toList();
    final latest = _clean(values.last);
    if (values.length == 1) return latest;
    return '${values.length} 个任务 · $latest';
  }

  static Future<void> _enqueue(Future<void> Function() fn) {
    final next = _chain.then((_) => fn()).catchError((_) {});
    _chain = next;
    return next;
  }

  static Future<void> _push() async {
    final text = composeText(_active);
    final debug = debugPush;
    if (_active.isEmpty) {
      if (!_started) return;
      _started = false;
      if (debug != null) {
        await debug('stop', title, '');
      } else {
        await Native.stopAiTask();
      }
      return;
    }
    if (!_started) {
      _started = true;
      if (debug != null) {
        await debug('start', title, text);
      } else {
        final ok = await Native.startAiTask(title: title, text: text);
        // 启动失败（例如系统拦了后台启动前台服务）：下次进度/阶段更新再试，
        // 不能在没服务的时候调用 updateAiTask。
        if (!ok) _started = false;
      }
      return;
    }
    if (debug != null) {
      await debug('update', title, text);
    } else {
      await Native.updateAiTask(text: text);
    }
  }

  /// 开始/登记一个长任务。重复调用同一个 key 会更新它的文案。
  static Future<void> begin(String key, {String text = '正在准备…'}) {
    _active[key] = _clean(text);
    return _enqueue(_push);
  }

  /// 阶段变化类更新（工具开始、摘要开始、暂停等），不节流。
  static Future<void> update(String key, String text) {
    if (!_active.containsKey(key)) return Future<void>.value();
    final clean = _clean(text);
    if (_active[key] == clean) return Future<void>.value();
    _active[key] = clean;
    return _enqueue(_push);
  }

  /// 长任务中间进度（「正在扒第 12/809 章」），节流到 1.2 秒一次。
  static Future<void> progress(String key, String text) {
    if (!_active.containsKey(key)) return Future<void>.value();
    final clean = _clean(text);
    if (_active[key] == clean) return Future<void>.value();
    _active[key] = clean;
    final now = debugNow();
    if (now.difference(_lastProgressAt) < minProgressInterval) {
      return Future<void>.value();
    }
    _lastProgressAt = now;
    return _enqueue(_push);
  }

  /// 长任务结束：移除这个 key；全空了就收掉前台服务并释放 WakeLock。
  static Future<void> end(String key) {
    if (_active.remove(key) == null) return Future<void>.value();
    return _enqueue(_push);
  }

  @visibleForTesting
  static void resetForTest() {
    _active.clear();
    _chain = Future<void>.value();
    _lastProgressAt = DateTime.fromMillisecondsSinceEpoch(0);
    _started = false;
    debugPush = null;
    debugNow = DateTime.now;
  }
}