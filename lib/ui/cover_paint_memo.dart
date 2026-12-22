/// 「这张封面已经出过图」的进程级记账（v1.32.7）。
///
/// 【为什么需要】
/// `CoverFlowGate` 的排队是为了「冷启动时一张张出」。但下面三种情况里，用户
/// **已经看过**这张图了，再排一次队就是肉眼可见的白闪：
///
///   * `ListView` / `SliverGrid` 把滚出视口的格子回收，滚回来重建；
///   * Hero 飞行落地 —— pop 时目标侧的 `_HeroState` 用无 child 的占位盒，
///     落地后再把子树装回去，`Cover` 整个 State 重建；
///   * 页面切走再切回来（探索页 ← 详情页）。
///
/// 这三种情况字节本来就在 `CoverStore` 内存里，直接同步上屏即可，一帧都不空。
/// 冷启动时集合是空的，顺序派发完全不受影响。
///
/// 【为什么单独一个文件】
/// 记账由 `Cover`（`widgets.dart`）写，但必须能被 `CoverFlowGate.reset()`
/// 一起清掉（测试隔离）。放进 `widgets.dart` 会让 `cover_flow_gate.dart`
/// 反向依赖 UI 层，循环。这里放在中间，两边都只依赖它。
library;

/// 已经出过一次图的封面地址集合。
class CoverPaintMemo {
  CoverPaintMemo._();

  static final Set<String> _painted = <String>{};

  /// 这张图以前画过（重建时可以直接同步上屏，不必排队）。
  static bool has(String url) => _painted.contains(url);

  /// 记一笔：这张图已经上过屏。
  static void mark(String url) {
    if (url.isEmpty) return;
    _painted.add(url);
  }

  /// 复位（测试隔离用；进程内真实使用时永不调用）。
  ///
  /// 由 [CoverFlowGate.reset] 转发，保证「闸门干净」= 「记账也干净」——
  /// 否则上一条用例画过的 url 会在下一条用例里跳过排队，看起来像闸门失灵。
  static void clear() => _painted.clear();

  /// 当前记账条数（诊断 / 测试用）。
  static int get size => _painted.length;
}