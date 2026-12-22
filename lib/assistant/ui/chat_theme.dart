/// AI 对话页的设计令牌。
///
/// v1.34.151：不再维护独立的 DeepSeek Demo 配色，所有颜色 / 圆角 / 阴影
/// 统一映射到全站设计系统（`AppColors` / `Ios27Colors` / `Ios27Radii` /
/// `Ios27Shadow`），聊天页与书架、探索、设置等页面共用同一套视觉语言。
library;

import 'package:flutter/material.dart';

import '../../core/ios27.dart';
import '../../core/theme.dart';

class DsColors {
  DsColors._();

  static bool get dark => AppColors.isDark;

  static Color get bg => AppColors.bg;
  static Color get bgLayer2 => AppColors.surface;
  static Color get bgLayer3 => AppColors.surfaceAlt;
  static Color get borderL1 => AppColors.line;
  static Color get borderL2 => AppColors.line;
  static Color get divider => AppColors.line.withValues(alpha: 0.72);
  static Color get dividerStrong => AppColors.line;

  static Color get brand => AppColors.accent;
  static Color get brandContainer => AppColors.accentSoft;
  static Color get brandContainerBorder =>
      AppColors.accent.withValues(alpha: dark ? 0.34 : 0.28);

  static Color get labelPrimary => AppColors.ink;
  static Color get labelSecondary => AppColors.inkSoft;
  static Color get labelTertiary => AppColors.inkSoft;
  static Color get labelPlaceholder => AppColors.inkFaint;
  static Color get labelDimmed => AppColors.inkFaint.withValues(alpha: 0.6);
  static Color get bodyText => AppColors.ink;

  static Color get bubble => dark ? AppColors.surfaceAlt : AppColors.accentSoft;
  static Color get bubbleText => AppColors.ink;
  static Color get inputMajor => AppColors.surface;
  static Color get attachTile => AppColors.surfaceAlt;
  static Color get iconPrimary => AppColors.ink;
  static Color get iconSecondary => AppColors.inkSoft;
  static Color get iconWeak => AppColors.inkFaint;
  static Color get rail => AppColors.line;
  static Color get caveat => AppColors.inkFaint.withValues(alpha: 0.7);
  static Color get menuBg => AppColors.surface;
  static Color get error => AppColors.danger;
  static Color get errorSoft => AppColors.danger.withValues(
        alpha: dark ? 0.16 : 0.10,
      );

  static BoxShadow get inputShadow => Ios27Shadow.soft(dark);
  static BoxShadow get floatShadow => Ios27Shadow.floating(dark);
}

/// 对话页常用间距 / 圆角，全部对齐全站尺寸阶梯。
class DsDims {
  DsDims._();

  static const double pageHorizontal = 20;
  static const double topBarHeight = 48;
  static const double topIconButton = Ios27Sizes.headerAction;
  static const double topIconSize = Ios27Sizes.iconLg;
  static const double inputRadius = Ios27Radii.lg;
  static const double bubbleRadius = Ios27Radii.sm;
  static const double bubbleRightMargin = 16;
  static const double drawerWidth = 300;
  static const double drawerSearchHeight = Ios27Sizes.button;
  static const double drawerRowHeight = Ios27Sizes.button;
  static const double drawerRadius = Ios27Radii.sm;
}

/// 首页问候语（顺序一致）。
const List<String> dsHomeGreetings = <String>[
  '欢迎回来，随时开始吧',
  '你好，有什么我能帮你的吗？',
  '你好，让我们开始聊天吧',
  '嗨！今天想聊些什么？',
  '欢迎回来，想从哪里开始？',
  '你好，我能帮什么忙吗？',
];