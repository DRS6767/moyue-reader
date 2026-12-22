/// 设计系统：iOS 27 系统色、HarmonyOS Sans 排版、连续曲率、轻薄材质与系统动效。
///
/// 对外仍保持原来的 `AppColors` / `T` / `Motion` 三个静态入口，
/// 所有 16k 行 UI 代码无需改动引用即可整体换肤；数值集中在 `ios27.dart`。
/// 分层靠透明度、模糊与留白，不靠描边、大阴影或高饱和色。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemChrome, SystemUiOverlayStyle;

import '../ui/motion/shared_element.dart';
import 'ios27.dart';

/// 主题切换的广播源。
///
/// 色板是可变静态量，改完之后**必须**推一下这个版本号，
/// 才能让「widget 实例与上一帧完全相同」的 Element 也重跑 build
/// （`IndexedStack` 的 const 子项、`MaterialPageRoute` 已缓存的页面）。
/// 玻璃组件订阅它来作废自己抓到的背景快照 —— 快照里是上一套主题的像素。
class ThemeSignal extends ChangeNotifier {
  int _revision = 0;
  int get revision => _revision;

  void bump() {
    _revision++;
    notifyListeners();
  }
}

/// 全局主题信号。切换主题 / 系统亮度变化时 [bump] 一次。
final ThemeSignal themeSignal = ThemeSignal();

/// 把 [themeSignal] 送到整棵树，并提供一个显式的依赖点。
///
/// 【为什么需要它】
/// 读 `AppColors.xxx` 的组件只有两种情况会重建：父级给了不同的 widget
/// 实例，或自己依赖了本次变更的 InheritedWidget。而
///   * `IndexedStack(children: const [ ... ])`：const 实例被规范化，永远
///     是同一个对象，`updateChild` 里 `child.widget == newWidget` 直接
///     return，整棵子树一次 build 都不跑；
///   * `MaterialPageRoute` 压栈的页面：route 缓存的 page widget 不会再
///     从 MaterialApp 往下传一遍。
/// 结果就是「标题栏变了、Dock 没变」「一级页变了、二级页没变」——
/// 同一屏两种主题并存。
///
/// 读色板的 build 里写一行 [watch]，就注册了依赖：即便自身 widget
/// 实例与上一帧指向同一个对象，也会被强制重跑。
class ThemeScope extends InheritedNotifier<ThemeSignal> {
  const ThemeScope({
    super.key,
    required ThemeSignal signal,
    required super.child,
  }) : super(notifier: signal);

  /// 注册「本次主题变化要重建我」，返回当前版本号（可作抓图签名的盐）。
  static int watch(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<ThemeScope>();
    return scope?.notifier?.revision ?? themeSignal.revision;
  }

  /// 只读不依赖：给「反正每帧都会重画」的地方用，避免白注册依赖。
  static int peek() => themeSignal.revision;
}

/// 运行期整体切换的调色板（浅 / 暗两套系统色）。
class AppColors {
  static const Map<String, Color> _light = Ios27Colors.light;
  static const Map<String, Color> _dark = Ios27Colors.dark;

  static bool _darkMode = false;
  static bool get isDark => _darkMode;

  static Color bg = _light['bg']!;
  static Color bgEnd = _light['bgEnd']!;
  static Color surface = _light['surface']!;
  static Color surfaceAlt = _light['surfaceAlt']!;
  static Color ink = _light['ink']!;
  static Color inkSoft = _light['inkSoft']!;
  static Color inkFaint = _light['inkFaint']!;
  static Color line = _light['line']!;
  static Color accent = _light['accent']!;
  static Color accentSoft = _light['accentSoft']!;
  static Color danger = _light['danger']!;

  /// 语义状态色（随浅 / 暗自动切换，全应用状态徽标 / 进度 / 提示共用）。
  static Color success = Ios27Colors.successLight;
  static Color warning = Ios27Colors.warningLight;
  static Color info = Ios27Colors.infoLight;

  static void setDark(bool dark) {
    if (_darkMode == dark) return;
    _darkMode = dark;
    final p = dark ? _dark : _light;
    bg = p['bg']!;
    bgEnd = p['bgEnd']!;
    surface = p['surface']!;
    surfaceAlt = p['surfaceAlt']!;
    ink = p['ink']!;
    inkSoft = p['inkSoft']!;
    inkFaint = p['inkFaint']!;
    line = p['line']!;
    accent = p['accent']!;
    accentSoft = p['accentSoft']!;
    danger = p['danger']!;
    success = dark ? Ios27Colors.successDark : Ios27Colors.successLight;
    warning = dark ? Ios27Colors.warningDark : Ios27Colors.warningLight;
    info = dark ? Ios27Colors.infoDark : Ios27Colors.infoLight;
  }
}

/// 顶部系统栏（Android 状态栏）/ 底部导航栏的图标样式。
///
/// 【用户口径 · v1.26.5】
/// 状态栏**不铺任何底色**（既没有黑底也没有白底），文字与图标直接叠在页面
/// 自己的材质上 —— 也就是那条渐进模糊带（`PageChrome` 的 `frostBand` /
/// 阅读页顶栏的模糊带）。仅图标明暗按**当前页面实际底色**反向：
/// - 页面浅 → 黑色文字图标；
/// - 页面深 → 白色文字图标。
/// 阅读正文区同样遵守（跟随当前纸张底色，而不是系统暗黑模式）。
///
/// 【为什么底色必须透明】targetSdk 36（Android 15/16）强制 edge-to-edge，
/// 系统会忽略 `statusBarColor` 只透出后面的页面；v1.26.3 曾因此在状态栏
/// 区域自绘一条黑/白实心条兜底。用户明确不要那条实心条：观感应是 iOS 那种
/// 「内容（含模糊）一直铺到屏幕顶，只有字和图标浮在上面」。所以这里统一
/// 透明，底下是什么就是什么；浅色页有 `PageChrome` 的模糊带，深色页同理，
/// 每一页都自带可读的背景。
class SystemBars {
  SystemBars._();

  /// 一档图标的完整设定：透明底 + 对应的图标/文字亮度。
  ///
  /// 只动**顶部**状态栏；底部导航栏同样保持透明（跟随页面），手势条图标
  /// 随页面明暗取反，避免压到悬浮 Dock 的观感。
  static SystemUiOverlayStyle barFor({required bool darkPage}) {
    if (darkPage) {
      // 深色页面 → 透明底 + 白色文字图标。
      return const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light, // Android：白色图标
        statusBarBrightness: Brightness.dark, // iOS：深底 → 白字
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarDividerColor: Colors.transparent,
        systemNavigationBarIconBrightness: Brightness.light,
        systemStatusBarContrastEnforced: false,
        systemNavigationBarContrastEnforced: false,
      );
    }
    // 浅色页面 → 透明底 + 黑色文字图标。
    return const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.dark, // Android：黑色图标
      statusBarBrightness: Brightness.light, // iOS：浅底 → 黑字
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarDividerColor: Colors.transparent,
      systemNavigationBarIconBrightness: Brightness.dark,
      systemStatusBarContrastEnforced: false,
      systemNavigationBarContrastEnforced: false,
    );
  }

  /// 当前页面该用深色图标还是浅色图标（给自绘的顶部文字 / 图标取色用）。
  ///
  /// 透明底之后，「图标颜色」成为唯一的对比手段：浅页必须用深色墨，
  /// 深页必须用白色墨，不能沿用页面自己的 `ink`（夜间纸的 ink 是白的，
  /// 叠在浅色页上会看不见）。
  static Brightness iconBrightnessFor({required bool darkPage}) =>
      darkPage ? Brightness.light : Brightness.dark;

  /// 按任意颜色判断「这算不算深色页面」。
  ///
  /// 用相对亮度（`computeLuminance()`，0..1）而不是固定枚举：阅读器四套
  /// 纸张主题里深色两档亮度都 <0.1，浅色两档都 >0.8，取 0.5 作分界稳。
  static bool isDarkColor(Color c) => c.computeLuminance() < 0.5;

  /// 全局默认：按当前 App 色板底色判断（页面走 [AppColors.bg]）。
  static SystemUiOverlayStyle get forApp =>
      barFor(darkPage: isDarkColor(AppColors.bg));

  /// 把当前页面对应的条色真正下发到系统。
  static void apply(SystemUiOverlayStyle style) {
    SystemChrome.setSystemUIOverlayStyle(style);
  }
}

/// 「页面顶部实际底色」的全局信号（v1.26.3）。
///
/// 默认 `null` = 用 `AppColors.bg`（绝大多数页面）。阅读页会把它设成**当前
/// 纸张主题底色**（`_RTheme.bg`），于是顶部条会跟着「阅读器当前底色」反相，
/// 而不是跟着系统暗黑模式 —— 正是用户要的「亮页黑栏、暗页白栏」。离开阅读
/// 页时复位为 `null`，自动回到全局色板。
final ValueNotifier<Color?> pageTopColor = ValueNotifier<Color?>(null);

/// 系统缓动：进入强 ease-out、屏幕内移动标准曲线、sheet 用 iOS 专用曲线。
class Motion {
  static const easeOut = Ios27Motion.easeOut;
  static const easeInOut = Ios27Motion.standard;
  static const drawer = Ios27Motion.sheet;

  static const fast = Ios27Motion.fast;
  static const base = Ios27Motion.base;
  static const slow = Ios27Motion.slow;
}

class AppTheme {
  static ThemeData build() {
    final dark = AppColors.isDark;
    final shape = Ios27Radii.shape(Ios27Radii.pill);
    final sheetShape = Ios27Radii.shape(Ios27Radii.xl, topOnly: true);

    final textTheme = TextTheme(
      displayLarge: Ios27Type.largeTitle,
      displayMedium: Ios27Type.title,
      displaySmall: Ios27Type.title,
      headlineLarge: Ios27Type.title,
      headlineMedium: Ios27Type.section,
      headlineSmall: Ios27Type.section,
      titleLarge: Ios27Type.section,
      titleMedium: Ios27Type.headline,
      titleSmall: Ios27Type.label,
      bodyLarge: Ios27Type.body,
      bodyMedium: Ios27Type.body,
      bodySmall: Ios27Type.caption,
      labelLarge: Ios27Type.button,
      labelMedium: Ios27Type.label,
      labelSmall: Ios27Type.micro,
    ).apply(bodyColor: AppColors.ink, displayColor: AppColors.ink);

    final base = ThemeData(
      useMaterial3: true,
      brightness: dark ? Brightness.dark : Brightness.light,
      scaffoldBackgroundColor: AppColors.bg,
      colorScheme:
          ColorScheme.fromSeed(
            seedColor: AppColors.accent,
            brightness: dark ? Brightness.dark : Brightness.light,
            surface: AppColors.bg,
          ).copyWith(
            primary: AppColors.accent,
            onPrimary: Colors.white,
            surface: AppColors.surface,
            onSurface: AppColors.ink,
            outline: AppColors.line,
          ),
      // 安卓老式水波纹关掉；自绘组件用 IosPressable 的按下即时弹簧反馈，
      // Material 按钮只留一层 5% 的系统色按下高亮（极轻、无水波扩散）。
      splashFactory: NoSplash.splashFactory,
      highlightColor: AppColors.accent.withValues(alpha: 0.05),
      splashColor: Colors.transparent,
      hoverColor: Colors.transparent,
    );

    return base.copyWith(
      textTheme: textTheme,
      primaryTextTheme: textTheme,
      // 页面切换：iOS 侧向滑入 + 可中断手势返回（MaterialPageRoute 保持不变）
      //
      // 【v1.32.0】换成 [ApplePageTransitionsBuilder]：默认路径**原样委托**给
      // CupertinoPageTransitionsBuilder（一百多个 MaterialPageRoute 的观感、
      // 时长、手势一个字节都不变），只有被 `SharedOrigin.mark` 点名的路由
      // 才走 iOS 18 的 zoom 转场（整页从被点的那一块里长出来）。
      pageTransitionsTheme: PageTransitionsTheme(
        builders: <TargetPlatform, PageTransitionsBuilder>{
          TargetPlatform.android: const ApplePageTransitionsBuilder(),
          TargetPlatform.iOS: const ApplePageTransitionsBuilder(),
          TargetPlatform.fuchsia: const ApplePageTransitionsBuilder(),
        },
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: Ios27Type.headline.copyWith(
          fontSize: 17,
          color: AppColors.ink,
        ),
        iconTheme: IconThemeData(color: AppColors.inkSoft, size: 20),
        actionsIconTheme: IconThemeData(color: AppColors.inkSoft, size: 20),
      ),
      iconTheme: IconThemeData(color: AppColors.inkSoft, size: 20),
      dividerTheme: DividerThemeData(
        color: AppColors.line,
        thickness: 0.5,
        space: 0.5,
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: AppColors.accent,
        linearTrackColor: AppColors.surfaceAlt,
        circularTrackColor: AppColors.surfaceAlt,
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        modalElevation: 0,
        modalBarrierColor: dark
            ? const Color(0x77000000)
            : const Color(0x35000000),
        shape: sheetShape,
        clipBehavior: Clip.antiAlias,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: Ios27Radii.shape(Ios27Radii.menu),
        // 与校园跑 / iOS 27 原生 alert 同款遮罩：浅色 0x35、深色 0x77。
        barrierColor: dark
            ? const Color(0x77000000)
            : const Color(0x35000000),
        titleTextStyle: Ios27Type.section.copyWith(color: AppColors.ink),
        contentTextStyle: Ios27Type.body.copyWith(color: AppColors.inkSoft),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 8,
        shadowColor: Colors.black.withValues(alpha: 0.12),
        shape: Ios27Radii.shape(Ios27Radii.menu),
        textStyle: Ios27Type.body.copyWith(
          fontSize: 15,
          fontWeight: FontWeight.w500,
          color: AppColors.ink,
        ),
        labelTextStyle: WidgetStateProperty.all(
          Ios27Type.body.copyWith(fontSize: 15, color: AppColors.ink),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: AppColors.surface,
        elevation: 0,
        behavior: SnackBarBehavior.floating,
        shape: Ios27Radii.shape(Ios27Radii.md),
        contentTextStyle: Ios27Type.body.copyWith(color: AppColors.ink),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: ButtonStyle(
          backgroundColor: WidgetStateProperty.all(AppColors.accent),
          foregroundColor: WidgetStateProperty.all(Colors.white),
          elevation: WidgetStateProperty.all(0),
          shadowColor: WidgetStateProperty.all(Colors.transparent),
          shape: WidgetStateProperty.all(shape),
          padding: WidgetStateProperty.all(
            const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          ),
          minimumSize: WidgetStateProperty.all(
            const Size(0, Ios27Sizes.button),
          ),
          textStyle: WidgetStateProperty.all(
            Ios27Type.button.copyWith(color: Colors.white),
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: ButtonStyle(
          foregroundColor: WidgetStateProperty.all(AppColors.accent),
          overlayColor: WidgetStateProperty.all(Colors.transparent),
          shape: WidgetStateProperty.all(shape),
          textStyle: WidgetStateProperty.all(Ios27Type.button),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: ButtonStyle(
          foregroundColor: WidgetStateProperty.all(AppColors.accent),
          side: WidgetStateProperty.all(BorderSide.none),
          shape: WidgetStateProperty.all(shape),
          textStyle: WidgetStateProperty.all(Ios27Type.button),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: ButtonStyle(
          foregroundColor: WidgetStateProperty.all(AppColors.inkSoft),
          overlayColor: WidgetStateProperty.all(Colors.transparent),
          shape: WidgetStateProperty.all(shape),
        ),
      ),
      // iOS 开关：Glasmio 63×28 轨道、37×24 拇指、打开固定系统绿
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.all(Colors.white),
        trackColor: WidgetStateProperty.resolveWith<Color>((states) {
          return states.contains(WidgetState.selected)
              ? (AppColors.isDark
                    ? Ios27Colors.switchGreenDark
                    : Ios27Colors.switchGreenLight)
              : AppColors.surfaceAlt;
        }),
        trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
        trackOutlineWidth: WidgetStateProperty.all(0),
        overlayColor: WidgetStateProperty.all(Colors.transparent),
      ),
      sliderTheme: SliderThemeData(
        trackHeight: 6,
        activeTrackColor: AppColors.accent,
        inactiveTrackColor: AppColors.surfaceAlt,
        thumbColor: Colors.white,
        overlayColor: AppColors.accent.withValues(alpha: 0.08),
        thumbShape: const RoundSliderThumbShape(
          enabledThumbRadius: 12,
          elevation: 0,
          pressedElevation: 0,
        ),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 20),
        trackShape: const RoundedRectSliderTrackShape(),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: AppColors.surfaceAlt,
        hintStyle: Ios27Type.body.copyWith(color: AppColors.inkFaint),
        labelStyle: Ios27Type.body.copyWith(color: AppColors.inkSoft),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 12,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(Ios27Radii.sm),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(Ios27Radii.sm),
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(Ios27Radii.sm),
          borderSide: BorderSide.none,
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: AppColors.surfaceAlt,
        selectedColor: AppColors.accent,
        disabledColor: AppColors.surfaceAlt,
        labelStyle: Ios27Type.label.copyWith(color: AppColors.ink),
        secondaryLabelStyle: Ios27Type.label.copyWith(color: Colors.white),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        shape: Ios27Radii.shape(Ios27Radii.pill),
        side: BorderSide.none,
        showCheckmark: false,
        elevation: 0,
      ),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: AppColors.accent,
        selectionColor: AppColors.accentSoft,
        selectionHandleColor: AppColors.accent,
      ),
      scrollbarTheme: ScrollbarThemeData(
        thickness: WidgetStateProperty.all(3),
        radius: const Radius.circular(3),
        thumbColor: WidgetStateProperty.all(AppColors.inkFaint),
      ),
    );
  }
}

/// 排版阶梯（对外别名，值全部来自 [Ios27Type]）。
///
/// 【v1.26.95】从 `static const` 改成 getter：字族可以在运行期切到系统字体，
/// const 会在编译期钉死字族名，开关就失效了。getter 拿的是同一批缓存对象，
/// 没切字体时 `identical` 仍成立。
class T {
  static TextStyle get display => Ios27Type.largeTitle;
  static TextStyle get title => Ios27Type.title;
  static TextStyle get section => Ios27Type.section;
  static TextStyle get body => Ios27Type.body;
  static TextStyle get label => Ios27Type.label;

  /// caption 带运行期颜色，不能在 const 里取。
  static TextStyle get caption =>
      Ios27Type.caption.copyWith(color: AppColors.inkSoft);
}
