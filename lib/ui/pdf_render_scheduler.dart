/// PDF 页图渲染调度器（B2）：滑条、PageView、首次打开、双页伙伴共用一条链路。
///
/// 【解决什么】
/// 旧版每次滑动都从前两页开始逐页 `_ensure`，200 次快跳时中间页抢在目标页
/// 前面提交到原生通道；`_pages` 没有内存上限，读越多常驻越多。本调度器把
/// 「要哪些页」「先出哪页」「结果归谁」「内存留哪些」收口到一处：
///
/// * **优先级**：当前页 → 同屏另一页 → 邻页（按距离）。每次视口变化重建
///   待办集合，合并重复页，过时待办出队；已在飞的结果按归属校验后丢弃或复用。
/// * **通道闸门**：磁盘缓存读取允许有界并发（默认 2），跨原生通道的渲染
///   一次只放行 1 个。
/// * **生命周期归属**：结果按文档实例、页号、有效像素宽度、内容版本区分；
///   异步读 / 渲染 / 显示 / 写盘 / 关闭前后都查归属，迟到结果直接丢弃。
/// * **内存双上限**：可见页钉住保留，邻页按距离 + 最近使用淘汰；页数与字节
///   双上限；单张可见跨页超预算时只保留可见页并记录峰值字节。
///
/// 纯 Dart：原生通道与磁盘缓存都走可注入接口，可离线单测（
/// `test/pdf_render_scheduler_test.dart`）。
library;

import 'dart:async';
import 'dart:typed_data';

/// 一页图的身份与内存记录。
class PdfPageImage {
  final int index;
  final Uint8List bytes;
  final int pixelWidth;
  final int contentVersion;
  final int lastUsedTick;

  const PdfPageImage({
    required this.index,
    required this.bytes,
    required this.pixelWidth,
    required this.contentVersion,
    required this.lastUsedTick,
  });

  int get byteCount => bytes.lengthInBytes;
}

/// 一次渲染 / 缓存读取的身份。页号之外，宽度与内容版本不同就不能复用同一张图。
class PdfRequest {
  final String docId;
  final int index;
  final int pixelWidth;
  final int contentVersion;

  const PdfRequest({
    required this.docId,
    required this.index,
    required this.pixelWidth,
    required this.contentVersion,
  });
}

/// 可注入的原生渲染通道。生产实现走 `PdfBridge.page`，测试用假渲染器。
abstract class PdfRenderSink {
  Future<Uint8List> render(PdfRequest request);
}

/// 可注入的磁盘缓存。生产实现走 `PdfPageCache`，测试用假缓存。
abstract class PdfDiskSink {
  Future<Uint8List?> read(PdfRequest request);
  Future<void> write(PdfRequest request, Uint8List bytes);
  Future<void> trim(String docId, Set<int> keep, {required int pixelWidth});
}

/// 调度器配置。
class PdfSchedulerConfig {
  /// 常驻页数上限（可见页不计入淘汰，但超字节预算时另算）。
  final int maxResidentPages;

  /// 常驻字节上限。
  final int maxResidentBytes;

  /// 磁盘读取并发上限（原生渲染闸门固定为 1，不在此列）。
  final int cacheConcurrency;

  const PdfSchedulerConfig({
    this.maxResidentPages = 12,
    this.maxResidentBytes = 24 * 1024 * 1024,
    this.cacheConcurrency = 2,
  });
}

class PdfRenderScheduler {
  PdfRenderScheduler({
    required this.docId,
    required this.renderSink,
    required this.diskSink,
    this.config = const PdfSchedulerConfig(),
  });

  final String docId;
  final PdfRenderSink renderSink;
  final PdfDiskSink diskSink;
  final PdfSchedulerConfig config;

  /// 页数由文档打开后回填；越界页号直接丢弃，不提交。
  int pageCount = 0;

  /// 出图回调：页号 + 有效字节。
  void Function(int index, Uint8List bytes)? onReady;

  /// 淘汰回调：页号被移出常驻（页面侧同步移除显示）。
  void Function(int index)? onEvict;

  // ---------------- 内部状态 ----------------

  int _pixelWidth = 0;
  int _contentVersion = 0;
  bool _closed = false;

  /// 同屏可见页（按优先级顺序：当前页、伙伴页）。
  List<int> _visible = const [];

  /// 邻页（按距离由近到远）。
  List<int> _neighbors = const [];

  /// 待办队列（已排序）。
  final List<int> _pending = [];

  /// 已排队 / 在飞的页（去重，防止同页并发提交两次）。
  final Set<int> _loading = <int>{};

  /// 等待原生渲染的页。
  final List<int> _renderQueue = [];

  bool _renderInFlight = false;
  int? _activePage;

  int _cacheReadActive = 0;

  final Map<int, PdfPageImage> _resident = <int, PdfPageImage>{};
  final Map<int, int> _failures = <int, int>{};
  int _lruTick = 0;

  // ---------------- 诊断计数（测试 / 观察用） ----------------

  int renderSubmitCount = 0;
  int renderSuccessCount = 0;
  int renderDiscardedCount = 0;
  int cacheHitCount = 0;
  int cacheMissCount = 0;
  int evictCount = 0;
  int peakResidentBytes = 0;

  int get pendingCount => _pending.length;
  int get loadingCount => _loading.length;
  int get residentPageCount => _resident.length;
  int get residentBytes =>
      _resident.values.fold<int>(0, (sum, e) => sum + e.byteCount);

  Set<int> get residentPages => Set<int>.unmodifiable(_resident.keys);

  /// 常驻条目（测试 / 观察用）。
  PdfPageImage? residentImage(int index) => _resident[index];

  bool get isClosed => _closed;

  /// 文档实例 / 页数回填。换文档由调用方新建调度器；这里只做范围登记。
  void configureDoc({required int count}) {
    pageCount = count;
  }

  /// 视口变化：重建待办、按优先级排序、淘汰过时待办，并刷新内存身份。
  ///
  /// [visible] 按优先级排序（当前页在前，双页伙伴紧随其后）；
  /// [neighbors] 按距离由近到远。越界页号直接忽略。
  void updateViewport({
    required List<int> visible,
    required List<int> neighbors,
    required int pixelWidth,
    int contentVersion = 0,
  }) {
    if (_closed) return;

    bool inRange(int p) => p >= 0 && p < pageCount;
    final v = visible.where(inRange).toList();
    final n = neighbors.where(inRange).toList();

    // 宽度 / 内容版本变化：旧身份的常驻图不能复用（错误画质、旧文件页图）。
    if (pixelWidth != _pixelWidth || contentVersion != _contentVersion) {
      _pixelWidth = pixelWidth;
      _contentVersion = contentVersion;
      _resident.removeWhere((p, img) {
        final stale = img.pixelWidth != pixelWidth ||
            img.contentVersion != contentVersion;
        if (stale) onEvict?.call(p);
        return stale;
      });
    } else {
      _pixelWidth = pixelWidth;
      _contentVersion = contentVersion;
    }

    _visible = v;
    _neighbors = n;
    final wanted = <int>{...v, ...n};

    // 保留仍需要的排队项；过时待办出队并释放加载标记（在飞的那一页除外，
    // 它要等结果到达后按归属校验丢弃）。
    final kept = <int>[];
    for (final p in _pending) {
      if (wanted.contains(p)) {
        kept.add(p);
      } else {
        if (!_renderInFlight || _activePage != p) _loading.remove(p);
      }
    }

    // 新待办：没在加载、也不在常驻。
    final ordered = <int>[...v, ...n];
    final toAdd = <int>[];
    for (final p in ordered) {
      if (!wanted.contains(p)) continue;
      if (_loading.contains(p) || _resident.containsKey(p)) continue;
      if (!toAdd.contains(p) && !kept.contains(p)) toAdd.add(p);
    }

    _pending
      ..clear()
      ..addAll(kept)
      ..addAll(toAdd);

    // 邻页范围外的常驻图按内存规则淘汰。
    enforceMemory();
    _dispatch();
  }

  /// 主动失效某页（缓存损坏、换文件等）。
  void invalidatePage(int index) {
    _resident.remove(index);
    _failures.remove(index);
  }

  /// 关闭：清待办，在飞结果到达时一律丢弃。
  void close() {
    _closed = true;
    _pending.clear();
    _renderQueue.clear();
    _loading.clear();
    _visible = const [];
    _neighbors = const [];
    _resident.clear();
    _failures.clear();
  }

  // ---------------- 调度 ----------------

  void _dispatch() {
    if (_closed) return;
    _dispatchCache();
    _dispatchRender();
  }

  /// 磁盘读取有界并发：命中直接交付，未命中进原生渲染队列。
  void _dispatchCache() {
    while (_cacheReadActive < config.cacheConcurrency && _pending.isNotEmpty) {
      final p = _pending.removeAt(0);
      if (!_loading.contains(p)) _loading.add(p);
      _cacheReadActive++;
      final req = _requestOf(p);
      diskSink.read(req).then((bytes) {
        _cacheReadActive--;
        if (_closed) return;
        if (bytes != null && bytes.isNotEmpty) {
          cacheHitCount++;
          _deliver(p, bytes, fromCache: true);
          _loading.remove(p);
        } else {
          cacheMissCount++;
          _enqueueRender(p);
        }
        _dispatch();
      }).catchError((_) {
        // 缓存损坏：只失效这一条目，按未命中走原生渲染。
        _cacheReadActive--;
        if (_closed) return;
        _resident.remove(p);
        _enqueueRender(p);
        _dispatch();
      });
    }
  }

  void _enqueueRender(int p) {
    if (!_renderQueue.contains(p)) _renderQueue.add(p);
  }

  /// 原生渲染闸门：一次只放行 1 个。
  void _dispatchRender() {
    if (_closed || _renderInFlight) return;
    while (_renderQueue.isNotEmpty) {
      final p = _renderQueue.removeAt(0);
      if (!_stillWanted(p) && !_resident.containsKey(p)) {
        _loading.remove(p);
        continue;
      }
      _renderInFlight = true;
      _activePage = p;
      renderSubmitCount++;
      final req = _requestOf(p);
      renderSink.render(req).then((bytes) {
        _renderInFlight = false;
        _activePage = null;
        _onRenderOk(p, bytes);
      }).catchError((_) {
        _renderInFlight = false;
        _activePage = null;
        _onRenderFail(p);
      });
      return;
    }
  }

  bool _stillWanted(int p) =>
      _visible.contains(p) || _neighbors.contains(p);

  PdfRequest _requestOf(int p) => PdfRequest(
        docId: docId,
        index: p,
        pixelWidth: _pixelWidth,
        contentVersion: _contentVersion,
      );

  /// 渲染成功：归属校验通过才交付；迟到 / 换文档 / 错宽旧图一律丢弃。
  void _onRenderOk(int p, Uint8List bytes) {
    if (_closed) {
      renderDiscardedCount++;
      _loading.remove(p);
      return;
    }
    final img = _resident[p];
    final staleIdentity = img != null &&
        (img.pixelWidth != _pixelWidth ||
            img.contentVersion != _contentVersion);
    if (staleIdentity) {
      renderDiscardedCount++;
      _loading.remove(p);
      _dispatch();
      return;
    }
    if (!_stillWanted(p) && !_resident.containsKey(p)) {
      // 结果过时：不再展示，也不留存。
      renderDiscardedCount++;
      _loading.remove(p);
      _dispatch();
      return;
    }
    renderSuccessCount++;
    _loading.remove(p);
    _failures.remove(p);
    _deliver(p, bytes, fromCache: false);
    // 先显示有效字节，再尽力写盘；写盘失败不能挡住已渲染页面。
    unawaited(diskSink.write(_requestOf(p), bytes).catchError((_) {}));
    _dispatch();
  }

  void _onRenderFail(int p) {
    if (_closed) {
      _loading.remove(p);
      return;
    }
    _loading.remove(p);
    _failures[p] = (_failures[p] ?? 0) + 1;
    // 失败页可重试：下一次视口仍需要它时重新入队。
    _dispatch();
  }

  void _deliver(int p, Uint8List bytes, {required bool fromCache}) {
    if (_closed) return;
    if (!_stillWanted(p) && !_resident.containsKey(p)) {
      // 等待期间视口已移走：旧结果不落内存、不展示。
      _loading.remove(p);
      return;
    }
    _resident[p] = PdfPageImage(
      index: p,
      bytes: bytes,
      pixelWidth: _pixelWidth,
      contentVersion: _contentVersion,
      lastUsedTick: ++_lruTick,
    );
    onReady?.call(p, bytes);
    if (!fromCache) enforceMemory();
  }

  // ---------------- 内存上限 ----------------

  /// 可见页钉住；邻页按距离 + LRU 淘汰。页数与字节双上限。
  void enforceMemory() {
    if (_closed) return;
    final pinned = Set<int>.of(_visible);
    final wanted = <int>{..._visible, ..._neighbors};

    var total = residentBytes;
    if (total > peakResidentBytes) peakResidentBytes = total;

    int distanceToVisible(int p) {
      if (pinned.isEmpty) return 999999;
      var d = 999999;
      for (final v in _visible) {
        final dd = (p - v).abs();
        if (dd < d) d = dd;
      }
      return d;
    }

    final evictable = _resident.keys
        .where((k) => !pinned.contains(k))
        .toList()
      ..sort((a, b) {
        final da = distanceToVisible(a);
        final db = distanceToVisible(b);
        if (da != db) return da - db; // 远的先淘汰
        return (_resident[a]!.lastUsedTick - _resident[b]!.lastUsedTick);
      });

    while ((_resident.length > config.maxResidentPages ||
            total > config.maxResidentBytes) &&
        evictable.isNotEmpty) {
      final victim = evictable.removeAt(0);
      final img = _resident.remove(victim);
      if (img != null) {
        total -= img.byteCount;
        evictCount++;
        onEvict?.call(victim);
      }
    }

    // 可见跨页本身超预算：只保留最优先的可见页，其余可见页也让出来，
    // 峰值字节已在上面记录。
    if (total > config.maxResidentBytes) {
      final keep = _visible.isEmpty ? null : _visible.first;
      for (final p in _resident.keys.toList()) {
        if (keep != null && p == keep) continue;
        final img = _resident.remove(p);
        if (img != null) {
          total -= img.byteCount;
          evictCount++;
          onEvict?.call(p);
        }
      }
    }

    // 邻页范围外的常驻条目也清出内存（磁盘 trim 由调用方按 keep 集合触发）。
    for (final p in _resident.keys.toList()) {
      if (!wanted.contains(p)) {
        final img = _resident.remove(p);
        if (img != null) {
          total -= img.byteCount;
          evictCount++;
          onEvict?.call(p);
        }
      }
    }
  }

  /// 磁盘 trim：只保留当前视口集合（合并到最新视口，不逐次扫目录）。
  Future<void> trimDisk() async {
    if (_closed) return;
    await diskSink.trim(
      docId,
      <int>{..._visible, ..._neighbors},
      pixelWidth: _pixelWidth,
    );
  }
}
