/// 漫画「高清放大」开关的偏好存储。
///
/// 【为什么单独存，不塞进 ReaderSettings】
/// `lib/data/app_state.dart` 的 `ReaderSettings` 是那块的老家，但那个文件
/// 现在有别的同事在改（见团队分工）。为一个 boolean 去改它的
/// `copyWith` / `toJson` / `fromJson` 三处，撞车代价远大于收益。
/// 这份设置只服务漫画阅读页，落在自己目录下更干净：
///
///   files/manga/upscale.json   {"enabled": true, "seenNotice": true}
///
/// 目录跟着主应用根目录（`Native.filesDir()`，与 `covers/`、`wenku/` 同级），
/// 卸载重装才丢，与其它设置一致。
///
/// 【为什么不引 shared_preferences】
/// 项目里一处都没用（`lib/assistant/config/profile_store.dart:5` 明确写了
/// 「不引 shared_preferences」）。为两个布尔值引一个插件、加一份原生注册、
/// 桌面端再加一份实现，纯亏。写个小 JSON 就行。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../core/atomic_io.dart';

/// 进程内唯一实例。
final MangaUpscalePrefs mangaUpscalePrefs = MangaUpscalePrefs._();

class MangaUpscalePrefs {
  MangaUpscalePrefs._();

  File? _file;

  bool _enabled = false;
  bool _seenNotice = false;
  bool _loaded = false;

  /// 「高清」开关。默认 **false** —— 实测 1080×1500 的条漫要 1.7s，
  /// 默认打开会让「第一次翻页就卡两秒」，用户会当它是 bug。
  bool get enabled => _enabled;

  /// 用户是否已经看过一次「高清会变慢」的说明。看过就不再提示。
  bool get seenNotice => _seenNotice;

  bool get loaded => _loaded;

  /// 供 UI 监听。没有它的话，开关面板关掉再开、或者从别的入口改，
  /// 阅读页不会重建。
  final ValueNotifier<bool> notifier = ValueNotifier<bool>(false);

  Future<void> load(Directory baseDir) async {
    try {
      final dir = Directory('${baseDir.path}/manga');
      if (!await dir.exists()) await dir.create(recursive: true);
      _file = File('${dir.path}/upscale.json');
      if (await _file!.exists()) {
        final j = jsonDecode(await _file!.readAsString());
        if (j is Map) {
          _enabled = j['enabled'] == true;
          _seenNotice = j['seenNotice'] == true;
        }
      }
    } catch (_) {
      // 坏配置当没有 —— 高清只是增强项，不能因为这个卡启动
    }
    _loaded = true;
    notifier.value = _enabled;
  }

  Future<void> setEnabled(bool v) async {
    if (_enabled == v) return;
    _enabled = v;
    notifier.value = v;
    await _save();
  }

  Future<void> markNoticeSeen() async {
    if (_seenNotice) return;
    _seenNotice = true;
    await _save();
  }

  Future<void> _save() async {
    final f = _file;
    if (f == null) return;
    try {
      final body = jsonEncode({'enabled': _enabled, 'seenNotice': _seenNotice});
      // 串行 + 唯一临时文件 + 原子改名：连续点开关时旧实现会抢同一个 .tmp，
      // 后一次 rename 可能因源文件已被前一次带走而失败，最新状态反而没落盘。
      await atomicWriteString(f, body);
    } catch (_) {
      // 写失败就算了，下次用户改设置再写一遍
    }
  }

  /// 单测用：直接把状态摆好，不落盘。
  @visibleForTesting
  void debugSet({bool? enabled, bool? noticeSeen}) {
    if (enabled != null) _enabled = enabled;
    if (noticeSeen != null) _seenNotice = noticeSeen;
    notifier.value = _enabled;
  }
}
