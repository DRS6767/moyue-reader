/// 应用内 PDF 阅读页：原生 `PdfRenderer` 逐页出图，这里负责翻页、缩放、进度。
///
/// 交互与漫画单页模式一致（左右翻 + 双指缩放 + 点击左右三分之一翻页），
/// 因为对用户来说「PDF 就是一叠图」，没必要另造一套手势。
///
/// 双页模式（v1.26.49）：顶栏按钮切换，横过来看论文 / 平板上看文献时两页
/// 并排。配对锚定绝对页号，翻过去再翻回来不会错位，见 `pdf_spread.dart`。
///
/// 渲染是异步的：先给一张占位（白底 + 页码），出图后原地替换，
/// 所以快速连续翻页不会卡在某一页上等。
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'ios27/spring_slider.dart';

import '../core/ios27.dart';
import '../core/pdf_bridge.dart';
import '../core/theme.dart';
import '../data/app_history.dart';
import '../main.dart' show app;
import 'ios27/icons.dart';
import 'ios27/tablet.dart';
import 'pdf_render_scheduler.dart';
import 'pdf_spread.dart';
import 'pinch_peek.dart';

class PdfPage extends StatefulWidget {
  /// 本地 PDF 绝对路径。
  final String path;

  /// 书名，只用于标题栏。
  final String title;

  /// 作者，只用于历史记录展示。
  final String author;

  /// 从书架进来时恢复上次读到的页。
  final int startIndex;

  /// 读完一页后回写进度（页码从 0 开始）。
  final void Function(int index)? onPageChanged;

  /// 打开成功后回写总页数（书架格子靠它显示「PDF · 128 页」）。
  final void Function(int pageCount)? onPageCount;

  const PdfPage({
    super.key,
    required this.path,
    this.title = '',
    this.author = '',
    this.startIndex = 0,
    this.onPageChanged,
    this.onPageCount,
  });

  @override
  State<PdfPage> createState() => _PdfPageState();
}

class _PdfPageState extends State<PdfPage> with WidgetsBindingObserver {
  PdfDoc? _doc;
  String? _error;

  late PdfPageCache _cache;
  late PageController _pager;

  /// 原生会话代次：退出 close 时带上，防止关掉另一本文档。
  int _session = 0;

  PdfRenderScheduler? _scheduler;

  /// 当前页（0 基页号，**不是**摊号）。进度回写、缓存窗口都按它算。
  late int _index;

  /// 是否双页排布。来自设置，只有顶栏按钮会改。
  bool _spread = false;

  bool _bars = true;

  /// 双指临时放大期间锁住 PageView，避免一边缩放一边翻页。
  bool _pinching = false;
  late final _dragPhysics = PinchScrollPhysics(() => _pinching);

  void _onPinchChanged(bool active) {
    if (!mounted || _pinching == active) return;
    setState(() => _pinching = active);
  }

  /// 渲染出的页图。键是页号，值是 PNG 字节。调度器负责淘汰，这里只做显示。
  final Map<int, Uint8List> _pages = <int, Uint8List>{};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _index = widget.startIndex;
    _spread = app.settings.pdfSpread;
    // 关掉双页时「摊号」就是页号，所以两边的 itemCount 不同；初始页必须
    // 换算过去，否则重开文件会落在完全不相干的位置。
    _pager = PageController(initialPage: _viewIndexOf(_index));
    _cache = PdfPageCache(_keyOf(widget.path));
    _open();
  }

  @override
  void didChangeMetrics() {
    // 旋转 / 窗口尺寸变化：渲染宽度可能变了，下一帧按新宽度重建视口，
    // 旧宽度出的图由调度器按身份淘汰，不复用错误画质。
    super.didChangeMetrics();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _refreshViewport();
    });
  }

  /// 书指纹取路径的稳定哈希的一半就够——路径本身就唯一。
  static String _keyOf(String path) {
    var h = 0xcbf29ce484222325;
    for (final c in path.codeUnits) {
      h ^= c;
      h = (h * 0x100000001b3) & 0x7fffffffffffffff;
    }
    return h.toRadixString(16);
  }

  /// 一屏里有几「摊」（单页模式下一摊就是一页）。
  int get _viewCount {
    final doc = _doc;
    if (doc == null) return 0;
    return _spread ? pdfSpreadCount(doc.pageCount) : doc.pageCount;
  }

  /// 页号 → 摊号。单页模式下两者相同。
  int _viewIndexOf(int page) {
    if (!_spread) return page;
    // initState 里还没有 doc（页数未知）：这时也要能换算，否则接着上次
    // 读到第 42 页打开会落在封面 —— 换算本身不依赖总页数，夹取才需要。
    final total = _doc?.pageCount ?? 0;
    if (total <= 0) return pdfSpreadOfPage(page);
    return pdfSpreadOfPage(page.clamp(0, total - 1));
  }

  /// 摊号 → 这一摊的第一页。
  int _pageOfView(int view) {
    if (!_spread) return view;
    return pdfFirstPageOfSpread(view);
  }

  /// 切双页 / 单页。落盘 + 把当前这一页重新对上号。
  void _toggleSpread() {
    final doc = _doc;
    if (doc == null) return;
    final want = !_spread;
    setState(() => _spread = want);
    unawaited(app.updateSettings(pdfSpread: want));
    // 切换后 itemCount 变了：不显式 jump 的话 PageView 会按旧下标停住，
    // 从 (12,13) 切回单页会落在第 7 页 —— 看起来像「跳到了半本书前」。
    if (_pager.hasClients) {
      _pager.jumpToPage(_viewIndexOf(_index));
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _pager.hasClients) {
          _pager.jumpToPage(_viewIndexOf(_index));
        }
      });
    }
    _refreshViewport();
  }

  Future<void> _open() async {
    try {
      final doc = await PdfBridge.open(widget.path);
      if (!mounted) return;
      if (doc.pageCount == 0) throw const FormatException('这份 PDF 没有页面');
      _session = doc.session;
      // 同路径换文件：文件签名变了。缓存目录归属不变，但页图身份要换新签名，
      // 旧签名 / 旧宽度的孤儿图随后由 trim 清掉，不会被读到。
      _cache = PdfPageCache(_keyOf(widget.path), fileStamp: doc.fileStamp);
      setState(() {
        _doc = doc;
        _index = _index.clamp(0, doc.pageCount - 1);
      });
      widget.onPageCount?.call(doc.pageCount);
      _recordHistory();
      _ensureScheduler(doc);
      // PageView 要到这一帧之后才挂上 controller，所以不能只判 hasClients：
      // 没挂上就补一次 —— 否则「接着上次读」的那一页会被丢回封面。
      void syncPager() {
        if (!mounted || !_pager.hasClients) return;
        _pager.jumpToPage(_viewIndexOf(_index));
      }

      syncPager();
      WidgetsBinding.instance.addPostFrameCallback((_) => syncPager());
      _refreshViewport();
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '打不开这个 PDF：$e');
    }
  }

  /// 建一次调度器；重试 / 换文件时若旧调度器身份（路径|签名）已变，关掉重建。
  void _ensureScheduler(PdfDoc doc) {
    final docId = '${widget.path}|${doc.fileStamp}';
    final old = _scheduler;
    if (old != null && old.docId != docId) {
      old.close();
      _pages.clear();
      _scheduler = null;
    }
    final s = _scheduler ??= PdfRenderScheduler(
      docId: docId,
      renderSink: _BridgeRenderSink(),
      diskSink: _CacheDiskSink(_cache),
    );
    s.configureDoc(count: doc.pageCount);
    s.onReady = _onPageReady;
    s.onEvict = _onPageEvict;
  }

  void _onPageReady(int index, Uint8List bytes) {
    if (!mounted) return;
    setState(() => _pages[index] = bytes);
  }

  void _onPageEvict(int index) {
    _pages.remove(index);
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _recordHistory();
    unawaited(AppHistory.instance.flush());
    _scheduler?.close();
    // 带会话代次 close：只关仍是本文档的 renderer，不误伤另一本。
    unawaited(PdfBridge.close(session: _session));
    _pager.dispose();
    super.dispose();
  }

  /// 视口刷新：可见页（当前 + 双页伙伴）优先，邻页按距离排队；交给调度器。
  void _refreshViewport() {
    final doc = _doc;
    final s = _scheduler;
    if (doc == null || s == null) return;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final width = (MediaQuery.sizeOf(context).width * dpr).round();

    final visible = <int>[_index];
    if (_spread) {
      final partner = _index + 1;
      if (partner < doc.pageCount) visible.add(partner);
    }
    final neighbors = <int>[];
    for (var d = 1; d <= kPdfWindow; d++) {
      for (final p in [_index - d, _index + d]) {
        if (p >= 0 && p < doc.pageCount) neighbors.add(p);
      }
    }
    s.updateViewport(
      visible: visible,
      neighbors: neighbors,
      pixelWidth: width,
    );
    unawaited(s.trimDisk());
  }

  void _onPage(int view) {
    // 双页模式下回调给的是摊号，进度要记成这一摊的第一页 —— 记摊号的话
    // 下次打开会把「第 7 摊」当成「第 7 页」。
    final page = _pageOfView(view);
    if (page == _index) return;
    setState(() => _index = page);
    widget.onPageChanged?.call(page);
    _recordHistory(page);
    _refreshViewport();
  }

  void _recordHistory([int? page]) {
    AppHistory.instance.recordPdf(
      path: widget.path,
      title: widget.title,
      author: widget.author,
      pageIndex: page ?? _index,
      pageCount: _doc?.pageCount ?? 0,
    );
  }

  void _toggleBars() => setState(() => _bars = !_bars);

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final doc = _doc;
    return Scaffold(
      backgroundColor: AppColors.isDark
          ? const Color(0xFF0B0D12)
          : const Color(0xFF15181F),
      body: Stack(
        children: [
          Positioned.fill(child: _body(doc)),
          if (doc != null) _topBar(doc),
          if (doc != null && _bars) _bottomBar(doc),
        ],
      ),
    );
  }

  Widget _body(PdfDoc? doc) {
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 40),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                IosIcons.broken_image_outlined,
                size: 34,
                color: Colors.white.withValues(alpha: 0.5),
              ),
              const SizedBox(height: 14),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.65),
                  fontSize: 13.5,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 18),
              TextButton(
                onPressed: () {
                  setState(() {
                    _error = null;
                    _doc = null;
                  });
                  _open();
                },
                child: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }
    if (doc == null) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }

    return PageView.builder(
      controller: _pager,
      // 双指捏合查看细节期间锁翻页，抬手回弹还原后恢复。
      physics: _pinching ? const NeverScrollableScrollPhysics() : _dragPhysics,
      itemCount: _viewCount,
      onPageChanged: _onPage,
      itemBuilder: (context, view) => _spreadView(context, view),
    );
  }

  /// 一摊的渲染：单页就是一页，双页是两页并排。
  ///
  /// 【双页为什么不用 `Row + Expanded`】两页的版心尺寸可能不一样（一本
  /// 图录里混了 A4 与 B5），Expanded 会把每页各自拉满，视觉上一高一矮。
  /// 这里先算出统一的「页高」，再按各自的宽高比定宽，两页顶部底部对齐，
  /// 就是印刷书摊开的样子。
  Widget _spreadView(BuildContext context, int view) {
    final doc = _doc;
    if (doc == null) return const SizedBox.shrink();
    final pages = _spread ? pdfPagesOfSpread(view, doc.pageCount) : <int>[view];
    if (pages.isEmpty) return const SizedBox.shrink();
    final ar = doc.aspectRatio <= 0 ? 1.0 : doc.aspectRatio;

    return PinchPeek(
      key: ValueKey('pdf-${_spread ? 'spread' : 'page'}-${pages.first}'),
      autoResetOnRelease: false,
      transformKey: const ValueKey('pdf-pinch-transform'),
      onPinchChanged: _onPinchChanged,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _toggleBars,
        child: LayoutBuilder(
          builder: (ctx, c) {
            // 两页之间留一道缝：紧贴在一起会像一张图被竖着切开，
            // 跨页图的接缝反而更明显。
            final gap = pages.length > 1 ? 10.0 : 0.0;
            final availW = c.maxWidth - 12 - gap;
            final availH = c.maxHeight;
            var h = availH > 0 ? availH : 1.0;
            if (availW > 0) {
              final byWidth = availW / (pages.length * ar);
              if (byWidth > 0 && byWidth < h) h = byWidth;
            }
            final w = (h * ar).clamp(1.0, availW > 0 ? availW : 4096.0);

            return Center(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < pages.length; i++) ...[
                    if (i > 0) SizedBox(width: gap),
                    _pageBox(pages[i], w, h),
                  ],
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _pageBox(int i, double w, double h) {
    final bytes = _pages[i];
    return SizedBox(
      width: w,
      height: h,
      child: bytes == null
          ? _placeholder(i)
          : Image.memory(
              bytes,
              fit: BoxFit.contain,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => _placeholder(i, error: true),
            ),
    );
  }

  Widget _placeholder(int i, {bool error = false}) {
    return ColoredBox(
      color: Colors.white,
      child: Center(
        child: error
            ? Padding(
                padding: const EdgeInsets.all(6),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    '第 ${i + 1} 页渲染失败',
                    style: const TextStyle(
                      color: Color(0xFF9AA0A6),
                      fontSize: 13,
                    ),
                  ),
                ),
              )
            : SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 1.8,
                  color: Colors.black.withValues(alpha: 0.18),
                ),
              ),
      ),
    );
  }

  Widget _topBar(PdfDoc doc) {
    final top = MediaQuery.paddingOf(context).top;
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: AnimatedOpacity(
        opacity: _bars ? 1 : 0,
        duration: Ios27Motion.fast,
        child: IgnorePointer(
          ignoring: !_bars,
          child: Container(
            padding: EdgeInsets.fromLTRB(4, top + 4, 8, 8),
            color: const Color(0x66000000),
            child: Row(
              children: [
                const NavBack(color: Colors.white, glass: false),
                Expanded(
                  child: Text(
                    widget.title.isEmpty ? 'PDF' : widget.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                ),
                IconButton(
                  onPressed: _toggleSpread,
                  icon: Icon(
                    _spread
                        ? IosIcons.article_outlined
                        : IosIcons.menu_book_outlined,
                    size: 19,
                    color: Colors.white.withValues(alpha: 0.82),
                  ),
                  tooltip: _spread ? '切成单页' : '双页并排',
                ),
                Text(
                  '${pdfPageLabel(_viewIndexOf(_index), doc.pageCount, twoUp: _spread)}'
                  ' / ${doc.pageCount}',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: Colors.white.withValues(alpha: 0.72),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _bottomBar(PdfDoc doc) {
    final bottom = MediaQuery.paddingOf(context).bottom;
    final total = doc.pageCount;
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: Container(
        padding: EdgeInsets.fromLTRB(16, 6, 16, bottom + 8),
        color: const Color(0x66000000),
        child: Row(
          children: [
            Text(
              pdfPageLabel(_viewIndexOf(_index), total, twoUp: _spread),
              style: TextStyle(
                fontSize: 12,
                color: Colors.white.withValues(alpha: 0.72),
              ),
            ),
            Expanded(
              child: SpringSlider(
                // 拖动单位跟着排布走：双页时一格是两页，拖起来不会
                // 「停在半摊」—— 停了也只能显示这一摊，进度和画面就对不上。
                value: _viewIndexOf(_index).toDouble().clamp(0, _viewCount - 1),
                max: (_viewCount - 1).clamp(1, _viewCount).toDouble(),
                divisions: _viewCount > 1 ? _viewCount - 1 : null,
                activeColor: Colors.white,
                inactiveColor: Colors.white.withValues(alpha: 0.24),
                onChanged: (v) {
                  final view = v.round();
                  if (view == _viewIndexOf(_index)) return;
                  final page = _pageOfView(view);
                  setState(() => _index = page);
                  _pager.jumpToPage(view);
                  widget.onPageChanged?.call(page);
                  _recordHistory(page);
                  _refreshViewport();
                },
              ),
            ),
            Text(
              '$total',
              style: TextStyle(
                fontSize: 12,
                color: Colors.white.withValues(alpha: 0.72),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 调度器原生渲染适配器：走 `PdfBridge.page`，身份字段由调度器带上。
class _BridgeRenderSink implements PdfRenderSink {
  @override
  Future<Uint8List> render(PdfRequest request) =>
      PdfBridge.page(request.index, width: request.pixelWidth);
}

/// 调度器磁盘缓存适配器：走 `PdfPageCache`。
class _CacheDiskSink implements PdfDiskSink {
  _CacheDiskSink(this.cache);

  final PdfPageCache cache;

  @override
  Future<Uint8List?> read(PdfRequest request) =>
      cache.read(request.index, width: request.pixelWidth);

  @override
  Future<void> write(PdfRequest request, Uint8List bytes) =>
      cache.write(request.index, bytes, width: request.pixelWidth);

  @override
  Future<void> trim(String docId, Set<int> keep, {required int pixelWidth}) =>
      cache.trimPages(keep, width: pixelWidth);
}
