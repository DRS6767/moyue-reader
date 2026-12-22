/// 分类触感反馈 —— 全应用触觉的唯一出口。
///
/// 设计目标：**不同语义有不同手感，而不是所有点击都「嗡一下」**。
/// 每一类都给一段带呼吸感的波形（主触 + 渐弱余韵 / 上行 / 下坠 / 双拍），
/// 波形参数在 [HapticRecipe] 里集中定义，原生只负责按波形驱动马达；
/// 线性马达不可用时退回系统预设效果，仍按语义分组区分。
///
/// 约定：
///   · **语义化**：调用方只说「这是哪一类动作」，不关心时长/振幅；
///   · **只给确定的用户交互**：资源加载、自动翻页、后台任务一律不震；
///   · **一次交互只震一下**：全局 45ms 节流（[HapticGate]），嵌套按钮 / 手势
///     不会连震两次；
///   · **尊重用户与系统**：应用内总开关（[enabled]）关掉后静默；安卓侧
///     透传到原生 `moyue/native` 的 `haptic` 方法，按系统「触摸时振动」开关
///     与马达能力选择波形，不可用时回退 Flutter 预设。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// 一段触感波形：`timings` 与 `amplitudes` 等长、偶数长度。
/// 第 0 项是起始延时（恒为 0、振幅 0），之后奇数下标是振动段，偶数下标是停顿段。
class HapticRecipe {
  const HapticRecipe({
    required this.timings,
    required this.amplitudes,
  });

  final List<int> timings;
  final List<int> amplitudes;
}

/// 触感分类。前三个（light/medium/heavy）保留旧 API 的强度语义，
/// 其余按交互语义细分，让切页、确认、长按、成功、报错各有各的节拍。
enum HapticLevel {
  /// 极轻的一触：列表轻点、翻页触感，干净不拖尾。
  tick('轻点'),

  /// 轻：次级按钮；主触后带一点衰减余韵，像轻敲一下木头。
  light('轻'),

  /// 切换 / 分段 / 胶囊：两粒紧挨的小珠，前重后轻。
  selection('选择'),

  /// 中：主按钮；一点回声式双拍。
  medium('中'),

  /// dock 页签落定：一记短而厚的单体脉冲，不要双拍回声。
  dock('落定'),

  /// 确认 / 发送 / 提交：三拍上行，越来越亮。
  confirm('确认'),

  /// 重：厚实落点，短促前缀后接一记主体。
  heavy('重'),

  /// 长按菜单 / 编辑：慢慢蓄力后落下的三段波。
  longPress('长按'),

  /// 完成 / 保存成功：四拍上扬的小旋律。
  success('成功'),

  /// 需注意 / 拦截提醒：两下等力短促提示。
  warning('提醒'),

  /// 失败 / 错误：三记由重到轻的下坠余震。
  error('错误');

  const HapticLevel(this.label);

  /// 面向用户的中文档位名（设置页 / 调试展示用）。
  final String label;

  /// 该类触感的波形配方（单位：毫秒 / 振幅 0..255）。
  HapticRecipe get recipe => switch (this) {
    HapticLevel.tick => const HapticRecipe(
      timings: [0, 5],
      amplitudes: [0, 58],
    ),
    HapticLevel.light => const HapticRecipe(
      timings: [0, 5, 7, 6],
      amplitudes: [0, 78, 0, 32],
    ),
    HapticLevel.selection => const HapticRecipe(
      timings: [0, 4, 8, 5],
      amplitudes: [0, 118, 0, 58],
    ),
    HapticLevel.medium => const HapticRecipe(
      timings: [0, 7, 28, 8],
      amplitudes: [0, 152, 0, 70],
    ),
    HapticLevel.dock => const HapticRecipe(
      timings: [0, 12],
      amplitudes: [0, 232],
    ),
    HapticLevel.confirm => const HapticRecipe(
      timings: [0, 5, 22, 8, 20, 12],
      amplitudes: [0, 94, 0, 140, 0, 205],
    ),
    HapticLevel.heavy => const HapticRecipe(
      timings: [0, 4, 3, 17],
      amplitudes: [0, 165, 0, 255],
    ),
    HapticLevel.longPress => const HapticRecipe(
      timings: [0, 7, 10, 14, 34, 22],
      amplitudes: [0, 70, 0, 130, 0, 215],
    ),
    HapticLevel.success => const HapticRecipe(
      timings: [0, 6, 26, 7, 22, 10, 18, 16],
      amplitudes: [0, 72, 0, 118, 0, 172, 0, 228],
    ),
    HapticLevel.warning => const HapticRecipe(
      timings: [0, 9, 42, 9],
      amplitudes: [0, 178, 0, 178],
    ),
    HapticLevel.error => const HapticRecipe(
      timings: [0, 14, 30, 9, 20, 24],
      amplitudes: [0, 235, 0, 150, 0, 82],
    ),
  };
}

/// 全局节流闸门：同一交互里嵌套的多次调用只放行最靠前的那一次。
class HapticGate {
  HapticGate({this.minInterval = const Duration(milliseconds: 45)});

  final Duration minInterval;
  int _lastMicros = -1000000;

  /// 放行返回 true，并记下这次时间；被节流返回 false。
  bool accept(int nowMicros) {
    if (nowMicros - _lastMicros < minInterval.inMicroseconds) return false;
    _lastMicros = nowMicros;
    return true;
  }

  void reset() => _lastMicros = -1000000;
}

abstract final class AppHaptics {
  /// 复用原生已有的 `moyue/native` 通道（不新增 channel 名，符合项目约定）。
  static const MethodChannel _channel = MethodChannel('moyue/native');

  static final Stopwatch _clock = Stopwatch()..start();
  static HapticGate _gate = HapticGate();

  /// 应用内触感总开关（设置页「触感反馈」）。
  ///
  /// 默认开；关闭后 [play] 直接返回，所有按钮只保留视觉按压反馈。
  /// 由 `main.dart` 启动时按 `app.settings.hapticFeedback` 同步，
  /// `app.updateSettings(hapticFeedback: …)` 里也会即时写回。
  static bool enabled = true;

  /// 当前是否允许真正发出触感（开 + 前台）。
  static bool get active {
    if (!enabled || kIsWeb) return false;
    final life = WidgetsBinding.instance.lifecycleState;
    if (life != null && life != AppLifecycleState.resumed) return false;
    return true;
  }

  // ---------- 语义快捷入口 ----------

  /// 极轻一触（列表 / 翻页）。
  static void tick() => play(HapticLevel.tick);

  /// 轻档。
  static void light() => play(HapticLevel.light);

  /// 分段 / 标签 / 胶囊切换。
  static void selection() => play(HapticLevel.selection);

  /// Dock 页签切换：与「校园跑组队匹配」APP 一致，只走一次系统
  /// `HapticFeedback.selectionClick()`（干净的单下选择反馈）。
  ///
  /// 不套自定义波形、不走进 [play] 的 45ms 闸门；仍遵守总开关与前台判断。
  static void selectionClick() {
    if (!active) return;
    unawaited(_sendSystemSelectionClick());
  }

  static Future<void> _sendSystemSelectionClick() async {
    try {
      await HapticFeedback.selectionClick();
    } catch (_) {
      // 设备无马达时本身就是 no-op；通道异常也不影响页面切换。
    }
  }

  /// 中档。
  static void medium() => play(HapticLevel.medium);

  /// 普通主按钮确认 / 发送。
  static void confirm() => play(HapticLevel.confirm);

  /// 重档。
  static void heavy() => play(HapticLevel.heavy);

  /// 长按菜单 / 破坏性确认。
  static void longPress() => play(HapticLevel.longPress);

  /// 操作成功 / 保存完成。
  static void success() => play(HapticLevel.success);

  /// 提醒 / 需确认的拦截。
  static void warning() => play(HapticLevel.warning);

  /// 失败 / 错误。
  static void error() => play(HapticLevel.error);

  /// 触发一次分类触感。
  ///
  /// 生命周期 / 总开关 / 节流 / Web 平台都在这里统一处理：
  /// 调用方只管在「确定的用户动作」里调一次即可。
  static void play(HapticLevel level) {
    if (!active) return;
    if (!_gate.accept(_clock.elapsedMicroseconds)) return;
    unawaited(_send(level));
  }

  /// 预览某一类（设置页切换时用，不走节流，方便连点试手感）。
  static void preview(HapticLevel level) {
    if (!active) return;
    unawaited(_send(level));
  }

  static Future<void> _send(HapticLevel level) async {
    if (defaultTargetPlatform == TargetPlatform.android) {
      try {
        final recipe = level.recipe;
        final ok = await _channel.invokeMethod<bool>('haptic', {
          'level': level.name,
          'timings': recipe.timings,
          'amplitudes': recipe.amplitudes,
        });
        // true = 原生已振动；false = 无马达 / 系统关了触感 / 无权限。
        // 两种情况都不再回退 Flutter 预设，尊重系统与硬件事实。
        if (ok != null) return;
      } on MissingPluginException {
        // 旧宿主 / 测试环境没挂实现：回退 Flutter 预设。
      } catch (_) {
        // 通道异常不影响业务动作本身。
        return;
      }
    }
    try {
      switch (level) {
        case HapticLevel.tick:
        case HapticLevel.light:
        case HapticLevel.selection:
          await HapticFeedback.selectionClick();
        case HapticLevel.medium:
        case HapticLevel.dock:
        case HapticLevel.confirm:
        case HapticLevel.success:
          await HapticFeedback.mediumImpact();
        case HapticLevel.heavy:
        case HapticLevel.longPress:
        case HapticLevel.warning:
        case HapticLevel.error:
          await HapticFeedback.heavyImpact();
      }
    } catch (_) {
      // 设备无马达时 HapticFeedback 本身就是 no-op；异常也吞掉。
    }
  }

  /// 测试用：清空节流并恢复默认开关（不留给下一个用例脏状态）。
  @visibleForTesting
  static void resetForTesting({bool enable = true}) {
    _gate = HapticGate();
    enabled = enable;
  }
}