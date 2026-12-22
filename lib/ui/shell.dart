import '../core/bus.dart';
import '../core/haptics.dart';
import '../core/layout.dart';
import '../core/native.dart';
import '../core/theme.dart';
import '../main.dart';
import 'glass/glass_dock.dart';
import 'glass/glass_surface.dart';
import 'glass/lens.dart';
import 'motion/hero_occlusion.dart';
import 'recommend_page.dart';
import 'search_page.dart';
import 'settings_page.dart';
import 'shelf_page.dart';

import 'package:flutter/material.dart';

class ShellPage extends StatefulWidget {
  const ShellPage({super.key});

  @override
  State<ShellPage> createState() => _ShellPageState();
}

class _ShellPageState extends State<ShellPage> with WidgetsBindingObserver {
  int _index = 0;

  /// 页面横滑：PageView 承载 4 个页签，dock 的水滴跟着连续位置走。
  late final PageController _page = PageController();

  /// 连续的页面位置（0..3）。只在滚动时变化，dock 监听它、只重绘自己。
  final ValueNotifier<double> _pagePos = ValueNotifier<double>(0);

  /// 整屏背景源：所有玻璃组件共享同一张快照，切一次 tab 只抓一次图。
  late final GlassBackdrop _backdrop = GlassBackdrop(key: GlobalKey());

  /// 封面 Hero 飞行时用于读取 Dock 胶囊当前屏幕矩形的 key。
  final GlobalKey _dockHeroKey = GlobalKey(debugLabel: 'shell-dock-hero');

  /// 飞行期间把 Dock 临时抬到 Navigator Overlay 最上层，让它自己的液态玻璃
  /// 实时采样从下面穿过的封面；原位置那一条暂时隐藏，避免叠画两遍。
  bool _dockRaised = false;
  bool _dockRaisedWanted = false;
  OverlayEntry? _dockRaisedEntry;

  static const List<GlassDockItem> _dockItems = [
    GlassDockItem(
      icon: Icons.book_outlined,
      selectedIcon: Icons.book,
      label: '书架',
    ),
    GlassDockItem(
      icon: Icons.explore_outlined,
      selectedIcon: Icons.explore,
      label: '探索',
    ),
    GlassDockItem(
      icon: Icons.search_outlined,
      selectedIcon: Icons.search,
      label: '搜索',
    ),
    GlassDockItem(
      icon: Icons.settings_outlined,
      selectedIcon: Icons.settings,
      label: '设置',
    ),
  ];

  /// Shell 内页面（书架/探索/搜索/设置）封面被 Dock 挡住时，Hero 飞行先要
  /// 从 Dock 后面完整出来再飞详情页；返回时先到 Dock 外再钻回 Dock 后面。
  List<Rect> _heroOccluderRects() {
    final ro = _dockHeroKey.currentContext?.findRenderObject();
    if (ro is! RenderBox || !ro.attached || !ro.hasSize) {
      return const <Rect>[];
    }
    final r = ro.localToGlobal(Offset.zero) & ro.size;
    if (r.width <= 0 || r.height <= 0) return const <Rect>[];
    return <Rect>[r];
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _page.addListener(_syncPagePos);
    HeroFlightOcclusion.raisedFlightCount.addListener(_onRaisedFlightCount);
    GlassShaders.ensure();
    switchToTab = (i) {
      if (mounted) _go(i);
    };
    // 初始 tab 是否搜索页（=0 时不是，但要与 _index 同步初值）
    searchPageActive.value = _index == _searchTab;
    settingsPageActive.value = _index == _settingsTab;
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkIncoming());
  }

  /// 页面横滑：PageView 每滚动一帧就把连续位置递给 dock。
  void _syncPagePos() {
    final p = _page.page;
    if (p == null) return;
    if ((p - _pagePos.value).abs() > 1e-4) _pagePos.value = p;
  }

  void _onRaisedFlightCount() {
    final need = HeroFlightOcclusion.raisedFlightCount.value > 0;
    if (need == _dockRaisedWanted) return;
    _dockRaisedWanted = need;
    // RenderObject 的 attach/detach 可能发生在 build 阶段，这里只延后一帧
    // 处理 Overlay 插入/移除，避免在构建期间改树。
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncRaisedDock());
  }

  void _syncRaisedDock() {
    if (!mounted) return;
    final need = _dockRaisedWanted;
    if (need && _dockRaisedEntry == null) {
      final overlay = Overlay.maybeOf(context, rootOverlay: true);
      final route = ModalRoute.of(context);
      final anim = route?.secondaryAnimation;
      if (overlay == null || anim == null) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _syncRaisedDock());
        return;
      }
      final entry = OverlayEntry(
        builder: (_) => _RaisedDockLayer(
          routeAnimation: anim,
          items: _dockItems,
          selected: _index,
          pageProgress: _pagePos,
          screenWidth: MediaQuery.sizeOf(context).width,
          safeBottom: MediaQuery.paddingOf(context).bottom,
          onChanged: _go,
          onReady: _onRaisedDockReady,
        ),
      );
      _dockRaisedEntry = entry;
      overlay.insert(entry);
    } else if (!need && _dockRaisedEntry != null) {
      _dockRaisedEntry!.remove();
      _dockRaisedEntry!.dispose();
      _dockRaisedEntry = null;
      if (mounted && _dockRaised) setState(() => _dockRaised = false);
    }
  }

  /// 镜像 Dock 完成首帧量尺和滤镜预热后再替换原 Dock，避免切换瞬间
  /// 少一帧折射造成闪动。
  void _onRaisedDockReady() {
    if (!mounted || !_dockRaisedWanted || _dockRaisedEntry == null) return;
    if (_dockRaised) return;
    setState(() => _dockRaised = true);
  }

  @override
  void dispose() {
    HeroFlightOcclusion.raisedFlightCount.removeListener(_onRaisedFlightCount);
    _dockRaisedEntry?.remove();
    _dockRaisedEntry?.dispose();
    _dockRaisedEntry = null;
    _page.removeListener(_syncPagePos);
    _page.dispose();
    _pagePos.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _checkIncoming();
  }

  /// 搜索 tab 的下标（书架 0 / 探索 1 / 搜索 2 / 设置 3）。
  static const int _searchTab = 2;
  static const int _settingsTab = 3;

  void _go(int i) {
    if (i == _index) return;
    setState(() => _index = i);
    // 【v1.26.33】离开搜索 tab 就通知它收键盘（否则隐藏输入框仍持焦点，
    // 系统软键盘会在别的页面被反复拉起）。
    searchPageActive.value = i == _searchTab;
    // 设置页只在自己的 tab 被选中时才扫盘统计「下载」占用（性能卡 A3）。
    settingsPageActive.value = i == _settingsTab;
    _backdrop.invalidate();
    // dock 点选 → 页面滑过去；页面已经由手势滑到位时 hasClients 也成立，
    // animateToPage 到同页是空操作。
    if (_page.hasClients) {
      _page.animateToPage(
        i,
        duration: const Duration(milliseconds: 340),
        curve: Curves.easeOutCubic,
      );
    } else {
      _pagePos.value = i.toDouble();
    }
  }

  /// 其他应用「打开 / 分享到墨月」带进来的文件
  Future<void> _checkIncoming() async {
    final inc = await Native.takeIncoming();
    if (!mounted) return;
    if (inc.error != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(inc.error!)));
      return;
    }
    final pf = inc.file;
    if (pf == null) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(const SnackBar(content: Text('正在导入…')));
    try {
      final r = await app.importLocalFile(pf);
      if (!mounted) return;
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(r.message),
            duration: const Duration(seconds: 3),
            behavior: SnackBarBehavior.floating,
          ),
        );
      // 新书在书架最前面，直接切到书架就是「去看」
      _go(0);
    } catch (e) {
      if (!mounted) return;
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('导入失败：$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final safeBottom = MediaQuery.paddingOf(context).bottom;

    return GlassScope(
      backdrop: _backdrop,
      child: Scaffold(
        // 根容器必须有实色底：页面自身的 PageChrome 是透明材质，若这里只留
        // transparent，Android 窗口的默认黑色会从所有透明区域透出来，出现
        // 「黑底 + 白卡 + 黑标题」的假暗色。
        backgroundColor: AppColors.bg,
        // 键盘弹出时不压缩页面高度：dock 永远贴着屏幕底部，不随输入上浮。
        resizeToAvoidBottomInset: false,
        body: HeroOcclusionScope(
          resolver: _heroOccluderRects,
          aboveFlight: true,
          child: Stack(
            children: [
              Positioned.fill(
                child: RepaintBoundary(
                  key: _backdrop.key,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [AppColors.bg, AppColors.bgEnd],
                      ),
                    ),
                    child: NotificationListener<ScrollEndNotification>(
                      onNotification: (_) {
                        _backdrop.invalidate();
                        return false;
                      },
                      // Dock 是悬浮层，内容要能从它下面滚过去，不再在 Shell
                      // 里给页面预扣 96dp 的固定高度；页面自己的 bottomInset
                      // 只负责让最后一行停在 Dock 上方。
                      child: Padding(
                        padding: EdgeInsets.only(bottom: safeBottom),
                        // 四页常驻（KeepAlive）：书架滚到一半滑去探索再滑回来，
                        // 位置和状态都还在。
                        child: PageView(
                          controller: _page,
                          onPageChanged: (i) {
                            if (i != _index) {
                              // 横滑切页：轻档「过格」反馈，与 dock 点选（中档）区分。
                              AppHaptics.light();
                              setState(() => _index = i);
                            }
                            // 横滑切页同样要通知搜索页收键盘
                            searchPageActive.value = i == _searchTab;
                            settingsPageActive.value = i == _settingsTab;
                            _backdrop.invalidate();
                          },
                          children: const [
                            _KeepAlivePage(child: ShelfPage()),
                            _KeepAlivePage(child: RecommendPage()),
                            _KeepAlivePage(child: SearchPage()),
                            _KeepAlivePage(child: SettingsPage()),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              // Dock 的宽度**由格数撑开**（demo 的 `width(IntrinsicSize.Min)`）：
              // 4 格 × 76 + 8 = 312dp，屏幕上左右各留 12dp 只是上限，实际居中
              // 成一条短胶囊。之前是 `left:16 + right:16` 强制拉满屏宽，几乎
              // 横贯整屏 —— 用户说的「dock 大小太难看」就是这个。
              //
              // 底部留白 = demo 的 `navigationBarsPadding() + padding(bottom = 8.dp)`，
              // 就是 8dp，不再叠呼吸感 —— 用户要求「距最底部的边缘数值跟 demo 一样」。
              Positioned(
                left: 12,
                right: 12,
                bottom: 8 + safeBottom,
                child: Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: Layout.dockWidthFor(
                        MediaQuery.sizeOf(context).width - 24,
                        tabs: 4,
                      ),
                    ),
                    child: Opacity(
                      opacity: _dockRaised ? 0 : 1,
                      child: IgnorePointer(
                        ignoring: _dockRaised,
                        child: GlassDock(
                          key: _dockHeroKey,
                          // 顺序与 demo 的 4 项对齐：书架 / 探索 / 搜索 / 设置。
                          // 图标直接照搬 demo 的 Material Icons（选中实心、未选中线框），
                          // 不走 IosIcons 那套 Cupertino 细线映射。
                          items: _dockItems,
                          selected: _index,
                          revision: _index,
                          pageProgress: _pagePos,
                          onChanged: _go,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 飞行期间抬到 Navigator Overlay 最上层的镜像 Dock。
///
/// 位置与 Shell 页同步：Shell 被 Cupertino 转场推走时，它用同一组
/// `secondaryAnimation` 曲线做横向视差；自身的液态玻璃 BackdropFilter 会把
/// 飞行层里从下面穿过的封面实时采样进去。右侧按顶层页左边缘裁掉，避免页面
/// 已经盖上来之后 Dock 还浮在详情页上面。
class _RaisedDockLayer extends StatefulWidget {
  const _RaisedDockLayer({
    required this.routeAnimation,
    required this.items,
    required this.selected,
    required this.pageProgress,
    required this.screenWidth,
    required this.safeBottom,
    required this.onChanged,
    required this.onReady,
  });

  final Animation<double> routeAnimation;
  final List<GlassDockItem> items;
  final int selected;
  final ValueNotifier<double> pageProgress;
  final double screenWidth;
  final double safeBottom;
  final ValueChanged<int> onChanged;
  final VoidCallback onReady;

  @override
  State<_RaisedDockLayer> createState() => _RaisedDockLayerState();
}

class _RaisedDockLayerState extends State<_RaisedDockLayer> {
  late final CurvedAnimation _secondaryCurve;
  final ValueNotifier<bool> _revealed = ValueNotifier<bool>(false);

  @override
  void initState() {
    super.initState();
    _secondaryCurve = CurvedAnimation(
      parent: widget.routeAnimation,
      curve: Curves.linearToEaseOut,
      reverseCurve: Curves.easeInToLinear,
    );
    // 刚挂进 Overlay 时还没布局，GlassSurface 量不到玻璃矩形，第一帧只能
    // 走纯模糊。先隐藏预热一帧，等它按真实矩形建好折射滤镜，再和原 Dock
    // 同一帧交接；否则切换瞬间会少一帧折射，看起来就是 Dock 闪一下。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() {});
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        HeroFlightOcclusion.raisedDockMounted = true;
        _revealed.value = true;
        widget.onReady();
      });
    });
  }

  @override
  void dispose() {
    HeroFlightOcclusion.raisedDockMounted = false;
    _revealed.dispose();
    _secondaryCurve.dispose();
    super.dispose();
  }

  Widget _buildAnimatedDock() {
    return AnimatedBuilder(
      animation: widget.routeAnimation,
      // 只有外层裁切与位移随转场每帧更新，Dock 子树缓存起来不重建：
      // 每帧重建 GlassDock 会让 GlassSurface 重算 ImageFilter，
      // 真机上 BackdropFilter 抖动/闪烁；图标与文字层也不需要反复
      // 重挂。Material 补上 Scaffold 的文字样式，避免 Overlay 里
      // 没有 Material 祖先退回黄色双下划线错误样式。
      child: Material(
        type: MaterialType.transparency,
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: Layout.dockWidthFor(widget.screenWidth - 24, tabs: 4),
            ),
            child: GlassDock(
              items: widget.items,
              selected: widget.selected,
              revision: widget.selected,
              pageProgress: widget.pageProgress,
              onChanged: widget.onChanged,
            ),
          ),
        ),
      ),
      builder: (context, child) {
        // 与 CupertinoPageTransition 的 `_kMiddleLeftTween` 完全一致：
        // 底页向左退 1/3 屏宽，Dock 跟着底页一起走。
        final shift = _secondaryCurve.value * -widget.screenWidth / 3;
        // 飞行读取器先卸载时，按转场进度补出顶层页左边缘：
        // 推入结束进度 1 → 裁成 0 藏起来；返回结束进度 0 → 整屏可见。
        final fallback =
            (1.0 - widget.routeAnimation.value).clamp(0.0, 1.0) *
            widget.screenWidth;
        return ClipRect(
          clipper: _RevealRightClipper(fallbackRight: fallback),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                left: 12,
                right: 12,
                bottom: 8 + widget.safeBottom,
                child: Transform.translate(
                  offset: Offset(shift, 0),
                  child: child,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: IgnorePointer(
        child: SizedBox.expand(
          child: ValueListenableBuilder<bool>(
            valueListenable: _revealed,
            child: _buildAnimatedDock(),
            // 只切透明度，不重建已经预热好的 Dock 子树和滤镜。
            builder: (context, visible, child) =>
                Opacity(opacity: visible ? 1 : 0, child: child),
          ),
        ),
      ),
    );
  }
}

/// 只保留 `x < revealRight` 的屏幕区域。
///
/// [shouldReclip] 恒为 true：父级每帧随转场重建时，顶层页左边缘在 paint
/// 阶段才读得到最新值，必须让 ClipRect 重新取一次裁切矩形。
class _RevealRightClipper extends CustomClipper<Rect> {
  const _RevealRightClipper({required this.fallbackRight});

  final double fallbackRight;

  @override
  Rect getClip(Size size) {
    final raw = HeroFlightOcclusion.revealRight();
    final right = (raw ?? fallbackRight).clamp(0.0, size.width);
    return Rect.fromLTRB(0, 0, right, size.height);
  }

  @override
  bool shouldReclip(covariant _RevealRightClipper oldClipper) => true;
}

/// 让 PageView 的每一页常驻：滑走不销毁，滑回来滚动位置与内部状态都还在。
///
/// `PageView` 默认会用 `addAutomaticKeepAlives`，但那只对「自己声明
/// wantKeepAlive」的子树生效 —— 四个页面都没有混入这个 mixin，所以这里包一层。
class _KeepAlivePage extends StatefulWidget {
  final Widget child;

  const _KeepAlivePage({required this.child});

  @override
  State<_KeepAlivePage> createState() => _KeepAlivePageState();
}

class _KeepAlivePageState extends State<_KeepAlivePage>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}
