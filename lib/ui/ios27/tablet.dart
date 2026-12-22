/// 平板适配的公共积木（v1.26.38）。
///
/// 【为什么要有这个文件】
/// 「平板适配」这件事在用户眼里只有四条判据，但在代码里会散成二十几处：
/// 内容列宽、按钮长度、返回键位置、留白怎么补。每页各写一遍必然走形 ——
/// 实测已经出现过三种返回键位置（25 / 28 / 32 dp）和两处「返回键跑到屏幕
/// 中间」（把整条导航栏塞进了居中的定宽列里）。所以判据收敛到这里：
///
///   · [NavBack]        所有二级页唯一的返回键，位置固定；
///   · [TabletFrame]    定宽居中，**只对平板生效**（手机拿到的还是原样）；
///   · [TabletActionRow]底部操作条：手机上平分整宽，平板上不拉长。
///
/// 三个组件都按 [Layout.isTablet] 判，不按宽度判 —— 手机横屏 844×390 的
/// 短边只有 390，它不该被当成平板去收窄内容。
library;

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../core/layout.dart';
import '../../core/theme.dart';
import 'components.dart' show IosPressable;

/// 二级页统一的返回键：固定点击区（44×44）与图标（20）。
///
/// 【v1.34.134】完全改用「校园跑组队匹配」同款 `liquid_glass_widgets`
/// 官方 `GlassIconButton`：44dp 圆形液态玻璃底座，按下时沿指尖锚点做
/// 0.95 挤压 + 拖拽拉伸（squash & stretch）+ 弹簧回弹 + 触摸点高光，
/// 图标为 Cupertino `chevron_back` 20dp；不再用自写的单轴缩放近似。
///
/// 【位置约定】放在行首、整行左边距 [leading]（6dp）时，图标中心落在
/// 离屏幕左边 28dp、离行顶 22dp 处 —— 这是 iOS 导航栏的通行位置。
///
/// 调用方**不要**再自己加左右 Padding 去挪它：要挪就改 [_leading]，全站
/// 一起挪，这才是「统一」的意思。导航栏本身也不要跟着内容列一起收窄
/// （见 [TabletFrame] 的注释），否则平板上它会跑到屏幕中间。
class NavBack extends StatelessWidget {
  const NavBack({
    super.key,
    this.color,
    this.onTap,
    this.tooltip = '返回',
    this.glass = true,
  });

  /// 图标颜色。默认沿用正文色（浅色主题是近黑，深色是近白）。
  final Color? color;

  /// 不传则 `maybePop`。
  final VoidCallback? onTap;

  final String tooltip;

  /// 是否使用液态玻璃底座。阅读页（小说 / 漫画 / PDF）传 `false`，
  /// 只保留一个透明底的简单箭头，不铺玻璃、不加圆形底板。
  final bool glass;

  /// 点击区边长（正方形）。
  static const double hitSize = 44;

  /// 图标边长（对齐参考 APP 的 `chevron_back` 20dp）。
  static const double iconSize = 20;

  /// 整行左边距：`Row` 的第一个子节点应该让出这么多。
  static const double leading = 6;

  /// 图标中心距屏幕左边的距离（`leading + hitSize/2`），给测试与视觉核对用。
  static const double iconCenterX = leading + hitSize / 2;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final fg = color ?? AppColors.ink;
    return Semantics(
      button: true,
      label: tooltip,
      child: Tooltip(
        message: tooltip,
        child: glass
            ? GlassIconButton(
                icon: Icon(CupertinoIcons.chevron_back, size: iconSize),
                iconSize: iconSize,
                iconColor: fg,
                size: hitSize,
                // 独立悬浮按钮：必须自带玻璃层，才能拿到与校园跑一致的
                // 着色器折射、按压挤压/拉伸与弹簧回弹。
                useOwnLayer: true,
                onPressed: onTap ?? () => Navigator.of(context).maybePop(),
              )
            : IosPressable(
                onTap: onTap ?? () => Navigator.of(context).maybePop(),
                child: SizedBox(
                  width: hitSize,
                  height: hitSize,
                  child: Center(
                    child: Icon(
                      CupertinoIcons.chevron_back,
                      size: iconSize,
                      color: fg,
                    ),
                  ),
                ),
              ),
      ),
    );
  }
}

/// 与 [NavBack] 同一套官方玻璃底座的关闭键（全屏查看器 / WebView 页用）。
class NavClose extends StatelessWidget {
  const NavClose({
    super.key,
    this.color,
    this.onTap,
    this.tooltip = '关闭',
    this.glass = true,
  });

  final Color? color;
  final VoidCallback? onTap;
  final String tooltip;

  /// 同 [NavBack.glass]：阅读页内嵌的看图关闭键也走简单样式。
  final bool glass;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final fg = color ?? AppColors.ink;
    return Semantics(
      button: true,
      label: tooltip,
      child: Tooltip(
        message: tooltip,
        child: glass
            ? GlassIconButton(
                icon: Icon(CupertinoIcons.xmark, size: 18),
                iconSize: 18,
                iconColor: fg,
                size: NavBack.hitSize,
                useOwnLayer: true,
                onPressed: onTap ?? () => Navigator.of(context).maybePop(),
              )
            : IosPressable(
                onTap: onTap ?? () => Navigator.of(context).maybePop(),
                child: SizedBox(
                  width: NavBack.hitSize,
                  height: NavBack.hitSize,
                  child: Center(
                    child: Icon(
                      CupertinoIcons.xmark,
                      size: 18,
                      color: fg,
                    ),
                  ),
                ),
              ),
      ),
    );
  }
}

/// 平板上的定宽居中容器。
///
/// 【为什么手机端返回 child 原样】
/// 用户的原话是「适配的意思是只有识别到设备是平板时才触发适配」。所以这里
/// 不是「宽度小于 [maxWidth] 时什么都不做」，而是**先判设备类型**：折叠屏
/// 展开、小平板（短边 600）开始收窄，手机无论横竖都不动。
///
/// 【导航栏不要套进来】
/// 只裹「内容」。导航栏一起收窄的话，平板上返回键会跟着内容列缩到屏幕中间
/// —— 这正是用户报的「有些返回键跑到中间」的成因。
class TabletFrame extends StatelessWidget {
  const TabletFrame({
    super.key,
    required this.child,
    this.maxWidth = Layout.listMaxWidth,
    this.alignment = Alignment.topCenter,
  });

  final Widget child;

  /// 收窄上限。传 `null` = 明确「不收窄」：给调用点用「先把上限算成可空、
  /// 再直接丢进来」的写法（如找书页的 `contentMaxWidthFor` 手机返回 null），
  /// 省得每处都写 `cap == null ? child : TabletFrame(...)` 的分叉。
  final double? maxWidth;

  final Alignment alignment;

  @override
  Widget build(BuildContext context) {
    if (!Layout.isTablet(context)) return child;
    final maxW = maxWidth;
    if (maxW == null) return child;
    final w = MediaQuery.sizeOf(context).width;
    if (w <= maxW) return child;
    return Align(
      alignment: alignment,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxW),
        child: child,
      ),
    );
  }
}

/// 给「用 ListView 的 body 已经自己写了 padding」的页面用：平板两侧各让多少。
///
/// 和 [TabletFrame] 是一回事，只是这些页面的列表自己带 padding（14 / 16 / 18），
/// 外面再套一层定宽会让「列表 padding + 外层定宽」叠出双重留白，所以直接
/// 把该让的宽度加进列表自己的 padding 里。手机恒返回 0。
double tabletSideInset(
  BuildContext context, {
  double maxWidth = Layout.listMaxWidth,
}) {
  if (!Layout.isTablet(context)) return 0;
  final w = MediaQuery.sizeOf(context).width;
  final spare = w - maxWidth;
  return spare > 0 ? spare / 2 : 0;
}

/// 底部操作条：把「主按钮 + 次按钮」摆得**不被平板拉长**。
///
/// 手机上两个按钮平分整宽是对的（拇指横向可达范围就是整屏）。平板上平分
/// 就变成两条 500dp 的长条 —— 用户原话「不要出现特别长的按钮」。所以：
///   · 手机 / 折叠屏闭合：每颗 `Expanded`，保持原来的满宽观感；
///   · 平板：每颗固定宽度（受 [maxButtonWidth] 限制），整行居中。
///
/// 单颗按钮时同理：手机上满宽，平板上定宽居中（比如「开始阅读」）。
class TabletActionRow extends StatelessWidget {
  const TabletActionRow({
    super.key,
    required this.children,
    this.spacing = 10,
    this.maxButtonWidth = 240,
  });

  final List<Widget> children;
  final double spacing;

  /// 平板上单颗按钮的宽度上限。
  ///
  /// 240 是从「开始阅读」四个字 + 图标 + 左右 20 内边距 倒推的：再窄字会挤，
  /// 再宽按钮就开始像一条横幅。两颗并排 240 + 10 + 240 = 490，
  /// 在小平板（600）上还能居中留出边距。
  final double maxButtonWidth;

  @override
  Widget build(BuildContext context) {
    if (children.isEmpty) return const SizedBox.shrink();
    if (!Layout.isTablet(context)) {
      return Row(
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0) SizedBox(width: spacing),
            Expanded(child: children[i]),
          ],
        ],
      );
    }
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (var i = 0; i < children.length; i++) ...[
          if (i > 0) SizedBox(width: spacing),
          SizedBox(width: _widthFor(context), child: children[i]),
        ],
      ],
    );
  }

  /// 平板上的单颗宽度：内容区宽 / 颗数 − 间距，但不超过 [maxButtonWidth]。
  ///
  /// 小平板（短边 600，内容 560）两颗时算出 275 → 封到 240；
  /// 只有一颗时也是 240，不会变成一条横贯的巨按钮。
  double _widthFor(BuildContext context) {
    final w = MediaQuery.sizeOf(context).width;
    final per = (w - spacing * (children.length - 1)) / children.length;
    return per < maxButtonWidth ? per : maxButtonWidth;
  }
}
