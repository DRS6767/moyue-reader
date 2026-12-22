/// Apple 动效令牌 —— 按 Human Interface Guidelines「Motion」一节收敛出来的
/// 唯一事实来源，全应用的共享元素 / 错峰 / 数字滚动都只读这里的数。
///
/// HIG 对自定义动效的四条硬规矩，这里各对应一组常量：
///
/// 1. **用动效交代空间关系**：东西从哪来、到哪去必须看得见
///    → 共享元素转场（见 `shared_element.dart`）。
/// 2. **弹簧优先**：可中断、带速度，中途反向时从「屏幕上的当前值」接着跑，
///    而不是从 1.0 重新开始 → [spring] / [expressive]。
/// 3. **短而精确**：界面内位移 250~380ms，超过 500ms 就显得拖
///    → [enter] 380ms、[quick] 240ms。
/// 4. **一屏里不要所有东西同时动**：错峰是让用户看清「这一页有什么」最省力的
///    办法 → [staggerStep] / [staggerMaxSteps]。
///
/// 另外全应用统一尊重系统的「减弱动态效果」（Android 侧是
/// `ANIMATOR_DURATION_SCALE = 0`，Flutter 映射成 `MediaQuery.disableAnimations`）：
/// 开启后位移 / 缩放一律降级成淡入淡出，见 [reduceMotionOf]。
library;

import 'package:flutter/material.dart';

import '../../core/ios27.dart';

class AppleMotion {
  const AppleMotion._();

  // ── 错峰入场 ──────────────────────────────────────────────────────────

  /// 相邻两项的间隔。32ms：再短就看不出「次序」，再长长列表尾巴要等一秒。
  static const Duration staggerStep = Duration(milliseconds: 32);

  /// 错峰封顶步数：第 9 项以后不再加延迟。
  ///
  /// HIG 说「动效要引导注意力」—— 引导的是**首屏**的阅读顺序，不是把
  /// 一百行列表排成一条一秒钟的瀑布。
  static const int staggerMaxSteps = 9;

  /// 单项入场时长。
  static const Duration staggerItem = Duration(milliseconds: 420);

  /// 入场起始状态：上移 16dp + 缩到 0.965。
  ///
  /// 幅度刻意小 —— Apple 的入场是「落位」不是「表演」，超过 24dp 就会显得
  /// 轻浮，而且列表滚动时会晕。
  static const double staggerRise = 16;
  static const double staggerScaleFrom = 0.965;

  /// 第 [index] 项的延迟（封顶）。
  static Duration staggerDelay(int index) {
    final steps = index < 0
        ? 0
        : (index > staggerMaxSteps ? staggerMaxSteps : index);
    return staggerStep * steps;
  }

  // ── 数字滚动 ──────────────────────────────────────────────────────────

  /// 数值变化时逐位滚动的时长。
  static const Duration roll = Duration(milliseconds: 420);

  /// 首次出现 count-up 的时长。
  static const Duration countUp = Duration(milliseconds: 760);

  /// 逐位滚动的列间隔（从右往左）。
  static const Duration rollStep = Duration(milliseconds: 26);

  // ── 曲线 / 弹簧 ───────────────────────────────────────────────────────

  /// 入场：强 ease-out（Apple 的「进来快、收尾稳」）。
  static const Curve enter = Ios27Motion.easeOut;

  /// 界面内位移：标准曲线。
  static const Curve move = Ios27Motion.standard;

  /// 浮层 / sheet。
  static const Curve sheet = Ios27Motion.sheet;

  /// 共享元素飞行：与页面转场同一条曲线，飞和落才是一条线上的动作。
  static const Curve flight = Ios27Motion.easeOut;

  /// 页面级转场时长（zoom 展开 / 收起）。
  static const Duration zoom = Duration(milliseconds: 420);

  /// 位移类动效的弹簧：Glasmio 全局 spring（damping 0.8 / response 0.30）。
  static SpringDescription get spring => Ios27Motion.spring;

  /// 小幅形变（按钮 / 胶囊）：略欠阻尼，带一点回弹。
  static SpringDescription get expressive => Ios27Motion.expressiveSpring;

  // ── 无障碍 ────────────────────────────────────────────────────────────

  /// 系统「减弱动态效果」是否打开。
  ///
  /// 打开时：错峰不位移只淡入、数字不滚、共享元素飞行退化成淡入淡出
  /// （HIG：把 X/Y/Z 轴的移动换成淡入淡出、限制弹簧回弹）。
  static bool reduceMotionOf(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context);
}
