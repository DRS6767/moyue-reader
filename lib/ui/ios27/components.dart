/// iOS 27 组件层：轻薄材质、连续曲率、系统分组列表、可中断弹簧反馈。
///
/// 全部用 Flutter 现有组件实现（Material / Cupertino 图标字体 / BackdropFilter），
/// 不引入任何 iOS 私有控件，也不改业务状态与路由，只负责「长什么样 / 怎么动」。
library;

import 'dart:ui' show ColorFilter, ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show GlassIconButton;

import '../../core/haptics.dart';
import '../../core/ios27.dart';
import '../../core/theme.dart';
import '../glass/glass_kit.dart' show GlassSheetSurface;
import '../glass/glass_surface.dart';
import '../glass/lens.dart';
import '../motion/rolling_number.dart';
import '../motion/stagger.dart';
import 'icons.dart';

/// 液态玻璃背景提饱和矩阵（s≈1.35），透过玻璃的背景更鲜活但不刺眼。
/// 对角为主、交叉项补足亮度守恒，alpha 行保持单位。
const List<double> _kSaturateMatrix = <double>[
  1.24,
  -0.12,
  -0.12,
  0.0,
  0.0,
  -0.12,
  1.24,
  -0.12,
  0.0,
  0.0,
  -0.12,
  -0.12,
  1.24,
  0.0,
  0.0,
  0.0,
  0.0,
  0.0,
  1.0,
  0.0,
];

/// 按压反馈：pointer-down 立刻响应，弹簧带当前速度可随时重定向。
///
/// 对齐 apple-design skill 的 §1 / §3 / §4：反馈在按下那一帧发生，
/// 松手与中途反向都用同一条临界阻尼弹簧从「屏幕上的当前值」接着跑，
/// 不做固定时长的 CSS 式 transition，也不锁输入。
class IosPressable extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final double pressedScale;

  /// 点按时的触感档位（轻 / 中 / 重）。
  ///
  /// null（默认）= 纯视觉按压，不震动：普通列表项、封面格这些高频区域
  /// 不打扰用户；主按钮传 [HapticLevel.medium]，次级按钮 / 胶囊传
  /// [HapticLevel.light]。长按（[onLongPress]）固定走重档（见 `_fireLongPress`）。
  final HapticLevel? haptic;

  const IosPressable({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.pressedScale = 0.97,
    this.haptic,
  });

  @override
  State<IosPressable> createState() => _IosPressableState();
}

class _IosPressableState extends State<IosPressable>
    with SingleTickerProviderStateMixin {
  /// **按下才建**的弹簧控制器（v1.24.5）。
  ///
  /// [AnimationController] 在构造时就会走 `vsync.createTicker(_tick)`，也就是
  /// **无条件建一个 [Ticker]**（`SingleTickerProviderStateMixin`）。而 [Pressable]
  /// 全应用用了 122 处，书架每一格都包一层：一屏 20+ 格，滚动时格子被回收、
  /// 新格子 `initState` —— 每格都要白建一个控制器 + Ticker、滚走再白销毁。
  /// 用户真正按下的格子永远是极少数，所以改成第一次真的触到按下才建；
  /// 没按下时 build 连 `AnimatedBuilder` 都不挂（少一层 widget + 一个监听）。
  AnimationController? _scale;

  AnimationController _ensure() {
    final old = _scale;
    if (old != null) return old;
    return _scale = AnimationController.unbounded(vsync: this, value: 1.0);
  }

  void _to(double target) {
    final c = _scale;
    if (c == null) {
      // 还没按过：松手 / 取消（target == 1.0）时无事可做，不建控制器。
      if (target == 1.0) return;
      final created = _ensure();
      // 让下一次 build 把 `AnimatedBuilder` 挂上，再从 1.0 弹到按下值。
      setState(() {});
      created.animateWith(
        SpringSimulation(
          Ios27Motion.spring,
          created.value,
          target,
          created.velocity,
        ),
      );
      return;
    }
    if (!c.isAnimating && c.value == target) return;
    c.animateWith(
      SpringSimulation(Ios27Motion.spring, c.value, target, c.velocity),
    );
  }

  @override
  void dispose() {
    _scale?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final active = widget.onTap != null || widget.onLongPress != null;
    final scale = _scale;

    // 触感只在动作真正发生时给一次（与按压弹簧同帧）：
    //   · 点按 → 调用方指定的档位（主按钮中档 / 次级轻档）；
    //   · 长按 → 固定重档（长按菜单 / 进入编辑是「明确确认」的语义）。
    void fireTap() {
      final h = widget.haptic;
      if (h != null) AppHaptics.play(h);
      widget.onTap?.call();
    }

    void fireLongPress() {
      AppHaptics.longPress();
      widget.onLongPress?.call();
    }

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: active ? (_) => _to(widget.pressedScale) : null,
      onTapUp: active ? (_) => _to(1.0) : null,
      onTapCancel: active ? () => _to(1.0) : null,
      onLongPress: widget.onLongPress == null ? null : fireLongPress,
      onTap: widget.onTap == null ? null : fireTap,
      // 没按过就直出 child，不挂 AnimatedBuilder。
      child: scale == null
          ? widget.child
          : AnimatedBuilder(
              animation: scale,
              builder: (_, child) => Transform.scale(
                scale: scale.value.clamp(0.90, 1.04),
                child: child,
              ),
              child: widget.child,
            ),
    );
  }
}

/// 轻薄半透明材质：不是厚重毛玻璃。
///
/// 70~78% 不透明度 + 14~22px 模糊 + 顶部一点环境反光，配极软系统阴影；
/// 暗色遮罩由调用方（sheet / dialog）单独给，层级靠透明度与间距建立。
class IosGlass extends StatelessWidget {
  final Widget child;
  final double radius;
  final bool strong;
  final EdgeInsetsGeometry padding;
  final Color? tint;

  /// 贴边的系统栏不需要抬起感；浮层（悬浮条 / 脱离跟页胶囊）才带极软阴影。
  final bool elevated;

  /// 贴边标签栏不用 backdrop blur（避免软 GPU 上边缘出现暗色光晕）；
  /// 弹窗 / sheet / 悬浮条仍用轻微模糊。
  final bool blur;

  /// 圆形玻璃（顶部动作钮、搜索球）。默认 squircle。
  final bool circle;

  /// 胶囊玻璃（底部导航条、胶囊动作钮）。
  final bool pill;

  const IosGlass({
    super.key,
    required this.child,
    this.radius = Ios27Radii.lg,
    this.strong = false,
    this.padding = EdgeInsets.zero,
    this.tint,
    this.elevated = true,
    this.blur = true,
    this.circle = false,
    this.pill = false,
  });

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final dark = AppColors.isDark;
    final shape = circle
        ? const CircleBorder()
        : (pill ? const StadiumBorder() : Ios27Radii.shape(radius));
    // 在 Shell 内走真折射：从共享背景快照采样，不用 BackdropFilter 叠层。
    if (GlassScope.backdropOf(context) != null) {
      return GlassSurface(
        radius: radius,
        pathBuilder: (size) => shape.getOuterPath(Offset.zero & size),
        effects: <GlassEffect>[
          const GlassVibrancy(),
          GlassBlur(strong ? 8 : 5),
        ],
        refractionHeight: strong ? 12 : 8,
        refractionAmount: strong ? 12 : 8,
        surfaceColor:
            tint ?? (dark ? const Color(0x00000000) : const Color(0x33FFFFFF)),
        fallbackColor: dark ? Ios27Colors.glassDark : Ios27Colors.glassLight,
        highlight: GlassHighlight(
          color: Colors.white.withValues(alpha: dark ? 0.17 : 0.64),
          width: 0.5,
        ),
        innerShadow: const GlassInnerShadow(
          radius: 5,
          offset: Offset(0, 8),
          alpha: 0.25,
        ),
        shadowColor: elevated ? Colors.black.withValues(alpha: 0.04) : null,
        shadowBlur: 8,
        shadowOffset: const Offset(0, 8),
        child: Padding(padding: padding, child: child),
      );
    }

    final sigma = strong ? 8.0 : 5.0;
    // v1.24.6：不再随滚动 / 切后台去掉实时模糊 —— 那会让组件后面突然变成
    // 一片平涂色，观感割裂。模糊在所有状态下都保留。
    final wantBlur = blur;
    // iOS 26 Liquid Glass：迎光侧一条极细高光边 + 背光侧冷色反光，
    // 让半透明材质有"玻璃厚度"而不是一片平涂色。外层已 ClipPath 成
    // squircle，这里用普通渐变铺满即可，不必再做一次形状裁剪。
    final rim = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            dark ? Ios27Colors.specularDark : Ios27Colors.specularLight,
            const Color(0x00000000),
            Color.lerp(
              const Color(0x00000000),
              dark ? Ios27Colors.causticDark : Ios27Colors.causticLight,
              0.35,
            )!,
          ],
          stops: const [0.0, 0.45, 1.0],
        ),
      ),
    );
    final inner = DecoratedBox(
      decoration: ShapeDecoration(
        shape: shape,
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: const [0.0, 0.32],
          colors: [
            dark ? Ios27Colors.glossDark : Ios27Colors.glossLight,
            const Color(0x00000000),
          ],
        ),
      ),
      child: Padding(padding: padding, child: child),
    );
    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: shape,
        color: tint ?? (dark ? Ios27Colors.glassDark : Ios27Colors.glassLight),
        shadows: elevated ? Ios27Shadow.forOverlay(dark) : null,
      ),
      child: ClipPath(
        clipper: ShapeBorderClipper(shape: shape),
        child: Stack(
          children: [
            if (wantBlur)
              Positioned.fill(
                child: BackdropFilter(
                  // Liquid Glass：模糊 + 轻微提饱和，透过的背景更鲜活但不刺眼。
                  filter: ImageFilter.compose(
                    outer: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
                    inner: ColorFilter.matrix(_kSaturateMatrix),
                  ),
                  child: const SizedBox.expand(),
                ),
              ),
            // 高光边在内、模糊之上：不随背景模糊被洗掉。
            Positioned.fill(child: rim),
            inner,
          ],
        ),
      ),
    );
  }
}

/// 贴在系统背景上的轻薄卡片：连续曲率、无描边、极软阴影。
class IosSurface extends StatelessWidget {
  final Widget child;
  final double radius;
  final Color? color;
  final EdgeInsetsGeometry padding;
  final bool floating;

  const IosSurface({
    super.key,
    required this.child,
    this.radius = Ios27Radii.lg,
    this.color,
    this.padding = EdgeInsets.zero,
    this.floating = false,
  });

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final shape = Ios27Radii.shape(radius);
    final dark = AppColors.isDark;
    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: shape,
        color:
            color ?? (dark ? Ios27Colors.dark['surface'] : AppColors.surface),
        shadows: floating
            ? Ios27Shadow.forOverlay(dark)
            : Ios27Shadow.forSurface(dark),
      ),
      child: ClipPath(
        clipper: ShapeBorderClipper(shape: shape),
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}

/// 系统设置页的分组标题（小、淡、正字距）。
class IosSectionHeader extends StatelessWidget {
  final String text;
  final String? footer;

  /// 标题右侧的小字标签（v1.26.35），如「实验性」。
  final String? badge;

  const IosSectionHeader(this.text, {super.key, this.footer, this.badge});

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 16, 0, 9),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Flexible(
                child: Text(
                  text,
                  style: Ios27Type.section.copyWith(
                    fontSize: 20,
                    color: AppColors.inkSoft,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.45,
                  ),
                ),
              ),
              if (badge != null) ...[
                const SizedBox(width: 8),
                _SectionBadge(badge!),
              ],
            ],
          ),
          if (footer != null) ...[
            const SizedBox(height: 4),
            Text(footer!, style: T.caption),
          ],
        ],
      ),
    );
  }
}

/// 分组标题旁的小标签：低饱和药丸 + 淡字，只做「这是实验功能」的提示，
/// 不用 accent 抢走标题的视觉位。
class _SectionBadge extends StatelessWidget {
  final String text;
  const _SectionBadge(this.text);

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: ShapeDecoration(
        color: AppColors.surfaceAlt,
        shape: Ios27Radii.shape(Ios27Radii.pill),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11,
          height: 1.35,
          fontWeight: FontWeight.w500,
          color: AppColors.inkFaint,
          letterSpacing: 0.2,
        ),
      ),
    );
  }
}

/// 分组内 0.5px 内缩细线：只分隔同一组的单元格，不做装饰性边框。
class IosGroupSeparator extends StatelessWidget {
  const IosGroupSeparator({super.key});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(left: 58),
    child: Container(height: 0.5, color: AppColors.line),
  );
}

/// 图标容器：统一 squircle 比例与低饱和底色，细线图标居中。
class IosIconTile extends StatelessWidget {
  final IconData icon;
  final Color? tint;
  final double boxSize;
  final double iconSize;

  const IosIconTile(
    this.icon, {
    super.key,
    this.tint,
    this.boxSize = 36,
    this.iconSize = 19,
  });

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final dark = AppColors.isDark;
    return Container(
      width: boxSize,
      height: boxSize,
      alignment: Alignment.center,
      decoration: ShapeDecoration(
        // 图标方块：比 App 图标更方一点，11pt 圆角与 RiseDiary 对齐。
        shape: Ios27Radii.shape(11),
        color:
            tint ??
            (dark ? Ios27Colors.iconTintDark : Ios27Colors.iconTintLight),
      ),
      child: IosIcon(icon, size: iconSize, color: AppColors.accent),
    );
  }
}

/// 系统设置单元格：左侧图标容器、标题/副标题、右侧值或开关、尾部 chevron。
class IosCell extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? subtitle;
  final String? value;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool showChevron;

  const IosCell({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.value,
    this.trailing,
    this.onTap,
    this.showChevron = true,
  });

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return IosPressable(
      onTap: onTap,
      pressedScale: 0.985,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
        child: LayoutBuilder(
          builder: (context, box) {
            // 右侧文案最多占半行，超出截断。
            //
            // 【为什么必须给死上限】它决定了这一行还剩多少空间给标题
            // （标题是 `Expanded`，会把剩下的全吃掉）。只要右侧文案不是
            // flex 子节点，剩下的空白就必然落在标题里，尾部的箭头便贴着
            // 右边同一条竖线 —— 这正是「上下所有选项的箭头对齐」的做法。
            // 以前右侧用的是 `Flexible`（FlexFit.loose）：它同样分到半个
            // 槽位，但只用到文字那么宽，**槽位里剩下的空白留在了文案和箭头
            // 之间**，于是每个选项的箭头都停在自己文案的屁股后面，一屏里
            // 七上八下，看着很乱。
            final maxValue = box.maxWidth.isFinite
                ? box.maxWidth * 0.52
                : 240.0;
            return Row(
              children: [
                IosIconTile(icon, boxSize: 28, iconSize: 17),
                const SizedBox(width: Ios27Spacing.cell),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: Ios27Type.headline),
                      if (subtitle != null) ...[
                        const SizedBox(height: 3),
                        Text(subtitle!, style: T.caption),
                      ],
                    ],
                  ),
                ),
                if (value != null) ...[
                  const SizedBox(width: 10),
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: maxValue),
                    // 【v1.32.0】右侧值走 [RollingText]：值里只有一个数字段时
                    // （「3」「128 章」「8.4 MB」）数值变化会逐位滚一下；
                    // 含多个数字段（「12 / 1198 启用」「1.31.4」）原样返回 Text。
                    // 静止态渲染的就是 `Text(value!)` 本身，排版与原来一致。
                    child: RollingText(
                      value!,
                      style: T.caption,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.right,
                    ),
                  ),
                ],
                if (trailing != null) ...[const SizedBox(width: 8), trailing!],
                if (showChevron && onTap != null) ...[
                  const SizedBox(width: 6),
                  Icon(
                    IosIcons.chevron_right_rounded,
                    size: 17,
                    color: AppColors.inkFaint,
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

/// 分组列表：低密度留白 + 一整块连续曲率卡片。
class IosGroup extends StatelessWidget {
  final String? header;
  final String? footer;

  /// 标题旁的小标签（v1.26.35）。
  final String? headerBadge;
  final List<Widget> children;

  /// 【v1.32.0】错峰入场的序号（整组作为一个单位淡入 + 上移）。
  ///
  /// 传 null（默认）= 不参与错峰，行为与之前完全一致。页面按分组顺序传
  /// 0,1,2… 即可得到「一组一组依次落位」的入场。组内单元格不再单独错峰：
  /// 设置页一屏十几行再各自错峰会变成瀑布，HIG 说动效要引导注意力，
  /// 引导的是「先看哪一组」，不是「先看哪一行」。
  final int? staggerIndex;

  /// 错峰分组名。同一个页面里「换一批内容要重新入场」时换一个名字
  /// （如平板右栏按选中的分类换组），否则同位置只会播一次。
  final String staggerGroup;

  const IosGroup({
    super.key,
    this.header,
    this.footer,
    this.headerBadge,
    this.staggerIndex,
    this.staggerGroup = 'ios-group',
    required this.children,
  });

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final group = Padding(
      padding: const EdgeInsets.symmetric(horizontal: Ios27Spacing.gutter),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (header != null)
            IosSectionHeader(header!, footer: footer, badge: headerBadge),
          IosSurface(
            radius: Ios27Radii.lg,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < children.length; i++) ...[
                  if (i > 0) const IosGroupSeparator(),
                  children[i],
                ],
              ],
            ),
          ),
          if (footer != null && header == null) ...[
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(footer!, style: T.caption),
            ),
          ],
        ],
      ),
    );
    final index = staggerIndex;
    if (index == null) return group;
    return StaggerItem(index: index, group: staggerGroup, child: group);
  }
}

/// 低饱和胶囊（分类筛选 / 轻量标签 / 次要按钮）。
class IosPill extends StatelessWidget {
  final String label;
  final IconData? icon;
  final int? count;
  final bool active;
  final VoidCallback? onTap;

  const IosPill({
    super.key,
    required this.label,
    this.icon,
    this.count,
    this.active = false,
    this.onTap,
  });

  /// 固定顶栏和横向筛选条共享同一高度，系统大字号时为文字让出空间。
  static double countedHeightOf(BuildContext context) {
    final style = Ios27Type.caption;
    final text = MediaQuery.textScalerOf(context).scale(style.fontSize!);
    final height = text * style.height! + Ios27Spacing.tight * 2;
    return height > Ios27Sizes.touchTarget ? height : Ios27Sizes.touchTarget;
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    // 分类条/排序入口用实色胶囊：选中是纯 accent，未选中是 surface + 细边，
    // 不再走 IosGlass 的折射、内阴影和高光（那层会让胶囊看起来像一颗厚玻璃）。
    final shape = StadiumBorder(
      side: active
          ? BorderSide.none
          : BorderSide(
              color: AppColors.line.withValues(alpha: 0.55),
              width: 0.5,
            ),
    );
    final child = Container(
      height: count == null
          ? Ios27Sizes.capsule
          : countedHeightOf(context) - Ios27Spacing.tight,
      padding: EdgeInsets.symmetric(horizontal: count == null ? 15 : 12),
      decoration: ShapeDecoration(
        color: active ? AppColors.accent : AppColors.surface,
        shape: shape,
        shadows: active
            ? [
                BoxShadow(
                  color: AppColors.accent.withValues(alpha: 0.18),
                  blurRadius: 10,
                  offset: const Offset(0, 4),
                ),
              ]
            : Ios27Shadow.forSurface(AppColors.isDark),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(
              icon,
              size: 15,
              color: active ? Colors.white : AppColors.inkSoft,
            ),
            const SizedBox(width: 6),
          ],
          if (count == null)
            Text(
              label,
              style: Ios27Type.label.copyWith(
                fontSize: 13,
                fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                color: active ? Colors.white : AppColors.inkSoft,
              ),
            )
          else ...[
            Text(
              label,
              style: Ios27Type.caption.copyWith(
                fontWeight: FontWeight.w600,
                color: active ? Colors.white : AppColors.inkSoft,
              ),
            ),
            const SizedBox(width: Ios27Spacing.unit),
            RollingNumber(
              value: count!,
              style: T.caption.copyWith(
                color: active ? Colors.white : AppColors.inkSoft,
              ),
            ),
          ],
        ],
      ),
    );
    if (onTap == null) return child;
    return IosPressable(
      onTap: onTap,
      pressedScale: 0.95,
      haptic: HapticLevel.light,
      child: count == null
          ? child
          : Semantics(
              button: true,
              selected: active,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  vertical: Ios27Spacing.unit,
                ),
                child: child,
              ),
            ),
    );
  }
}

/// 系统级轻触觉：只在"因果明确"的节点触发（切换标签 / 确认动作），
/// 与 apple-design skill §13 的 causality + utility 对齐。
///
/// v1.34 起统一委托给 [AppHaptics]（`core/haptics.dart`）：全应用只剩一个
/// 触感出口，总开关、节流、分类波形都在那里。保留这个类名是为了不破坏
/// 既有调用点。
class IosHaptics {
  const IosHaptics._();

  /// 分段/标签切换：selection 分类双点。
  static void selection() => AppHaptics.selection();

  /// 确认类动作（加入书架 / 提交）：confirm 分类上行三拍。
  static void confirm() => AppHaptics.confirm();

  /// 轻 / 中 / 重三档直通（新代码直接用 [AppHaptics] 也可以）。
  static void light() => AppHaptics.light();
  static void medium() => AppHaptics.medium();
  static void heavy() => AppHaptics.heavy();
}

/// Material 3 Expressive / iOS 26 分段控件：选中态是一枚"流动"的胶囊，
/// 用略欠阻尼弹簧从当前屏幕位置滑向新位置，手势切换时带一点回弹惯性。
///
/// [groupValue] 变化即可，调用方不需要自己管理动画控制器；
/// [items] 每项给标签和可选图标，等宽平铺。整体套在 [IosSurface] 里使用。
class IosSegmented<T> extends StatefulWidget {
  final List<T> values;
  final T groupValue;
  final String Function(T) label;
  final IconData? Function(T)? icon;
  final ValueChanged<T> onChanged;

  const IosSegmented({
    super.key,
    required this.values,
    required this.groupValue,
    required this.label,
    this.icon,
    required this.onChanged,
  });

  @override
  State<IosSegmented<T>> createState() => _IosSegmentedState<T>();
}

class _IosSegmentedState<T> extends State<IosSegmented<T>>
    with SingleTickerProviderStateMixin {
  late final AnimationController _slide = AnimationController.unbounded(
    vsync: this,
    value: _index.toDouble(),
  );

  int get _index {
    final i = widget.values.indexOf(widget.groupValue);
    return i < 0 ? 0 : i;
  }

  @override
  void didUpdateWidget(covariant IosSegmented<T> old) {
    super.didUpdateWidget(old);
    final target = _index.toDouble();
    if (_slide.value != target) {
      _slide.animateWith(
        SpringSimulation(
          Ios27Motion.expressiveSpring,
          _slide.value,
          target,
          _slide.velocity,
        ),
      );
    }
  }

  @override
  void dispose() {
    _slide.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final count = widget.values.length;
    if (count == 0) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, box) {
        final slot = box.maxWidth / count;
        final innerPad = 2.0;
        return SizedBox(
          height: Ios27Sizes.segmented,
          child: Stack(
            children: [
              Positioned.fill(
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    shape: Ios27Radii.shape(Ios27Radii.pill),
                    color: AppColors.surfaceAlt,
                  ),
                ),
              ),
              // 流动指示胶囊：位置来自弹簧当前值，可随时打断反向。
              // 实色胶囊（v51 的观感）。之前换成玻璃后小尺寸 + 大圆角
              // 会露出直角边，看起来像一块方的色块。
              Positioned.fill(
                child: IgnorePointer(
                  child: AnimatedBuilder(
                    animation: _slide,
                    builder: (_, __) => Stack(
                      children: [
                        Positioned(
                          left:
                              innerPad +
                              _slide.value.clamp(0, count - 1) * slot,
                          top: innerPad,
                          bottom: innerPad,
                          width: slot - innerPad * 2,
                          child: DecoratedBox(
                            decoration: ShapeDecoration(
                              shape: Ios27Radii.shape(Ios27Radii.pill),
                              color: AppColors.surface,
                              shadows: Ios27Shadow.forSurface(AppColors.isDark),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              // 每个 option 占一格，命中区整格可点。
              for (var i = 0; i < count; i++)
                Positioned(
                  left: i * slot,
                  width: slot,
                  top: 0,
                  bottom: 0,
                  child: IosPressable(
                    onTap: () {
                      if (widget.values[i] == widget.groupValue) return;
                      IosHaptics.selection();
                      widget.onChanged(widget.values[i]);
                    },
                    pressedScale: 0.96,
                    child: Center(
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (widget.icon != null &&
                              widget.icon!(widget.values[i]) != null) ...[
                            IosIcon(
                              widget.icon!(widget.values[i])!,
                              size: 15,
                              color: i == _index
                                  ? AppColors.ink
                                  : AppColors.inkSoft,
                            ),
                            const SizedBox(width: 5),
                          ],
                          Text(
                            widget.label(widget.values[i]),
                            style: Ios27Type.label.copyWith(
                              fontSize: 13,
                              color: i == _index
                                  ? AppColors.ink
                                  : AppColors.inkSoft,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

/// Glasmio 顶部圆形动作钮（44dp，IconButtonSize）。
///
/// 统一用「校园跑组队匹配」同款官方 `GlassIconButton`：与 [NavBack] 退出键
/// 完全一致的液态玻璃底座，带按压挤压/拖拽拉伸/弹簧回弹与触摸点高光；
/// 只保留原图标，不再使用随明暗主题变白/变黑的实色圆片。
class GlasmioHeaderAction extends StatelessWidget {
  final IconData icon;
  final VoidCallback? onTap;
  final String? semanticLabel;
  final double size;
  final Color? iconColor;

  const GlasmioHeaderAction({
    super.key,
    required this.icon,
    this.onTap,
    this.semanticLabel,
    this.size = Ios27Sizes.headerAction,
    this.iconColor,
  });

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    // 与退出键 [NavBack] 保持同一档 44dp，传入更小的 size 也不缩小，
    // 避免顶部动作钮比返回键小一圈、玻璃高光显得局促。
    final hit = size < Ios27Sizes.headerAction ? Ios27Sizes.headerAction : size;
    final button = GlassIconButton(
      icon: Icon(icon, size: Ios27Sizes.iconLg),
      iconSize: Ios27Sizes.iconLg,
      iconColor: iconColor ?? AppColors.ink,
      size: hit,
      useOwnLayer: true,
      onPressed: onTap ?? () {},
    );
    return Semantics(
      button: true,
      label: semanticLabel,
      child: semanticLabel == null
          ? button
          : Tooltip(message: semanticLabel!, child: button),
    );
  }
}

/// Glasmio 34dp 胶囊动作钮（顶部“文献库”这类次级动作）。
///
/// 与圆形动作钮一样去玻璃化，只保留实色 surface 与极轻投影。
class GlasmioCapsuleAction extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onTap;

  const GlasmioCapsuleAction({
    super.key,
    required this.label,
    this.icon,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return IosPressable(
      onTap: onTap,
      pressedScale: 0.94,
      haptic: HapticLevel.light,
      child: Container(
        height: Ios27Sizes.capsule,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: ShapeDecoration(
          color: AppColors.surface,
          shape: Ios27Radii.shape(17),
          shadows: Ios27Shadow.forSurface(AppColors.isDark),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 15, color: AppColors.inkSoft),
              const SizedBox(width: 5),
            ],
            Text(
              label,
              style: Ios27Type.label.copyWith(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: AppColors.inkSoft,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Glasmio 48dp 搜索控件：静息是系统灰胶囊，聚焦后渐变成导航玻璃。
class GlasmioSearchBar extends StatefulWidget {
  final TextEditingController controller;
  final FocusNode? focusNode;
  final String hintText;
  final ValueChanged<String>? onSubmit;
  final VoidCallback? onClear;

  const GlasmioSearchBar({
    super.key,
    required this.controller,
    this.focusNode,
    required this.hintText,
    this.onSubmit,
    this.onClear,
  });

  @override
  State<GlasmioSearchBar> createState() => _GlasmioSearchBarState();
}

class _GlasmioSearchBarState extends State<GlasmioSearchBar> {
  late final FocusNode _focus = widget.focusNode ?? FocusNode();
  late final bool _ownsFocus = widget.focusNode == null;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocus);
    widget.controller.addListener(_onText);
  }

  void _onFocus() => setState(() {});

  void _onText() => setState(() {});

  @override
  void dispose() {
    _focus.removeListener(_onFocus);
    widget.controller.removeListener(_onText);
    if (_ownsFocus) _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final active = _focus.hasFocus;
    final hasText = widget.controller.text.isNotEmpty;
    return SizedBox(
      height: Ios27Sizes.searchBar,
      child: Stack(
        children: [
          Positioned.fill(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 260),
              curve: Curves.fastOutSlowIn,
              decoration: ShapeDecoration(
                shape: Ios27Radii.shape(Ios27Radii.pill),
                // 顶部搜索框也不再叠玻璃/折射；聚焦时换成实色 surface。
                color: active ? AppColors.surface : AppColors.surfaceAlt,
              ),
            ),
          ),
          Positioned.fill(
            child: Padding(
              padding: const EdgeInsets.only(left: 11, right: 8),
              child: Row(
                children: [
                  Icon(IosIcons.search_rounded, size: 22, color: AppColors.ink),
                  const SizedBox(width: 6),
                  Expanded(
                    child: TextField(
                      controller: widget.controller,
                      focusNode: _focus,
                      textInputAction: TextInputAction.search,
                      onSubmitted: widget.onSubmit,
                      style: Ios27Type.body.copyWith(
                        fontSize: 17,
                        fontWeight: FontWeight.w500,
                        color: AppColors.ink,
                      ),
                      cursorColor: AppColors.accent,
                      decoration: InputDecoration(
                        isDense: true,
                        border: InputBorder.none,
                        hintText: widget.hintText,
                        hintStyle: Ios27Type.body.copyWith(
                          fontSize: 17,
                          fontWeight: FontWeight.w400,
                          color: AppColors.inkFaint,
                        ),
                      ),
                    ),
                  ),
                  if (hasText)
                    IosPressable(
                      onTap: () {
                        widget.controller.clear();
                        widget.onClear?.call();
                      },
                      pressedScale: 0.9,
                      child: Padding(
                        padding: const EdgeInsets.all(6),
                        child: Icon(
                          IosIcons.close_rounded,
                          size: 19,
                          color: AppColors.inkFaint,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 底部 sheet 的抓手：纯视觉。
///
/// 这个 30dp 条在真机上**收不到指针事件**（同一个 sheet 里的按钮点击正常，
/// 单测里也能命中），Listener / GestureDetector 换了三版都一样。
/// 所以下拉改成由 [showIosSheet] 在整张 sheet 上接管：手指落在玻璃上任何
/// 位置都能往下拖，比只能拖那根 4.5dp 的小条更好用。
class IosGrabber extends StatelessWidget {
  const IosGrabber({super.key});

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return SizedBox(
      height: 30,
      child: Center(
        child: Container(
          width: 44,
          height: 4.5,
          decoration: ShapeDecoration(
            shape: Ios27Radii.shape(Ios27Radii.pill),
            color: AppColors.inkFaint.withValues(alpha: 0.42),
          ),
        ),
      ),
    );
  }
}

/// 校园跑同款底部 sheet：真实液态玻璃容器 + 8pt 四周留白 + 32pt 超椭圆圆角。
///
/// 全面移植自「校园跑组队匹配」APP 的 `GlassSheetSurface`：
///   · 容器材质交给 `liquid_glass_widgets` 的 `GlassContainer`（真实折射/高光）；
///   · 圆角固定 32pt `LiquidRoundedSuperellipse`，左右与底部各留 8pt；
///   · 底部自动避让键盘与系统手势条（`max(viewInsets, padding) + 8`）；
///   · 最大高度 86% 屏高，内容超出内部滚动。
/// 下拉关闭由 [_SheetDrag] 在整张 sheet 上接管；外面 modal 的 `enableDrag`
/// 仍然关着，免得一次下拉触发两条关闭路径、把底下页面一起 pop 掉。
/// [tint] 参数保留只为兼容旧调用点（玻璃材质由主题统一决定）。
Future<R?> showIosSheet<R>(
  BuildContext context,
  Widget child, {
  bool draggable = true,
  Color? tint,
}) {
  return showModalBottomSheet<R>(
    context: context,
    backgroundColor: Colors.transparent,
    barrierColor: AppColors.isDark
        ? const Color(0x77000000)
        : const Color(0x35000000),
    isScrollControlled: true,
    useSafeArea: false,
    enableDrag: false,
    builder: (sheetContext) {
      return _SheetDrag(
        enabled: draggable,
        child: GlassSheetSurface(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const IosGrabber(),
              const SizedBox(height: 4),
              Flexible(child: child),
            ],
          ),
        ),
      );
    },
  );
}

/// 整张 sheet 的下拉关闭：往下拖 60dp、或快速下甩就 pop，松手没到量就回弹。
///
/// 用 [ValueNotifier] 只驱动 `Transform`，拖的时候不重建 sheet 子树
/// （里面可能是几十个 chip，逐帧重建会抖）。
class _SheetDrag extends StatefulWidget {
  final bool enabled;
  final Widget child;

  const _SheetDrag({required this.enabled, required this.child});

  @override
  State<_SheetDrag> createState() => _SheetDragState();
}

class _SheetDragState extends State<_SheetDrag> {
  final ValueNotifier<double> _dy = ValueNotifier<double>(0);

  @override
  void dispose() {
    _dy.dispose();
    super.dispose();
  }

  void _end(DragEndDetails d) {
    final v = d.primaryVelocity ?? 0;
    final close = _dy.value > 60 || (_dy.value > 18 && v > 600);
    if (close) {
      Navigator.of(context).maybePop();
      return;
    }
    _dy.value = 0;
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onVerticalDragUpdate: (d) {
        // 只跟向下，上滑交给内部的列表
        final next = _dy.value + d.delta.dy;
        _dy.value = next < 0 ? 0 : (next > 220 ? 220 : next);
      },
      onVerticalDragEnd: _end,
      onVerticalDragCancel: () => _dy.value = 0,
      child: ValueListenableBuilder<double>(
        valueListenable: _dy,
        child: widget.child,
        builder: (_, v, child) =>
            Transform.translate(offset: Offset(0, v * 0.4), child: child),
      ),
    );
  }
}

/// 系统式居中弹窗：轻薄玻璃 + 极简按钮文字（供新弹窗直接使用）。
Future<R?> showIosDialog<R>({
  required BuildContext context,
  required String title,
  String? message,
  Widget? content,
  List<Widget> actions = const [],

  /// 用 dialog **自身**的 context 构造按钮（推荐）。旧的 [actions] 里若写
  /// `Navigator.of(context).pop()`，用的是调用方的 context —— 当调用页就在
  /// root navigator 上时，这会把**整页** pop 掉（表现为「一点按钮整页白掉」）。
  /// 用这个 builder 拿到的 context 属于 dialog 路由，pop 只关弹窗。
  List<Widget> Function(BuildContext dialogContext)? actionsBuilder,
}) {
  return showGeneralDialog<R>(
    context: context,
    barrierDismissible: true,
    barrierLabel: '关闭',
    barrierColor: Ios27Colors.scrim,
    transitionDuration: const Duration(milliseconds: 404),
    transitionBuilder: (_, animation, _, child) => FadeTransition(
      opacity: CurvedAnimation(parent: animation, curve: Ios27Motion.easeOut),
      child: ScaleTransition(
        scale: Tween<double>(begin: 1.2, end: 1.0).animate(
          CurvedAnimation(parent: animation, curve: Ios27Motion.easeOut),
        ),
        child: child,
      ),
    ),
    pageBuilder: (dialogContext, __, ___) {
      ThemeScope.watch(dialogContext);
      final builtActions = actionsBuilder?.call(dialogContext) ?? actions;
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 300),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: IosGlass(
              radius: Ios27Radii.menu,
              strong: true,
              padding: const EdgeInsets.fromLTRB(16, 18, 16, 12),
              child: Material(
                color: Colors.transparent,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      title,
                      textAlign: TextAlign.center,
                      style: Ios27Type.headline,
                    ),
                    if (message != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        message,
                        textAlign: TextAlign.center,
                        style: T.caption,
                      ),
                    ],
                    if (content != null) ...[
                      const SizedBox(height: 16),
                      content,
                    ],
                    if (builtActions.isNotEmpty) ...[
                      const SizedBox(height: 19),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: builtActions,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// 细圆角半透明滚动条（全站统一的一条）。
///
/// 为什么不用 Material 默认的 [Scrollbar]：Android/桌面上它要么是 8dp 粗的
/// 灰条、要么只能看不能拖。这里用 [RawScrollbar] 定制：
///  - 3.5dp 细条 + pill 圆角 + 62% 透明度的 `inkFaint`：贴着内容浮一层，
///    不是盖在页面上的一个控件
///  - `interactive: true`：按住滑块能直接拖（长列表里比反复甩快得多）
///  - `timeToFade: 2s`：停手两秒再淡出；立刻消失会让人以为压根没有滚动条
///  - 悬浮绘制：**不占布局宽度**，压在列表自己的左右内边距上，碰不到正文
///  - `minThumbLength: 40`：几千条消息按比例算出来的滑块只剩几像素，
///    给个下限才抓得住（只在内容极长时生效，不影响正常比例观感）
///
/// `scrollbars: false` 是防桌面端叠加：Material 在 linux/macOS/windows 上会
/// 自动再挂一条系统滚动条，两条同时出现时一条跟着手指走、另一条不跟，
/// 看起来像卡了。
class IosScrollbar extends StatelessWidget {
  final Widget child;
  final ScrollController? controller;

  /// 距列表右边缘的距离（浮动，不占列宽）。
  final double inset;

  const IosScrollbar({
    super.key,
    required this.child,
    this.controller,
    this.inset = 3,
  });

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return ScrollConfiguration(
      behavior: const Ios27ScrollBehavior().copyWith(scrollbars: false),
      child: RawScrollbar(
        controller: controller,
        thickness: 3.5,
        radius: Radius.circular(Ios27Radii.pill),
        thumbColor: AppColors.inkFaint.withValues(alpha: 0.62),
        minThumbLength: 40,
        crossAxisMargin: inset,
        mainAxisMargin: 8,
        interactive: true,
        fadeDuration: const Duration(milliseconds: 220),
        timeToFade: const Duration(seconds: 2),
        child: child,
      ),
    );
  }
}
