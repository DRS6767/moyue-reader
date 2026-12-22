/*
   Copyright 2012 Harri Smatt

   Licensed under the Apache License, Version 2.0 (the "License");
   you may not use this file except in compliance with the License.
   You may obtain a copy of the License at

       http://www.apache.org/licenses/LICENSE-2.0

   Unless required by applicable law or agreed to in writing, software
   distributed under the License is distributed on an "AS IS" BASIS,
   WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
   See the License for the specific language governing permissions and
   limitations under the License.
 */

import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'curl/curl_page.dart';
import 'curl/curl_renderer.dart';
import 'curl/curl_view.dart';

/// 「书本翻页」的外部遥控器：点击翻页 / 音量键 / 助手翻页都走这里。
class BookCurlController {
  _BookCurlViewState? _state;

  /// 翻一页。[dir] > 0 下一页，< 0 上一页，0 不动。
  void turn(int dir) {
    if (dir == 0) {
      return;
    }
    _state?.turn(dir > 0);
  }

  bool get isAnimating => _state?._engine.animate ?? false;
}

typedef BookCurlPageBuilder = Widget Function(
  BuildContext context,
  int viewIndex,
  bool rightHalf,
);

/// 「书本翻页」视图：原版 harism/android_page_curl 的 Flutter 版。
///
///   · 手机 / 单页：[CurlRenderer.showOnePage]，只用原版右页那套卷曲；
///   · 平板 / 双页：[CurlRenderer.showTwoPages]，原版摊开成书的那套。
///
/// 页面内容还是 Flutter widget：这一层把它们按页码挂进一个不可见的 deck，
/// 每页套 [RepaintBoundary]，post-frame 用 `toImageSync` 抓成贴图喂给引擎；
/// 真正上屏的是最上面那个 painter（`Canvas.drawVertices` + `ImageShader`）。
/// 贴图没抓齐时 painter 什么都不画，底下的 deck widget 顶着，所以不会闪白。
class BookCurlView extends StatefulWidget {
  const BookCurlView({
    super.key,
    required this.pageCount,
    required this.index,
    required this.dual,
    required this.paperColor,
    required this.pageBuilder,
    required this.onIndexChanged,
    this.controller,
    this.contentRevision,
  });

  /// view 数（含章节首尾的占位页）。
  final int pageCount;

  /// 当前 view（双页时一个 view = 一整屏左右两页）。
  final int index;

  /// 双页（平板摊开成书）还是单页。
  final bool dual;

  /// 纸色：引擎清屏用（只有缺页那一角会露出来）。
  final Color paperColor;

  /// 取某一 view 的左半页 / 右半页（单页时 [rightHalf] 恒为 false）。
  final BookCurlPageBuilder pageBuilder;

  /// 翻页动画真正结束时回调，参数是新的 view 序号。
  final ValueChanged<int> onIndexChanged;

  final BookCurlController? controller;

  /// 页面内容版本（朗读高亮、划线、主题等）。变化时丢弃缓存贴图重新抓图，
  /// 否则卷曲画面上永远是旧的一帧文字。
  final Object? contentRevision;

  @override
  State<BookCurlView> createState() => _BookCurlViewState();
}

typedef _PlateKey = ({int view, bool right});

/// 贴图捕获时记录的边界信息：逻辑尺寸 + 像素比。尺寸 / DPR 变化后旧纵横比、
/// 旧分辨率的贴图必须重抓，否则旋转 / 分屏 / 显示缩放会残留旧帧。
typedef _PlateMeta = ({Size size, double dpr});

class _DeckEntry {
  const _DeckEntry(this.view, this.right, this.rect);

  final int view;
  final bool right;
  final ui.Rect rect;

  _PlateKey get key => (view: view, right: right);
}

class _BookCurlViewState extends State<BookCurlView>
    with SingleTickerProviderStateMixin {
  late final CurlViewEngine _engine;
  late final Ticker _ticker;
  late final _PlateProvider _provider;

  final Map<_PlateKey, GlobalKey> _keys = <_PlateKey, GlobalKey>{};
  final Map<_PlateKey, ui.Image> _plates = <_PlateKey, ui.Image>{};

  /// 每张贴图捕获时的边界信息，和 [_plates] 一一对应。
  final Map<_PlateKey, _PlateMeta> _plateMeta = <_PlateKey, _PlateMeta>{};

  /// 延迟释放的旧贴图：引擎网格仍引用、或引擎正忙时不能直接 dispose，
  /// 先挂在这里，等空闲且不再被引用时回收（优先级：不崩溃、不黑帧）。
  final List<ui.Image> _pendingDispose = <ui.Image>[];

  Size _size = Size.zero;

  /// 上次布局时记录的像素比，配合 [_size] 在 build 阶段发现 DPR 变化。
  double _lastDpr = 1.0;
  bool _captureScheduled = false;
  bool _deferredRender = false;
  /// 引擎的纯几何重绘信号：拖拽/动画每帧只通知 [CustomPainter] 重画，
  /// 不再 setState 重建整棵底页 deck 和 pageBuilder。
  final ValueNotifier<int> _repaintTick = ValueNotifier<int>(0);
  bool _dragging = false;
  bool _pendingContentRefresh = false;
  Offset? _down;
  Offset _last = Offset.zero;

  /// 测试可见：成功抓图（含尺寸 / DPR 变化后的重抓）次数，不影响运行行为。
  @visibleForTesting
  int testCaptureCount = 0;

  // ---- 引擎页码 ↔ view 序号 ----------------------------------------------
  //
  // 原版里「页码 = 右页那张纸的序号」，左页是上一张纸的背面，所以第 0 屏没有
  // 左页。阅读器的第 0 个 view 左右两半都是真页面，于是双页模式把引擎页码
  // 整体 +1、页数也 +1：
  //   引擎第 s 张纸：正面 = view(s-1) 的右半页，背面 = view(s) 的左半页；
  //   引擎页码 e = v + 1 时，左页 = view v 左半、背面；右页 = view v 右半。
  // 单页模式左页整个在屏幕外，不需要偏移：第 s 张纸正面 = view s。
  // 单页的背面例外：不是下一张纸，而是**这一页自己的镜像**（见 _PlateProvider）。

  int _toEngineIndex(int view) => widget.dual ? view + 1 : view;

  int _fromEngineIndex(int engine) => widget.dual ? engine - 1 : engine;

  int get _enginePageCount =>
      widget.dual ? widget.pageCount + 1 : widget.pageCount;

  @override
  void initState() {
    super.initState();
    _provider = _PlateProvider(this);
    _engine = CurlViewEngine(_provider);
    _engine.onRequestRender = _requestRender;
    _engine.onIndexChanged = (int engine) {
      if (!mounted) {
        return;
      }
      widget.onIndexChanged(_fromEngineIndex(engine));
    };
    // 最后一页不允许再卷（否则页码会越界）。
    _engine.setAllowLastPageCurl(false);
    _engine.setBackgroundColor(widget.paperColor.toARGB32());
    _engine.setPaperColor(widget.paperColor);
    _engine.setViewMode(
        widget.dual ? CurlRenderer.showTwoPages : CurlRenderer.showOnePage);
    _engine.setCurrentIndex(_toEngineIndex(widget.index));
    _ticker = createTicker(_onTick);
    widget.controller?._state = this;
  }

  @override
  void didUpdateWidget(covariant BookCurlView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.controller != oldWidget.controller) {
      oldWidget.controller?._state = null;
      widget.controller?._state = this;
    }
    if (widget.paperColor != oldWidget.paperColor) {
      _engine.setBackgroundColor(widget.paperColor.toARGB32());
      _engine.setPaperColor(widget.paperColor);
    }
    final bool modeChanged = widget.dual != oldWidget.dual;
    final int engineIndex = _toEngineIndex(widget.index);
    final bool indexChanged = engineIndex != _engine.currentIndex;
    final bool countChanged = widget.pageCount != oldWidget.pageCount;
    final bool contentChanged =
        widget.contentRevision != oldWidget.contentRevision;
    if (modeChanged || indexChanged || countChanged) {
      // 外部改页码 / 换章节 / 切单双页：把正在进行的翻页收掉，整套贴图重抓。
      _engine.cancelCurl();
      if (modeChanged) {
        _engine.setViewMode(widget.dual
            ? CurlRenderer.showTwoPages
            : CurlRenderer.showOnePage);
      }
      _engine.clearTextures();
      _engine.setCurrentIndex(engineIndex);
      _dropAllPlates();
      _dragging = false;
      _down = null;
      _pendingContentRefresh = false;
    } else if (contentChanged) {
      if (_engine.busy) {
        // 正在卷/拖：等这一下结束再换贴图，免得半途把网格手里的图回收掉。
        _pendingContentRefresh = true;
      } else {
        _refreshContent();
      }
    }
  }

  /// 页面内容变了（朗读高亮推进等）：清掉旧贴图，下一帧按新内容重抓。
  void _refreshContent() {
    _pendingContentRefresh = false;
    _engine.cancelCurl();
    _engine.clearTextures();
    _dropAllPlates();
    _dragging = false;
    _down = null;
    _scheduleCapture();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _repaintTick.dispose();
    _engine.onRequestRender = null;
    _engine.onIndexChanged = null;
    widget.controller?._state = null;
    for (final ui.Image image in _plates.values) {
      image.dispose();
    }
    _plates.clear();
    for (final ui.Image image in _pendingDispose) {
      image.dispose();
    }
    _pendingDispose.clear();
    super.dispose();
  }

  // ---- 渲染调度 ----------------------------------------------------------

  void _requestRender() {
    if (!mounted) {
      return;
    }
    final SchedulerPhase phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.persistentCallbacks ||
        phase == SchedulerPhase.midFrameMicrotasks) {
      // build / layout 里不能直接改通知对象（setSize 就是在 build 里调的），
      // 排到这一帧结束之后只通知 painter 重画。
      if (_deferredRender) {
        return;
      }
      _deferredRender = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _deferredRender = false;
        if (mounted) {
          _repaintTick.value++;
        }
      });
      return;
    }
    _repaintTick.value++;
  }

  void _onTick(Duration _) {
    if (!mounted) {
      return;
    }
    _engine.onDrawFrame();
    if (!_engine.animate) {
      _ticker.stop();
      if (_pendingContentRefresh && !_engine.busy && mounted) {
        _refreshContent();
      } else {
        _drainPendingDispose();
      }
    }
  }

  void _ensureTicker() {
    if (!_ticker.isActive) {
      _ticker.start();
    }
  }

  // ---- 贴图 --------------------------------------------------------------

  /// 引擎要画的那几屏（按原版 updatePages / startCurl 的取页范围）：
  /// 静止时左 = 本屏左页、右 = 本屏右页；往右翻要露出下一屏的左右两页；
  /// 往左翻要露出上一屏的左右两页。
  List<_DeckEntry> _deckEntries() {
    final int v = _fromEngineIndex(_engine.currentIndex);
    final ui.Rect left = _engine.renderer.pageRectPixels(CurlRenderer.pageLeft);
    final ui.Rect right =
        _engine.renderer.pageRectPixels(CurlRenderer.pageRight);
    final List<_DeckEntry> out = <_DeckEntry>[];
    // 当前屏排最后（盖在最上面）：贴图没抓齐时 painter 不画，露出的是当前页。
    for (final int view in <int>[v - 1, v + 1, v]) {
      if (view < 0 || view >= widget.pageCount) {
        continue;
      }
      if (widget.dual) {
        out.add(_DeckEntry(view, false, left));
        out.add(_DeckEntry(view, true, right));
      } else {
        out.add(_DeckEntry(view, false, right));
      }
    }
    return out;
  }

  void _syncKeys(List<_DeckEntry> deck) {
    for (final _DeckEntry e in deck) {
      _keys.putIfAbsent(e.key, () => GlobalKey());
    }
    if (_keys.length > deck.length + 6) {
      final Set<_PlateKey> alive = <_PlateKey>{for (final e in deck) e.key};
      _keys.removeWhere((_PlateKey k, _) => !alive.contains(k));
    }
  }

  void _scheduleCapture() {
    if (_captureScheduled) {
      return;
    }
    _captureScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _captureScheduled = false;
      if (!mounted) {
        return;
      }
      final bool got = _captureNow();
      _prunePlates();
      if (got) {
        // 新贴图到手：空闲时把贴图重新喂一遍网格（否则网格里还是 null）。
        if (!_engine.busy) {
          _engine.updatePages();
        }
        setState(() {});
      }
    });
  }

  /// 某张已有贴图是否仍匹配当前边界尺寸 / 像素比；不匹配就算过期要重抓。
  bool _isFresh(_DeckEntry e, double dpr) {
    final _PlateMeta? meta = _plateMeta[e.key];
    if (meta == null) {
      return false;
    }
    final RenderObject? ro = _keys[e.key]?.currentContext?.findRenderObject();
    if (ro is! RenderRepaintBoundary) {
      return false;
    }
    if (meta.size != ro.size) {
      return false;
    }
    return (meta.dpr - dpr).abs() <= 1e-6;
  }

  bool _captureNow() {
    final double dpr =
        (MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0).clamp(1.0, 3.0);
    bool got = false;
    for (final _DeckEntry e in _deckEntries()) {
      if (_isFresh(e, dpr)) {
        continue;
      }
      final RenderObject? ro = _keys[e.key]?.currentContext?.findRenderObject();
      if (ro is! RenderRepaintBoundary) {
        continue;
      }
      if (ro.size.width < 4 || ro.size.height < 4) {
        continue;
      }
      try {
        final ui.Image image = ro.toImageSync(pixelRatio: dpr);
        final ui.Image? old = _plates[e.key];
        _plates[e.key] = image;
        _plateMeta[e.key] = (size: ro.size, dpr: dpr);
        if (old != null) {
          // 引擎网格还引用着旧图、或正在卷 / 拖：不能立刻 dispose，延迟回收。
          _releaseLater(old);
        }
        testCaptureCount++;
        got = true;
      } catch (_) {
        // 这一帧没画出来，下一帧再来。
      }
    }
    return got;
  }

  void _ensurePlates() {
    final List<_DeckEntry> deck = _deckEntries();
    final double dpr =
        (MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0).clamp(1.0, 3.0);
    if (deck.every((_DeckEntry e) => _isFresh(e, dpr))) {
      return;
    }
    _captureNow();
  }

  void _dropAllPlates() {
    for (final ui.Image image in _plates.values) {
      image.dispose();
    }
    _plates.clear();
    _plateMeta.clear();
    for (final ui.Image image in _pendingDispose) {
      image.dispose();
    }
    _pendingDispose.clear();
  }

  /// 旧图不能立刻 dispose 时先挂起，等空闲且不再被网格引用时回收。
  void _releaseLater(ui.Image image) {
    if (_engine.busy || _engine.referencedTextures.contains(image)) {
      _pendingDispose.add(image);
    } else {
      image.dispose();
    }
  }

  void _drainPendingDispose() {
    if (_pendingDispose.isEmpty || _engine.busy) {
      return;
    }
    final Set<ui.Image> referenced = _engine.referencedTextures;
    final List<ui.Image> still = <ui.Image>[];
    for (final ui.Image image in _pendingDispose) {
      if (referenced.contains(image)) {
        still.add(image);
      } else {
        image.dispose();
      }
    }
    _pendingDispose
      ..clear()
      ..addAll(still);
  }

  void _prunePlates() {
    if (_engine.busy) {
      return;
    }
    final Set<ui.Image> referenced = _engine.referencedTextures;
    final Set<_PlateKey> keep = <_PlateKey>{
      for (final _DeckEntry e in _deckEntries()) e.key,
    };
    final List<_PlateKey> gone = <_PlateKey>[];
    _plates.forEach((_PlateKey key, ui.Image image) {
      if (!keep.contains(key) && !referenced.contains(image)) {
        gone.add(key);
      }
    });
    for (final _PlateKey key in gone) {
      final ui.Image? image = _plates.remove(key);
      _plateMeta.remove(key);
      image?.dispose();
    }
    _drainPendingDispose();
  }

  // ---- 手势 --------------------------------------------------------------

  void _onPanDown(DragDownDetails d) {
    if (_engine.animate) {
      _down = null;
      return;
    }
    _down = d.localPosition;
    _last = d.localPosition;
    _dragging = false;
  }

  void _onPanUpdate(DragUpdateDetails d) {
    final Offset? down = _down;
    if (down == null || _engine.animate) {
      return;
    }
    _last = d.localPosition;
    if (!_dragging) {
      // 手指按下点决定往哪边卷（单页：半屏分界；双页：右页左缘）。
      final double splitX = widget.dual
          ? _engine.renderer.pageRectPixels(CurlRenderer.pageRight).left
          : _size.width / 2;
      final bool leftSide = down.dx < splitX;
      // 第一屏没有「左页」可翻：单页模式原版自己会拒（页码 0），
      // 双页模式引擎页码从 1 起算、原版的 index>0 拦不住，这里补一道。
      if (leftSide && widget.index <= 0) {
        _down = null;
        return;
      }
      _ensurePlates();
      final bool started =
          _engine.onTouch(CurlViewEngine.actionDown, down.dx, down.dy);
      if (!started || _engine.curlState == CurlViewEngine.curlNone) {
        _down = null;
        return;
      }
      _dragging = true;
    }
    _engine.onTouch(CurlViewEngine.actionMove, _last.dx, _last.dy);
  }

  void _onPanEnd(DragEndDetails d) => _finishDrag();

  void _onPanCancel() => _finishDrag();

  void _finishDrag() {
    if (!_dragging) {
      _down = null;
      return;
    }
    _dragging = false;
    _down = null;
    _engine.onTouch(CurlViewEngine.actionUp, _last.dx, _last.dy);
    if (_engine.animate) {
      _ensureTicker();
    } else if (_pendingContentRefresh && !_engine.busy) {
      _refreshContent();
    } else {
      _drainPendingDispose();
    }
  }

  /// 点击 / 音量键 / 助手翻页：模拟一次从页边拖到对侧。
  void turn(bool next) {
    if (!mounted || _engine.busy) {
      return;
    }
    if (next ? widget.index >= widget.pageCount - 1 : widget.index <= 0) {
      return;
    }
    _ensurePlates();
    _engine.turn(next);
    if (_engine.animate) {
      _ensureTicker();
    }
  }

  // ---- 画 ----------------------------------------------------------------

  void _paint(Canvas canvas, Size size) {
    // 贴图还没抓齐：整帧不画，底下的页面 widget 顶着（不闪白）。
    if (!_engine.texturesReady) {
      return;
    }
    _engine.draw(canvas);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.pageCount <= 0) {
      return const SizedBox.expand();
    }
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints box) {
        final Size size = Size(box.maxWidth, box.maxHeight);
        final double dpr =
            (MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0).clamp(1.0, 3.0);
        final bool sizeChanged =
            size != _size && size.width >= 8 && size.height >= 8;
        if (sizeChanged) {
          _size = size;
          // setSize → 原版 onSurfaceChanged：重算页矩形 → onPageSizeChanged
          // → updatePages（build 阶段不能 setState，_requestRender 会自己排后）。
          _engine.setSize(size.width.round(), size.height.round());
        }
        final bool dprChanged = (dpr - _lastDpr).abs() > 1e-6;
        // 尺寸 / DPR 变化：旧贴图纵横比 / 分辨率过期，排 post-frame 重抓。
        // 这里只排抓图回调，不 setState 重建底页 deck（保持 C2 只 repaint 验收）。
        if (sizeChanged || dprChanged) {
          _lastDpr = dpr;
          _scheduleCapture();
        }
        final List<_DeckEntry> deck = _deckEntries();
        _syncKeys(deck);
        if (deck.any((_DeckEntry e) =>
            !_plates.containsKey(e.key) || !_plateMeta.containsKey(e.key))) {
          _scheduleCapture();
        }
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanDown: _onPanDown,
          onPanUpdate: _onPanUpdate,
          onPanEnd: _onPanEnd,
          onPanCancel: _onPanCancel,
          child: ClipRect(
            child: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                for (final _DeckEntry e in deck)
                  Positioned(
                    left: e.rect.left,
                    top: e.rect.top,
                    width: e.rect.width,
                    height: e.rect.height,
                    child: RepaintBoundary(
                      key: _keys[e.key],
                      child: widget.pageBuilder(context, e.view, e.right),
                    ),
                  ),
                Positioned.fill(
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter: _CurlPainter(this, repaint: _repaintTick),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _CurlPainter extends CustomPainter {
  _CurlPainter(this._state, {super.repaint});

  final _BookCurlViewState _state;

  @override
  void paint(Canvas canvas, Size size) => _state._paint(canvas, size);

  @override
  bool shouldRepaint(covariant _CurlPainter oldDelegate) => true;
}

/// 原版 PageProvider 的实现：把 deck 里抓好的页面贴图交给引擎。
class _PlateProvider implements CurlPageProvider {
  const _PlateProvider(this._state);

  final _BookCurlViewState _state;

  @override
  int getPageCount() => _state._enginePageCount;

  @override
  void updatePage(CurlPage page, int width, int height, int index) {
    final bool dual = _state.widget.dual;
    final Map<_PlateKey, ui.Image> plates = _state._plates;

    // ---- 平板双页：背面就是这张纸的背面 ----------------------------------
    // 一屏两页 (1 2) → (3 4) → (5 6)。掀右页时 2 的背面是 3、4 的背面是 5；
    // 往右翻回（掀左页）时 3 的背面是 2、5 的背面是 4。也就是「相邻的那一页」，
    // 跟真书一样，不镜像、不透印。
    //   第 index 张纸：正面 = view(index-1) 右半页，背面 = view(index) 左半页。
    //   掀右页：index = 当前 view+1 → 正面 2、背面 3 ✓
    //   掀左页：index = 当前 view   → 正面 0（不画）、背面 3；网格带 flipTexture，
    //           露在外面的是背面 3，翻过去那半张取正面…所以左页要单独吃相邻页。
    if (dual) {
      final _PlateKey front = (view: index - 1, right: true);
      final _PlateKey back = (view: index, right: false);
      page.setTexture(plates[front], CurlPage.sideFront);
      page.setTexture(plates[back], CurlPage.sideBack);
      page.setColor(0xFFFFFFFF, CurlPage.sideBoth);
      return;
    }

    // ---- 手机单页：背面 = 这一页自己的镜像 ---------------------------------
    // 照仿真翻页 `_paintMirror()` 的做法：正反共用同一张图（sideBoth），
    // 网格画背面时不再翻贴图坐标（原版行为），屏幕上是同一页的镜像；
    // 再叠一层 0.70 纸色（CurlMesh 的纸背透印）就是掀起来看到的纸背。
    final _PlateKey face = (view: index, right: false);
    page.setTexture(plates[face], CurlPage.sideBoth);
    // 贴图不染色（原版 demo 会给某些页配半透明色，这里页面就是最终样子）。
    page.setColor(0xFFFFFFFF, CurlPage.sideBoth);
  }
}
