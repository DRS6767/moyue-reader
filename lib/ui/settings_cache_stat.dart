import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../core/bus.dart';

/// 一轮「下载」统计的结果：文件数与字节数。
typedef CacheStatResult = ({int files, int bytes});

/// 设置页「下载」一行背后的统计调度（性能卡 A3）。
///
/// 设置页常驻在 Shell 的 PageView 里（KeepAlive），又监听全局 `app`：阅读
/// 进度、搜索、下载、PDF 进度……任何一处通知都会让它 400ms 后重新扫一遍
/// 磁盘。可这个页面大多数时候根本不在台前——用户在书架看书时，一个看不见
/// 的页面在后台反复扫盘。
///
/// 规则：
///  · 「被选中 + 没被别的路由盖住 + App 在前台」才算可见；只有可见时才
///    重建、才统计；
///  · 触发条件只看 [revision]（缓存内容版本）：只有真的写入 / 删除了缓存
///    文件版本才变，阅读进度、搜索历史之类的全局通知不再引起扫盘；
///  · 不可见期间只记脏标记，回到台前最多补一次；
///  · 重新进入页面、回到前台、从二级页返回、手动刷新走 [calibrate] 校准，
///    兜住第一版还没埋点的写入口；
///  · 统计进行中又来了变化，结束后补一次（以前忙时直接 return，会丢掉
///    最后一次更新）；
///  · 任一部分失败都不发布半截数字，保留上次有效值，等下一次变化 / 回到
///    页面再试，不自己定时重试。
///
/// 页面只需要：`attach()`、在 `didChangeDependencies` 里 [bindRoute]、
/// `addListener(setState)`、`dispose()`，以及读 [files] / [bytes] / [ready]。
class CacheStatsController extends ChangeNotifier
    with WidgetsBindingObserver, RouteAware {
  CacheStatsController({
    required this.measure,
    required this.revision,
    required this.active,
    this.debounce = const Duration(milliseconds: 400),
  });

  /// 真正去数磁盘。抛异常 = 这一轮失败。
  final Future<CacheStatResult> Function() measure;

  /// 缓存内容版本（[revision]）。只有值真的变了才算「缓存变了」。
  final ValueListenable<int> revision;

  /// Shell 选中的是不是设置页。
  final ValueListenable<bool> active;

  final Duration debounce;

  int _seenRevision = 0;
  bool _wasVisible = false;

  int _files = 0;
  int _bytes = 0;
  bool _ready = false;

  int get files => _files;
  int get bytes => _bytes;

  /// 是否已经拿到过一份完整统计。之前「下载」一行该显示占位，而不是 0 项。
  bool get ready => _ready;

  bool _selected = false;
  bool _covered = false;
  bool _foreground = true;

  /// 用户此刻能不能看到这一行。
  bool get visible => _selected && !_covered && _foreground;

  /// 自上次统计完成后缓存变过（或从没统计过）。
  bool _dirty = true;

  /// 每次变化加一。统计结束时对不上号，说明统计中途又有变化。
  int _rev = 0;

  /// 隐藏期间攒下的界面变化还没重建到页面上。
  bool _rebuildPending = false;
  bool _busy = false;
  Timer? _timer;
  bool _attached = false;
  bool _routeBound = false;
  bool _disposed = false;

  /// 开始监听。挂上时不扫盘——页面可能只是被预建、用户根本没进来；
  /// 就算此刻已经可见，也等防抖过去再统计。
  void attach() {
    if (_attached || _disposed) return;
    _attached = true;
    WidgetsBinding.instance.addObserver(this);
    _selected = active.value;
    _seenRevision = revision.value;
    active.addListener(_onActiveChanged);
    revision.addListener(_onRevisionChanged);
    if (visible) {
      _wasVisible = true;
      _schedule();
    }
  }

  /// 订阅路由观察者：被别的页面盖住 / 盖住的页面退回来。
  void bindRoute(ModalRoute<dynamic> route) {
    if (_routeBound || _disposed) return;
    appRouteObserver.subscribe(this, route);
    _routeBound = true;
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    if (_attached) {
      WidgetsBinding.instance.removeObserver(this);
      active.removeListener(_onActiveChanged);
      revision.removeListener(_onRevisionChanged);
    }
    if (_routeBound) appRouteObserver.unsubscribe(this);
    super.dispose();
  }

  /// 缓存内容真的变了（版本自增）。可见：防抖后重建并统计；不可见：只记脏标记。
  void _onRevisionChanged() {
    final v = revision.value;
    if (v == _seenRevision) return;
    _seenRevision = v;
    _markChanged();
  }

  /// 「我知道数字该变了」的入口，比如下载管理页返回之后。
  void markDirty() => _markChanged();

  /// 校准：重新进入 / 回前台 / 从二级页返回 / 手动刷新时调用。
  ///
  /// 与 [markDirty] 等价，语义上表示「没有观察到版本变化也得补一次」——
  /// 第一版缓存写入口未必全部埋点，靠这些时机兜底。
  void calibrate() => _markChanged();

  void _markChanged() {
    if (_disposed) return;
    _dirty = true;
    _rebuildPending = true;
    _rev++;
    if (visible) _schedule();
  }

  void _onActiveChanged() {
    _selected = active.value;
    _onVisibilityChanged();
  }

  @override
  void didPushNext() {
    _covered = true;
    _onVisibilityChanged();
  }

  @override
  void didPopNext() {
    _covered = false;
    _onVisibilityChanged();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // inactive（权限弹窗、下拉通知栏）页面还看得见，不算离开。
    final foreground =
        state != AppLifecycleState.paused && state != AppLifecycleState.hidden;
    if (foreground == _foreground) return;
    _foreground = foreground;
    _onVisibilityChanged();
  }

  void _onVisibilityChanged() {
    if (_disposed) return;
    final now = visible;
    if (!now) {
      _wasVisible = false;
      // 切走 / 被盖住 / 退后台：撤销还没触发的刷新。在途的统计照常跑完，
      // 只更新内存里的数字，不再连带重建或排下一次。
      _timer?.cancel();
      _timer = null;
      return;
    }
    if (!_wasVisible) {
      _wasVisible = true;
      // 回到台前先校准一次：隐藏期间可能有过未埋点的文件改动。
      // 校准只把数字标脏，不额外计一次界面变化（界面变化由 _rebuildPending 记）。
      _dirty = true;
    }
    // 先把隐藏期间攒下的界面变化显示出来；统计等翻页动画过去再补。
    if (_rebuildPending) {
      _rebuildPending = false;
      notifyListeners();
    }
    if (_dirty) _schedule();
  }

  void _schedule() {
    _timer?.cancel();
    _timer = Timer(debounce, () {
      _timer = null;
      if (_disposed || !visible) return;
      // 整页重建也并进这次防抖：连续操作只重建一次。
      if (_rebuildPending) {
        _rebuildPending = false;
        notifyListeners();
      }
      unawaited(_scan());
    });
  }

  Future<void> _scan() async {
    if (_busy) return;
    _busy = true;
    final rev = _rev;
    CacheStatResult? result;
    try {
      result = await measure();
    } catch (_) {
      // 失败：不发布半截数字，也不定时重试，等下一次变化再来。
    }
    _busy = false;
    if (_disposed) return;
    if (result == null) {
      _dirty = true;
      return;
    }
    _dirty = rev != _rev;
    final changed =
        _ready && (result.files != _files || result.bytes != _bytes);
    final first = !_ready;
    _files = result.files;
    _bytes = result.bytes;
    _ready = true;
    if (visible && (first || changed)) notifyListeners();
    // 统计中途有变化：这一份可能已经旧了，可见时补一次。
    if (_dirty && visible) _schedule();
  }
}
