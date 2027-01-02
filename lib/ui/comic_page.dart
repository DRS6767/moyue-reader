/// 漫画阅读页：条漫连读 / 单页 / 双页，支持缩放、跨话续读、下载
library;

import 'package:moyue_reader/core/ios27.dart';
import 'package:moyue_reader/ui/ios27/icons.dart';

import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;

import '../core/image_header.dart';
import '../core/native.dart';
import '../core/theme.dart';
import '../data/app_history.dart';
import '../data/cover_store.dart' show looksLikeImage;
import '../data/models.dart';
import '../data/net.dart';
import '../data/reading_cache_cleaner.dart';
import '../data/source_repo.dart';
import '../main.dart';
import '../manga/jm_descramble_native.dart';
import '../manga/png_native.dart';
import '../manga/manga_models.dart';
import '../manga/manga_repository.dart';
import '../manga/upscale_prefs.dart';
import 'manga/comic_picture.dart' show comicPicture, clearUpscaleCache;
import 'manga/manga_detail_page.dart';
import 'manga/strip_layout.dart';
import 'paging.dart' show keyScrollTarget, prefetchIndices;
import 'pinch_peek.dart';
import 'reader/page_turn/book_curl_view.dart';
import 'shelf_reading.dart';
import 'glass/glass_components.dart';
import 'ios27/tablet.dart';
import 'motion/rolling_number.dart';
import 'widgets.dart';

import 'package:moyue_reader/ui/glass/glass_kit.dart';

final RegExp _kJmsHashRe = RegExp(r'#jms=(\d+)');

/// 图片字节的进程内缓存，回翻时不再重新下载。
///
/// 张数不能贪多：条漫一页常见 1200x1800，解成 RGBA 约 8MB，
/// 80 张能吃掉几百 MB（连读跨十几话时尤其明显）。36 张≈二十来屏，够回头翻。
final _imgCache = <String, Uint8List>{};
const _imgCacheMax = 36;

/// url -> 宽高比。条漫是纵向无限滚动，图片高度必须在**放进列表之前**就确定，
/// 否则「占位高度 0.72 → 真实高度」那一下会把下面的内容整体推走，
/// 表现就是「滑一下就跳一张」。
final _imgAspect = <String, double>{};

/// 同一个 Future 只发一次请求：阅读页 build() 很频繁，
/// 每次重建都新建 FutureBuilder.future 会造成重复下载和闪空白。
final _imgFutures = <String, Future<Uint8List?>>{};

/// 只解图片头拿宽高，不做完整解码：先纯 Dart 头解析，descriptor / 解码兜底。
Future<double?> _aspectOfBytes(Uint8List bytes) =>
    aspectFromCompressedBytes(bytes);

/// 已见过的图片宽高比均值。条漫占位高度用它而不是固定的 0.72 ——
/// 占位和真实高度差得越多，图片陆续到位时内容被推走的距离就越大。
///
/// 结果按 [_avgAspectRev] 记忆：占位块（`_placeholder`）每次 build 都要这个
/// 值，而求它要遍历整张宽高比表（最多 ~108 项）。连读滚动时一屏十几个占位
/// 每帧都遍历一遍是纯浪费；只有宽高比表真的写入了才需要重算。
double get _avgAspect {
  if (_avgAspectRev == _avgAspectCachedRev) return _avgAspectCached;
  var v = 0.72;
  if (_imgAspect.isNotEmpty) {
    var sum = 0.0;
    var n = 0;
    for (final a in _imgAspect.values) {
      if (a > 0.15 && a < 3) {
        sum += a;
        n++;
      }
    }
    if (n != 0) v = (sum / n).clamp(0.3, 1.6);
  }
  _avgAspectCached = v;
  _avgAspectCachedRev = _avgAspectRev;
  return v;
}

/// 宽高比表写入计数（[_avgAspect] 的记忆键）。
int _avgAspectRev = 0;
int _avgAspectCachedRev = -1;
double _avgAspectCached = 0.72;

Future<Uint8List?> _fetchImage(String url, Map<String, String> headers) {
  final hit = _imgCache[url];
  // 命中缓存必须用 SynchronousFuture：ListView 回收后重建时，
  // 普通 Future 会让 FutureBuilder 先渲染一帧占位（高度 0.72），
  // 下一帧才变成真实高度 —— 往回翻时正是这一下造成「跳」。
  if (hit != null) return SynchronousFuture(hit);
  final pending = _imgFutures[url];
  if (pending != null) return pending;

  late final Future<Uint8List?> f;
  f = _loadImage(url, headers).whenComplete(() {
    // 完成的 Future 会把结果（也就是整张图的字节）一直挂在自己身上。
    // 以前这里只在失败时删，于是 `_imgCache` 的 36 张上限形同虚设：
    // 连读十几话、或者「缓存整本」，几百张图的字节全都留在 _imgFutures 里。
    // 只保留「进行中」的请求，字节由 _imgCache 负责有上限地留。
    // 注意写成块体：回调若返回 remove 的结果就是返回这个 Future 自己 → 死锁。
    if (identical(_imgFutures[url], f)) _imgFutures.remove(url);
  });
  _imgFutures[url] = f;
  return f;
}

Future<Uint8List?> _loadImage(String url, Map<String, String> headers) async {
  final hash = url.indexOf('#');
  final fetchUrl = hash >= 0 ? url.substring(0, hash) : url;
  var b = await Net.fetchBytes(fetchUrl, headers: headers);
  if (b == null || b.isEmpty) return null;
  // 【v1.26.27】图床回 404 页 / 风控页时是 HTTP 200 + HTML：老实现照收，
  // 于是这张「图」被解码失败画成破图，还占着一格缓存。按魔数挡一道，
  // 挡下的不进缓存、下次滚动还能重试。
  if (!looksLikeImage(b)) return null;
  // 禁漫图片按 scramble_id 重排过；#jms=N 是图源附带的条带数标记。
  final jm = _kJmsHashRe.firstMatch(url);
  if (jm != null) {
    final n = int.tryParse(jm.group(1) ?? '') ?? 0;
    if (n > 1) {
      final d = await descrambleJm(b, n);
      if (d != null && d.isNotEmpty) b = d;
    }
  }
  if (_imgCache.length >= _imgCacheMax) {
    _imgCache.remove(_imgCache.keys.first);
  }
  _imgCache[url] = b;
  final a = await _aspectOfBytes(b);
  if (a != null) {
    if (_imgAspect.length > _imgCacheMax * 3) _imgAspect.clear();
    _imgAspect[url] = a;
    _avgAspectRev++; // 均值可能变，[_avgAspect] 的记忆作废
  }
  return b;
}

/// 纯 Dart 的条带重排（Rust 原生不可用时的兜底，算法与 Rust `descramble_rgba` 一致）。
Uint8List rearrangeJmRgba(Uint8List rgba, int w, int h, int num) {
  final out = Uint8List(rgba.length);
  final move = h ~/ num;
  final over = h % num;
  if (move <= 0) return out;
  for (var i = 0; i < num; i++) {
    final ySrc = h - (move * (i + 1)) - over;
    var yDst = move * i;
    var m = move;
    if (i == 0) {
      m += over;
    } else {
      yDst += over;
    }
    if (ySrc < 0 || yDst < 0 || ySrc + m > h || yDst + m > h) continue;
    out.setRange(yDst * w * 4, (yDst + m) * w * 4, rgba, ySrc * w * 4);
  }
  return out;
}

/// 禁漫图片反混淆：把横向切成 num 条并倒序存放的图片恢复原顺序。
///
/// 算法与 jmcomic 的 decode_image 一致；返回 PNG 字节。
Future<Uint8List?> descrambleJm(Uint8List bytes, int num) async {
  if (num <= 1) return bytes;
  ui.Codec? codec;
  ui.Image? src;
  try {
    codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    src = frame.image;
    final w = src.width;
    final h = src.height;
    final raw = await src.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (raw == null || w <= 0 || h <= 0) return bytes;
    final rgba = raw.buffer.asUint8List(raw.offsetInBytes, raw.lengthInBytes);
    // Android 上把「条带重排 + PNG 编码」整体丢到后台 isolate（Rust FFI 纯计算，
    // 不碰 UI 引擎），主线程只留 Flutter 编解码器的异步解码阶段，
    // 避免大图重排/压缩把阅读页帧率拖崩。
    if (Platform.isAndroid) {
      final png = await Isolate.run<Uint8List?>(() {
        final o =
            nativeJmDescramble(rgba, w, h, num) ??
            rearrangeJmRgba(rgba, w, h, num);
        final p = nativePngEncode(o, w, h, alpha: true, level: 4);
        return (p != null && p.isNotEmpty) ? p : null;
      });
      if (png != null) return png;
    }
    final nativeOut = nativeJmDescramble(rgba, w, h, num);
    final out = nativeOut ?? rearrangeJmRgba(rgba, w, h, num);
    // Rust 直接出 PNG，绕开 Flutter ImageDescriptor 的二次编码（实测 434ms 的瓶颈）。
    final fast = nativePngEncode(out, w, h, alpha: true, level: 4);
    if (fast != null && fast.isNotEmpty) return fast;
    final buf = await ui.ImmutableBuffer.fromUint8List(out);
    final desc = ui.ImageDescriptor.raw(
      buf,
      width: w,
      height: h,
      pixelFormat: ui.PixelFormat.rgba8888,
    );
    final c2 = await desc.instantiateCodec();
    final f2 = await c2.getNextFrame();
    final png = await f2.image.toByteData(format: ui.ImageByteFormat.png);
    f2.image.dispose();
    c2.dispose();
    desc.dispose();
    buf.dispose();
    if (png == null) return bytes;
    return png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes);
  } catch (_) {
    return bytes;
  } finally {
    src?.dispose();
    codec?.dispose();
  }
}

/// 条漫连读时的一个「图位」。跨话拼接就靠它。
class _Leaf {
  const _Leaf(this.chapter, this.page);
  final int chapter;
  final int page;
}

class ComicPage extends StatefulWidget {
  final ShelfItem item;
  final int startIndex;
  const ComicPage({super.key, required this.item, this.startIndex = 0});

  @override
  State<ComicPage> createState() => _ComicPageState();
}

class _ComicPageState extends State<ComicPage> {
  late ShelfItem _item;
  late int _index;

  /// 章号 -> 图片地址（联网）
  final Map<int, List<String>> _chPages = {};

  /// 章号 -> 已下载到本地的图片
  final Map<int, List<File>> _chLocal = {};

  /// 条漫连读序列：把当前章及其后续章扁平化成一条纵向流
  final List<_Leaf> _stream = [];
  int _tailChapter = 0;
  bool _tailEnded = false;
  int _appendBusyGen = -1;

  /// 连读流代次：每次重建（换话 / 切模式 / 切到翻页）都 +1。
  /// 在途的 `_resetStream` / `_appendNext` / `_prependPrev` 回来先比对代次，
  /// 旧流的加载结果不能再改动新流的列表和滚动位置。
  int _streamGen = 0;

  /// 连读流**头部**是哪一章。
  ///
  /// 以前只记 [_tailChapter]（尾部），流只能朝后长：滑到这一话第一张再往上
  /// 什么都发生不了，只能退出重进或点目录跳上一话 —— 这正是「能无缝划到
  /// 下一章、不能无缝划到上一章」的原因。头部前插后 [_headChapter] 才会减。
  int _headChapter = 0;
  bool _headEnded = false;
  int _prependBusyGen = -1;

  bool _loading = true;
  bool _bars = false;
  String? _error;
  bool _exitPromptBusy = false;

  int _page = 0;
  int _loadGen = 0;
  PageController _pageCtrl = PageController();
  final BookCurlController _bookCurlCtrl = BookCurlController();
  final ScrollController _scroll = ScrollController();

  // —— 书本翻页（漫画单页/双页）——
  // BookCurlView 会把页面按 RepaintBoundary 抓成贴图；Image 组件解码是异步
  // 的，首帧抓到的只会是占位，所以这里先自己把图解成 ui.Image，再用
  // RawImage 同步绘制，解码完 bump 一下 rev 让 BookCurlView 重抓贴图。
  final Map<String, ui.Image> _curlImages = <String, ui.Image>{};
  final Set<String> _curlLoading = <String>{};
  final Set<String> _curlFailed = <String>{};
  final Set<ui.Image> _curlDisposed = Set<ui.Image>.identity();
  final List<String> _curlOrder = <String>[];
  int _curlGen = 0;
  int _curlRev = 0;
  Set<String> _curlDesired = <String>{};

  bool get _curlActive => app.settings.comicCurl && app.settings.comicMode != 0;

  Color get _readerBg =>
      AppColors.isDark ? const Color(0xFF0B0D12) : const Color(0xFF15181F);

  Timer? _barsTimer;
  Timer? _touchTimer;
  Timer? _chapterTurnTimer;
  int _lastBuilt = -1;
  int _lastTouchedChapter = -1;
  int _lastTouchedPage = -1;
  bool _chapterTurning = false;

  /// 「缓存整本」进行中：防止连点两次起两条下载循环
  bool _downloading = false;

  /// 用户自己拖动过列表（区别于 `jumpTo`、追加下一话这类程序滚动）
  bool _userScrolled = false;

  /// 本地图片宽高比缓存（key = 文件路径）
  final _fileAspect = <String, double>{};
  final _fileMeasuring = <String, Future<void>>{};

  /// 上一话的数据/宽高比已经准备好，但用户还在滑，等滚动停下再头插。
  bool _pendingPrepend = false;

  /// 【批 82】双指临时放大进行中：条漫 ListView / 翻页 PageView 在捏合期间
  /// 锁住滚动，免得双指移动一边放大一边翻页/滚屏；抬手即解。
  bool _pinching = false;

  void _onPinchChanged(bool active) {
    if (!mounted || _pinching == active) return;
    setState(() => _pinching = active);
  }

  late final _dragPhysics = PinchScrollPhysics(() => _pinching);

  int get _chapterCount => _item.chapters.length;

  /// 头部占位区高度。取值与判定都在 `strip_layout.dart` 里（可单测）：
  /// 滚动回调里同步算，取不到渲染树，只能靠常量。
  double get _headerSlotHeight => headerSlotHeight(headChapter: _headChapter);

  /// 「每张图底边的 y 坐标」缓存 + 生成它的签名，供 [_firstVisibleIndex]
  /// 二分定位用。签名没变就直接复用，变了（换话 / 量到新宽高比 / 屏宽变）
  /// 才重算一次 O(张数)；滚动回调里不再每帧从头累加。
  List<double>? _bottomsCache;
  String _bottomsSig = '';

  List<String> get _curPages => _chPages[_index] ?? const [];
  List<File>? get _curLocal => _chLocal[_index];
  int get _curCount => _curLocal?.length ?? _curPages.length;

  @override
  void initState() {
    super.initState();
    _item = widget.item;
    ReadingCacheCleaner.enter(_item.book);
    _index = widget.startIndex.clamp(
      0,
      (_item.totalChapters == 0 ? 1 : _item.totalChapters) - 1,
    );
    _recordHistory(_index, _index == _item.chapterIndex ? _item.pageIndex : 0);
    _scroll.addListener(_onStripScroll);
    _bootstrap();
    _scheduleBarsHide();
    _syncVolumeKeys(active: true);
  }

  /// 目录单独存盘，进来先补一次；已在内存里时只多一次判断。
  Future<void> _bootstrap() async {
    if (_item.chapters.isEmpty && _item.totalChapters > 0) {
      final loaded = await app.ensureToc(_item);
      if (!mounted) return;
      _item = loaded;
      if (loaded.chapters.isNotEmpty) {
        _index = _index.clamp(0, loaded.chapters.length - 1);
      }
    }
    if (!mounted) return;
    setState(() {});
    if (app.settings.comicMode == 0) {
      unawaited(_resetStream(_index));
    } else {
      _load(_index, restore: true);
    }
  }

  @override
  void dispose() {
    ReadingCacheCleaner.leave(_item.book);
    _barsTimer?.cancel();
    _chapterTurnTimer?.cancel();
    // 进度是 1.2s 防抖落盘的：刚滑两下就退出时定时器会被取消，
    // 最后这一段就白读了。退出前把待写的位置补上。
    //
    // 注意不能只在定时器「还在跑」时补写：定时器触发过之后走的是
    // notify:false 的静默写入，书架（keepAlive）不会重建，里面的格子还握着
    // 旧的 ShelfItem。退出后马上再点，会把旧的 chapterIndex（通常是 0）当
    // 起始章传进来，看起来就是「读到哪里都不算，重新点跳回第一话」。
    // 所以只要本页写过进度，退出时无条件再 touch 一次（notify:true）：
    // 既落盘最新位置，也让书架拿到新条目。
    if (_lastTouchedChapter >= 0) {
      _touchTimer?.cancel();
      final ch = _lastTouchedChapter;
      final page = _lastTouchedPage < 0 ? 0 : _lastTouchedPage;
      _recordHistory(ch, page);
      unawaited(app.touch(_item.book, chapterIndex: ch, pageIndex: page));
    } else {
      _touchTimer?.cancel();
    }
    unawaited(AppHistory.instance.flush());
    _scroll.removeListener(_onStripScroll);
    _scroll.dispose();
    _pageCtrl.dispose();
    _clearCurlCache();
    // 退出时只留最近几张：36 张条漫长图解成位图是几百 MB 量级的常驻内存，
    // 留在进程里对下一本书没有任何帮助（宽高比是小 double，留着无妨）。
    if (_imgCache.length > 8) {
      final keep = _imgCache.keys.skip(_imgCache.length - 8).toSet();
      _imgCache.removeWhere((k, _) => !keep.contains(k));
    }
    // 退出漫画页要把音量键还给系统，否则书架上按音量调不了音量。
    _syncVolumeKeys(active: false);
    _volumeCaptured = false;
    super.dispose();
  }

  void _scheduleBarsHide() {
    _barsTimer?.cancel();
    if (!_bars) return;
    _barsTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _bars = false);
    });
  }

  // ---------------- 音量键翻页（v1.26.37） ----------------

  /// 上一次下发给原生侧的接管状态：只在翻转时打通道。
  bool? _volumeCaptured;

  void _syncVolumeKeys({required bool active}) {
    final want = active && app.settings.volumeKeyPaging;
    if (want) {
      Native.listenVolumeKey(_onVolumeKey);
    } else {
      Native.unhookVolumeKey();
    }
    if (_volumeCaptured == want) return;
    _volumeCaptured = want;
    unawaited(Native.captureVolumeKey(want));
  }

  /// 音量键：`-1` = 加音量 = **上一页**（与小说阅读页同一约定）。
  ///
  /// 条漫模式没有「页」，按一屏滚动；翻页模式走 [_turn]，到边界自动换话
  /// （[_turn] 内部已经处理了越界）。方向要翻：`_turn(+1)` 是下一页。
  void _onVolumeKey(int dir) {
    if (!mounted || !app.settings.volumeKeyPaging) return;
    if (app.settings.comicMode == 0) {
      if (!_scroll.hasClients) return;
      final target = keyScrollTarget(
        offset: _scroll.offset,
        viewport: _scroll.position.viewportDimension,
        maxExtent: _scroll.position.maxScrollExtent,
        dir: dir,
      );
      _scroll.animateTo(
        target,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
      return;
    }
    final perPage = app.settings.comicMode == 2 ? 2 : 1;
    final pages = (_curCount + perPage - 1) ~/ perPage;
    _turn(-dir, pages);
  }

  void _toggleBars() {
    setState(() => _bars = !_bars);
    _scheduleBarsHide();
  }

  /// 图片请求头必须按「这一话属于哪个图源」来取。
  Map<String, String> _headersFor(String imageUrl, {String? chapterUrl}) {
    final cu =
        chapterUrl ??
        (_index < _chapterCount ? _item.chapters[_index].url : '');
    final hook = SourceRepo.comicImageHeaders;
    if (hook != null && cu.startsWith('manga:')) {
      return hook(cu, imageUrl);
    }
    final src = sources.sourceByUrl(_item.book.sourceUrl);
    return <String, String>{
      if (src != null && src.url.isNotEmpty) 'Referer': src.url,
    };
  }

  BookSource _sourceFor(int i) {
    final existing = sources.sourceByUrl(_item.book.sourceUrl);
    if (existing != null) return existing;
    if (i < _chapterCount && _item.chapters[i].url.startsWith('manga:')) {
      return BookSource(
        name: '漫画',
        url: _item.book.sourceUrl,
        type: MediaKind.comic,
      );
    }
    throw '找不到该章节所属的书源';
  }

  // ---------------- 取图源数据 ----------------

  /// 同一话可能被「预取上一话 / 追加下一话 / 用户点目录」同时要，
  /// 不合并的话一次翻页会打出两三个同样的请求。
  final Map<int, Future<bool>> _chapterJobs = {};

  Future<bool> _ensureChapter(int ch) {
    if (_chLocal.containsKey(ch) || _chPages.containsKey(ch)) {
      return SynchronousFuture(true);
    }
    if (ch < 0 || ch >= _chapterCount) return SynchronousFuture(false);
    return _chapterJobs.putIfAbsent(
      ch,
      // 注意：块体，不能写成 `=> _chapterJobs.remove(ch)` ——
      // remove 返回的正是这个还没完成的 Future 自己，whenComplete 会等它，
      // 于是这一话永远加载不完（表现为阅读页一直转圈、黑屏）。
      () => _fetchChapterData(ch).whenComplete(() {
        _chapterJobs.remove(ch);
      }),
    );
  }

  Future<bool> _fetchChapterData(int ch) async {
    // 1) 优先读已下载
    final cached = await app.readCachedImages(_item, ch);
    if (cached != null && cached.isNotEmpty) {
      _chLocal[ch] = cached;
      // 离线图也要量一次宽高，否则连读时同样会跳
      for (final f in cached) {
        unawaited(_measureFile(f));
      }
      return true;
    }

    // 2) 联网取图片地址
    final urls = await sources.loadComicPages(
      _item.chapters[ch],
      _sourceFor(ch),
    );
    if (urls.isEmpty) return false;
    _chPages[ch] = urls;
    return true;
  }

  List<_Leaf> _leavesOf(int ch) {
    final n = _chLocal[ch]?.length ?? _chPages[ch]?.length ?? 0;
    return [for (var i = 0; i < n; i++) _Leaf(ch, i)];
  }

  // ---------------- 条漫连读 ----------------

  /// 重建连读流：以 ch 为起点，再预取下一话。
  Future<void> _resetStream(int ch, {int? initialPage}) async {
    // 换话 / 切模式会重建整条流：作废还在飞的翻页加载，也给自己领一个新代次。
    final gen = ++_streamGen;
    ++_loadGen;
    // 只有「从书架直接进来」才恢复上次的位置；从目录/上一话跳进来的
    // 就是从头看这一话。这里先不 clamp —— 此时这一话还没加载，
    // 张数是 0，clamp 会把要恢复的页码直接抹成 0。
    final wantRestore =
        initialPage ?? (ch == _item.chapterIndex ? _item.pageIndex : 0);

    setState(() {
      _loading = true;
      _error = null;
      _index = ch;
      _stream.clear();
      _headChapter = ch;
      _headEnded = false;
      _pendingPrepend = false;
      _tailChapter = ch;
      _tailEnded = false;
    });
    try {
      final ok = await _ensureChapter(ch);
      if (!mounted || gen != _streamGen) return;
      if (!ok) {
        setState(() {
          _loading = false;
          _error = '这一话没有取到图片，可能源站限制或规则失效';
        });
        return;
      }
      final leaves = _leavesOf(ch);
      final page = wantRestore.clamp(0, leaves.isEmpty ? 0 : leaves.length - 1);
      setState(() {
        _loading = false;
        _stream
          ..clear()
          ..addAll(leaves);
        _headChapter = ch;
        _tailChapter = ch;
      });
      _lastBuilt = -1;
      _userScrolled = false;
      _warmChapter(ch);
      // 以前这里固定写 0：一进阅读页就把上次看到的页码覆盖成第一张。
      _touch(ch, page, force: true);
      // 跳到哪里：有头部占位区时，第 0 张图的顶部在 176px 之后。
      // 直接 jumpTo(0) 会把头部占位区露出来（看着像「怎么跑到上一话那块」）。
      if (_scroll.hasClients) _scroll.jumpTo(_headerSlotHeight);
      if (page > 0) _restoreScroll(ch, page, gen);
      // 预取下一话的图片地址：滑到章末时列表里已经有内容，不用等
      unawaited(_appendNext());
      // 上一话只预热目录/首图，不在这里往流头插：加载完成时用户可能已经
      // 在滑了，中途头插再补滚动位置会让画面抽一下。等真滑到顶部再插。
      _prefetchFirst(ch - 1);
    } catch (e) {
      if (!mounted || gen != _streamGen) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  /// 把连读流滚回上次看到的那一张。
  ///
  /// 条漫里每张图宽度恒等于屏宽，高度 = 屏宽 / 宽高比，所以只要知道
  /// 前面每张的宽高比就能算出偏移；未知的用 [_avgAspect]，跟列表里
  /// 占位高度用的是同一个值，落点不会偏太多。
  ///
  /// 冷启动时列表高度还是估算值，`maxScrollExtent` 会小于目标值，
  /// 一次 `jumpTo` 会被截断到很前面（实测「第 25 张」落到第 4 张）。
  /// 所以连着几帧重试，等 Sliver 的估算长起来再贴上去。
  void _restoreScroll(int ch, int page, int gen) {
    final target = _estimatedOffset(ch, page) + _headerSlotHeight;
    if (target <= 0) return;
    var tries = 0;

    void attempt() {
      if (!mounted || gen != _streamGen || !_scroll.hasClients) return;
      final max = _scroll.position.maxScrollExtent;
      final want = target.clamp(0.0, max);
      if ((_scroll.position.pixels - want).abs() > 1) _scroll.jumpTo(want);
      tries++;
      if (want < target - 1 && tries < 10) {
        WidgetsBinding.instance.addPostFrameCallback((_) => attempt());
      }
    }

    WidgetsBinding.instance.addPostFrameCallback((_) => attempt());
  }

  double _estimatedOffset(int ch, int page) {
    final w = MediaQuery.sizeOf(context).width;
    if (w <= 0) return 0;
    final local = _chLocal[ch];
    final urls = _chPages[ch] ?? const <String>[];
    var h = 0.0;
    for (var i = 0; i < page; i++) {
      double? a;
      if (local != null && i < local.length) {
        a = _fileAspect[local[i].path];
      } else if (i < urls.length) {
        a = _imgAspect[urls[i]];
      }
      h += w / (a ?? _avgAspect);
    }
    return h;
  }

  /// 往连读流末尾追加下一话。滚到接近底部时自动调用。
  ///
  /// `_tailEnded` 只表示「这一话没加载出来」，不等于全书结束 ——
  /// 不然一次网络抖动就会让连读以为读到结尾了。
  Future<void> _appendNext() async {
    if (_appendBusyGen == _streamGen || _tailEnded || _loading) return;
    final next = _tailChapter + 1;
    if (next >= _chapterCount) return;
    final gen = _streamGen;
    _appendBusyGen = gen;
    try {
      final ok = await _ensureChapter(next);
      if (!mounted || gen != _streamGen) return;
      if (!ok) {
        setState(() => _tailEnded = true);
        return;
      }
      setState(() {
        _stream.addAll(_leavesOf(next));
        _tailChapter = next;
      });
      _warmChapter(next);
      _prefetchFirst(next + 1);
      _fillIfShort();
    } catch (_) {
      if (mounted && gen == _streamGen) setState(() => _tailEnded = true);
    } finally {
      if (_appendBusyGen == gen) _appendBusyGen = -1;
    }
  }

  /// 有些话只有一两张图，接上一话后仍不满一屏 —— 主动再补一话，
  /// 否则用户看到的是「一屏就没得滑了」。
  void _fillIfShort() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      if (_scroll.position.maxScrollExtent > 240) return;
      if (_tailChapter >= _chapterCount - 1) return;
      unawaited(_appendNext());
    });
  }

  /// 往连读流**头部**插入上一话。滑到第一张再往上拉时自动调用。
  ///
  /// 【为什么要补偿滚动位置】
  /// 头部插入 N 张图后，列表里原本的内容整体下移了「这 N 张图的高度」。
  /// 不补偿的话，用户手指没动、画面却会瞬间跳下去一屏 —— 看起来像
  /// 「往上滑结果往前跳」，比不支持上一章还糟。
  /// 所以插入后必须 `jumpTo(原位置 + 新插入部分的总高度)`。
  ///
  /// 【为什么要 `correctPixels`】
  /// `jumpTo` 走的是动画通道，会让 ScrollPosition 把「位置变化」当成用户
  /// 滚动写回 `_touch`；而且插入瞬间 `maxScrollExtent` 还是旧值，直接
  /// jumpTo 会被 clamp 截断。`correctPixels` 是给「内容尺寸变了但逻辑位置
  /// 不变」这种情况准备的，正好用在这里。
  /// 等上一话所有图片的宽高比都量出来再头插。
  ///
  /// 未知宽高比的图只能用均值估高；插进流头后图片陆续到位会一张张改高度，
  /// 而它们全在视口上方——用户手指没动，画面却被一次次顶下去，看起来就是
  /// 持续抽搐。先备齐这一话的宽高比，插入时一次算准，之后高度不再变。
  Future<void> _prepareChapterAspects(int ch) async {
    final local = _chLocal[ch];
    if (local != null) {
      await Future.wait(local.map(_measureFile));
      return;
    }
    final urls = _chPages[ch];
    if (urls == null || urls.isEmpty) return;
    final cu = _item.chapters[ch].url;
    await Future.wait([
      for (final u in urls) _fetchImage(u, _headersFor(u, chapterUrl: cu)),
    ]);
  }

  Future<void> _prependPrev() async {
    if (_prependBusyGen == _streamGen || _pendingPrepend || _loading) return;
    if (_headChapter <= 0) return;
    if (_headEnded) {
      // 失败过就等用户点「重试」，不要每次滚动都重新联网打一遍
      return;
    }
    final prev = _headChapter - 1;
    final gen = _streamGen;
    _prependBusyGen = gen;
    try {
      final ok = await _ensureChapter(prev);
      if (!mounted || gen != _streamGen) return;
      if (!ok) {
        setState(() => _headEnded = true);
        return;
      }
      await _prepareChapterAspects(prev);
      if (!mounted || gen != _streamGen) return;
      final head = _leavesOf(prev);
      if (head.isEmpty) {
        if (mounted) setState(() => _headEnded = true);
        return;
      }
      // 还在拖/惯性滑：先挂着，等滚动停下再插，避免插到一半被手指顶走。
      if (_scroll.hasClients && _scroll.position.isScrollingNotifier.value) {
        _pendingPrepend = true;
        return;
      }
      _insertPrevHead(prev, head);
    } catch (_) {
      if (mounted && gen == _streamGen) setState(() => _headEnded = true);
    } finally {
      if (_prependBusyGen == gen) _prependBusyGen = -1;
    }
  }

  void _flushPendingPrepend() {
    if (!mounted || !_pendingPrepend) return;
    if (_scroll.hasClients && _scroll.position.isScrollingNotifier.value) {
      return;
    }
    _pendingPrepend = false;
    if (_loading || _headChapter <= 0) return;
    final prev = _headChapter - 1;
    final head = _leavesOf(prev);
    if (head.isEmpty) return;
    _insertPrevHead(prev, head);
  }

  void _insertPrevHead(int prev, List<_Leaf> head) {
    // 插入前先钉住当前可见图位与图内位置，插入后按锚点补偿，
    // 比「按估算高度补差量」更不容易被宽高比估算误差带偏。
    final anchor = _captureAnchor();
    final oldHead = _headChapter;
    final shift = prependCompensation(
      contentHeight: _heightOfLeaves(head),
      oldHeadChapter: oldHead,
      newHeadChapter: prev,
    );
    setState(() {
      _stream.insertAll(0, head);
      _headChapter = prev;
    });
    _lastBuilt = -1;
    _compensateAfterPrepend(shift, head.length, anchor: anchor);
    _warmChapter(prev);
    _prefetchFirst(prev - 1);
    // 流变长了，尾部也许该顺带补齐（这一话很短时）
    _fillIfShort();
  }

  /// 补偿头部插入造成的滚动位移。
  ///
  /// [firstPass] 为 true 时按估算值贴；下一帧再按「新插入那几张图的实际
  /// 高度」修正一次。单次补偿在冷启动（宽高比还没量到）时误差可达几十像素，
  /// 两帧收敛后用户察觉不到。
  void _compensateAfterPrepend(
    double shift,
    int count, {
    bool firstPass = true,
    StripAnchor? anchor,
  }) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final pos = _scroll.position;
      final want = pos.pixels + shift;
      // correctPixels：内容尺寸变化但用户「看的位置」应当不变
      pos.correctPixels(want);
      if (!firstPass) return;
      // 第二遍：优先按锚点钉住原来可见的那张图及其图内位置；
      // 锚点已不在流里（换话 / 重建）时退回新插入部分的真实高度差。
      final target = anchor == null ? null : _anchorTarget(anchor);
      if (target != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_scroll.hasClients) return;
          _scroll.position.correctPixels(target);
        });
        return;
      }
      final exact = _heightOfLeaves(_stream.take(count).toList());
      final diff = exact - shift;
      if (diff.abs() > 1) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_scroll.hasClients) return;
          _scroll.position.correctPixels(_scroll.position.pixels + diff);
        });
      }
    });
  }

  /// 前插前记下当前可见图位与图内相对偏移。
  StripAnchor? _captureAnchor() {
    if (!_scroll.hasClients || _stream.isEmpty) return null;
    final vi = _firstVisibleIndex();
    if (vi == null || vi < 0 || vi >= _stream.length) return null;
    final leaf = _stream[vi];
    final off = _scroll.position.pixels - _headerSlotHeight;
    var top = 0.0;
    if (_bottomsCache != null && vi > 0 && vi - 1 < _bottomsCache!.length) {
      top = _bottomsCache![vi - 1];
    }
    var relY = off - top;
    if (relY.isNegative) relY = 0;
    return StripAnchor(leaf: StripLeaf(leaf.chapter, leaf.page), relY: relY);
  }

  /// 按锚点在新流里重算目标偏移；锚点找不到返回 null。
  double? _anchorTarget(StripAnchor anchor) {
    final stream = [for (final l in _stream) StripLeaf(l.chapter, l.page)];
    final w = MediaQuery.sizeOf(context).width;
    if (w <= 0) return null;
    final bottoms = stripBottoms(
      stream: stream,
      screenWidth: w,
      averageAspect: _avgAspect,
      aspectOf: _aspectOfLeaf,
    );
    return anchorTargetOffset(stream: stream, bottoms: bottoms, anchor: anchor);
  }

  /// 一批叶子在连读流里占的总高度（含换话分隔条）。
  double _heightOfLeaves(List<_Leaf> leaves) {
    final w = MediaQuery.sizeOf(context).width;
    if (w <= 0) return 0;
    var h = 0.0;
    int? lastChapter;
    for (final leaf in leaves) {
      // 换话处有一条分隔标题，与 _firstVisibleIndex 用同一个 62px
      if (lastChapter != null && lastChapter != leaf.chapter) h += 62;
      lastChapter = leaf.chapter;
      double? a;
      final local = _chLocal[leaf.chapter];
      final urls = _chPages[leaf.chapter];
      if (local != null && leaf.page < local.length) {
        a = _fileAspect[local[leaf.page].path];
      } else if (urls != null && leaf.page < urls.length) {
        a = _imgAspect[urls[leaf.page]];
      }
      h += w / (a ?? _avgAspect);
    }
    return h;
  }

  void _retryPrepend() {
    final broken = _headChapter - 1;
    if (broken < 0) return;
    setState(() {
      _headEnded = false;
      _pendingPrepend = false;
      _chPages.remove(broken);
      _chLocal.remove(broken);
    });
    unawaited(_prependPrev());
  }

  void _retryAppend() {
    final broken = _tailChapter + 1;
    setState(() {
      _tailEnded = false;
      _chPages.remove(broken);
      _chLocal.remove(broken);
    });
    unawaited(_appendNext());
  }

  void _onStripScroll() {
    if (!_scroll.hasClients) return;
    final p = _scroll.position;
    if (p.pixels >= p.maxScrollExtent - 1400) {
      unawaited(_appendNext());
    }
    // 快滑到顶部时开始准备上一话。
    //
    // 800px 这个阈值的来由：条漫一张图约 1.4 屏高（≈1200px），提前
    // 800px 触发意味着「上一话最后一张还差大半屏就到底」时就开始加载，
    // 手速快的人滑到顶时上一话多半已经在了。阈值太大（比如 200）会让
    // 用户滑到顶才发现「没了」，滑不动，体验和不支持一样。
    if (p.pixels <= 800) {
      unawaited(_prependPrev());
    }
    // 进度/章节名要按「视口最上面那一张」算。
    // 不能用 _lastBuilt —— 它是 ListView 预建区（scrollCacheExtent 2600）
    // 的最后一个，比用户真正看到的位置提前四五张，实测看到第 21 张、
    // 存进去却是第 25 张；连读时还会把章节名提前跳到下一话。
    final i = _firstVisibleIndex() ?? _lastBuilt;
    if (i >= 0 && i < _stream.length) {
      final ch = _stream[i].chapter;
      if (ch != _index) {
        _index = ch;
        if (_bars && mounted) setState(() {});
      }
      // 只有用户自己拖动过才写进度。
      // 恢复位置、自动续读会把列表整体顶上去（`jumpTo` / 追加下一话），
      // 这些程序滚动如果也写进度，冷启动时估算偏小就会把进度一路缩回去
      // —— 实测「看到第 25 张」重启后变成第 4 张。
      if (_userScrolled) _touch(ch, _stream[i].page);
    }
  }

  /// 视口顶部对应的是第几张。条漫里每张宽度都是屏宽，高度 = 屏宽 / 宽高比，
  /// 逐张累加就能定位；宽高比未知的用均值（和列表占位高度同一个值）。
  ///
  /// 结果按「每张底边坐标表」缓存后再二分：滚动回调每帧都会调一次，若每帧
  /// 都从第 0 张重新累加（并在未知宽高比时遍历全局宽高比表求均值），
  /// 连读十几话时开销随张数线性涨。表只在流 / 宽高比 / 屏宽变化时重建。
  int? _firstVisibleIndex() {
    if (!_scroll.hasClients || _stream.isEmpty) return null;
    final w = MediaQuery.sizeOf(context).width;
    if (w <= 0) return null;
    // 头部占位区占的高度要从滚动偏移里先扣掉，否则「第 0 张」会被判成
    // 负值，章节名与进度会一直停在一话开头。
    final off = _scroll.position.pixels - _headerSlotHeight;

    // 签名只用「不需要求均值就能拿到」的量：流结构、屏宽、以及两张宽高比表
    // 的变化计数（`_avgAspectRev` 每次学到新比值 +1；本地图走 `_fileAspect`
    // 的 length）。均值本身由 `_imgAspect` 决定，它的任何变化都会伴随 rev
    // 变化 —— 所以稳定帧不必为了算签名再去遍历一次宽高比表求均值。
    final sig =
        '${_stream.length}|$_headChapter|${w.toStringAsFixed(1)}|'
        '$_avgAspectRev|${_fileAspect.length}';
    if (_bottomsSig != sig || _bottomsCache == null) {
      final avg = _avgAspect;
      _bottomsCache = stripBottoms(
        stream: [for (final l in _stream) StripLeaf(l.chapter, l.page)],
        screenWidth: w,
        averageAspect: avg,
        aspectOf: _aspectOfLeaf,
      );
      _bottomsSig = sig;
    }
    final i = visibleLeafIndex(_bottomsCache!, off);
    return i < 0 ? null : i;
  }

  /// 某张图的宽高比（本地优先，其次联网地址；都没量到返回 0 → 用均值）。
  double _aspectOfLeaf(StripLeaf leaf) {
    final local = _chLocal[leaf.chapter];
    final urls = _chPages[leaf.chapter];
    if (local != null && leaf.page < local.length) {
      return _fileAspect[local[leaf.page].path] ?? 0;
    }
    if (urls != null && leaf.page < urls.length) {
      return _imgAspect[urls[leaf.page]] ?? 0;
    }
    return 0;
  }

  /// 进度回写节流：连读时每次滚动都会命中，不能每帧写盘。
  /// 定时器回调必须读字段而不是闭包里的参数，否则缓冲期内的新位置会被旧值覆盖。
  void _recordHistory(int chapter, int page) {
    final total = _item.totalChapters;
    final index = total > 0 ? chapter.clamp(0, total - 1) : chapter;
    final title = index >= 0 && index < _item.chapters.length
        ? _item.chapters[index].name
        : '';
    AppHistory.instance.recordBook(
      _item.book,
      kind: HistoryKind.comic,
      chapterIndex: index,
      pageIndex: page < 0 ? 0 : page,
      chapterCount: total,
      chapterTitle: title,
      localCover: _item.localCover ?? '',
    );
  }

  void _touch(int chapter, int page, {bool force = false}) {
    if (force) {
      _touchTimer?.cancel();
      _lastTouchedChapter = chapter;
      _lastTouchedPage = page;
      _recordHistory(chapter, page);
      unawaited(app.touch(_item.book, chapterIndex: chapter, pageIndex: page));
      return;
    }
    if (chapter == _lastTouchedChapter && page == _lastTouchedPage) return;
    _lastTouchedChapter = chapter;
    _lastTouchedPage = page;
    if (_touchTimer?.isActive ?? false) return;
    _touchTimer = Timer(const Duration(milliseconds: 1200), () {
      // 静默写：漫画页整屏都是图，进度变化时没必要把书架（keepAlive 在
      // PageView 里）整页重建一遍。退出时 dispose 会补一次带通知的写入。
      _recordHistory(_lastTouchedChapter, _lastTouchedPage);
      unawaited(
        app.touch(
          _item.book,
          chapterIndex: _lastTouchedChapter,
          pageIndex: _lastTouchedPage,
          notify: false,
        ),
      );
    });
  }

  // ---------------- 分页模式 ----------------

  Future<void> _load(
    int i, {
    bool restore = false,
    bool toLast = false,
    int? initialPage,
  }) async {
    if (i < 0 || i >= _chapterCount) return;
    // 翻页模式快速连点上一话/下一话时，只认最后一次加载的结果；
    // 旧请求晚回来不能把新章节清成 loading=false、重建 PageController 或报错。
    final gen = ++_loadGen;
    ++_streamGen;
    _clearCurlCache();
    final doRestore = restore && i == _item.chapterIndex;
    setState(() {
      _loading = true;
      _error = null;
      _index = i;
      _page = doRestore ? _item.pageIndex : (initialPage ?? 0);
    });

    try {
      final ok = await _ensureChapter(i);
      if (!mounted || gen != _loadGen) return;
      if (!ok) {
        setState(() {
          _loading = false;
          _error = '这一话没有取到图片，可能源站限制或规则失效';
        });
        return;
      }
      setState(() {
        if (toLast) {
          final perPage = app.settings.comicMode == 2 ? 2 : 1;
          final pages = (_curCount + perPage - 1) ~/ perPage;
          _page = pages > 0 ? pages - 1 : 0;
        }
        _loading = false;
      });
      _afterLoad();
    } catch (e) {
      if (!mounted || gen != _loadGen) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  void _afterLoad() {
    final count = _curCount;
    if (count == 0) return;
    final perPage = app.settings.comicMode == 2 ? 2 : 1;
    final pages = (count + perPage - 1) ~/ perPage;
    final initial = (_page >= 0 && _page < pages) ? _page : 0;
    final old = _pageCtrl;
    _pageCtrl = PageController(initialPage: initial);
    _page = initial;
    _touch(_index, _page, force: true);
    // 旧 controller 可能还被这一帧的 PageView 持有，等这帧结束再释放
    WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    _prefetchNeighbors();
    // 翻页模式当前章也顺手预取：刚打开就往后翻时，不预取一样会白一下。
    _prefetchPages(_page * perPage + (perPage - 1));
  }

  /// 预取相邻话的第一张图，翻过去时不用等
  void _prefetchNeighbors() {
    _prefetchFirst(_index + 1);
    _prefetchFirst(_index - 1);
  }

  /// 预热一章的前几张：占位高度要等图片字节到手才准，先下几张能让
  /// 首屏尽快稳定，滑动时不会因为「占位 → 真实高度」来回跳。
  void _warmChapter(int ch, {int n = 6}) {
    final urls = _chPages[ch];
    if (urls == null || urls.isEmpty) return;
    final cu = _item.chapters[ch].url;
    for (final u in urls.take(n)) {
      unawaited(_fetchImage(u, _headersFor(u, chapterUrl: cu)));
    }
  }

  void _prefetchFirst(int ch) {
    if (ch < 0 || ch >= _chapterCount) return;
    unawaited(() async {
      try {
        final ok = await _ensureChapter(ch);
        if (!ok) return;
        final local = _chLocal[ch];
        if (local != null && local.isNotEmpty) return;
        final urls = _chPages[ch];
        if (urls == null || urls.isEmpty) return;
        for (final u in urls.take(2)) {
          await _fetchImage(
            u,
            _headersFor(u, chapterUrl: _item.chapters[ch].url),
          );
        }
      } catch (_) {}
    }());
  }

  /// 打开某一话：条漫模式重建连读流，分页模式只换当前章
  Future<void> _openChapter(int i, {bool toLast = false}) async {
    if (i < 0 || i >= _chapterCount) {
      _toast(i < 0 ? '已经是第一话' : '已经是最后一话');
      return;
    }
    if (app.settings.comicMode == 0) {
      await _resetStream(i);
    } else {
      await _load(i, toLast: toLast);
    }
  }

  void _go(int delta) => unawaited(_openChapter(_index + delta));

  void _toast(String s) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(content: Text(s), duration: const Duration(seconds: 1)),
      );
  }

  // ---------------- 详情 ----------------

  /// 右上角「详情」：回漫画详情页看简介 / 目录 / 换源。
  ///
  /// 书架里的老条目可能没有 `manga:` 前缀的章节地址，这时按书源根地址反查
  /// 内置图源；实在对不上就提示，不硬跳（详情页拿不到 id 会直接报错）。
  Future<void> _openDetail() async {
    final chapters = _item.chapters;
    final url = _index < chapters.length ? chapters[_index].url : '';
    final ref = MangaRepository.parseChapterUrl(url);

    var sourceId = ref?.sourceId ?? '';
    if (sourceId.isEmpty) {
      for (final s in manga.all) {
        if (s.baseUrl == _item.book.sourceUrl) {
          sourceId = s.id;
          break;
        }
      }
    }
    if (sourceId.isEmpty) {
      _toast('这本书没有关联漫画图源，去漫画书城重新搜索加入');
      return;
    }

    var comicId = ref?.comicId ?? '';
    if (comicId.isEmpty) {
      final segs = Uri.tryParse(_item.book.bookUrl)?.pathSegments ?? const [];
      for (final s in segs.reversed) {
        if (s.isNotEmpty) {
          comicId = s;
          break;
        }
      }
    }

    // 详情页期间不能由这本看不见的漫画抢音量键。
    _syncVolumeKeys(active: false);
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => MangaDetailPage(
          brief: MangaBrief(
            id: comicId,
            title: _item.book.name,
            cover: _item.book.coverUrl,
            sourceId: sourceId,
            url: _item.book.bookUrl,
            latest: _item.book.lastChapter,
          ),
        ),
      ),
    );
    if (!mounted) return;
    // 详情页看得见的时候不该由这本看不见的漫画抢音量键。
    _syncVolumeKeys(active: true);
    // 详情页里可能拉到了新章节，把书架里的最新条目取回来。
    final fresh = app.find(_item.book);
    if (fresh != null) setState(() => _item = fresh);
  }

  // ---------------- 下载 ----------------

  Future<void> _downloadChapter() async {
    final ch = _index;
    if (_chLocal[ch] != null) {
      _toast('本话已下载');
      return;
    }
    _toast('正在下载本话…');
    try {
      final src = _sourceFor(ch);
      final known = _chPages[ch];
      final urls = known != null && known.isNotEmpty
          ? known
          : await sources.loadComicPages(_item.chapters[ch], src);
      if (urls.isEmpty) {
        _toast('没有可下载的图片');
        return;
      }
      final bytes = <List<int>>[];
      for (final u in urls) {
        final b = await _fetchImage(
          u,
          _headersFor(u, chapterUrl: _item.chapters[ch].url),
        );
        if (b != null) bytes.add(b);
      }
      if (bytes.length != urls.length) {
        if (mounted) {
          _toast('下载不完整（${bytes.length}/${urls.length} 张），请重试');
        }
        return;
      }
      // 下载期间用户可能已翻到别的章：全程按开始时捕获的 ch 落盘，
      // 不能再用可变的 _index，否则会把这一话的图写进下一话的缓存。
      await app.writeCachedImages(_item, ch, bytes);
      final saved = await app.readCachedImages(_item, ch);
      if (saved != null && saved.isNotEmpty) {
        // 立刻切到本地文件：否则本次会话还走 _chPages 的在线地址，
        // 下载完再翻回来仍会重新联网。
        _chLocal[ch] = saved;
        _chPages.remove(ch);
        for (final f in saved) {
          unawaited(_measureFile(f));
        }
        if (mounted) setState(() {});
      }
      if (mounted) _toast('已下载 ${bytes.length} 张');
    } catch (e) {
      if (mounted) _toast('下载失败：$e');
    }
  }

  Future<void> _downloadBook() async {
    if (_downloading) {
      _toast('正在下载，请稍候');
      return;
    }

    final total = _chapterCount;
    if (total == 0) {
      // 目录还没补回来（或本身为空）时别弹进度框：没有循环可跑，
      // 对话框要等下一个微任务才建好，收尾时 dlg 还是 null 关不掉。
      _toast('目录为空，无法下载');
      return;
    }
    _downloading = true;
    var done = 0;
    var stop = false;
    var open = true;
    StateSetter? refresh;
    BuildContext? dlg;

    // 进度必须走对话框自己的 StateSetter：`setState` 只重建页面，
    // 对话框里的 `done` 是上一次 build 的闭包值，会一直显示 0 / N。
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) {
          dlg = ctx;
          return StatefulBuilder(
            builder: (ctx, setSt) {
              refresh = setSt;
              return PopScope(
                // 不加这层，返回键能把对话框关掉，而下面的收尾还会
                // `Navigator.pop(context)` —— 那一下弹掉的是阅读页本身。
                canPop: false,
                child: GlassAlertDialog(
                  title: const Text('下载整本漫画'),
                  content: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('$done / $total 话', style: T.body),
                      const SizedBox(height: 12),
                      LinearProgressIndicator(
                        value: total == 0 ? null : done / total,
                        minHeight: 4,
                        backgroundColor: AppColors.surfaceAlt,
                      ),
                    ],
                  ),
                  actions: [
                    TextButton(
                      onPressed: () {
                        stop = true;
                        open = false;
                        Navigator.of(ctx).pop();
                      },
                      child: Text(stop ? '正在停止…' : '停止'),
                    ),
                  ],
                ),
              );
            },
          );
        },
      ),
    );

    try {
      for (var i = 0; i < total && !stop; i++) {
        final exist = await app.readCachedImages(_item, i);
        if (exist == null) {
          try {
            final urls = await sources.loadComicPages(
              _item.chapters[i],
              _sourceFor(i),
            );
            final bytes = <List<int>>[];
            for (final u in urls) {
              if (stop) break;
              final b = await _fetchImage(
                u,
                _headersFor(u, chapterUrl: _item.chapters[i].url),
              );
              if (b != null) bytes.add(b);
            }
            // 有缺页就不落盘：写进去会被 readCachedImages 当成「整话已缓存」，
            // 以后再点缓存也不会补下缺的那几页。
            if (bytes.isNotEmpty && bytes.length == urls.length) {
              await app.writeCachedImages(_item, i, bytes);
            }
          } catch (_) {
            // 单话失败不影响整本继续，跳过继续下一话
          }
        }
        done = i + 1;
        refresh?.call(() {});
      }
    } finally {
      _downloading = false;
      if (open) {
        open = false;
        final c = dlg;
        if (c != null && c.mounted) Navigator.of(c).pop();
      }
    }
    // 本次会话里看过的章节可能还留着 _chPages（在线地址）；批量缓存完成后
    // 已落盘的章节要换成 _chLocal，否则断网再翻仍会去请求在线图。
    final viewed = _chPages.keys.toList();
    var adopted = false;
    for (final ch in viewed) {
      final cached = await app.readCachedImages(_item, ch);
      if (cached == null || cached.isEmpty) continue;
      _chLocal[ch] = cached;
      _chPages.remove(ch);
      for (final f in cached) {
        unawaited(_measureFile(f));
      }
      adopted = true;
    }
    if (mounted) {
      if (adopted) setState(() {});
      _toast(stop ? '已停止，已下载 $done 话' : '下载完成：$done 话');
    }
  }

  // ---------------- 构建 ----------------

  Future<void> _handleExitRequest() async {
    if (_exitPromptBusy) return;
    _exitPromptBusy = true;
    try {
      try {
        final ch = _lastTouchedChapter >= 0 ? _lastTouchedChapter : _index;
        final pg = _lastTouchedPage >= 0
            ? _lastTouchedPage
            : (_index == _item.chapterIndex ? _item.pageIndex : _page);
        await maybePromptShelfOnExit(
          context,
          book: _item.book,
          chapters: _item.chapters,
          chapterCount: _item.totalChapters,
          chapterIndex: ch < 0 ? 0 : ch,
          pageIndex: pg < 0 ? 0 : pg,
        );
      } catch (_) {
        // 提示/入架保存失败也不能把用户困在阅读页里。
      }
      if (!mounted) return;
      Navigator.of(context).pop();
    } finally {
      _exitPromptBusy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        unawaited(_handleExitRequest());
      },
      child: Scaffold(
        backgroundColor: AppColors.isDark
            ? const Color(0xFF0B0D12)
            : const Color(0xFF15181F),
        body: Stack(
          children: [
            Positioned.fill(child: _body()),
            _topBar(),
            if (_bars) _bottomBar(),
          ],
        ),
      ),
    );
  }

  Widget _body() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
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
                  _chPages.remove(_index);
                  _chLocal.remove(_index);
                  unawaited(
                    app.settings.comicMode == 0
                        ? _resetStream(_index)
                        : _load(_index),
                  );
                },
                child: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }

    final mode = app.settings.comicMode;
    if (mode == 0) {
      if (_stream.isEmpty) return const SizedBox.shrink();
      return _strip();
    }
    final count = _curCount;
    if (count == 0) return const SizedBox.shrink();
    if (app.settings.comicCurl) return _curlPaged(count, mode == 2);
    return _paged(count, mode == 2);
  }

  // ---------------- 图片 ----------------

  Future<void> _measureFile(File f) {
    if (_fileAspect.containsKey(f.path)) return SynchronousFuture<void>(null);
    final pending = _fileMeasuring[f.path];
    if (pending != null) return pending;
    late final Future<void> job;
    job = () async {
      try {
        // 只读文件头拿宽高比，不再把整份压缩文件读进来；
        // 头解析失败时 helper 内部再回退读整份 + descriptor。
        final a = await readAspectFromFile(f);
        if (a == null) return;
        final old = _fileAspect[f.path];
        // 重复测到同一个值：高度不动，不补偿。
        if (old != null && (old - a).abs() < 1e-9) return;
        // 先按旧宽高比表算好锚点补偿（写表前读数），写表 + 刷新缓存后再校正。
        final compensate = _lateAspectCompensation(f, newAspect: a);
        _fileAspect[f.path] = a;
        _avgAspectRev++; // 均值记忆作废；底边表签名随之失效
        _bottomsCache = null;
        _bottomsSig = '';
        if (mounted) setState(() {});
        compensate?.call();
      } catch (_) {
      } finally {
        _fileMeasuring.remove(f.path);
      }
    }();
    _fileMeasuring[f.path] = job;
    return job;
  }

  /// 本地图宽高比迟到到位后，算「锚点以上高度变化 Δ」并在布局更新后校正
  /// 滚动位置，保持当前可见图与图内偏移不变。
  ///
  /// 返回 null 表示没有可靠锚点 / 当前不该校正（手动拖动、前插 / 追加在跑、
  /// 捏合、停在顶部等），调用方保持原行为：只写宽高比表，不动滚动位置。
  VoidCallback? _lateAspectCompensation(File f, {required double newAspect}) {
    if (!mounted || !_scroll.hasClients || _stream.isEmpty) return null;
    // 装载 / 前插 / 追加 / 捏合 / 手动拖动或惯性滚动期间不插手，避免和
    // 程序滚动、手指拖动互相顶；停在顶部（头部占位区）时交给前插补偿路径。
    if (_loading || _pendingPrepend) return null;
    if (_prependBusyGen == _streamGen || _appendBusyGen == _streamGen)
      return null;
    if (_pinching) return null;
    final pos = _scroll.position;
    if (pos.isScrollingNotifier.value) return null;
    if (pos.pixels <= _headerSlotHeight + 1) return null;

    // 找到这张图在当前流里的位置；不在流里（预热到的邻章）就不补偿。
    var leafIndex = -1;
    for (var i = 0; i < _stream.length; i++) {
      final leaf = _stream[i];
      final local = _chLocal[leaf.chapter];
      if (local != null &&
          leaf.page < local.length &&
          local[leaf.page].path == f.path) {
        leafIndex = i;
        break;
      }
    }
    if (leafIndex < 0) return null;

    // 当前可见锚点：可见图位 + 图内相对偏移。锚点不可靠就不补。
    final anchor = _captureAnchor();
    if (anchor == null) return null;
    var anchorIndex = -1;
    for (var i = 0; i < _stream.length; i++) {
      final l = _stream[i];
      if (l.chapter == anchor.leaf.chapter && l.page == anchor.leaf.page) {
        anchorIndex = i;
        break;
      }
    }
    if (anchorIndex < 0) return null;

    final w = MediaQuery.sizeOf(context).width;
    if (w <= 0) return null;

    // before/after 都取旧表（写表前）；本图若在锚点之前，after 用新比例替换。
    final before = <double?>[];
    final after = <double?>[];
    for (var i = 0; i < anchorIndex; i++) {
      final l = _stream[i];
      final a = _aspectOfLeaf(StripLeaf(l.chapter, l.page));
      // _aspectOfLeaf 未知返回 0；stripLeafHeight 口径里 0 也按均值，转 null 等价。
      before.add(a == 0 ? null : a);
      after.add(a == 0 ? null : a);
    }
    if (leafIndex < anchorIndex) after[leafIndex] = newAspect;

    final delta = lateAspectDelta(
      stream: [for (final l in _stream) StripLeaf(l.chapter, l.page)],
      screenWidth: w,
      averageAspect: _avgAspect,
      aspectsBefore: before,
      aspectsAfter: after,
      anchorIndex: anchorIndex,
    );
    if (delta.abs() < 1) return null;

    return () {
      if (!mounted || !_scroll.hasClients) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients) return;
        final p = _scroll.position;
        // 补偿窗口内又开始拖动 / 前插 / 装载：放弃校正。
        if (p.isScrollingNotifier.value || _loading || _pendingPrepend) return;
        p.correctPixels(p.pixels + delta);
      });
    };
  }

  Widget _fileImage(
    File f, {
    BoxFit fit = BoxFit.contain,
    bool fillWidth = false,
    int? decodeWidth,
  }) {
    final a = _fileAspect[f.path];
    final img = comicPicture(
      file: f,
      fit: fit,
      fillWidth: fillWidth,
      decodeWidth: decodeWidth,
      errorBuilder: () => _placeholder('图片加载失败'),
    );
    if (a == null) {
      unawaited(_measureFile(f));
      return AspectRatio(aspectRatio: _avgAspect, child: img);
    }
    return AspectRatio(
      aspectRatio: a,
      child: fillWidth ? SizedBox(width: double.infinity, child: img) : img,
    );
  }

  Widget _netImage(
    String url, {
    required String chapterUrl,
    BoxFit fit = BoxFit.contain,
    bool fillWidth = false,
    int? decodeWidth,
    int? upscaleTo,
  }) {
    final hit = _imgCache[url];
    if (hit != null) {
      return _buildImage(
        url,
        hit,
        fit: fit,
        fillWidth: fillWidth,
        decodeWidth: decodeWidth,
        upscaleTo: upscaleTo,
      );
    }
    return FutureBuilder<Uint8List?>(
      future: _fetchImage(url, _headersFor(url, chapterUrl: chapterUrl)),
      builder: (context, snap) {
        final data = snap.data;
        if (data != null) {
          return _buildImage(
            url,
            data,
            fit: fit,
            fillWidth: fillWidth,
            decodeWidth: decodeWidth,
            upscaleTo: upscaleTo,
          );
        }
        final done = snap.connectionState == ConnectionState.done;
        return _placeholder(done ? '图片加载失败' : null, aspect: _imgAspect[url]);
      },
    );
  }

  Widget _buildImage(
    String url,
    Uint8List bytes, {
    required BoxFit fit,
    bool fillWidth = false,
    int? decodeWidth,
    int? upscaleTo,
  }) {
    final img = comicPicture(
      bytes: bytes,
      fit: fit,
      fillWidth: fillWidth,
      decodeWidth: decodeWidth,
      upscaleTo: upscaleTo,
      errorBuilder: () => _placeholder('图片加载失败'),
    );
    final a = _imgAspect[url];
    if (a == null) return img;
    return AspectRatio(
      aspectRatio: a,
      child: fillWidth ? SizedBox(width: double.infinity, child: img) : img,
    );
  }

  Widget _placeholder(String? text, {double? aspect}) {
    return AspectRatio(
      aspectRatio: aspect ?? _avgAspect,
      child: Center(
        child: text == null
            ? const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(
                  strokeWidth: 1.6,
                  color: Colors.white24,
                ),
              )
            : Text(
                text,
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.35),
                  fontSize: 12,
                ),
              ),
      ),
    );
  }

  // ---------------- 条漫连读 ----------------

  Widget _strip() {
    final count = _stream.length;
    // 条漫是 fitWidth 撑满屏宽、**没有缩放手势**，按屏宽档位解码即可：
    // 原图 1200×1800 全尺寸解成 RGBA 约 8MB，一屏几张就撑爆 imageCache。
    // 每帧算一次，一屏几十张共用；翻页 / 双页模式有 4× 缩放，不走这条路。
    final stripDecodeWidth = comicStripDecodeWidth(
      MediaQuery.sizeOf(context).width,
      MediaQuery.devicePixelRatioOf(context),
    );
    // 高清开关打开时，按屏宽物理像素做「刚好铺满」的放大目标。
    // 关着就传 null，一条 upscale 路径都不进（连尺寸探测都不做）。
    final upTo = mangaUpscalePrefs.enabled ? stripDecodeWidth : null;
    // 头部占位：只有「上面还有话」时才加。加在 index 0 之前，
    // 计数器整体 +1，所以下面的 _stream[i - 1] 要相应平移。
    final hasHeadSlot = _headChapter > 0;
    return PinchPeek(
      transformKey: const ValueKey('comic-pinch-transform'),
      onPinchChanged: _onPinchChanged,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: _toggleBars,
        child: NotificationListener<ScrollStartNotification>(
          // 只有「手指拖动」起来的滚动才算用户在看这一页；
          // jumpTo 恢复位置、追加下一话都不带 dragDetails。
          onNotification: (n) {
            if (n.dragDetails != null) _userScrolled = true;
            return false;
          },
          child: NotificationListener<ScrollEndNotification>(
            onNotification: (n) {
              if (n.depth == 0) _flushPendingPrepend();
              return false;
            },
            child: ListView.builder(
              controller: _scroll,
              // 双指捏合查看细节期间锁滚动，抬手回弹还原后恢复（单指滑动不受影响）。
              physics: _pinching
                  ? const NeverScrollableScrollPhysics()
                  : _dragPhysics,
              padding: EdgeInsets.zero,
              // 多预建一两屏，滑到之前图片已经在下载
              scrollCacheExtent: const ScrollCacheExtent.pixels(2600),
              itemCount: count + 1 + (hasHeadSlot ? 1 : 0),
              itemBuilder: (context, raw) {
                if (hasHeadSlot && raw == 0) return _stripHeader();
                final i = hasHeadSlot ? raw - 1 : raw;
                if (i >= count) return _stripFooter();
                _lastBuilt = i;
                final leaf = _stream[i];
                final chapterUrl = _item.chapters[leaf.chapter].url;
                final local = _chLocal[leaf.chapter];
                final Widget pic;
                if (local != null && leaf.page < local.length) {
                  pic = _fileImage(
                    local[leaf.page],
                    fit: BoxFit.fitWidth,
                    fillWidth: true,
                    decodeWidth: stripDecodeWidth,
                  );
                } else {
                  final urls = _chPages[leaf.chapter];
                  pic = (urls == null || leaf.page >= urls.length)
                      ? _placeholder(null)
                      : _netImage(
                          urls[leaf.page],
                          chapterUrl: chapterUrl,
                          fit: BoxFit.fitWidth,
                          fillWidth: true,
                          decodeWidth: stripDecodeWidth,
                          upscaleTo: upTo,
                        );
                }
                // 换话的地方插一条细标题，读起来才知道已经接上下一话了
                final isHead = i > 0 && _stream[i - 1].chapter != leaf.chapter;
                if (!isHead) return pic;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [_chapterDivider(leaf.chapter), pic],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _chapterDivider(int ch) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 26, 20, 18),
      child: Row(
        children: [
          Expanded(
            child: Container(
              height: 1,
              color: Colors.white.withValues(alpha: 0.12),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Text(
              // 章节名本身常带「第 14 话」前缀，别叠加成「第 14 话 · 第14话 鲁莽」
              _item.chapters[ch].name.startsWith('第')
                  ? _item.chapters[ch].name
                  : '第 ${ch + 1} 话 · ${_item.chapters[ch].name}',
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.5),
                fontSize: 11.5,
              ),
            ),
          ),
          Expanded(
            child: Container(
              height: 1,
              color: Colors.white.withValues(alpha: 0.12),
            ),
          ),
        ],
      ),
    );
  }

  /// 连读流顶部：正在接上一话 / 上一话没加载出来。
  ///
  /// 这一块高度**固定**（不是「加载完突然变高」），所以头部前插后的滚动
  /// 补偿能算准；换成 0 高加载条会让补偿值每帧都变，画面反而抖。
  Widget _stripHeader() {
    if (_headEnded) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(24, 90, 24, 36),
        child: Column(
          children: [
            Text(
              '上一话没加载出来',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.55),
                fontSize: 13.5,
              ),
            ),
            const SizedBox(height: 14),
            Pressable(
              onTap: _retryPrepend,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 22,
                  vertical: 10,
                ),
                decoration: ShapeDecoration(
                  color: Colors.white.withValues(alpha: 0.12),
                  shape: Ios27Radii.shape(Ios27Radii.pill),
                ),
                child: const Text(
                  '重试',
                  style: TextStyle(color: Colors.white, fontSize: 13.5),
                ),
              ),
            ),
          ],
        ),
      );
    }
    final prev = _headChapter - 1;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 90, 24, 36),
      child: Column(
        children: [
          const SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(
              strokeWidth: 1.6,
              color: Colors.white24,
            ),
          ),
          const SizedBox(height: 14),
          Text(
            prev >= 0 && prev < _chapterCount
                ? '正在接上「${_item.chapters[prev].name}」…'
                : '正在接上一话…',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.45),
              fontSize: 12.5,
            ),
          ),
        ],
      ),
    );
  }

  /// 连读流末尾：还有下一话就在后台自动接上，只有真到全书结尾才给提示。
  Widget _stripFooter() {
    final hasMore = _tailChapter < _chapterCount - 1;
    if (_tailEnded && hasMore) {
      // 追加失败（多半是网络），给一个可点的重试，但不打断阅读
      return Padding(
        padding: EdgeInsets.fromLTRB(24, 36, 24, 90),
        child: Column(
          children: [
            Text(
              '下一话没加载出来',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.55),
                fontSize: 13.5,
              ),
            ),
            const SizedBox(height: 14),
            Pressable(
              onTap: _retryAppend,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 22,
                  vertical: 10,
                ),
                decoration: ShapeDecoration(
                  color: Colors.white.withValues(alpha: 0.12),
                  shape: Ios27Radii.shape(Ios27Radii.pill),
                ),
                child: const Text(
                  '重试',
                  style: TextStyle(color: Colors.white, fontSize: 13.5),
                ),
              ),
            ),
          ],
        ),
      );
    }
    if (hasMore) {
      return Padding(
        padding: EdgeInsets.fromLTRB(24, 36, 24, 90),
        child: Column(
          children: [
            const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(
                strokeWidth: 1.6,
                color: Colors.white24,
              ),
            ),
            const SizedBox(height: 14),
            Text(
              '正在接上「${_item.chapters[_tailChapter + 1].name}」…',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.45),
                fontSize: 12.5,
              ),
            ),
          ],
        ),
      );
    }
    return Padding(
      padding: EdgeInsets.fromLTRB(24, 36, 24, 90),
      child: Text(
        '已经是最后一话',
        textAlign: TextAlign.center,
        style: TextStyle(
          color: Colors.white.withValues(alpha: 0.5),
          fontSize: 13.5,
        ),
      ),
    );
  }

  // ---------------- 书本翻页（单页 / 双页） ----------------

  String? _curlKeyFor(int p, int targetW) {
    final local = _curLocal;
    if (local != null && p < local.length) {
      return 'f:${local[p].path}|w$targetW';
    }
    final urls = _curPages;
    if (p < urls.length) return 'u:${urls[p]}|w$targetW';
    return null;
  }

  void _disposeCurlImage(ui.Image img, {bool delayed = true}) {
    if (delayed) {
      Future<void>.delayed(const Duration(seconds: 1), () {
        if (!_curlDisposed.add(img)) return;
        try {
          img.dispose();
        } catch (_) {}
      });
      return;
    }
    if (!_curlDisposed.add(img)) return;
    try {
      img.dispose();
    } catch (_) {}
  }

  void _clearCurlCache() {
    _curlGen++;
    _curlLoading.clear();
    _curlFailed.clear();
    _curlDesired = <String>{};
    final old = _curlImages.values.toList();
    _curlImages.clear();
    _curlOrder.clear();
    for (final img in old) {
      _disposeCurlImage(img);
    }
    _curlRev++;
  }

  /// 把当前屏及前后一屏要用的几张图先解成 ui.Image。
  /// BookCurlView 抓贴图是同步的，异步 Image 首帧只会抓到占位。
  void _warmCurlPages(int pages, int perPage, int targetW, int spread) {
    if (_curCount == 0 || pages <= 0) return;
    final s0 = (spread - 1).clamp(0, pages - 1);
    final s1 = (spread + 1).clamp(0, pages - 1);
    final desired = <String>{};
    final todo = <(String, int)>[];
    for (var s = s0; s <= s1; s++) {
      for (var k = 0; k < perPage; k++) {
        final p = s * perPage + k;
        if (p >= _curCount) continue;
        final key = _curlKeyFor(p, targetW);
        if (key == null) continue;
        desired.add(key);
        if (!_curlImages.containsKey(key) &&
            !_curlLoading.contains(key) &&
            !_curlFailed.contains(key)) {
          todo.add((key, p));
        }
      }
    }
    _curlDesired = desired;
    final stale = _curlImages.keys
        .where((k) => !desired.contains(k))
        .toList(growable: false);
    final staleFailed = _curlFailed
        .where((k) => !desired.contains(k))
        .toList(growable: false);
    if (stale.isNotEmpty || staleFailed.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        for (final k in staleFailed) {
          _curlFailed.remove(k);
        }
        for (final k in stale) {
          if (_curlDesired.contains(k)) continue;
          final img = _curlImages.remove(k);
          _curlOrder.remove(k);
          if (img != null) _disposeCurlImage(img);
        }
      });
    }
    for (final e in todo) {
      _startCurlDecode(e.$1, e.$2, targetW);
    }
  }

  void _startCurlDecode(String key, int p, int targetW) {
    final gen = _curlGen;
    _curlLoading.add(key);
    unawaited(() async {
      ui.Image? decoded;
      try {
        Uint8List? bytes;
        final local = _curLocal;
        if (local != null && p < local.length) {
          bytes = await local[p].readAsBytes();
        } else {
          final urls = _curPages;
          if (p >= urls.length) throw StateError('no page');
          final cu = _index < _chapterCount ? _item.chapters[_index].url : '';
          bytes = await _fetchImage(
            urls[p],
            _headersFor(urls[p], chapterUrl: cu),
          );
        }
        if (bytes == null || bytes.isEmpty) throw StateError('empty');
        final codec = await ui.instantiateImageCodec(
          bytes,
          targetWidth: targetW,
        );
        try {
          final frame = await codec.getNextFrame();
          decoded = frame.image;
        } finally {
          codec.dispose();
        }
        final image = decoded;
        if (!mounted || gen != _curlGen) {
          image.dispose();
          return;
        }
        _curlLoading.remove(key);
        final old = _curlImages.remove(key);
        if (old != null) {
          _curlOrder.remove(key);
          _disposeCurlImage(old);
        }
        _curlImages[key] = image;
        _curlOrder.add(key);
        _curlFailed.remove(key);
        _curlRev++;
        setState(() {});
      } catch (_) {
        if (!mounted || gen != _curlGen) return;
        _curlLoading.remove(key);
        if (_curlFailed.add(key)) {
          _curlRev++;
          setState(() {});
        }
      }
    }());
  }

  Widget _curlImageWidget(int p, int targetW) {
    final key = _curlKeyFor(p, targetW);
    final img = key == null ? null : _curlImages[key];
    if (img != null) {
      return ColoredBox(
        color: _readerBg,
        child: SizedBox.expand(
          child: RawImage(
            image: img,
            fit: BoxFit.contain,
            filterQuality: FilterQuality.medium,
          ),
        ),
      );
    }
    if (key != null && _curlFailed.contains(key)) {
      return ColoredBox(
        color: _readerBg,
        child: Center(
          child: Text(
            '图片加载失败',
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.4),
              fontSize: 12,
            ),
          ),
        ),
      );
    }
    return ColoredBox(
      color: _readerBg,
      child: const Center(
        child: SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(
            strokeWidth: 1.6,
            color: Colors.white24,
          ),
        ),
      ),
    );
  }

  Widget _curlEdgePage(String label, {bool blank = false}) {
    if (blank) {
      return ColoredBox(color: _readerBg, child: const SizedBox.expand());
    }
    return ColoredBox(
      color: _readerBg,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              label == '上一话'
                  ? IosIcons.chevron_left_rounded
                  : IosIcons.chevron_right_rounded,
              color: Colors.white.withValues(alpha: 0.45),
              size: 30,
            ),
            const SizedBox(height: 8),
            Text(
              label,
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.55),
                fontSize: 13,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _curlPaged(int count, bool double) {
    final perPage = double ? 2 : 1;
    final pages = (count + perPage - 1) ~/ perPage;
    if (pages <= 0) return const SizedBox.shrink();
    final rtl = app.settings.comicRtl;
    final hasPrev = _index > 0;
    final hasNext = _index < _chapterCount - 1;
    final offset = hasPrev ? 1 : 0;
    final total = pages + offset + (hasNext ? 1 : 0);
    final spread = _page.clamp(0, pages - 1);
    final dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 3.0);
    final screenW = MediaQuery.sizeOf(context).width;
    final targetW = (screenW * dpr / perPage).round().clamp(360, 2048);
    _warmCurlPages(pages, perPage, targetW, spread);

    Widget buildPage(BuildContext ctx, int view, bool rightHalf) {
      final Widget content;
      if (view < offset) {
        content = _curlEdgePage('上一话', blank: rightHalf);
      } else if (view >= offset + pages) {
        content = _curlEdgePage('下一话', blank: rightHalf);
      } else {
        final s = view - offset;
        final first = s * perPage;
        final p = double ? first + (rightHalf ? 1 : 0) : first;
        content = p >= count
            ? _curlEdgePage('', blank: true)
            : _curlImageWidget(p, targetW);
      }
      if (rtl) {
        return Transform(
          alignment: Alignment.center,
          transform: Matrix4.diagonal3Values(-1, 1, 1),
          child: content,
        );
      }
      return content;
    }

    Widget curl = BookCurlView(
      pageCount: total,
      index: spread + offset,
      dual: double,
      paperColor: _readerBg,
      pageBuilder: buildPage,
      controller: _bookCurlCtrl,
      contentRevision: [
        _index,
        _streamGen,
        _curlRev,
        rtl,
        double,
        count,
        pages,
        targetW,
        identityHashCode(_curLocal),
        identityHashCode(_curPages),
      ].join('|'),
      onIndexChanged: (i) {
        if (i < offset) {
          _turnChapter(-1, toLast: true);
          return;
        }
        if (i >= offset + pages) {
          _turnChapter(1);
          return;
        }
        final next = i - offset;
        if (!mounted || next == _page) return;
        setState(() => _page = next);
        _touch(_index, next, force: true);
        final last = (next * perPage + (perPage - 1)).clamp(0, count - 1);
        _prefetchPages(last);
      },
    );
    if (rtl) {
      // 日漫从右往左：把整本书水平镜像，页面内容在 buildPage 里反镜像；
      // 拖动手势也会经 Transform 命中测试自动镜像成从左边翻向右边。
      curl = Transform(
        alignment: Alignment.center,
        transform: Matrix4.diagonal3Values(-1, 1, 1),
        child: curl,
      );
    }
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTapUp: (d) {
        final x = d.localPosition.dx;
        final w = MediaQuery.of(context).size.width;
        if (x < w * 0.28) {
          _turn(rtl ? 1 : -1, pages);
        } else if (x > w * 0.72) {
          _turn(rtl ? -1 : 1, pages);
        } else {
          _toggleBars();
        }
      },
      child: ColoredBox(color: _readerBg, child: curl),
    );
  }

  // ---------------- 单页 / 双页 ----------------

  Widget _paged(int count, bool double) {
    final perPage = double ? 2 : 1;
    final pages = (count + perPage - 1) ~/ perPage;
    final rtl = app.settings.comicRtl;

    Widget buildPage(int i) {
      final first = i * perPage;
      if (!double) {
        return _Zoomable(
          onHint: _zoomHint,
          onPinchChanged: _onPinchChanged,
          child: _pageImage(first),
        );
      }
      final b = first + 1;
      // 张数是奇数时最后一屏只有一张：另一侧留白。
      // 旧写法在「从右往左」下会把第一张画两次（左槽拿不到 b 就退回 first），
      // 视觉上是同一张图并排出现两遍。
      final single = b >= count;
      if (rtl) {
        return _Zoomable(
          onHint: _zoomHint,
          onPinchChanged: _onPinchChanged,
          child: Row(
            children: [
              Expanded(child: single ? const SizedBox.shrink() : _pageImage(b)),
              Expanded(child: _pageImage(first)),
            ],
          ),
        );
      }
      return _Zoomable(
        onHint: _zoomHint,
        onPinchChanged: _onPinchChanged,
        child: Row(
          children: [
            Expanded(child: _pageImage(first)),
            Expanded(child: single ? const SizedBox.shrink() : _pageImage(b)),
          ],
        ),
      );
    }

    return GestureDetector(
      onTapUp: (d) {
        final x = d.localPosition.dx;
        final w = MediaQuery.of(context).size.width;
        if (x < w * 0.28) {
          _turn(rtl ? 1 : -1, pages);
        } else if (x > w * 0.72) {
          _turn(rtl ? -1 : 1, pages);
        } else {
          _toggleBars();
        }
      },
      child: NotificationListener<OverscrollNotification>(
        // 翻到本章最后一页还继续往前滑 → 直接接下一话
        onNotification: (n) {
          if (n.depth != 0) return false;
          if (n.overscroll > 0 && _page >= pages - 1) {
            _turnChapter(1);
          } else if (n.overscroll < 0 && _page <= 0) {
            _turnChapter(-1);
          }
          return false;
        },
        child: PageView.builder(
          controller: _pageCtrl,
          reverse: rtl,
          // 双指捏合查看细节期间锁翻页，抬手回弹还原后恢复（单指滑动翻页不受影响）。
          physics: _pinching
              ? const NeverScrollableScrollPhysics()
              : _dragPhysics,
          itemCount: pages,
          onPageChanged: (i) {
            setState(() => _page = i);
            _touch(_index, i, force: true);
            // 双页模式一屏两张，预取从「本屏最后一张」往后数，
            // 否则永远少预取一张、翻过去还是白一下。
            _prefetchPages(i * perPage + (perPage - 1));
          },
          itemBuilder: (context, i) => buildPage(i),
        ),
      ),
    );
  }

  void _turnChapter(int delta, {bool toLast = false}) {
    if (_chapterTurning) return;
    final target = _index + delta;
    if (target < 0 || target >= _chapterCount) return;
    _chapterTurning = true;
    _chapterTurnTimer?.cancel();
    _chapterTurnTimer = Timer(const Duration(milliseconds: 700), () {
      if (mounted) _chapterTurning = false;
    });
    unawaited(_openChapter(target, toLast: toLast));
  }

  Widget _pageImage(int i) {
    final local = _curLocal;
    if (local != null && i < local.length) {
      return SizedBox.expand(child: _fileImage(local[i]));
    }
    final urls = _curPages;
    if (i >= urls.length) return const SizedBox.shrink();
    return SizedBox.expand(
      child: _netImage(urls[i], chapterUrl: _item.chapters[_index].url),
    );
  }

  void _zoomHint() => _toast('已放大');

  /// 翻页模式的前瞻预取（v1.26.37）：把紧随其后的 [n] 张先拉下来。
  ///
  /// 【为什么需要】条漫模式靠 `ListView` 的 `scrollCacheExtent: 2600`（约两屏）
  /// 自动把下一批图拉进来 —— 那个机制在 `PageView` 上不存在：`PageView` 默认
  /// 只建当前页（`allowImplicitScrolling` 为 false 时连紧邻页都不建），
  /// 于是每翻一页都要现场 `_fetchImage`，用户看到的就是「翻过去白一下」。
  ///
  /// 只取当前章的后面几张。**不跨话预取**：下一话的图得先知道章节的图片地址，
  /// 而那是 `_ensureChapter` 的活（要联网拿目录页）—— 翻页模式一次只看到一页，
  /// 提前为 3 页之后的换话付一次网络请求不划算，且会和 `_turnChapter` 抢。
  /// 换话的预取由 `_prefetchNeighbors` 单独负责（它只取第一张）。
  void _prefetchPages(int from, {int n = 3}) {
    final urls = _curPages;
    if (urls.isEmpty) return;
    final cu = _index < _chapterCount ? _item.chapters[_index].url : '';
    for (final i in prefetchIndices(from: from, total: urls.length, n: n)) {
      // 已命中缓存的会被 _fetchImage 立刻返回 SynchronousFuture，不产生开销
      unawaited(_fetchImage(urls[i], _headersFor(urls[i], chapterUrl: cu)));
    }
  }

  void _turn(int dir, int pages) {
    if (_curlActive) {
      if (_bookCurlCtrl.isAnimating) return;
      final target = _page + dir;
      if (target < 0) {
        _turnChapter(-1, toLast: true);
        return;
      }
      if (target >= pages) {
        _turnChapter(1);
        return;
      }
      _bookCurlCtrl.turn(dir);
      return;
    }
    final now = _pageCtrl.hasClients
        ? (_pageCtrl.page?.round() ?? _page)
        : _page;
    final target = now + dir;
    if (target < 0) {
      _turnChapter(-1, toLast: true);
      return;
    }
    if (target >= pages) {
      _turnChapter(1);
      return;
    }
    _pageCtrl.animateToPage(
      target,
      duration: Motion.base,
      curve: Motion.easeOut,
    );
  }

  // ---------------- 工具栏 ----------------

  Widget _topBar() {
    return AnimatedPositioned(
      duration: Motion.base,
      curve: Motion.easeOut,
      top: _bars ? 0 : -110,
      left: 0,
      right: 0,
      child: Container(
        padding: EdgeInsets.only(
          top: MediaQuery.of(context).padding.top,
          bottom: 8,
          left: NavBack.leading,
          right: 6,
        ),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Colors.black.withValues(alpha: 0.82),
              Colors.black.withValues(alpha: 0.0),
            ],
          ),
        ),
        child: Row(
          children: [
            // 【v1.26.38】退出键统一走 NavBack：全屏阅读的工具栏原来用
            // IconButton（48 宽、居中偏右 30dp），与二级页的 28dp 差一点点，
            // 退出阅读再进别的页面时能看出箭头横跳。
            NavBack(color: Colors.white, glass: false),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _item.book.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    _chapterCount == 0
                        ? ''
                        : '${_index + 1}/$_chapterCount · ${_item.chapters[_index].name}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.55),
                      fontSize: 11.5,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              onPressed: _openDetail,
              tooltip: '详情',
              icon: const Icon(
                IosIcons.info_outline_rounded,
                color: Colors.white,
              ),
            ),
            IconButton(
              onPressed: _downloadChapter,
              tooltip: '下载本话',
              icon: const Icon(IosIcons.download_rounded, color: Colors.white),
            ),
          ],
        ),
      ),
    );
  }

  Widget _bottomBar() {
    final mode = app.settings.comicMode;
    final label = mode == 0
        ? '条漫'
        : app.settings.comicCurl
        ? (mode == 1 ? '书本单页' : '书本双页')
        : mode == 1
        ? '${_page + 1}/$_curCount'
        : '双页';

    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: Container(
        padding: EdgeInsets.only(
          top: 10,
          bottom: MediaQuery.of(context).padding.bottom + 8,
        ),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.bottomCenter,
            end: Alignment.topCenter,
            colors: [
              Colors.black.withValues(alpha: 0.85),
              Colors.black.withValues(alpha: 0.0),
            ],
          ),
        ),
        child: Row(
          children: [
            _bar(IosIcons.format_list_bulleted_rounded, '目录', _openToc),
            _bar(IosIcons.chevron_left_rounded, '上一话', () => _go(-1)),
            _bar(IosIcons.image_rounded, label, _openStyle),
            _bar(IosIcons.chevron_right_rounded, '下一话', () => _go(1)),
            _bar(IosIcons.download_for_offline_outlined, '下载', _downloadBook),
          ],
        ),
      ),
    );
  }

  Widget _bar(IconData icon, String label, VoidCallback onTap) {
    return Expanded(
      child: Pressable(
        onTap: onTap,
        scale: 0.94,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            children: [
              IosIcon(icon, size: 21, color: Colors.white.withValues(alpha: 0.86)),
              const SizedBox(height: 5),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  color: Colors.white.withValues(alpha: 0.6),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openToc() {
    showSheet(
      context,
      SizedBox(
        height: MediaQuery.of(context).size.height * 0.7,
        child: Column(
          children: [
            const SizedBox(height: 10),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
              child: Row(
                children: [
                  Text('目录 · $_chapterCount 话', style: T.section),
                  const Spacer(),
                  // 【v1.32.0 数字滚动】当前话序号逐位滚。
                  RollingText('${_index + 1}', style: T.caption),
                ],
              ),
            ),
            Expanded(
              child: ListView.builder(
                itemCount: _chapterCount,
                itemBuilder: (context, i) {
                  final active = i == _index;
                  return InkWell(
                    onTap: () {
                      Navigator.pop(context);
                      unawaited(_openChapter(i));
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 13,
                      ),
                      decoration: BoxDecoration(
                        border: Border(
                          bottom: BorderSide(color: AppColors.line),
                        ),
                      ),
                      child: Text(
                        _item.chapters[i].name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          color: active ? AppColors.accent : AppColors.ink,
                          fontWeight: active
                              ? FontWeight.w600
                              : FontWeight.w400,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _openStyle() {
    // 高清放大第一次开启的说明要在弹层内显示：弹层盖着底层的 SnackBar。
    String? upscaleHint;
    showSheet(
      context,
      StatefulBuilder(
        builder: (context, setSheet) {
          void apply({int? mode, bool? rtl, bool? curl}) {
            final oldMode = app.settings.comicMode;
            final switchingMode = mode != null && mode != oldMode;
            // 切换阅读方式时按「当前实际在看第几张图」换算到新模式，不能把
            // 单页页码当双页屏号、也不能切回条漫时拿旧历史页号从第一张开始。
            int? anchorImage;
            if (switchingMode) {
              if (oldMode == 0) {
                final vis = _firstVisibleIndex() ?? _lastBuilt;
                final leaf = (vis >= 0 && vis < _stream.length)
                    ? _stream[vis]
                    : null;
                if (leaf != null && leaf.chapter == _index) {
                  anchorImage = leaf.page;
                } else if (_lastTouchedChapter == _index &&
                    _lastTouchedPage >= 0) {
                  anchorImage = _lastTouchedPage;
                } else {
                  anchorImage = 0;
                }
              } else {
                final oldPer = oldMode == 2 ? 2 : 1;
                anchorImage = _page * oldPer;
              }
              if (_curCount > 0) {
                anchorImage = anchorImage.clamp(0, _curCount - 1);
              } else if (anchorImage < 0) {
                anchorImage = 0;
              }
            }
            app.updateSettings(comicMode: mode, comicRtl: rtl, comicCurl: curl);
            setSheet(() {});
            if (mode != null || curl != null) {
              _clearCurlCache();
              final newMode = app.settings.comicMode;
              if (switchingMode) {
                if (newMode == 0) {
                  unawaited(
                    _resetStream(_index, initialPage: anchorImage ?? 0),
                  );
                } else {
                  final newPer = newMode == 2 ? 2 : 1;
                  final target = (anchorImage ?? 0) ~/ newPer;
                  if (_curCount == 0) {
                    unawaited(_load(_index, initialPage: target));
                  } else {
                    _page = target;
                    _afterLoad();
                  }
                }
              } else if (newMode == 0) {
                if (mode != null) unawaited(_resetStream(_index));
              } else if (_curCount == 0) {
                // 从条漫切过来时这一话可能还没取到图片（比如刚进页面就切），
                // 直接 _afterLoad 会拿着 0 张的列表构造 PageView，
                // 结果是整屏黑、什么也点不出来。老实走一次加载。
                unawaited(_load(_index));
              } else {
                _afterLoad();
              }
            }
            setState(() {});
          }

          const labels = ['条漫', '单页', '双页'];
          return Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('阅读方式', style: T.section),
                const SizedBox(height: 12),
                Row(
                  children: [
                    for (var i = 0; i < labels.length; i++)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: Pressable(
                          onTap: () => apply(mode: i),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 9,
                            ),
                            decoration: ShapeDecoration(
                              color: app.settings.comicMode == i
                                  ? AppColors.accentSoft
                                  : Colors.transparent,
                              shape: Ios27Radii.shape(Ios27Radii.pill),
                            ),
                            child: Text(
                              labels[i],
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: app.settings.comicMode == i
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                                color: app.settings.comicMode == i
                                    ? AppColors.accent
                                    : AppColors.inkSoft,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Text('从右往左翻', style: T.label),
                    const Spacer(),
                    GlassToggle(
                      value: app.settings.comicRtl,
                      onChanged: (v) => apply(rtl: v),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                Opacity(
                  opacity: app.settings.comicMode == 0 ? 0.45 : 1,
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('书本翻页', style: T.label),
                            const SizedBox(height: 2),
                            Text(
                              '单页 / 双页都支持，带纸张卷曲翻页动效',
                              style: TextStyle(
                                fontSize: 11,
                                color: AppColors.inkFaint,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IgnorePointer(
                        ignoring: app.settings.comicMode == 0,
                        child: GlassToggle(
                          value: app.settings.comicMode == 0
                              ? false
                              : app.settings.comicCurl,
                          onChanged: (v) => apply(curl: v),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Text('高清放大', style: T.label),
                    const Spacer(),
                    GlassToggle(
                      value: mangaUpscalePrefs.enabled,
                      onChanged: (v) async {
                        final showFirstHint =
                            v && !mangaUpscalePrefs.seenNotice;
                        await mangaUpscalePrefs.setEnabled(v);
                        // 缓存里可能还留着上一档的放大结果，先清再重建，
                        // 否则「关掉开关还是高清图」。
                        clearUpscaleCache();
                        if (!v) {
                          upscaleHint = null;
                        } else if (showFirstHint) {
                          await mangaUpscalePrefs.markNoticeSeen();
                          upscaleHint = '已开启高清放大，首次处理会稍慢，之后不会重复处理';
                        }
                        if (!mounted) return;
                        if (context.mounted) setSheet(() {});
                        setState(() {});
                      },
                    ),
                  ],
                ),
                if (upscaleHint != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    upscaleHint!,
                    style: TextStyle(
                      fontSize: 11,
                      height: 1.4,
                      color: AppColors.accent,
                    ),
                  ),
                ],
              ],
            ),
          );
        },
      ),
    );
  }
}

/// 单页容器：默认只是一张图，手势全部留给 PageView（这样横滑翻页才跟手）。
///
/// 三档手势（批 82 补了中间那档）：
/// - 默认适配态：单指横滑翻页；双指**临时捏合放大**看细节，抬手 180ms
///   回弹还原到原来的适配比例/位置（[PinchPeek]，不持久占位）；
/// - 双击进入缩放态：InteractiveViewer 常驻缩放/拖动，双指缩回 1× 或再
///   双击退出；这一档保持旧行为不动。
///
/// 旧实现每页都包一层 InteractiveViewer，它的 scale recognizer 会抢走
/// PageView 的水平拖动 —— 于是只能点左右区域「单跳」，滑不出上一页的边。
class _Zoomable extends StatefulWidget {
  const _Zoomable({required this.child, this.onHint, this.onPinchChanged});
  final Widget child;
  final VoidCallback? onHint;
  final ValueChanged<bool>? onPinchChanged;

  @override
  State<_Zoomable> createState() => _ZoomableState();
}

class _ZoomableState extends State<_Zoomable> {
  final _ctrl = TransformationController();
  bool _zoomed = false;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _enter() {
    if (_zoomed) return;
    setState(() => _zoomed = true);
    widget.onHint?.call();
  }

  void _exitIfReset() {
    if (_ctrl.value.getMaxScaleOnAxis() <= 1.01) {
      _ctrl.value = Matrix4.identity();
      setState(() => _zoomed = false);
    }
  }

  /// 双击退出缩放。
  ///
  /// 以前只能靠双指缩回 1 倍退出，单指用户根本退不出来（左右滑又被
  /// `InteractiveViewer` 吃掉），只能退出阅读页重进。
  void _reset() {
    _ctrl.value = Matrix4.identity();
    setState(() => _zoomed = false);
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    if (!_zoomed) {
      return PinchPeek(
        transformKey: const ValueKey('comic-pinch-transform'),
        onPinchChanged: widget.onPinchChanged,
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onDoubleTap: _enter,
          child: widget.child,
        ),
      );
    }
    return InteractiveViewer(
      transformationController: _ctrl,
      minScale: 1,
      maxScale: 4,
      panEnabled: true,
      onInteractionEnd: (_) => _exitIfReset(),
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onDoubleTap: _reset,
        child: widget.child,
      ),
    );
  }
}
