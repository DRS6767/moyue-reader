/// AI 助手 · 未完成任务恢复（重启后续跑横幅的状态机）。
///
/// 借鉴 dsh-Go 的 "session auto-resume"：一轮对话真正开始时落一条活跃标记
/// （`<files>/assistant/active_runs.json`），正常完成 / 用户停止 / 终态报错时
/// 清掉；如果进程被杀、或停在半路（pause 等用户点继续），标记会留下来。
/// 下次启动读回这些标记，按状态机推进：
///
///   awaiting（等待用户决定） → queued（排队） → resuming（正在恢复）
///        → resumed（已接回） / failed（没恢复起来）
///
/// 用户也可以忽略（dismiss），或对已结束项「清除」。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../core/atomic_io.dart';

/// 一条「上一次没跑完的任务」的持久化信息。
class ActiveRunMarker {
  final String sessionId;

  /// 这一轮用户原本说的话（续跑时 `reuseTurn: true` 仍要带回去，工具引用原话）。
  final String userText;
  final String title;
  final String profileId;
  final String? presetId;
  final bool webSearchEnabled;
  final bool memoryEnabled;
  final bool modelThinking;
  final int startedAt;

  const ActiveRunMarker({
    required this.sessionId,
    required this.userText,
    required this.title,
    required this.profileId,
    this.presetId,
    this.webSearchEnabled = false,
    this.memoryEnabled = true,
    this.modelThinking = true,
    this.startedAt = 0,
  });

  Map<String, dynamic> toJson() => {
    'session_id': sessionId,
    'user_text': userText,
    'title': title,
    'profile_id': profileId,
    if (presetId != null) 'preset_id': presetId,
    'web_search': webSearchEnabled,
    'memory': memoryEnabled,
    'model_thinking': modelThinking,
    'started_at': startedAt,
  };

  static ActiveRunMarker? fromJson(Map<String, dynamic> j) {
    final sid = j['session_id']?.toString().trim() ?? '';
    if (sid.isEmpty) return null;
    return ActiveRunMarker(
      sessionId: sid,
      userText: j['user_text']?.toString() ?? '',
      title: j['title']?.toString() ?? '',
      profileId: j['profile_id']?.toString() ?? '',
      presetId: j['preset_id']?.toString(),
      webSearchEnabled: j['web_search'] == true,
      memoryEnabled: j['memory'] != false,
      modelThinking: j['model_thinking'] != false,
      startedAt: (j['started_at'] as num?)?.toInt() ?? 0,
    );
  }
}

enum AutoResumeStatus {
  /// 等待用户决定：恢复 / 忽略。
  awaiting,

  /// 已选入恢复队列，等待执行。
  queued,

  /// 正在恢复（已把续跑交给运行器）。
  resuming,

  /// 已接回运行。
  resumed,

  /// 没能恢复（例如档案被删 / 接口不可用）。
  failed,
}

class AutoResumeItem {
  AutoResumeItem({required this.marker, this.status = AutoResumeStatus.awaiting, this.error});

  final ActiveRunMarker marker;
  AutoResumeStatus status;
  String? error;

  String get sessionId => marker.sessionId;

  String get displayTitle {
    final t = marker.title.trim();
    if (t.isNotEmpty && t != '新对话') return t;
    final u = marker.userText.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (u.isEmpty) return '未命名对话';
    return u.length <= 18 ? u : '${u.substring(0, 18)}…';
  }
}

class TaskRecovery extends ChangeNotifier {
  TaskRecovery._();
  static final TaskRecovery instance = TaskRecovery._();

  /// 测试用独立实例，避免单例串状态。
  @visibleForTesting
  factory TaskRecovery.forTest() => TaskRecovery._();

  File? _file;
  bool _loaded = false;
  final Map<String, ActiveRunMarker> _markers = {};
  final Map<String, AutoResumeItem> _items = {};
  Future<void> _writeChain = Future<void>.value();

  bool get loaded => _loaded;

  List<AutoResumeItem> get items => List<AutoResumeItem>.unmodifiable(_items.values);

  List<AutoResumeItem> get awaitingItems => [
    for (final it in _items.values)
      if (it.status == AutoResumeStatus.awaiting) it,
  ];

  int get awaitingCount => awaitingItems.length;

  /// 侧栏横幅要不要出现。
  bool get worthShowing => _items.values.any(
    (it) =>
        it.status == AutoResumeStatus.awaiting ||
        it.status == AutoResumeStatus.queued ||
        it.status == AutoResumeStatus.resuming,
  );

  /// 有没有已结束（成功/失败）可以「清除」的项。
  bool get hasSettled => _items.values.any(
    (it) =>
        it.status == AutoResumeStatus.resumed ||
        it.status == AutoResumeStatus.failed,
  );

  /// 读取上次遗留的活跃标记。重复调用是空操作。
  Future<void> load(Directory baseDir) async {
    if (_loaded) return;
    try {
      final dir = Directory('${baseDir.path}/assistant');
      if (!await dir.exists()) await dir.create(recursive: true);
      _file = File('${dir.path}/active_runs.json');
      if (await _file!.exists()) {
        final j = jsonDecode(await _file!.readAsString());
        if (j is Map) {
          final runs = j['runs'];
          if (runs is Map) {
            for (final e in runs.values) {
              if (e is! Map) continue;
              final m = ActiveRunMarker.fromJson(Map<String, dynamic>.from(e));
              if (m == null) continue;
              _markers[m.sessionId] = m;
              _items.putIfAbsent(
                m.sessionId,
                () => AutoResumeItem(marker: m),
              );
            }
          }
        }
      }
    } catch (_) {
      // 文件损坏：当作没有可恢复任务，不阻塞启动。
    }
    _loaded = true;
    if (_markers.isNotEmpty) notifyListeners();
  }

  Future<void> _persist() {
    final map = <String, dynamic>{
      'version': 1,
      'runs': {for (final m in _markers.values) m.sessionId: m.toJson()},
    };
    final task = _writeChain.then((_) async {
      final f = _file;
      if (f == null) return;
      try {
        await atomicWriteString(f, jsonEncode(map));
      } catch (_) {}
    });
    _writeChain = task.catchError((Object _) {});
    return task;
  }

  /// 一轮开始时登记活跃标记（同时把它从「已结束」里清掉重新进入运行态）。
  // 正在「排队/恢复中」的那一项要保留，让横幅继续显示它的状态；其余
  // （残留的等待项或已结束项）被新一轮运行接管，直接撤掉。
  Future<void> markRunning(ActiveRunMarker marker) async {
    _markers[marker.sessionId] = marker;
    final cur = _items[marker.sessionId];
    if (cur == null ||
        (cur.status != AutoResumeStatus.queued &&
            cur.status != AutoResumeStatus.resuming)) {
      _items.remove(marker.sessionId);
    }
    notifyListeners();
    await _persist();
  }

  /// 正常结束 / 用户停止 / 终态失败：清掉持久化标记。
  ///
  /// 不删已结束的展示项（用于横幅上「已恢复 N 个」与「清除」），只有等待中的
  /// 那项需要撤掉。
  Future<void> clear(String sessionId) async {
    final it = _items[sessionId];
    if (it != null && it.status == AutoResumeStatus.awaiting) {
      _items.remove(sessionId);
      notifyListeners();
    }
    if (_markers.remove(sessionId) != null) await _persist();
  }

  /// 会话被删：标记和展示项一起忘掉。
  Future<void> forgetSession(String sessionId) async {
    final hadMarker = _markers.remove(sessionId) != null;
    final hadItem = _items.remove(sessionId) != null;
    if (hadMarker) await _persist();
    if (hadMarker || hadItem) notifyListeners();
  }

  /// 启动读完会话后剔除「会话已经被删」的残留标记。
  Future<void> pruneMissing(Set<String> aliveSessionIds) async {
    var changed = false;
    final drop = <String>[];
    for (final m in _markers.values) {
      if (!aliveSessionIds.contains(m.sessionId)) {
        drop.add(m.sessionId);
      }
    }
    for (final sid in drop) {
      _markers.remove(sid);
      _items.remove(sid);
      changed = true;
    }
    // 也剔除已结束但会话没了的展示项
    final beforeItems = _items.length;
    _items.removeWhere((sid, _) => !aliveSessionIds.contains(sid));
    if (changed || _items.length != beforeItems) {
      notifyListeners();
      if (changed) await _persist();
    }
  }

  /// 忽略若干等待项：不发任务，直接忘掉。
  Future<void> dismiss(List<String> sessionIds) async {
    var changed = false;
    for (final sid in sessionIds) {
      _markers.remove(sid);
      if (_items.remove(sid) != null) changed = true;
    }
    if (changed) {
      notifyListeners();
      await _persist();
    }
  }

  /// 清除已结束（resumed / failed）的展示项。
  void clearSettled() {
    final before = _items.length;
    _items.removeWhere(
      (_, it) =>
          it.status == AutoResumeStatus.resumed ||
          it.status == AutoResumeStatus.failed,
    );
    if (_items.length != before) notifyListeners();
  }

  /// 恢复指定的若干项（默认全部等待项）。串行执行，避免同时起一堆请求。
  ///
  /// [runner] 由调用方提供（通常是 `AgentRunner.resumeMarker`），返回 true
  /// 表示已接回运行。
  Future<void> resume(
    Future<bool> Function(ActiveRunMarker marker) runner, {
    List<String>? sessionIds,
  }) async {
    final targets = <AutoResumeItem>[
      for (final sid in sessionIds ?? awaitingItems.map((e) => e.sessionId).toList())
        if (_items[sid]?.status == AutoResumeStatus.awaiting) _items[sid]!,
    ];
    if (targets.isEmpty) return;
    for (final it in targets) {
      it.status = AutoResumeStatus.queued;
    }
    notifyListeners();
    for (final it in targets) {
      it.status = AutoResumeStatus.resuming;
      notifyListeners();
      var ok = false;
      String? err;
      try {
        ok = await runner(it.marker);
      } catch (e) {
        err = '$e';
      }
      if (ok) {
        it.status = AutoResumeStatus.resumed;
        it.error = null;
        _markers.remove(it.sessionId);
      } else {
        it.status = AutoResumeStatus.failed;
        it.error = err ?? '未能重新开始（可能档案不可用或会话已删）';
        _markers.remove(it.sessionId);
      }
      notifyListeners();
    }
    await _persist();
  }

  @visibleForTesting
  Future<void> flushForTest() => _writeChain;

  @visibleForTesting
  void resetForTest() {
    _markers.clear();
    _items.clear();
    _file = null;
    _loaded = false;
    _writeChain = Future<void>.value();
  }
}