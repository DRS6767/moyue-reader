/// 将 `ios27.dart` 的色板、字阶、间距与动效映射到 Material 和自绘组件。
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

/// 系统栏透明，透出页面的模糊带；图标按实际底色反相，阅读时以纸张为准。
class SystemBars {
  SystemBars._();

  static SystemUiOverlayStyle barFor({required bool darkPage}) {
    final icons = iconBrightnessFor(darkPage: darkPage);
    return SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: icons,
      // iOS 接收的是底色亮度，Android 接收的是图标亮度。
      statusBarBrightness: darkPage ? Brightness.dark : Brightness.light,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarDividerColor: Colors.transparent,
      systemNavigationBarIconBrightness: icons,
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
  // 运行期切换字族、色板后重新取值。正文、紧凑行文、说明分别用 17/22、15/20、13/18。
  static TextTheme _textTheme() {
    TextStyle primary(TextStyle style) => style.copyWith(color: AppColors.ink);
    final title = primary(T.title);
    final section = primary(T.section);
    final headline = primary(Ios27Type.headline);
    final label = primary(T.label);
    return TextTheme(
      displayLarge: primary(T.display),
      displayMedium: title,
      displaySmall: title,
      headlineLarge: title,
      headlineMedium: section,
      headlineSmall: section,
      titleLarge: headline,
      titleMedium: headline,
      titleSmall: label,
      bodyLarge: primary(T.body),
      bodyMedium: label.copyWith(fontWeight: T.body.fontWeight),
      bodySmall: T.caption,
      labelLarge: primary(Ios27Type.button),
      labelMedium: label,
      labelSmall: Ios27Type.micro.copyWith(color: AppColors.inkSoft),
    );
  }

  // 页面底、分组面、内嵌填充与自绘组件共用三档，不让 M3 再叠一层种子色。
  static ColorScheme _colors(bool dark) => ColorScheme.fromSeed(
    seedColor: AppColors.accent,
    brightness: dark ? Brightness.dark : Brightness.light,
    primary: AppColors.accent,
    onPrimary: Colors.white,
    primaryContainer: AppColors.accentSoft,
    onPrimaryContainer: AppColors.ink,
    surface: AppColors.surface,
    surfaceContainerLowest: AppColors.bg,
    surfaceContainerLow: AppColors.surface,
    surfaceContainer: AppColors.surface,
    surfaceContainerHigh: AppColors.surfaceAlt,
    surfaceContainerHighest: AppColors.surfaceAlt,
    surfaceTint: Colors.transparent,
    onSurface: AppColors.ink,
    onSurfaceVariant: AppColors.inkSoft,
    outline: AppColors.line,
    outlineVariant: AppColors.line,
    error: AppColors.danger,
  );

  static ThemeData build() {
    final dark = AppColors.isDark;
    final colors = _colors(dark);
    final text = _textTheme();
    final pill = Ios27Radii.shape(Ios27Radii.pill);
    final barrier = dark ? const Color(0x77000000) : const Color(0x35000000);
    const cellPadding = EdgeInsets.symmetric(horizontal: Ios27Spacing.cell);
    final button = ButtonStyle(
      shape: WidgetStatePropertyAll(pill),
      textStyle: WidgetStatePropertyAll(Ios27Type.button),
      minimumSize: const WidgetStatePropertyAll(Size(0, Ios27Sizes.button)),
      foregroundColor: ButtonStyleButton.defaultColor(
        colors.primary,
        AppColors.inkFaint,
      ),
    );
    final fieldHint = T.body.copyWith(color: AppColors.inkSoft);
    final field = ShapedInputBorder(
      shape: Ios27Radii.shape(Ios27Radii.sm),
      borderSide: BorderSide.none,
    );

    final base = ThemeData(
      useMaterial3: true,
      scaffoldBackgroundColor: AppColors.bg,
      colorScheme: colors,
      disabledColor: AppColors.inkFaint,
      splashFactory: NoSplash.splashFactory,
      highlightColor: AppColors.accent.withValues(alpha: 0.05),
      splashColor: Colors.transparent,
      hoverColor: Colors.transparent,
    );

    // 直接替换字阶，避免 ThemeData 构造器给系统字体模式的 null 字族补回默认值。
    return base.copyWith(
      textTheme: text,
      primaryTextTheme: text,
      // 默认手势返回；仅 SharedOrigin 标记的路由使用缩放转场。
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: ApplePageTransitionsBuilder(),
          TargetPlatform.iOS: ApplePageTransitionsBuilder(),
          TargetPlatform.fuchsia: ApplePageTransitionsBuilder(),
        },
      ),
      // 标题沿用 titleLarge，让深底封面页能用自己的 foregroundColor。
      appBarTheme: const AppBarThemeData(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: true,
        titleSpacing: Ios27Spacing.gutter,
      ),
      iconTheme: IconThemeData(
        color: AppColors.inkSoft,
        size: Ios27Sizes.iconLg,
      ),
      // 只在组外留白和裁圆角，行本身透明，保留父级的选中底色和玻璃材质。
      cardTheme: CardThemeData(
        color: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: Ios27Radii.shape(Ios27Radii.lg),
        clipBehavior: Clip.antiAlias,
        margin: const EdgeInsets.symmetric(
          horizontal: Ios27Spacing.gutter,
          vertical: Ios27Spacing.tight,
        ),
      ),
      listTileTheme: ListTileThemeData(
        contentPadding: cellPadding,
        minLeadingWidth: Ios27Sizes.iconLg,
        horizontalTitleGap: Ios27Spacing.cell,
        minVerticalPadding: Ios27Spacing.tight,
        minTileHeight: Ios27Sizes.touchTarget,
        titleTextStyle: text.titleMedium,
        subtitleTextStyle: text.bodySmall,
        leadingAndTrailingTextStyle: text.bodySmall,
        iconColor: AppColors.inkSoft,
        selectedColor: AppColors.accent,
      ),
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
        modalBarrierColor: barrier,
        shape: Ios27Radii.shape(Ios27Radii.xl, topOnly: true),
        clipBehavior: Clip.antiAlias,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: Ios27Radii.shape(Ios27Radii.alert),
        barrierColor: barrier,
        titleTextStyle: text.headlineSmall,
        contentTextStyle: text.bodyMedium!.copyWith(color: AppColors.inkSoft),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 4,
        shadowColor: Ios27Shadow.floating(dark).color,
        shape: Ios27Radii.shape(Ios27Radii.menu),
        menuPadding: const EdgeInsets.symmetric(vertical: Ios27Spacing.tight),
        labelTextStyle: WidgetStateProperty<TextStyle>.fromMap({
          WidgetState.disabled: text.bodyMedium!.copyWith(
            color: AppColors.inkFaint,
          ),
          WidgetState.any: text.bodyMedium!,
        }),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: AppColors.surface,
        elevation: 0,
        behavior: SnackBarBehavior.floating,
        shape: Ios27Radii.shape(Ios27Radii.md),
        contentTextStyle: text.bodyMedium,
        actionTextColor: AppColors.accent,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: button.copyWith(
          backgroundColor: ButtonStyleButton.defaultColor(
            colors.primary,
            AppColors.surfaceAlt,
          ),
          foregroundColor: ButtonStyleButton.defaultColor(
            colors.onPrimary,
            AppColors.inkFaint,
          ),
          elevation: const WidgetStatePropertyAll(0),
          padding: const WidgetStatePropertyAll(cellPadding),
        ),
      ),
      textButtonTheme: TextButtonThemeData(style: button),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: button.copyWith(
          side: const WidgetStatePropertyAll(BorderSide.none),
          padding: const WidgetStatePropertyAll(cellPadding),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          foregroundColor: AppColors.inkSoft,
          disabledForegroundColor: AppColors.inkFaint,
          minimumSize: const Size.square(Ios27Sizes.touchTarget),
          shape: pill,
        ),
      ),
      // 固定系统绿，解析状态时不再读取可能已切换的全局色板。
      switchTheme: SwitchThemeData(
        thumbColor: const WidgetStatePropertyAll(Colors.white),
        trackColor: WidgetStateProperty<Color>.fromMap({
          WidgetState.selected: dark
              ? Ios27Colors.switchGreenDark
              : Ios27Colors.switchGreenLight,
          WidgetState.any: AppColors.surfaceAlt,
        }),
        trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
        trackOutlineWidth: const WidgetStatePropertyAll(0),
        overlayColor: const WidgetStatePropertyAll(Colors.transparent),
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
      inputDecorationTheme: InputDecorationThemeData(
        filled: true,
        fillColor: AppColors.surfaceAlt,
        hintStyle: fieldHint,
        labelStyle: fieldHint,
        helperStyle: text.bodySmall,
        errorStyle: T.caption.copyWith(color: AppColors.danger),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: Ios27Spacing.cell,
          vertical: Ios27Spacing.tight + Ios27Spacing.unit,
        ),
        border: field,
        enabledBorder: field,
        focusedBorder: field,
      ),
      chipTheme: ChipThemeData(
        backgroundColor: AppColors.surfaceAlt,
        selectedColor: AppColors.accent,
        disabledColor: AppColors.surfaceAlt,
        labelStyle: T.label.copyWith(
          color: WidgetStateColor.fromMap({
            WidgetState.disabled: AppColors.inkFaint,
            WidgetState.selected: colors.onPrimary,
            WidgetState.any: AppColors.ink,
          }),
        ),
        secondaryLabelStyle: T.label.copyWith(color: colors.onPrimary),
        padding: const EdgeInsets.symmetric(
          horizontal: Ios27Spacing.tight,
          vertical: Ios27Spacing.unit,
        ),
        shape: pill,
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
