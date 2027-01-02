/// 校园跑组队匹配 APP 同款液态玻璃组件（除 Dock 栏外全站统一）。
///
/// 直接复用 `liquid_glass_widgets` 1.31.0 的真实着色器折射材质：
///   · 底部弹层：四周留 8pt、顶部 32pt 连续曲率超椭圆、随键盘上移；
///   · 提示 / 确认框：34pt 连续曲率、320pt 宽玻璃底板、44pt 胶囊按钮；
///   · 返回键：官方 GlassIconButton（按压挤压 + 拖拽拉伸 + 弹簧回弹）。
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../core/theme.dart';
import '../../core/ios27.dart';

/// 底部浮动的真实液态玻璃面板（与校园跑 `GlassSheetSurface` 完全一致）。
class GlassSheetSurface extends StatelessWidget {
  const GlassSheetSurface({
    super.key,
    required this.child,
    this.maxHeight,
    this.margin = const EdgeInsets.symmetric(horizontal: 8),
  });

  final Widget child;
  final double? maxHeight;
  final EdgeInsets margin;

  // 弹层文字多、面积大：背景模糊在 ios27 基准上提高 1/2（blur 0.6→0.9、
  // frost 8→12），同时略微抬高玻璃底色与雾覆盖，避免底下内容透出影响阅读。
  static final LiquidGlassSettings _sheetLight =
      GlassThemeSettings.ios27Light.applyTo(const LiquidGlassSettings()).copyWith(
            blur: 0.9,
            frost: 12,
            frostOpacity: 0.58,
            glassColor: const Color(0xA6F8F8F8),
          );
  static final LiquidGlassSettings _sheetDark =
      GlassThemeSettings.ios27Dark.applyTo(const LiquidGlassSettings()).copyWith(
            blur: 0.9,
            frost: 12,
            frostOpacity: 0.74,
            glassColor: const Color(0x30FFFFFF),
          );

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final bottom =
        math.max(media.viewInsets.bottom, media.padding.bottom) + 8;
    final height = maxHeight ?? media.size.height * 0.86;
    return Padding(
      padding: margin.copyWith(bottom: bottom),
      child: Align(
        alignment: Alignment.bottomCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: height),
          child: GlassContainer(
            useOwnLayer: true,
            settings: AppColors.isDark ? _sheetDark : _sheetLight,
            shape: const LiquidRoundedSuperellipse(borderRadius: Ios27Radii.xl),
            clipBehavior: Clip.antiAlias,
            child: MediaQuery.removePadding(
              context: context,
              removeBottom: true,
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

/// 真实液态玻璃提示框（替代 CupertinoAlertDialog）。
Future<void> showGlassAlert(
  BuildContext context, {
  required String title,
  String? message,
  Widget? content,
  String actionLabel = '好',
  bool barrierDismissible = true,
}) {
  return GlassDialog.show<void>(
    context: context,
    title: title,
    message: message,
    content: content,
    barrierDismissible: barrierDismissible,
    actions: [
      GlassDialogAction(
        label: actionLabel,
        isPrimary: true,
        onPressed: () =>
            Navigator.of(context, rootNavigator: true).pop(),
      ),
    ],
  );
}

/// 真实液态玻璃二次确认框；确认返回 true，取消返回 false。
Future<bool?> showGlassConfirm(
  BuildContext context, {
  required String title,
  String? message,
  String confirmLabel = '确定',
  String cancelLabel = '取消',
  bool destructive = false,
  bool barrierDismissible = true,
}) {
  return GlassDialog.show<bool>(
    context: context,
    title: title,
    message: message,
    barrierDismissible: barrierDismissible,
    actions: [
      GlassDialogAction(
        label: cancelLabel,
        onPressed: () =>
            Navigator.of(context, rootNavigator: true).pop(false),
      ),
      GlassDialogAction(
        label: confirmLabel,
        isPrimary: !destructive,
        isDestructive: destructive,
        onPressed: () =>
            Navigator.of(context, rootNavigator: true).pop(true),
      ),
    ],
  );
}

/// 全项目统一替换的 `AlertDialog`：保持原构造参数，外观完全走校园跑
/// 的 GlassDialog 规格（34pt 超椭圆玻璃底板 + 44pt 胶囊按钮 + 同一暗色遮罩）。
class GlassAlertDialog extends StatelessWidget {
  const GlassAlertDialog({
    super.key,
    this.title,
    this.titlePadding,
    this.content,
    this.contentPadding,
    this.actions,
    this.actionsPadding,
    this.backgroundColor,
    this.elevation,
    this.shadowColor,
    this.surfaceTintColor,
    this.shape,
    this.insetPadding,
    this.icon,
    this.iconPadding,
    this.scrollable = false,
  });

  final Widget? title;
  final EdgeInsetsGeometry? titlePadding;
  final Widget? content;
  final EdgeInsetsGeometry? contentPadding;
  final List<Widget>? actions;
  final EdgeInsetsGeometry? actionsPadding;
  final Color? backgroundColor;
  final double? elevation;
  final Color? shadowColor;
  final Color? surfaceTintColor;
  final ShapeBorder? shape;
  final EdgeInsetsGeometry? insetPadding;
  final Widget? icon;
  final EdgeInsetsGeometry? iconPadding;
  final bool scrollable;

  @override
  Widget build(BuildContext context) {
    final dark = AppColors.isDark;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.86;
    final actionList = actions ?? const <Widget>[];
    final titlePaddingResolved =
        titlePadding ?? const EdgeInsetsDirectional.fromSTEB(14, 4, 14, 6);
    final contentPaddingResolved =
        contentPadding ?? const EdgeInsetsDirectional.fromSTEB(4, 2, 4, 12);
    final actionsPaddingResolved =
        actionsPadding ?? const EdgeInsets.only(top: 4);

    Widget contentWidget = content ?? const SizedBox.shrink();
    if (scrollable) {
      contentWidget = SingleChildScrollView(child: contentWidget);
    } else {
      contentWidget = SingleChildScrollView(
        padding: EdgeInsets.zero,
        physics: const ClampingScrollPhysics(),
        child: contentWidget,
      );
    }

    final inset = contentPaddingResolved.resolve(Directionality.of(context));
    final border = ShapedInputBorder(
      shape: Ios27Radii.nested(Ios27Radii.alert,
        const EdgeInsets.fromLTRB(16, 18, 16, 16) + inset),
      borderSide: BorderSide.none,
    );
    final body = InputDecorationTheme(
      data: InputDecorationTheme.of(context).copyWith(
        border: border, enabledBorder: border, focusedBorder: border,
      ),
      child: contentWidget,
    );

    return AnimatedPadding(
      duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      padding: EdgeInsets.only(bottom: keyboard),
      child: Center(
        child: Padding(
          padding:
              insetPadding ??
              const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: 320, maxHeight: maxHeight),
            child: GlassContainer(
              useOwnLayer: true,
              shape: const LiquidRoundedSuperellipse(borderRadius: Ios27Radii.alert),
              clipBehavior: Clip.antiAlias,
              child: Material(
                color: Colors.transparent,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 18, 16, 16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (icon != null)
                        Padding(
                          padding:
                              iconPadding ?? const EdgeInsets.only(bottom: 10),
                          child: Center(child: icon),
                        ),
                      if (title != null)
                        Padding(
                          padding: titlePaddingResolved,
                          child: DefaultTextStyle(
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 17,
                              height: 1.3,
                              fontWeight: FontWeight.w600,
                              color: dark
                                  ? const Color(0xFFFFFFFF)
                                  : const Color(0xFF000000),
                            ),
                            child: title!,
                          ),
                        ),
                      if (content != null)
                        Flexible(
                          child: Padding(
                            padding: contentPaddingResolved,
                            child: DefaultTextStyle(
                              style: TextStyle(
                                fontSize: 13,
                                height: 1.45,
                                fontWeight: FontWeight.w400,
                                color: dark
                                    ? const Color(0xFFB3B3B8)
                                    : const Color(0xFF6E6E73),
                              ),
                              child: body,
                            ),
                          ),
                        ),
                      if (actionList.isNotEmpty)
                        Padding(
                          padding: actionsPaddingResolved,
                          child: _GlassDialogActions(actions: actionList),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _GlassDialogActions extends StatelessWidget {
  const _GlassDialogActions({required this.actions});

  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final dark = AppColors.isDark;
    final neutralFill = dark
        ? Colors.white.withValues(alpha: 0.10)
        : Colors.white.withValues(alpha: 0.55);
    final disabledFill = dark
        ? Colors.white.withValues(alpha: 0.05)
        : Colors.white.withValues(alpha: 0.28);
    final textStyle = const TextStyle(
      fontSize: 16,
      fontWeight: FontWeight.w600,
      height: 1.2,
    );
    final base = Theme.of(context);
    final themed = base.copyWith(
      textButtonTheme: TextButtonThemeData(
        style: ButtonStyle(
          minimumSize: WidgetStateProperty.all(const Size.fromHeight(44)),
          padding: WidgetStateProperty.all(
            const EdgeInsets.symmetric(horizontal: 12),
          ),
          shape: WidgetStateProperty.all(const StadiumBorder()),
          backgroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.disabled)
                ? disabledFill
                : neutralFill,
          ),
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) =>
                states.contains(WidgetState.disabled)
                    ? AppColors.inkFaint
                    : AppColors.accent,
          ),
          overlayColor: WidgetStateProperty.all(
            AppColors.accent.withValues(alpha: 0.10),
          ),
          textStyle: WidgetStateProperty.all(textStyle),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: ButtonStyle(
          minimumSize: WidgetStateProperty.all(const Size.fromHeight(44)),
          padding: WidgetStateProperty.all(
            const EdgeInsets.symmetric(horizontal: 12),
          ),
          shape: WidgetStateProperty.all(const StadiumBorder()),
          backgroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.disabled)
                ? (dark
                      ? Colors.white.withValues(alpha: 0.14)
                      : const Color(0x1F000000))
                : AppColors.accent,
          ),
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.disabled)
                ? AppColors.inkFaint
                : Colors.white,
          ),
          overlayColor: WidgetStateProperty.all(
            Colors.white.withValues(alpha: 0.12),
          ),
          textStyle: WidgetStateProperty.all(textStyle),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: ButtonStyle(
          minimumSize: WidgetStateProperty.all(const Size.fromHeight(44)),
          padding: WidgetStateProperty.all(
            const EdgeInsets.symmetric(horizontal: 12),
          ),
          shape: WidgetStateProperty.all(const StadiumBorder()),
          backgroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.disabled)
                ? disabledFill
                : neutralFill,
          ),
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) =>
                states.contains(WidgetState.disabled)
                    ? AppColors.inkFaint
                    : AppColors.accent,
          ),
          side: WidgetStateProperty.all(BorderSide.none),
          textStyle: WidgetStateProperty.all(textStyle),
        ),
      ),
    );

    final children = <Widget>[];
    if (actions.length <= 2) {
      for (var i = 0; i < actions.length; i++) {
        children.add(
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(left: i == 0 ? 0 : 8),
              child: actions[i],
            ),
          ),
        );
      }
      return Theme(
        data: themed,
        child: Row(children: children),
      );
    }
    for (var i = 0; i < actions.length; i++) {
      children.add(
        Padding(
          padding: EdgeInsets.only(top: i == 0 ? 0 : 8),
          child: actions[i],
        ),
      );
    }
    return Theme(
      data: themed,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }
}