/// AI 助手 · 界面偏好（提示条是否已关闭、上次用的会话）
///
/// 只存两三个 bool/string，落 `<files>/assistant/prefs.json`。
/// 不复用项目其它配置是为了「删掉整个 assistant 目录 = 彻底恢复」，方便回退。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../core/atomic_io.dart';

class AssistantPrefs extends ChangeNotifier {
  AssistantPrefs._();
  static final AssistantPrefs instance = AssistantPrefs._();

  /// 测试用：不挂文件的独立实例，免得用例之间互相污染单例状态。
  @visibleForTesting
  factory AssistantPrefs.forTest() => AssistantPrefs._();

  File? _file;
  bool _loaded = false;

  /// 用户已明确关掉「免费源不稳定」提示条（对话页用）。
  /// 设置页仍然常驻——那里是配置入口，提示不能消失。
  bool bannerDismissed = false;

  /// 上次打开的会话 id（重进对话页直接续上）
  String? lastSessionId;

  /// 【v1.26.6】「联网搜索」开关（对话框上拉框里那个）。开了才给模型注册
  /// `web_search` 工具。按用户上次的选择记忆，免得每次都要重开。
  bool webSearchEnabled = false;

  /// 【v1.30.4】「模型思考」开关（对话框动作条上那个胶囊）。
  ///
  /// 语义：开 = 请求里带 `reasoning_effort` 让模型先想再答；关 = 带
  /// `reasoning_effort: "none"`（DeepSeek / OpenAI 系网关的通用关法），
  /// 模型直接出结果。默认**开** —— 用户装上来第一件事是问它能不能干活，
  /// 思考过程能让他看到「它在动脑」，关掉反而像是卡住了。
  ///
  /// 【为什么做成全局偏好而不是档案字段】思考与否是「这一问想不想等」的
  /// 即时选择，同一份档案下常常要来回切（问概念要思考、让它扒书要快）。
  /// 挂档案上就得建两份重复档案，正是之前模型选择踩过的坑。
  bool modelThinking = true;

  /// 【v1.26.60】暂存引导的倒计时（秒）。默认 8 秒。
  ///
  /// 语义：输进「待发引导」条里的内容**不会**立刻打断当前生成，而是倒计时
  /// 到点之后作为下一轮发出。秒数太小等于「悄悄替你发了一条」，太大又变成
  /// 忘了要发什么 —— 8 秒是「能看清那句话、改得动、又不会等太久」。
  int steerDelaySeconds = 8;

  /// 【v1.26.61】AI 记忆开关。默认**开**。
  ///
  /// 开着时：每轮结束让模型总结经验写进「AI 产物 → AI 记忆.md」，下一轮把
  /// 这份记忆注入系统提示（记住用户习惯、好用的资源站、抓过哪些书）。关掉后
  /// 既不读也不写记忆 —— 但文件保留，随时能再打开。用户口径里这是明确要的
  /// 「AI 记忆功能用户可选择是否开启」。
  bool memoryEnabled = true;

  /// 【v1.35.23】任务结果通知：应用在后台时，AI 轮次完成 / 失败 / 可能卡住
  /// 发一条系统通知（不展示对话正文，点开回 App）。默认开。
  bool taskNotifications = true;

  /// 【v1.26.60】当天提问计数（按本地日期滚动）与「建议换强模型」的提示日。
  ///
  /// 高频使用是「该换更合适的模型」的可靠信号：免费档/小模型答不好时，
  /// 用户往往不是去配 Key，而是反复重问 —— 问得越多越说明该提示一次。
  /// 一天最多提示一次（`strongTipDay` 记住当天已经提示过）。
  String questionDay = '';
  int questionCount = 0;
  String strongTipDay = '';

  /// 【v1.26.84】各会话的输入草稿：`{会话id: 还没发出去的那半句话}`。
  ///
  /// 记在这里而不是只在内存里，是为了「切会话 / 退出对话页 / 杀进程」三种
  /// 情况都不丢字。写入方（对话页）已经做过长度与条数上限（见 `DraftBook`），
  /// 这里原样收下即可。
  Map<String, String> drafts = const {};

  bool get loaded => _loaded;

  Future<void> load(Directory baseDir) async {
    if (_loaded) return;
    final dir = Directory('${baseDir.path}/assistant');
    if (!await dir.exists()) await dir.create(recursive: true);
    _file = File('${dir.path}/prefs.json');
    try {
      if (await _file!.exists()) {
        final j = jsonDecode(await _file!.readAsString());
        if (j is Map) {
          bannerDismissed = j['banner_dismissed'] == true;
          webSearchEnabled = j['web_search'] == true;
          // 默认开：只有明确写了 false 才关。老版本的 prefs.json 里没有这个键，
          // 不能因为「键不存在」就把老用户默认成关。
          modelThinking = j['model_thinking'] != false;
          final s = j['last_session']?.toString();
          lastSessionId = (s == null || s.isEmpty) ? null : s;
          final sd = j['steer_delay'];
          if (sd is int && sd >= 3 && sd <= 60) steerDelaySeconds = sd;
          memoryEnabled = j['memory_enabled'] != false;
          taskNotifications = j['task_notifications'] != false;
          questionDay = j['q_day']?.toString() ?? '';
          final qc = j['q_count'];
          if (qc is int && qc >= 0) questionCount = qc;
          strongTipDay = j['strong_tip_day']?.toString() ?? '';
          final dr = j['drafts'];
          if (dr is Map) {
            final m = <String, String>{};
            dr.forEach((k, v) {
              if (k is String &&
                  k.isNotEmpty &&
                  v is String &&
                  v.trim().isNotEmpty) {
                m[k] = v;
              }
            });
            drafts = Map.unmodifiable(m);
          }
        }
      }
    } catch (_) {}
    _loaded = true;
    notifyListeners();
  }

  Future<void> dismissBanner() async {
    if (bannerDismissed) return;
    bannerDismissed = true;
    notifyListeners();
    await _persist();
  }

  Future<void> rememberSession(String? id) async {
    if (lastSessionId == id) return;
    lastSessionId = id;
    await _persist();
  }

  /// 切换「联网搜索」开关（对话框上拉框里用）。
  Future<void> setWebSearch(bool on) async {
    if (webSearchEnabled == on) return;
    webSearchEnabled = on;
    notifyListeners();
    await _persist();
  }

  /// 改暂存引导的倒计时（秒）。夹在 3~60：3 以下等于没给改的机会，
  /// 60 以上用户早就忘了自己排过队。
  Future<void> setSteerDelay(int seconds) async {
    final v = seconds.clamp(3, 60);
    if (steerDelaySeconds == v) return;
    steerDelaySeconds = v;
    notifyListeners();
    await _persist();
  }

  /// 开关「AI 记忆」。
  Future<void> setMemoryEnabled(bool on) async {
    if (memoryEnabled == on) return;
    memoryEnabled = on;
    notifyListeners();
    await _persist();
  }

  /// 开关「任务结果通知」。
  Future<void> setTaskNotifications(bool on) async {
    if (taskNotifications == on) return;
    taskNotifications = on;
    notifyListeners();
    await _persist();
  }

  /// 开关「模型思考」。关掉 = 请求里 `reasoning_effort: none`，直接出结果。
  Future<void> setModelThinking(bool on) async {
    if (modelThinking == on) return;
    modelThinking = on;
    notifyListeners();
    await _persist();
  }

  /// 写入草稿表。内容没变就不落盘 —— 切会话来回点同一对会话时不该反复写文件。
  Future<void> saveDrafts(Map<String, String> d) async {
    if (mapEquals(drafts, d)) return;
    drafts = Map.unmodifiable(d);
    await _persist();
  }

  /// 本地日期（`2026-12-05`）。用本地时区而不是 UTC：用户说的「一天」是
  /// 他自己的那一天。
  static String todayKey([DateTime? now]) {
    final d = now ?? DateTime.now();
    final m = d.month.toString().padLeft(2, '0');
    final day = d.day.toString().padLeft(2, '0');
    return '${d.year}-$m-$day';
  }

  /// 记一次提问（跨天自动归零），返回当天的累计次数。
  Future<int> countQuestion({DateTime? now}) async {
    final today = todayKey(now);
    if (questionDay != today) {
      questionDay = today;
      questionCount = 0;
    }
    questionCount++;
    await _persist();
    return questionCount;
  }

  /// 今天是否还能弹「建议换更强的模型」的提示；能则顺手记下今天已提示。
  Future<bool> takeStrongTip({DateTime? now}) async {
    final today = todayKey(now);
    if (strongTipDay == today) return false;
    strongTipDay = today;
    await _persist();
    return true;
  }

  Future<void> _persist() async {
    try {
      final f = _file;
      if (f == null) return;
      await atomicWriteString(
        f,
        jsonEncode({
          'banner_dismissed': bannerDismissed,
          'last_session': lastSessionId,
          'web_search': webSearchEnabled,
          'model_thinking': modelThinking,
          'steer_delay': steerDelaySeconds,
          'memory_enabled': memoryEnabled,
          'task_notifications': taskNotifications,
          'q_day': questionDay,
          'q_count': questionCount,
          'strong_tip_day': strongTipDay,
          'drafts': drafts,
        }),
      );
    } catch (_) {}
  }
}
