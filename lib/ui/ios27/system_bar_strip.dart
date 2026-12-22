import 'package:flutter/material.dart';

import '../../core/theme.dart';

/// 状态栏图标同步器（v1.26.5）。
///
/// 【它现在只干一件事】把「当前页面顶部实际底色是深还是浅」换算成系统状态栏
/// 图标的明暗，下发一次。
///
/// v1.26.3 它还会在状态栏区域**自绘一条黑/白实心条** —— 因为 targetSdk 36
/// 的 edge-to-edge 会忽略 `statusBarColor`，当时想让「亮页黑栏 / 暗页白栏」
/// 真的可见。用户看过后否掉了那条实心条：观感应是 iOS 那种「页面（含顶部
/// 模糊）一直铺到屏幕最顶，只有文字和图标浮在上面」。所以这里不再画任何
/// 像素，`build` 返回空盒子，视觉完全交给页面自己的模糊带：
/// - `PageChrome` 的 `frostBand` 从 y=0 起铺（高 = 状态栏 + 标题 + 34）；
/// - 阅读页顶栏自带一条模糊带（见 `reader_page._topBar`）。
///
/// 订阅两件事：① [pageTopColor]（页面主动上报的「顶部实际底色」，阅读页用
/// 它传当前纸张主题）；② [themeSignal]（全局换肤）。翻转到另一档时才下发，
/// 避免每帧重复调 `SystemChrome`。
class SystemBarStrip extends StatefulWidget {
  const SystemBarStrip({super.key});

  @override
  State<SystemBarStrip> createState() => _SystemBarStripState();
}

class _SystemBarStripState extends State<SystemBarStrip> {
  /// 上次下发的深/浅判定；只在翻转时重新下发系统栏，避免每帧重复。
  bool? _lastDark;

  void _sync(bool darkPage) {
    if (darkPage == _lastDark) return;
    _lastDark = darkPage;
    // 帧后下发：不干扰本帧其它系统栏写入（例如阅读页 build 里的 apply）。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) SystemBars.apply(SystemBars.barFor(darkPage: darkPage));
    });
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    // 不铺任何底色：透明状态栏，图标直接叠在页面的模糊带上。
    return ValueListenableBuilder<Color?>(
      valueListenable: pageTopColor,
      builder: (context, pageColor, _) {
        return ListenableBuilder(
          listenable: themeSignal,
          builder: (context, _) {
            final base = pageColor ?? AppColors.bg;
            _sync(SystemBars.isDarkColor(base));
            return const SizedBox.shrink();
          },
        );
      },
    );
  }
}
