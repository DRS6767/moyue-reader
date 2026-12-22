import 'package:flutter/material.dart';

import '../../core/layout.dart';
import '../../core/theme.dart';
import '../motion/hero_occlusion.dart';
import '../motion/stagger.dart';
import 'components.dart' show IosScrollbar;
import 'progressive_blur.dart';

/// 页面骨架：内容满屏 + 悬浮标题栏 + 标题栏底下的渐进模糊带。
///
/// 层序（自下而上）：
///   ① 背景以上的可滚动内容，贯穿整屏；
///   ② 渐进模糊带：贴着标题栏那一块，把从下面滚过去的内容糊掉；
///   ③ 标题栏本身。
///
/// 内容**不要**自己套 `SafeArea` 或给顶部留白：把 [topInsetOf] 加进列表的
/// `padding.top` 即可——这样首屏内容从标题下方开始，滚动后又能从标题底下
/// 穿过去（穿过去时被 ② 模糊，而不是和标题叠在一起互相干扰）。
///
/// 【为什么要包一层 Material】
/// `PageChrome` 没有 `Scaffold` / `Material` 祖先时，`Text` 会回落到
/// `MaterialApp` 内置的 `_errorTextStyle`：红色等宽 + **黄色双下划线**，
/// 字号还会被顶到 48。文献库整页的字都挂过这个样式。
class PageChrome extends StatelessWidget {
  /// 顶部功能组件（标题、搜索框、分类条……），自己不要再包 SafeArea。
  final Widget header;

  /// 满屏内容，通常是 `GridView` / `ListView` / `CustomScrollView`。
  final Widget content;

  /// [header] 的高度（不含状态栏）。
  final double headerHeight;

  /// 整页底色。`null` = 透明，交给外层（Dock tab 用，玻璃要采到下面的壁纸）。
  ///
  /// 二级页**必须**传：本页由 `MaterialPageRoute` 压栈时，Cupertino 转场会让
  /// 旧页面从左边滑出、新页面从右边盖上来。整页透明的话，「盖上来」这一帧
  /// 里新页的组件是逐块出现的，旧页的字和卡片从缝隙里透出来——观感就是
  /// 「组件一起出来、互相重叠」，而不是「一页新纸推上来」。
  final Color? background;

  /// 内容区滚动控制器（可选）。
  ///
  /// 【v1.26.58】给了就在内容外面挂一条细滚动条。
  /// 为什么一定要 controller：滑块要能按住拖，就必须拿到真正驱动这个列表的
  /// 那个 controller；这几个页面的列表都没用 `PrimaryScrollController`，
  /// 不给就只能是「能看不能拖」的半成品。
  final ScrollController? scrollController;

  /// 平板上把内容区收窄到多少（`null` = 满屏）。
  ///
  /// 系统「设置」在 iPad 上是定宽居中的：分组列表拉到 12 寸屏的整宽后，
  /// 一行的标题和右侧值隔了半米远，视线要横跳。列表页传
  /// [Layout.listMaxWidth] 即可，手机端因为可用宽度本来就小于它，等于没变。
  ///
  /// 收窄的是**内容与标题栏**，背景与模糊带仍然铺满：模糊带必须覆盖整屏
  /// 顶部，否则两侧各露一条未模糊的滚动内容。
  final double? contentMaxWidth;

  const PageChrome({
    super.key,
    required this.header,
    required this.content,
    this.headerHeight = 96,
    this.background,
    this.contentMaxWidth,
    this.scrollController,
  });

  /// 内容要让开的顶部高度 = 状态栏 + 标题。
  static double topInsetOf(BuildContext context, double headerHeight) =>
      MediaQuery.paddingOf(context).top + headerHeight;

  /// 底部悬浮 Dock 压住的高度（含手势条）。
  ///
  /// Dock 顶边 = `安全区 + 8（下边距，等于 demo 的 padding bottom 8dp）
  /// + barHeight（64）` = `安全区 + 72`；这里留 74，让最后一行内容停在 Dock
  /// 上方 2dp，不预留整块 Dock 高度 —— Dock 是覆盖在内容上的悬浮层。
  static double bottomInsetOf(BuildContext context) =>
      MediaQuery.paddingOf(context).bottom + 74;

  /// 顶部高斯模糊的 sigma（Glasmio 顶部材质 10dp）。
  static const double frostRadius = 10;

  /// 模糊带向内容区延伸的支撑区（原项目 `headerHeight + 34.dp`）。
  ///
  /// 这 34dp 是给渐隐收尾用的：alpha 在带高 42% 处开始衰减、到带底正好归零，
  /// 所以最下面几像素只是极轻的一层雾，不会糊住第一行封面。
  static const double frostSupport = 34;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final top = MediaQuery.paddingOf(context).top;
    final bandH = top + headerHeight;
    final blurH = bandH + frostSupport;
    final bg = background;
    final maxW = contentMaxWidth;

    final frostBand = Positioned(
      top: 0,
      left: 0,
      right: 0,
      height: blurH,
      child: IgnorePointer(child: _frost(blurH)),
    );

    /// 定宽只作用在**内容**上：两侧用 Padding 收出来，而不是给
    /// `content` 套 `ConstrainedBox`——`Stack` 里的 `Positioned.fill` 拿到的是
    /// 父级紧约束，套 `ConstrainedBox` 之后内层 `Stack` 会退化成宽松约束，
    /// 整页高度跟着内容塌掉。Padding 不改约束形态，`fill` 仍然是满高。
    ///
    /// 模糊带留在收窄的外面：它必须覆盖整屏顶部，否则两侧各露一条
    /// 没被模糊的滚动内容。
    ///
    /// 【v1.26.38 标题栏不再跟着收窄】
    /// 之前这里对 `header` 也做了同样的收窄，结果平板上所有二级页的返回键
    /// 都被推到「内容列的左边缘」—— 1200 宽屏上离屏幕左边 240dp，看着就是
    /// 「跑到屏幕中间去了」（用户原话）。导航栏在大厂应用里一律是整屏宽、
    /// 返回键贴屏幕左上角，只有内容列居中。所以现在 `header` 拿到的是整屏
    /// 宽度；需要和内容列对齐的子元素（搜索框、分段条）由页面自己套一层
    /// `TabletFrame`，见 `lib/ui/lit_page.dart`。
    Widget inset(double available, Widget child) {
      if (maxW == null) return child;
      final side = (available - maxW) / 2;
      if (side <= 0) return child;
      return Padding(
        padding: EdgeInsets.symmetric(horizontal: side),
        child: child,
      );
    }

    // 【v1.32.0】页面骨架自带错峰 scope：子树里的 StaggerItem 自动归属到它，
    // 页面 pop 时记录清掉（下次再进重播）。不改变 Stack 结构。
    final layers = StaggerHost(
      child: LayoutBuilder(
        builder: (context, box) => Stack(
          children: [
            Positioned.fill(
              child: inset(
                box.maxWidth,
                scrollController == null
                    ? content
                    : IosScrollbar(
                        controller: scrollController,
                        child: content,
                      ),
              ),
            ),
            frostBand,
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              // Align + heightFactor 让 header 只占自身高度：否则 Positioned 的
              // 宽松约束会让内部 Column 撑满整屏，透明区域把整页的点击都吃掉。
              child: SafeArea(
                bottom: false,
                child: Align(
                  alignment: Alignment.topCenter,
                  heightFactor: 1,
                  child: header,
                ),
              ),
            ),
          ],
        ),
      ),
    );

    final material = Material(
      type: MaterialType.transparency,
      // 底色垫在 Stack 最底下（不是给 Material 上色）：模糊带的 `BackdropFilter`
      // 采的是「本页已绘制的内容」，底色必须在内容之下、模糊带之上才能被一起
      // 模糊成同一块面。放到 Material.color 会让整页先糊掉再画字。
      child: bg == null
          ? layers
          : Stack(
              children: [
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: <Color>[bg, AppColors.bgEnd],
                      ),
                    ),
                  ),
                ),
                layers,
              ],
            ),
    );

    // 二级页大多由 MaterialPageRoute 直接 return PageChrome，没有自己的
    // Scaffold；但页面里的 `ScaffoldMessenger.of(context).showSnackBar`
    // 需要一个注册在当前路由上的 Scaffold 才会真正显示（否则提示会落到
    // 被压栈盖住的旧页面底部，用户完全看不到）。这里在缺少 Scaffold 祖先
    // 时补一个透明、不参与键盘缩放的宿主：不改变现有布局与 SafeArea，
    // 只负责承载 SnackBar。已经有外层 Scaffold 的页面（tab 页 / 带底部
    // 操作栏的页面）保持原样，避免重复 Scaffold 抢 SnackBar 位置。
    final root = Scaffold.maybeOf(context) != null
        ? material
        : Scaffold(
            // 二级页没有外层 Scaffold 时，用它直接托住页面底色。内部渐变层
            // 仍按原样绘制；这里再垫一层同色可避免短内容页面只来得及画出
            // 内容块，整页背景和深色标题落在透明或黑色窗口底上。
            backgroundColor: bg ?? Colors.transparent,
            resizeToAvoidBottomInset: false,
            body: material,
          );
    // 把顶部模糊带的高度挂到整页外层：封面 Hero 飞行层靠它在自己的绘制层
    // 上叠同一条渐进模糊，避免封面一飞起来就跑到模糊带上面（见
    // hero_occlusion.dart 的 HeroFrostGeometry）。
    return HeroFrostGeometry(
      bandHeight: blurH,
      sigma: frostRadius,
      child: root,
    );
  }

  /// 顶部渐进模糊带：整条带统一高斯 sigma 10，alpha 从顶部满强度收到 0。
  Widget _frost(double height) {
    return ProgressiveBlurBand(
      height: height,
      sigma: PageChrome.frostRadius,
      fadeExtent: frostSupport,
    );
  }
}
