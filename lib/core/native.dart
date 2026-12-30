/// 原生能力桥接：应用私有目录、系统分享。
/// 只依赖 MainActivity 里约 60 行 Kotlin，不引入任何 Flutter 插件。
library;

import 'dart:io';

import 'package:flutter/services.dart';

class Native {
  static const _ch = MethodChannel('moyue/native');

  /// 音量键上报通道（原生 → Dart 单向推）。
  ///
  /// 和 `moyue/native` 分开：那条是 Dart 主动调的请求-响应通道，
  /// 原生侧没有往它上面推过事件，混用会让两边的语义对不上。
  static const _volumeCh = MethodChannel('moyue/volume');

  /// 音量键回调。参数是 `-1`（音量减）或 `+1`（音量加）。
  ///
  /// 语义由调用方定：阅读页里「音量加 = 上一页、音量减 = 下一页」，
  /// 这是主流阅读器的约定（Kobo / Moon+ Reader / 微信读书都这样）。
  static void Function(int dir)? onVolumeKey;

  static bool _volumeHooked = false;

  /// 挂上音量键回调。重复调用只挂一次（handler 是单例位上的一把钩子，
  /// 页面来回进出不该越挂越多）。
  static void listenVolumeKey(void Function(int dir) cb) {
    onVolumeKey = cb;
    if (_volumeHooked) return;
    _volumeHooked = true;
    _volumeCh.setMethodCallHandler((call) async {
      if (call.method == 'volumeKey') {
        final d = call.arguments;
        if (d is int) onVolumeKey?.call(d);
      }
    });
  }

  static void unhookVolumeKey() {
    onVolumeKey = null;
  }

  /// 请求原生侧接管音量键（true）或交还系统（false）。
  ///
  /// 非 Android / 原生不可用时返回 false，调用方不要据此做任何事 ——
  /// 拿不到接管权就是「音量键照常调音量」，不是错误。
  static Future<bool> captureVolumeKey(bool enabled) async {
    if (!Platform.isAndroid) return false;
    try {
      final ok = await _ch.invokeMethod<bool>('setVolumeKeyCapture', {
        'enabled': enabled,
      });
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<String> filesDir() async {
    try {
      final p = await _ch.invokeMethod<String>('filesDir');
      if (p != null && p.isNotEmpty) return p;
    } catch (_) {}
    return Directory.systemTemp.path;
  }

  /// 把书源订阅下载抬成 Android 前台服务，锁屏/切后台继续跑。
  /// 非 Android 或原生不可用时返回 false，不影响调用方继续下载。
  static Future<bool> startSourceSync({
    required String title,
    required String text,
    int total = 0,
  }) async {
    if (!Platform.isAndroid) return false;
    try {
      final ok = await _ch.invokeMethod<bool>('startSourceSync', {
        'title': title,
        'text': text,
        'total': total,
      });
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> updateSourceSync({
    required String text,
    int total = 0,
    int done = 0,
  }) async {
    if (!Platform.isAndroid) return;
    try {
      await _ch.invokeMethod<bool>('updateSourceSync', {
        'text': text,
        'total': total,
        'done': done,
      });
    } catch (_) {}
  }

  static Future<void> stopSourceSync() async {
    if (!Platform.isAndroid) return;
    try {
      await _ch.invokeMethod<bool>('stopSourceSync');
    } catch (_) {}
  }

  /// 把 AI 长任务（扒书 / 批量抓页）抬成 Android 前台服务并持 WakeLock，
  /// 锁屏/切后台继续跑。非 Android 或原生不可用时返回 false。
  static Future<bool> startAiTask({
    String title = 'AI 助手正在执行',
    String text = '后台运行中',
  }) async {
    if (!Platform.isAndroid) return false;
    try {
      final ok = await _ch.invokeMethod<bool>('startAiTask', {
        'title': title,
        'text': text,
      });
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> updateAiTask({required String text}) async {
    if (!Platform.isAndroid) return;
    try {
      await _ch.invokeMethod<bool>('updateAiTask', {'text': text});
    } catch (_) {}
  }

  static Future<void> stopAiTask() async {
    if (!Platform.isAndroid) return;
    try {
      await _ch.invokeMethod<bool>('stopAiTask');
    } catch (_) {}
  }

  /// 发送 AI 任务结果通知。非 Android、通知被关闭或原生异常时返回 false。
  static Future<bool> notifyAiResult({
    required String title,
    required String text,
    String sessionId = '',
    int tag = 0,
  }) async {
    if (!Platform.isAndroid) return false;
    try {
      final ok = await _ch.invokeMethod<bool>('notifyAiResult', {
        'title': title,
        'text': text,
        'sessionId': sessionId,
        'tag': tag,
      });
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 电池状态：是否在充电、电量百分比（-1 表示读不到）。
  ///
  /// 原生侧读的是 `ACTION_BATTERY_CHANGED` 这条**粘性广播**——不用注册
  /// receiver、不用常驻监听，`registerReceiver(null, filter)` 直接返回最后
  /// 一次系统广播的内容。比引 `battery_plus` 少一个依赖和一套生命周期。
  ///
  /// 拿不到时返回 null（非 Android、通道没接上），调用方按「没插电」处理：
  /// 这只会让预热退回深夜窗口，不会让功能失效。
  static Future<({bool charging, int level})?> batteryState() async {
    if (!Platform.isAndroid) return null;
    try {
      final r = await _ch.invokeMapMethod<String, dynamic>('batteryState');
      if (r == null) return null;
      return (
        charging: r['charging'] == true,
        level: (r['level'] as num?)?.toInt() ?? -1,
      );
    } catch (_) {
      return null;
    }
  }

  /// 调起系统分享面板，把文件发给其他应用
  static Future<bool> shareFile(
    String path, {
    String mime = 'text/plain',
    String subject = '',
  }) async {
    try {
      final ok = await _ch.invokeMethod<bool>('shareFile', {
        'path': path,
        'mime': mime,
        'subject': subject,
      });
      return ok ?? false;
    } on PlatformException {
      return false;
    }
  }

  /// 用系统里的其它应用打开文件（PDF / DOC / CAJ 这类不在应用内解析）。
  /// 没有可处理的应用时返回 false。
  static Future<bool> openFile(
    String path, {
    String mime = 'application/octet-stream',
  }) async {
    try {
      final ok = await _ch.invokeMethod<bool>('openFile', {
        'path': path,
        'mime': mime,
      });
      return ok ?? false;
    } on PlatformException {
      return false;
    }
  }

  /// 用系统浏览器打开一个网页。
  ///
  /// 只用于「原文页 / 落地页」这类**给人看**的地址：应用内不去抓、也不去
  /// 解析，交给浏览器，Cookie / 人机质询 / PDF 预览都归它管。
  /// 非 http(s) 的 scheme 在原生侧就被拒（见 MainActivity 的 `openUrl`），
  /// 这里再挡一次，免得调试时从 Dart 侧绕过。
  /// 没有浏览器（极少数 ROM 会这样）时返回 false。
  static Future<bool> openUrl(String url) async {
    final u = url.trim();
    if (u.isEmpty) return false;
    final lower = u.toLowerCase();
    if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
      return false;
    }
    if (!Platform.isAndroid) return false;
    try {
      final ok = await _ch.invokeMethod<bool>('openUrl', {'url': u});
      return ok ?? false;
    } on PlatformException {
      return false;
    }
  }

  /// 系统文件选择器。返回本地副本路径与原始文件名，取消时返回 null。
  static Future<PickedFile?> pickFile() async {
    try {
      final r = await _ch.invokeMapMethod<String, dynamic>('pickFile');
      if (r == null) return null;
      final path = r['path'] as String?;
      final name = r['name'] as String?;
      if (path == null || name == null) return null;
      return PickedFile(path, name);
    } on PlatformException {
      return null;
    }
  }

  /// 从「其他应用打开 / 分享到墨月」带进来的文件。
  /// 没有文件时都返回 null；读取失败时 error 给出原因。
  static Future<({PickedFile? file, String? error})> takeIncoming() async {
    try {
      final r = await _ch.invokeMapMethod<String, dynamic>('takeIncoming');
      if (r == null) return (file: null, error: null);
      final err = r['error'] as String?;
      if (err != null) return (file: null, error: err);
      final path = r['path'] as String?;
      final name = r['name'] as String?;
      if (path == null || name == null) return (file: null, error: null);
      return (file: PickedFile(path, name), error: null);
    } on PlatformException catch (e) {
      return (file: null, error: e.message ?? '无法读取文件');
    }
  }
}

class PickedFile {
  final String path;
  final String name;
  const PickedFile(this.path, this.name);

  String get ext {
    final i = name.lastIndexOf('.');
    return i < 0 ? '' : name.substring(i + 1).toLowerCase();
  }
}
