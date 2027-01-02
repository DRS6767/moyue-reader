import 'package:moyue_reader/ui/ios27/icons.dart';
import 'package:moyue_reader/ui/ios27/page_chrome.dart';
import 'package:moyue_reader/ui/ios27/progressive_blur.dart';

import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../assistant/bridge/reader_bridge.dart';
import '../assistant/ui/web_view_page.dart';
import '../assistant/bridge/reader_ops.dart';
import '../assistant/tools/tool.dart' show OpResult;
import '../assistant/ui/embedded/inline_ai_sheet.dart';
import '../core/bus.dart';
import '../core/haptics.dart';
import '../core/image_header.dart';
import '../core/layout.dart';
import '../core/native.dart';
import '../core/text_variant.dart';
import '../core/url_text.dart';

import '../core/theme.dart';
import '../core/tts.dart';
import '../data/app_state.dart';
import '../data/app_history.dart';
import '../data/chapter_images.dart';
import '../data/chapter_source.dart';
import '../data/cover_store.dart';
import '../data/models.dart';
import '../data/reading_cache_cleaner.dart';
import '../data/reading_stats.dart';
import '../main.dart';
import '../wenku/wenku_binder.dart';
import 'download_sheet.dart';
import 'detail_page.dart';
import 'ios27/tablet.dart';
import 'glass/glass_components.dart';
import 'tts_studio_page.dart';
import 'listen_panel.dart';
import 'listen_detach.dart';
import 'motion/rolling_number.dart';
import 'paging.dart';
import 'reader/page_turn/book_curl_view.dart';
import 'reader/page_turn/page_mode.dart';
import 'toc_search_pane.dart';
import 'book_recommend_strip.dart';
import 'quote_card_page.dart';
import 'shelf_reading.dart';
import 'widgets.dart';

import 'package:moyue_reader/core/ios27.dart';
import 'package:moyue_reader/ui/glass/glass_kit.dart';

class _RTheme {
  final Color bg;
  final Color fg;
  const _RTheme(this.bg, this.fg);
}

// 阅读纸张四套主题：对齐 iOS 27 系统色（浅灰 / 米白 / 黑蓝 / 纯黑），
// 只换配色，不动分页与排版不变量。
const _themes = [
  _RTheme(Color(0xFFF7F8FB), Color(0xFF1B1D24)),
  _RTheme(Color(0xFFF3F0E9), Color(0xFF34312B)),
  _RTheme(Color(0xFF15181F), Color(0xFFD6D9E0)),
  _RTheme(Color(0xFF0B0D12), Color(0xFFB9BDC7)),
];

/// 阅读器是否摊开双页。
///
/// 规则集中在这里，排版面板和测试共用：
/// · 上下滚动没有「页」，始终单页；
/// · 用户点过单页 / 双页就严格按选择 —— **手机也能摊开双页**（横屏 / 大屏手机
///   想看对开就自己打开，排版照半页宽重排）；
/// · `twoPage == null` 表示用户没选过：平板 / 折叠屏（短边 ≥ 600dp）默认双页，
///   手机默认单页。
bool readerTwoPageEnabled({
  required bool tablet,
  required int pageMode,
  required bool? twoPage,
}) {
  if (pageMode == 0) return false;
  if (twoPage != null) return twoPage;
  return tablet;
}

/// 打开某一章时，初始落在第几页。
///
/// 三条来源，优先级从高到低：
/// 1. **书签带过来的页号** [startPage]：只在「打开的就是书签所在章」
///    （[chapter] == [bookmarkChapter]）时生效 —— 换到别的章还用书签页号
///    会翻到驴唇不对马嘴的一页。这正是「从书签页点第 37 页的书签，进去却
///    停在第 1 页」的根因，抽成纯函数便于单测。
/// 2. **恢复上次阅读位置** [restoreProgress]：回到「上次在看的那一章」时
///    沿用落盘的 [savedPage]。
/// 3. 其余一律第 0 页。
///
/// 抽成顶层纯函数（与 [readerTwoPageEnabled] 同样的理由）：排版面板和测试
/// 共用，不依赖 State。
int readerInitialPageIndex({
  required int chapter,
  required int bookmarkChapter,
  int? startPage,
  required bool restoreProgress,
  required int savedPage,
}) {
  if (startPage != null && startPage > 0 && chapter == bookmarkChapter) {
    return startPage;
  }
  if (restoreProgress) return savedPage < 0 ? 0 : savedPage;
  return 0;
}

final RegExp _kVolumeLabelRe = RegExp(r'第[一二三四五六七八九十百零〇\d]+卷');
final RegExp _kChapterPrefixRe = RegExp(
  r'^第?\s*[0-9零一二三四五六七八九十百千]+\s*[章节回]?\s*',
);

class ReaderPage extends StatefulWidget {
  final ShelfItem item;
  final int startIndex;

  /// 进来后滚到这个段落下标（划线列表点进来时用），null 表示不定位
  final int? focusLine;

  /// 进来后翻到本章第几页（书签页点「第 N 页」的书签时用），null 表示
  /// 不按页定位。
  ///
  /// 【为什么需要】[focusLine] 是「按段落」定位，书签在翻页模式下只存了
  /// 页号、没有段落下标，所以书签回跳得靠这个参数。没有它时，从书签页点进
  /// 来只会落到 [ReaderPage] 恢复出的阅读进度页（或第 1 页），而不是书签
  /// 记录的那一页 —— 用户点「第 37 页的书签」，进去却在第 1 页。
  final int? startPage;

  /// 进来后自动弹出听书面板（听书悬浮控件点进来时用）
  final bool autoOpenListen;

  const ReaderPage({
    super.key,
    required this.item,
    this.startIndex = 0,
    this.focusLine,
    this.startPage,
    this.autoOpenListen = false,
  });

  @override
  State<ReaderPage> createState() => _ReaderPageState();
}

class _ReaderPageState extends State<ReaderPage>
    with RouteAware, WidgetsBindingObserver {
  late ShelfItem _item;
  late int _index;

  /// 当前翻页档位（已收敛过的合法值）。
  ///
  /// 落盘的老值可能是 4（仿真翻页）/ 5（旧书本翻页），而档位现已合并到
  /// 0..4（4 = 书本翻页）。所有判断都走这里，绝不直接读
  /// `app.settings.pageMode` —— 否则老用户进来 `pageMode == 5` 会同时不匹配
  /// 任何分支，翻页静默失效。
  int get _preferredPageMode => normalizePageMode(app.settings.pageMode);

  // 图文混排只支持滚动。排版、音量键、自动翻页和听书必须使用同一模式。
  ChapterImageLayout _imageLayout = ChapterImageLayout.text;
  int get _pageMode => _imageLayout == ChapterImageLayout.mixed
      ? kPageModeScroll
      : _preferredPageMode;

  /// 本章原始正文（缓存里那一份，繁体原样）。
  ///
  /// 与 [_lines] 分开存是**必须**的：繁简开关是个可来回拨的开关，
  /// 若直接在 `_lines` 上转换，关掉之后就没法还原原文，而且第二次打开
  /// 会在已转过的文本上再转一遍（虽然幂等，但用户永远回不到繁体）。
  List<String> _rawLines = const [];

  /// 送给排版 / 朗读的正文。开了繁简转换时是 [_rawLines] 的简体版，
  /// 否则与 [_rawLines] 是**同一个对象**。
  List<String> _lines = const [];

  /// [_lines] 当前是不是按「繁体显示」的状态构建的。
  ///
  /// 只作为一致性检查的标记：用户在任何地方拨了这个开关，下一次 build
  /// 就能发现不一致并重排，不需要每个入口都手动通知阅读页。
  bool _variantActive = false;

  /// 本章是不是图片章（正文只有一行 `image://`）。
  ///
  /// 图片章走的是一条完全不同的渲染与交互路径：没有文字可排版、
  /// 没有句子可朗读、没有段落可划线。判断只看首行，因为图片章约定
  /// 就是「整章=一行」，文本章不会有这种前缀。
  bool get _isImageChapter => _imageLayout == ChapterImageLayout.imageOnly;

  /// 图片章已经读到磁盘上的图（`files/chapters/img/...`）。
  List<File> _images = const [];

  /// 【v1.26.7】混排章节里的插图：正文行里的 `image://..` 标记 → 磁盘文件。
  ///
  /// EPUB 每章可能「文字 + 插图」混排（轻小说文库也一样），这时候不能整章
  /// 当图片章走看图视图，而要按段落顺序把图插在文字之间。
  List<File> _chapterFigures = const [];
  bool _imagesLoading = false;
  String? _imagesError;
  bool _loading = true;
  String? _error;
  int _loadGen = 0;
  bool _bars = true;

  /// 顶栏收起动画期间继续保留渐进模糊，等完全滑出屏幕外再关闭 BackdropFilter。
  bool _topBlurOn = true;
  bool _readerRouteCovered = false;
  bool _exitPromptBusy = false;
  bool _exportingChapterAudio = false;

  /// 本章插图的原图宽高比（key = 磁盘文件路径，value = w/h）。
  ///
  /// 【为什么必须有】`Image.file` 在**解码完成之前**不知道图片多大，`fit:
  /// fitWidth` 又要求按宽度反推高度，于是这一帧的布局高度是 0 —— 读者滑到
  /// 插图那一行，ListView 认为「这一项没有高度」，滚动条瞬间变短甚至原地
  /// 卡住，等解码完才「啪」地撑开。用户描述成「滑到插图位置就滑不动了」，
  /// 正是这个瞬态：拖动被吃掉，松手后又归位。
  ///
  /// 现在解码前就拿 [instantiateImageCodec] 只读文件头把尺寸问出来（几毫秒，
  /// 不解像素，也不占 imageCache），按「宽度 / 高宽比」先把高度占住，图解码
  /// 完只是把内容画进这块位置，布局一点不跳。
  final Map<String, double> _figureAspect = {};

  /// 【v1.26.3】上次下发的「深色页面」判定，避免每帧重复设置系统栏。
  bool? _lastDarkPage;

  final _scroll = ScrollController();

  // 左右翻页相关
  PageController? _pageCtrl;

  /// 书本翻页的外部控制器：点击 / 音量键翻页也走原版那套卷曲动画。
  final BookCurlController _bookCurlCtrl = BookCurlController();
  List<PageSlice> _pages = const [];

  /// 每页在全文里的起始字符偏移（与 _pages 一一对应，边听边读用）
  List<int> _pageStarts = const [];

  /// 每段在全文里的起始字符偏移（含 2 字全角缩进）
  List<int> _lineStarts = const [];
  String _pagesKey = '';
  String _ctrlKey = '';

  /// 正文内容版本号：每加载到一份新正文 +1。
  ///
  /// 分页缓存的键原来只有「章号 + 尺寸 + 字号 + 章名长度」—— 同一章被重新
  /// 载入时（点「重试」、换源后重下、朗读驱动重新拉一次）章号没变，键也就
  /// 没变，`_buildPages` 直接返回上一份 `_pages`：新正文已经在 `_lines` 里，
  /// 屏幕上却还是旧的几页（或者上一章末尾那半页）。这份版本号进键就治住了。
  int _contentRev = 0;

  /// 章名块高度的缓存（[尺寸宽, 字号, 行高, 字体, textScaler, 章名] → 高度）。
  ///
  /// 量它要跑一次 `TextPainter.layout`，而它原来是**每次 build 都量**：
  /// 翻页一次 setState 量一次，和缓存键无关的那几十毫秒就是这么来的。
  String _titleHKey = '';
  double _titleHCache = 0;
  int _pageIndex = 0;
  int _pageOffset = 0;
  bool _pendingLast = false;
  bool _pendingControllerReset = false;

  Timer? _saveTimer;
  Timer? _barsTimer;
  Timer? _batteryTimer;

  /// 沉浸阅读页脚上的实时电量（非 Android 或读不到时为 null）。
  ({bool charging, int level})? _battery;

  // ---------------- 下一章预取（无缝续章） ----------------

  /// 预取同时**最多**几章在跑。
  ///
  /// 预取是「顺手把后面几章拉下来」，不能和当前章抢带宽、更不能把书源
  /// 请求打爆（部分源对并发很敏感，3 个一起拉就限流换验证码）。
  static const int _prefetchConcurrency = 2;

  /// 正在拉的章号（用于并发计数 + 去重）。
  final Set<int> _prefetching = <int>{};

  /// 排队等着拉的章号。同一章不重复入队（第一层去重：请求层）。
  /// 第二层去重在 [_prefetchChapter] 里 —— 命中 `readCached` 直接放弃。
  final List<int> _prefetchQueue = <int>[];

  /// 页面已销毁：预取不再启动新请求，已在途的回来后也不再写盘。
  bool _prefetchDisposed = false;

  /// 改排版前记下的「当前页首字符偏移」，等重排完成后用它找回同一句话。
  /// `-1` = 没有待恢复的锚点。
  int _pendingAnchor = -1;

  /// 滚动模式下待恢复的段落下标（`-1` = 无）。
  int _pendingAnchorLine = -1;

  /// 拖动倍速 / 音调滑块时的设置落盘防抖（见 _saveSettingsSoon）。
  Timer? _settingsSaveTimer;

  // 听书
  bool _listening = false;

  /// 用户手动翻页 / 滚动，脱离了「边听边读」的自动跟页。
  ///
  /// 脱离期间**播放照常继续**，只是不再自动把页面拽回正在朗读的那一句；
  /// 底部浮出「原进度 / 从本页听」，由用户决定要不要把朗读切过去。
  final ListenDetach _detach = ListenDetach();

  /// 点了「原进度」且需要跨章：等章节正文加载完再定位到朗读句
  bool _pendingFollowSpeech = false;

  /// 脱离期间上一次算出的「会话是否还活着」。
  ///
  /// TtsService 播放时每 250ms 就 notifyListeners() 一次，整页不能跟着重建；
  /// 只有这个值翻转（会话停了 / 又活了）才需要刷一次胶囊显隐。
  bool _detachAlive = false;

  /// 脱离期间上一次的「播放中」读数。暂停时 `_speechSessionAlive` 被
  /// hasSession 兜底仍是 true，单看它发现不了「暂停 + 面板已关 → 收起」
  /// 这个变化，所以要单独记 playing 的翻转。
  bool _detachPlaying = false;

  /// 后台朗读会话还活着（停止后 stopped=true，胶囊不该继续挂着）
  bool get _speechSessionAlive => ListenDetach.sessionAlive(
    mine: _sessionMine,
    stopped: tts.stopped,
    playing: tts.playing,
    building: tts.building,
    hasSession: tts.hasSession,
  );

  /// 后台朗读服务发来的事件（换章、段落下标）
  StreamSubscription<TtsEvent>? _ttsSub;

  /// 正在播的会话是不是这一本书的。
  ///
  /// 听书是前台服务的会话，可能来自别的阅读页（甚至是已经退出的页面）；
  /// 只有自己的会话才能驱动本页翻章/高亮，别人的事件一律不许把正文翻走。
  bool get _sessionMine => tts.bookId.isNotEmpty && tts.bookId == _item.book.id;

  /// 当前正在朗读的段落下标，-1 表示没在读
  int _activeSegment = -1;

  /// 每个正文段落对应朗读句子的起始下标（用于把「读到第几句」映射回段落）
  List<int> _segStarts = const [];

  /// 本章被划线的段落下标
  Set<int> _underlines = <int>{};

  /// 写有想法的划线段落：下划线会换成强调色，长按菜单里也会变成「改想法」。
  Set<int> _noted = <int>{};

  /// AI 助手桥的宿主实现。只做「命令 → 已有方法」的转发，不改任何已有逻辑。
  late final _ReaderOpsImpl _assistantOps = _ReaderOpsImpl(this);

  void _rebuildUnderlines() {
    final marks = app.underlinesOf(_item.book.id, _index);
    _underlines = {for (final m in marks) m.lineIndex};
    _noted = {
      for (final m in marks)
        if (m.note.trim().isNotEmpty) m.lineIndex,
    };
  }

  /// AI 助手改完排版后的重排入口。
  ///
  /// 与「排版」面板里的 `apply()` 做的是同一件事：分页缓存作废 + 控制器重建。
  /// 单独开一个方法是因为那个 `apply` 是 sheet 里的闭包，ops 拿不到。
  /// 【改字号 / 行距 / 边距 / 翻页方式前调用】记下「现在读到哪」。
  ///
  /// 只记**字符偏移**与**当前段落下标**，不记页号：页号在旧排版下有意义、
  /// 新排版下毫无意义，按页号恢复就是「改个字号跳到十几页开外」。
  ///
  /// 翻页模式记 [_pageStarts] 里当前页的起始偏移（[_pendingAnchor]），滚动模式
  /// 记视口首段（[_pendingAnchorLine]），重排完成后分别用
  /// [pageIndexForOffset] / [_revealLine] 找回同一句话。
  void _rememberRelayoutAnchor() {
    _pendingAnchor = -1;
    _pendingAnchorLine = -1;
    if (_lines.isEmpty) return;
    if (_pageMode == kPageModeScroll || _isImageChapter) {
      _pendingAnchorLine = _currentPageFirstLine();
      return;
    }
    if (_pageStarts.isEmpty || _pages.isEmpty) return;
    _pendingAnchor = _pageStarts[_pageIndex.clamp(0, _pageStarts.length - 1)];
  }

  /// 改排版后把阅读位置挪回同一句话。由 [_pagedContent] / [_scrollContent]
  /// 在重排那一帧之后调用（一次性消费，调完即清）。
  void _restoreRelayoutAnchor(int total) {
    final anchor = _pendingAnchor;
    if (anchor < 0 || _pageStarts.isEmpty) return;
    _pendingAnchor = -1;
    final dual = _useTwoPage(app.settings);
    var target = pageIndexForOffset(_pageStarts, anchor);
    if (dual) target = (target ~/ 2) * 2;
    target = target.clamp(0, total <= 0 ? 0 : total - 1);
    if (target == _pageIndex) return;
    _pageIndex = target;
    // PageController 在 _ensureController 里按 initialPage 重建；下一帧
    // jump 到目标页，避免一帧停在错误页面（重建时也会命中新 initialPage）。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final c = _pageCtrl;
      if (c == null || !c.hasClients) return;
      final page = _pageOffset + (dual ? target ~/ 2 : target);
      // 重排后页码已经变了，动画翻页只会让用户看到「一路翻过去」，
      // 直接跳过去更像「原地没动、字变了」。
      c.jumpToPage(page);
    });
  }

  void _restoreScrollAnchor() {
    final line = _pendingAnchorLine;
    if (line < 0) return;
    _pendingAnchorLine = -1;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _revealLine(line);
    });
  }

  void _assistantRelayout() {
    if (!mounted) return;
    _rememberRelayoutAnchor();
    _pagesKey = '';
    _pendingControllerReset = true;
    setState(() {});
  }

  int _segTotal = 0;

  /// 段落 → 可视区域定位用
  final Map<int, GlobalKey> _paraKeys = {};

  /// 段落 widget 缓存：下标 → (是否正在朗读, widget)。
  ///
  /// 上下滚动模式下所有段落都塞在一个 `ListView(children: [...])` 里，
  /// 每次 `setState` 都要把整章几十上百个 `Padding` + `Text.rich`（外加
  /// `TextStyle.copyWith`、`TextSpan`）重新构造一遍。而真正会变的只有两段：
  /// 「刚读过的那段」和「正在读的那段」—— 朗读每推进一句就 setState 一次，
  /// 整章重建的代价就压在每一句的间隙里。
  ///
  /// 缓存后其余段落的 widget **实例**不变，`updateChild` 里
  /// `child.widget == newWidget` 会直接短路，连 build 都不进。
  ///
  /// 失效条件只跟「排版 / 主题 / 划线 / 朗读位置」有关，见 [_paraSigOf]：
  /// 换章时连同 [_paraKeys] 一起 clear。
  final Map<int, (int, Widget)> _paraCache = {};

  /// 【v1.26.66】正文里裸 URL 的点击识别器。
  ///
  /// 抓来的书在第 1 章正文最前面写着来源地址（见 `core/source_line.dart`），
  /// 用户点它就该打开原站详情页。TXT 没有富文本，只能自己把 URL 切出来挂手势。
  /// 识别器必须自己管生命周期：`TextSpan.recognizer` 不会被 Flutter 回收，
  /// 换章 / 换书 / 退出时不清就是一路泄漏（和服务端渲染那条链路同一个坑）。
  final List<TapGestureRecognizer> _lineTaps = [];

  void _disposeLineTaps() {
    for (final r in _lineTaps) {
      r.dispose();
    }
    _lineTaps.clear();
  }

  /// 打开正文里的链接（应用内浏览器，返回键回到原来那页，不会丢阅读位置）。
  void _openTextLink(String url) {
    final u = url.trim();
    if (!u.startsWith('http://') && !u.startsWith('https://')) return;
    if (!mounted) return;
    final title = u.length > 80 ? '${u.substring(0, 80)}…' : u;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => InAppWebPage(url: u, title: title),
      ),
    );
  }

  /// 一段正文切成「普通文字 / 链接」若干 TextSpan。没有 URL 时返回 null，
  /// 调用方走原来的单段快路径（绝大多数段落都没有链接，不该为它多建几个对象）。
  List<TextSpan>? _linkSpans(
    String text,
    TextStyle style, {
    String prefix = '',
    TextStyle? prefixStyle,
  }) {
    if (!containsUrl(text)) return null;
    final segs = splitUrlSegments(text);
    if (segs.length <= 1) return null;
    final out = <TextSpan>[];
    if (prefix.isNotEmpty) {
      out.add(TextSpan(text: prefix, style: prefixStyle ?? style));
    }
    final linkStyle = style.copyWith(
      color: AppColors.accent,
      decoration: TextDecoration.underline,
      decorationColor: AppColors.accent.withValues(alpha: 0.4),
    );
    for (final seg in segs) {
      if (!seg.isLink) {
        out.add(TextSpan(text: seg.text, style: style));
        continue;
      }
      final r = TapGestureRecognizer()..onTap = () => _openTextLink(seg.text);
      _lineTaps.add(r);
      out.add(TextSpan(text: seg.text, style: linkStyle, recognizer: r));
    }
    return out.isEmpty ? null : out;
  }

  /// 上一帧的排版签名；变了就整份缓存作废。
  String _paraSig = '';

  /// 重建「段落 → 朗读句起始下标」表（[`_segStarts`]）。
  ///
  /// **只在要听书时才算**（见 [_ensureSegIndex]）。原来每次换章都无条件跑，
  /// 而它对整章每行都要 `splitForSpeech` 一遍 —— 实测一章 0.5~4ms、超大
  /// 导入章十几毫秒，普通阅读根本用不到这张表，纯属白烧一帧。
  ///
  /// 单遍完成：`splitForSpeech` 是这里最贵的调用，所以只在算累加时跑一次；
  /// 「标题是否已写在正文里」交给 [firstLineIsTitle]（只看首行、不切句），
  /// 不再像旧版那样先把整章切一遍再切一遍。
  void _rebuildSegIndex() {
    final starts = <int>[];
    var acc = 0;
    // 标题作为朗读首段时占 segment 0；正文所有行的起点顺延一位，
    // 于是 segment 0 不落进任何正文行区间（不高亮正文，正确），
    // 正文第一段从 segment 1 开始，与 TTS 的下标一一对应。
    // 判据与 `withSpokenTitle` 完全一致（见 [spokenTitlePrepended]），只是
    // 不切句：旧版为了判这一位先把整章切一遍句，正是要省掉的开销。
    _titlePrefixed =
        _item.chapters.isNotEmpty &&
        _index < _item.chapters.length &&
        spokenTitlePrepended(_lines, _item.chapters[_index].name);
    if (_titlePrefixed) acc = 1;
    for (final line in _lines) {
      starts.add(acc);
      // 图片段不参与切分：它没有文字，`splitForSpeech` 会按标点切出一堆
      // 碎片或直接返回空，而图片段本来就不该有 segment。
      // 只数段数不需要子串，别再 splitForSpeech 把每段文本都切出来。
      if (!isImageLine(line)) acc += speechRanges(line).length;
    }
    _segStarts = starts;
    _segTotal = acc;
    _lineCacheSeg = -2;
  }

  /// 确保 [`_segStarts`] 与当前正文对齐（不对齐就重建）。听书的所有入口
  /// 都先调它，保证高亮下标不会和正文错位。
  void _ensureSegIndex() {
    if (_segStarts.length != _lines.length) _rebuildSegIndex();
  }

  /// 当前朗读句落在第几段
  int get _activeLine {
    // 一段一算的话，几百段的章节每帧要跑几万次比较；
    // 朗读句没变就直接吃上次的结果。
    if (_activeSegment == _lineCacheSeg) return _lineCacheVal;
    _lineCacheSeg = _activeSegment;
    _lineCacheVal = _computeActiveLine();
    return _lineCacheVal;
  }

  int _lineCacheSeg = -2;
  int _lineCacheVal = -1;

  int _lineForSegment(int segment) {
    if (_segStarts.isEmpty ||
        segment < _segStarts.first ||
        segment >= _segTotal) {
      return -1;
    }
    return firstLineAtOffset(_segStarts, segment);
  }

  int _computeActiveLine() => _lineForSegment(_activeSegment);

  /// 用户主动翻页 / 换章：脱离「边听边读」的自动跟页。
  ///
  /// 只改 UI 状态，**完全不碰朗读服务**——播放继续、进度继续，
  /// 只是不再把用户正在看的页面抢回朗读位置。
  void _markDetached() {
    if (!_detach.onUserPaging(_speechSessionAlive)) return;
    _detachAlive = _speechSessionAlive;
    _detachPlaying = tts.playing || tts.building;
    setState(() {});
  }

  /// 精准订阅 TtsService：只关心「脱离中胶囊是否该显/隐」，
  /// 播放心跳（250ms 一次）不会被放大成整页重建。
  void _onTtsStateChanged() {
    if (!mounted || !_detach.detached) return;
    final alive = _speechSessionAlive;
    final playing = tts.playing || tts.building;
    if (alive == _detachAlive && playing == _detachPlaying) return;
    _detachAlive = alive;
    _detachPlaying = playing;
    // 停止/失败时 _onTtsEvent 会 reset()，这里只兜底「状态变了但没来事件」，
    // 例如从通知栏或睡眠定时停止、暂停/恢复（playing 翻转但会话仍活着）。
    setState(() {});
  }

  /// 胶囊「原进度」：回到正在朗读的那一句，恢复自动跟页。
  void _backToSpeechProgress() {
    if (!mounted) return;
    final ch = tts.activeChapterIndex;
    final crossChapter = ch >= 0 && ch < _item.chapters.length && ch != _index;
    setState(() {
      _detach.reset();
      _activeSegment = tts.activeSegment;
      if (crossChapter) _pendingFollowSpeech = true;
    });
    if (crossChapter) {
      // fromSpeech: true → 只同步正文，绝不重新触发朗读
      _load(ch, fromSpeech: true);
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_detach.detached) _followSpeech();
      });
    }
  }

  /// 用户手动翻页 / 滚动又回到当前朗读句所在页面：立刻恢复高亮并重新跟随，
  /// 不必再点一次底部「原进度」胶囊。
  void _maybeReattachToSpeech() {
    if (!mounted || !_detach.detached) return;
    if (!_sessionMine || !_speechSessionAlive) return;
    if (tts.activeChapterIndex != _index) return;
    final seg = tts.activeSegment;
    if (seg < 0) return;
    _ensureSegIndex();
    final line = _lineForSegment(seg);
    if (line < 0) return;
    if (_pageMode == kPageModeScroll || _isImageChapter) {
      final ctx = _paraKeys[line]?.currentContext;
      if (ctx == null) return;
      final box = ctx.findRenderObject();
      if (box is! RenderBox || !box.hasSize) return;
      final top = box.localToGlobal(Offset.zero).dy;
      final h = MediaQuery.of(context).size.height;
      if (top >= h || top + box.size.height <= 0) return;
    } else {
      final target = _pageOfSpeechSegmentLine(line, seg);
      if (target < 0 || target != _pageIndex) return;
    }
    setState(() {
      _detach.reset();
      _listening = true;
      _activeSegment = seg;
      _detachAlive = _speechSessionAlive;
      _detachPlaying = tts.playing || tts.building;
    });
  }

  /// 当前这一页（或滚动视口）里的第一段，用于「从本页听」。
  int _currentPageFirstLine() {
    if (_lines.isEmpty) return -1;
    if (_pageMode == 0) {
      final top = MediaQuery.of(context).padding.top + 8;
      for (var i = 0; i < _lines.length; i++) {
        final box = _paraKeys[i]?.currentContext?.findRenderObject();
        if (box is RenderBox && box.hasSize) {
          final y = box.localToGlobal(Offset.zero).dy;
          if (y + box.size.height > top) return i;
        }
      }
      return 0;
    }
    if (_pages.isEmpty || _lineStarts.isEmpty) return 0;
    final page = _pages[_pageIndex.clamp(0, _pages.length - 1)];
    final leading = page.text.length - page.text.trimLeft().length;
    return firstLineAtOffset(_lineStarts, page.start + leading);
  }

  /// 胶囊「从本页听」：把朗读进度挪到当前这一页的第一句。
  Future<void> _listenFromCurrentPage() async {
    if (!mounted) return;
    final line = _currentPageFirstLine();
    if (line < 0 || line >= _lines.length) return;
    _ensureSegIndex();
    final seg = _segStarts[line];

    final sameChapter =
        _sessionMine &&
        tts.hasSession &&
        tts.activeChapterIndex == _index &&
        tts.duration > Duration.zero;
    setState(() {
      _detach.reset();
      _activeSegment = seg;
      _listening = true;
    });

    if (sameChapter) {
      // 同一章只拖进度，不重新合成，播放不中断。
      // autoPlay: true —— 用户点「从本页听」就是要现在听，不能再要求他点播放键
      await tts.seekToSegment(seg, autoPlay: true);
    } else {
      // 用户翻到了别的章：重新载入当前章，从本页这一句起播
      final ok = await tts.init();
      if (!mounted) return;
      if (!ok) {
        _toast(tts.lastNotice ?? '这个语音来源当前不可用');
        return;
      }
      _bindChapterLoader();
      unawaited(app.markTtsEnabled());
      await tts.startFromSegment(
        _speechSegments(),
        seg,
        chapterIndex: _index,
        chapterName: _index < _item.chapters.length
            ? _item.chapters[_index].name
            : '',
        bookName: _item.book.name,
        bookId: _item.book.id,
        coverUri: await _resolveCoverUri(),
      );
    }
    if (!mounted) return;
    _toast('从本页开始朗读');
  }

  /// 朗读推进时把对应段落滚进视野
  void _followSpeech() {
    // 用户手动翻页「脱离跟页」后不再抢页面；播放照常继续
    if (_detach.detached) return;
    final line = _activeLine;
    if (line < 0) return;
    final scrollMode = _pageMode == kPageModeScroll || _isImageChapter;
    if (!scrollMode) {
      _turnToPageOfLine(line);
      return;
    }
    final ctx = _paraKeys[line]?.currentContext;
    if (ctx == null) {
      // 目标段还没挂载（长章节懒构建）：按段落定位滚过去，挂载后再对齐。
      _revealLine(line);
      return;
    }
    // 已经在「舒适区」里就别再滚：一句一滚会让正文一直抖，
    // 眼睛跟着抖反而找不到正在读的那句。
    final box = ctx.findRenderObject();
    if (box is RenderBox && box.hasSize) {
      final top = box.localToGlobal(Offset.zero).dy;
      final h = MediaQuery.of(context).size.height;
      if (top > h * 0.16 && top + box.size.height < h * 0.84) return;
    }
    Scrollable.ensureVisible(
      ctx,
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
      alignment: 0.28,
    );
  }

  /// 翻页模式下：跟着朗读自动翻到「正在读的那一句」所在的页面。
  ///
  /// 用分页时记下的原文偏移把句子直接映射到页码。以前是拿段落前
  /// 10 个字去每页文本里找，段落一跨页就两头都找不到，页面停在原地，
  /// 看起来就是「边听边读不跟页」。卷曲模式没有 PageController，
  /// 也走同一条映射，只改 _pageIndex。
  /// [charInLine] 指定段内第几个字（搜索命中用）。不传就按正在朗读的句
  /// 定位 —— 一段跨两页时，命中落在后半页也能翻对。
  /// 朗读句所在的页号（双页模式对齐到摊开后的左页）。
  int _pageOfSpeechSegmentLine(int line, int segment) {
    if (_pages.isEmpty || line < 0 || line >= _lines.length) return -1;
    if (_pageStarts.length != _pages.length) return -1;
    if (_lineStarts.length != _lines.length) return -1;
    var probe = _lineStarts[line] + 2; // 跳过全角缩进
    if (segment >= 0 && _segStarts.length == _lines.length) {
      final ranges = _speechRanges(_lines[line]);
      final k = segment - _segStarts[line];
      if (k >= 0 && k < ranges.length) probe += ranges[k].$1;
    }
    var target = pageIndexForOffset(_pageStarts, probe);
    if (_useTwoPage(app.settings)) target = (target ~/ 2) * 2;
    return target;
  }

  void _turnToPageOfLine(int line, {int charInLine = -1}) {
    if (_pages.isEmpty || line < 0 || line >= _lines.length) return;
    if (_pageStarts.length != _pages.length) return;
    if (_lineStarts.length != _lines.length) return;

    int target;
    if (charInLine >= 0) {
      final probe =
          _lineStarts[line] + 2 + charInLine.clamp(0, _lines[line].length);
      target = pageIndexForOffset(_pageStarts, probe);
      if (_useTwoPage(app.settings)) target = (target ~/ 2) * 2;
    } else {
      // 正在读的那一句在段内的字符起点 → 全文偏移
      target = _pageOfSpeechSegmentLine(line, _activeSegment);
      if (target < 0) return;
    }
    if (target == _pageIndex) return;
    final dual = _useTwoPage(app.settings);

    // 书本翻页没有挂 PageController，直接改索引即可（卷曲几何由子组件播动画）
    if (_pageMode == kPageModeBook) {
      setState(() => _pageIndex = target);
      _persistNow(notify: false);
      return;
    }
    final c = _pageCtrl;
    if (c == null || !c.hasClients) return;
    setState(() => _pageIndex = target);
    final page = _pageOffset + (dual ? target ~/ 2 : target);
    if (_pageMode == 3) {
      c.jumpToPage(page);
    } else {
      c.animateToPage(
        page,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      );
    }
    _persistNow(notify: false);
  }

  /// 把第 [line] 段滚到眼前 —— 搜索结果跳转、划线回跳共用。
  ///
  /// 【为什么不能直接 `ensureVisible`】上下滚动模式下正文是一个
  /// `ListView(children: [...])`，只有视口附近的段落真正挂载。从第 3 段
  /// 跳到第 280 段时，目标段落根本没有 RenderObject，`currentContext` 是
  /// null —— 以前遇到这种情况就静默停住，表现是「点进去还在章首」。
  ///
  /// 所以分三步：已挂载就直接对齐；没挂载先按段落高度估算跳一次（误差
  /// 通常不到一屏）；还不够就按「最近已挂载段落」判断方向，一屏半一屏
  /// 地逼近。最多 12 步，防止估算离谱时死磕。
  void _revealLine(int line, {int charInLine = 0, int attempts = 0}) {
    if (!mounted || _lines.isEmpty) return;
    final safe = line.clamp(0, _lines.length - 1);

    // 分页模式：整章按页渲染，段落没有独立 widget，改按页定位
    final scrollMode = _pageMode == kPageModeScroll || _isImageChapter;
    if (!scrollMode && _pages.isNotEmpty) {
      _turnToPageOfLine(safe, charInLine: charInLine);
      return;
    }
    if (!_scroll.hasClients) return;

    final ctx = _paraKeys[safe]?.currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        alignment: 0.15,
        duration: const Duration(milliseconds: 240),
      );
      return;
    }
    if (attempts >= 12) return;

    final pos = _scroll.position;
    final view = pos.viewportDimension;
    double target;
    if (attempts == 0) {
      target = _estimateOffsetOfLine(safe, app.settings);
    } else {
      final near = _nearestMountedLine(safe);
      if (near == null) return;
      // 最近的已挂载段在目标下方 → 目标还在更上面，反过来同理
      target = pos.pixels + (safe > near ? view * 0.6 : -view * 0.6);
    }
    pos.jumpTo(target.clamp(0.0, pos.maxScrollExtent));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _revealLine(safe, charInLine: charInLine, attempts: attempts + 1);
    });
  }

  /// 找一个已挂载、离 [target] 最近的段落下标（从近到远扫）。
  int? _nearestMountedLine(int target) {
    for (var d = 1; d < _lines.length; d++) {
      final a = target - d;
      final b = target + d;
      if (a >= 0 && _paraKeys[a]?.currentContext != null) return a;
      if (b < _lines.length && _paraKeys[b]?.currentContext != null) return b;
      if (a < 0 && b >= _lines.length) break;
    }
    return null;
  }

  /// 估算第 [line] 段顶部在滚动列表里的纵向偏移（像素）。
  ///
  /// 段高 = 行数 × 行高 + 段间距；行数按「每行能排几个汉字」估 —— 中文字宽
  /// 约等于字号，误差主要来自标点与西文，实测一屏以内。估歪了无所谓，
  /// [_revealLine] 后面还会逐屏逼近。
  double _estimateOffsetOfLine(int line, ReaderSettings s) {
    final width = MediaQuery.sizeOf(context).width;
    final side = Layout.readingExtraInset(available: width, marginX: s.marginX);
    final avail = width - 2 * (s.marginX + side);

    var top = MediaQuery.paddingOf(context).top + 34;
    if (_chapterTitle.isNotEmpty) top += (s.fontSize + 3) * 1.4 + 20;
    return estimateParagraphOffset(
      lines: _lines,
      line: line,
      fontSize: s.fontSize,
      lineHeight: s.lineHeight,
      contentWidth: avail,
      topInset: top,
    );
  }

  @override
  void initState() {
    super.initState();
    _item = widget.item;
    ReadingCacheCleaner.enter(_item.book);
    // 新开的阅读页一律先算「非沉浸」：上一个阅读页若没走 dispose（replace）
    // 留下 true，听书悬浮条会被永久藏掉
    immersiveReading.value = false;
    // 进入阅读页立刻隐藏顶部系统状态栏，保持沉浸阅读。
    _enterReaderFullscreen();
    _index = widget.startIndex.clamp(
      0,
      _item.totalChapters == 0 ? 0 : _item.totalChapters - 1,
    );
    // 正在听的就是这本书：进来就跟上朗读状态（高亮/听书中图标）
    _listening = _sessionMine && (tts.playing || tts.building);
    _activeSegment = _sessionMine ? tts.activeSegment : -1;
    _scroll.addListener(_onScroll);
    _bootstrap();
    _scheduleBarsHide();
    _syncBatteryWatch();
    // 注意：**不**在这里绑 chapterLoader——只有开始听这一本书时才绑。
    // 否则打开别的书的阅读页会把正在播的书的换章回调劫走。
    tts.prefetchNext = app.settings.ttsPrefetchNext;
    _ttsSub = tts.events.listen(_onTtsEvent);
    // AI 助手：把本页注册成当前阅读器。attach 只存一个引用，零开销。
    ReaderBridge.instance.attach(_assistantOps);
    // 阅读统计：进来记一次打开，之后按 20 秒一跳累计前台时长。
    WidgetsBinding.instance.addObserver(this);
    _statsTick = DateTime.now();
    _statsIndex = _index;
    ReadingStats.instance.noteOpen(_item.book.name);
    _recordHistory(
      pageIndex: widget.startPage ?? _item.pageIndex,
      scrollOffset: _item.scrollOffset,
    );
    _startStatsTimer();
    tts.addListener(_onTtsStateChanged);
    // 音量键翻页：进来就按当前开关接管（开关没开则什么都不做）。
    _syncVolumeKeys(active: true);
    // 繁简词表解析约 20ms（3700 条字符串）。放在帧后预热，绝不能让这
    // 20ms 落在首帧的换章路径上 —— 那时 `_load` 正在解析正文，叠加起来
    // 就是肉眼可见的一顿。
    WidgetsBinding.instance.addPostFrameCallback((_) => TextVariant.warmUp());
    if (widget.autoOpenListen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _openListen();
      });
    }
  }

  /// 章节表是单独存盘的：进来先把目录读回来，再加载正文。
  /// 正常路径下 `chapters` 已在内存里，这一步只多一次布尔判断。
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
    _load(_index, restore: true);
  }

  bool get _appForeground {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    return lifecycle == null || lifecycle == AppLifecycleState.resumed;
  }

  /// 后台听书期间不做跟页/加载正文，回前台后只按最新朗读位置同步一次。
  ///
  /// 以前每过一个语段都会在后台 setState + 排 postFrame 回调，换章时还会
  /// 在后台把整章读盘、解析、分页做一遍；这些工作用户看不见，却实打实耗电，
  /// 回前台时还会一次性涌出好几个 ensureVisible 让页面抖一下。
  void _syncSpeechAfterResume() {
    if (!mounted || !_sessionMine) return;
    final wasPending = _pendingFollowSpeech;
    _pendingFollowSpeech = false;
    if (!_speechSessionAlive || tts.stopped) {
      if (_listening || _activeSegment != -1 || _detach.detached) {
        setState(() {
          _listening = false;
          _activeSegment = -1;
          _detach.reset();
        });
      }
      return;
    }
    final seg = tts.activeSegment;
    final ch = tts.activeChapterIndex;
    final validCh = ch >= 0 && ch < _item.chapters.length;
    if (validCh && ch != _index) {
      _activeSegment = seg;
      _pendingFollowSpeech = true;
      _load(ch, fromSpeech: true);
      return;
    }
    if (_detach.detached) {
      if (_activeSegment != seg) setState(() => _activeSegment = seg);
      return;
    }
    final changed = _activeSegment != seg || !_listening;
    if (changed) {
      setState(() {
        _activeSegment = seg;
        _listening = true;
      });
    }
    if (wasPending || changed) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_detach.detached) _followSpeech();
      });
    }
  }

  /// 后台服务换了章：同步页码与正文，但**不要**再触发一次朗读
  void _onTtsEvent(TtsEvent e) {
    if (!mounted || !_sessionMine) return;
    // 合成进度正文不关心，后台也不需要为它做任何事。
    if (e is TtsBuildProgress) return;
    // 退后台期间只记一个待同步标记，所有跟页/换章工作留到回前台一次做完。
    if (!_appForeground) {
      _pendingFollowSpeech = true;
      return;
    }
    switch (e) {
      case TtsSegmentStarted(:final chapterIndex, :final segmentIndex):
        // 用户手动翻页「脱离跟页」后，朗读继续播，但正文不跟着动：
        // 不自动翻页、不自动换章（否则用户刚翻过去又被拽回朗读位置）。
        // 点底部胶囊「原进度」/「从本页听」才恢复跟随。
        if (_detach.detached) break;
        setState(() => _activeSegment = segmentIndex);
        if (chapterIndex != _index &&
            chapterIndex >= 0 &&
            chapterIndex < _item.chapters.length) {
          _load(chapterIndex, fromSpeech: true);
        } else {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && !_detach.detached) _followSpeech();
          });
        }
      case TtsBuildProgress():
        // 合成进度由听书面板自己订阅 TtsService 显示；正文这里不需要重建
        break;
      case TtsChapterFinished():
        setState(() => _activeSegment = -1);
      case TtsStopped():
        // 只收 UI 状态，**不**调 tts.stop()：这条事件本来就是停止引发的
        setState(() {
          _listening = false;
          _activeSegment = -1;
          _detach.reset();
          _pendingFollowSpeech = false;
        });
      case TtsFailed():
        // 合成/播放失败后别再让面板停在「正在朗读」，否则就是「点了没声音」。
        // 提示已由 TtsService 全局 toast，这里只收状态。
        setState(() {
          _listening = false;
          _detach.reset();
          _pendingFollowSpeech = false;
        });
      case TtsChapterChangeRequested():
        // 服务已自行处理换章，这里不需要额外动作
        break;
    }
  }

  // ── 阅读统计（今天读了多久 / 连续天数）─────────────────────
  Timer? _statsTimer;
  DateTime _statsTick = DateTime.now();
  int _statsIndex = 0;

  void _startStatsTimer() {
    _statsTimer?.cancel();
    _statsTimer = Timer.periodic(
      const Duration(seconds: 20),
      (_) => _tickStats(),
    );
  }

  // ── 自动阅读（定时翻页）──────────────────────────────────
  Timer? _autoTimer;
  int _autoSec = 0; // 0 = 关闭；否则每 N 秒翻一屏

  /// 结算一次时长：只在阅读页处于前台时调用（后台/锁屏时不计）。
  /// 单段超过 5 分钟视为被系统挂起过，不补 —— 宁可少记也不虚报。
  ///
  /// 【批 81】后台守门：`Timer.periodic` 在 App 退后台 / 锁屏后仍可能被
  /// 系统唤醒（Dart 定时器不会跟着生命周期自动停）。以前定时器照点，
  /// 后台每 20 秒也 `addSeconds(20)`，锁屏挂机一晚上能把「今天已读」
  /// 刷成好几个小时。现在非 resumed 的定时器回调只重置基准不记账；
  /// 真正退后台那一刻（paused/inactive）与 dispose 走 `force` 结算
  /// 前台最后一段。
  void _tickStats({bool force = false}) {
    final now = DateTime.now();
    final lc = WidgetsBinding.instance.lifecycleState;
    if (!force && lc != null && lc != AppLifecycleState.resumed) {
      _statsTick = now;
      _statsIndex = _index;
      return;
    }
    final start = _statsTick;
    _statsTick = now;
    final sec = now.difference(start).inSeconds;
    if (sec <= 0) return;
    if (sec > 300) {
      _statsIndex = _index;
      return;
    }
    final ch = _index != _statsIndex ? 1 : 0;
    _statsIndex = _index;
    ReadingStats.instance.addSpan(
      start,
      now,
      book: _item.book.name,
      chapters: ch,
    );
  }

  /// 自动阅读：按固定秒数往下翻一屏。
  ///
  /// 分页模式走 [_turn]（和点右侧同一条路，含书本翻页）；滚动模式
  /// 每次向下滚 0.86 屏，滚到章末再 [_go] 进下一章。朗读在放时让位。
  void _setAuto(int sec) {
    _autoTimer?.cancel();
    _autoTimer = null;
    setState(() => _autoSec = sec);
    if (sec <= 0) return;
    _armAuto();
  }

  void _armAuto() {
    _autoTimer?.cancel();
    if (_autoSec <= 0) return;
    _autoTimer = Timer.periodic(
      Duration(seconds: _autoSec),
      (_) => _autoStep(),
    );
  }

  void _autoStep() {
    if (!mounted || _loading || _lines.isEmpty) return;
    // 朗读在放就让位：听书自己会跟页，两条一起翻会打架
    if (_listening) return;
    if (_bars) _setBars(false);
    if (_pageMode == kPageModeScroll) {
      if (!_scroll.hasClients) return;
      final pos = _scroll.position;
      if (pos.pixels >= pos.maxScrollExtent - 12) {
        _go(1);
        return;
      }
      final target = (pos.pixels + pos.viewportDimension * 0.86).clamp(
        0.0,
        pos.maxScrollExtent,
      );
      unawaited(
        _scroll.animateTo(
          target,
          duration: const Duration(milliseconds: 420),
          curve: Curves.easeOutCubic,
        ),
      );
    } else {
      _turn(1);
    }
  }

  void _openAuto() {
    showSheet(
      context,
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('自动阅读', style: T.label),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _modePill('关闭', _autoSec == 0, () {
                  Navigator.of(context).pop();
                  _setAuto(0);
                }),
                for (final sec in const [3, 5, 8, 12, 20])
                  _modePill('$sec 秒', _autoSec == sec, () {
                    Navigator.of(context).pop();
                    _setAuto(sec);
                  }),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    switch (state) {
      case AppLifecycleState.resumed:
        // 回到前台重新起算，否则后台那段会被记成本页时长。
        _statsTick = DateTime.now();
        _statsIndex = _index;
        // 后台期间统计心跳也停掉，回前台再续上。
        _startStatsTimer();
        // 后台期间自动阅读已停，回来接着走
        if (_autoSec > 0) _armAuto();
        _syncBatteryWatch();
        _syncSpeechAfterResume();
        // 部分 ROM 回前台会重新拉起系统栏，这里再隐藏一次。
        if (!_readerRouteCovered) _enterReaderFullscreen();
      case AppLifecycleState.inactive:
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        // 退后台前把前台这最后一段结算掉（force：此时 lifecycleState 已不是 resumed）。
        _tickStats(force: true);
        _statsTimer?.cancel();
        _statsTimer = null;
        _autoTimer?.cancel();
        _autoTimer = null;
        _batteryTimer?.cancel();
        _batteryTimer = null;
    }
  }

  @override
  void dispose() {
    // 预取：停止启动新请求、清空队列。在途请求不会被强杀（Dart 没有取消
    // 语义），但真正取数和写盘都在 chapter_source 的共享请求里完成 ——
    // 退出页面只解除本页的等待，不会取消别处（听书/下载）也在等的同一笔，
    // 也不会误丢已经取回来的缓存。
    ReadingCacheCleaner.leave(_item.book);
    _prefetchDisposed = true;
    _prefetchQueue.clear();
    _prefetching.clear();
    ReaderBridge.instance.detach(_assistantOps);
    appRouteObserver.unsubscribe(this);
    _hideParaMenu();
    // 正文里的链接识别器必须自己回收（Flutter 不管 TextSpan.recognizer）。
    _disposeLineTaps();
    // 退出阅读页 = 不再是沉浸态，否则听书悬浮条会被永久藏掉
    immersiveReading.value = false;
    _saveTimer?.cancel();
    _barsTimer?.cancel();
    _batteryTimer?.cancel();
    // 手停后 400ms 内就退出阅读页的话，别把最后一次倍速/音调丢了
    if (_settingsSaveTimer != null) {
      _settingsSaveTimer!.cancel();
      _settingsSaveTimer = null;
      unawaited(app.save());
    }
    _ttsSub?.cancel();
    tts.removeListener(_onTtsStateChanged);
    // 注意：**不**停止朗读、**不**解绑 chapterLoader。
    // 听书是前台服务的会话：退出阅读页（甚至去看别的书）都应当继续播；
    // chapterLoader 保留，界面不在时后台照样能接下一章。
    _tickStats(force: true);
    // 【批 81】退出阅读页立刻落盘：只入账不 flush 的话，最后一段还在 20s
    // 防抖窗口里，pop 之后立刻杀进程就会丢。
    unawaited(ReadingStats.instance.flush());
    _statsTimer?.cancel();
    _autoTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _persistNow();
    unawaited(AppHistory.instance.flush());
    _scroll.dispose();
    _pageCtrl?.dispose();
    _tocCtrl?.dispose();
    _tocSearchCtrl?.dispose();
    // 【v1.26.3】离开阅读页 → 顶部条色交回全局色板，否则会把阅读纸张的
    // 底色一直带到书架/设置等页面上去（表现为「回书架还是白条」）。
    pageTopColor.value = null;
    // 退出阅读页恢复系统状态栏。
    _leaveReaderFullscreen();
    // 【v1.26.37】退出阅读页必须把音量键还给系统，否则用户在书架上按音量
    // 调不了音量（拿着一个被吞掉的键，会以为音量坏了）。
    _syncVolumeKeys(active: false);
    _volumeCaptured = false;
    super.dispose();
  }

  /// 【v1.26.3】顶部条色：被别的页盖住时交回全局色板、回来时再上报纸张底色。
  /// 阅读页被 DetailPage 等盖住不会 dispose，若不处理，浅色详情页会顶着阅读
  /// 纸张算出的白/黑条。`ModalRoute.of` 只能在依赖变更里读，不能放 initState。
  bool _routeSubscribed = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_routeSubscribed) return;
    final route = ModalRoute.of(context);
    if (route != null) {
      appRouteObserver.subscribe(this, route);
      _routeSubscribed = true;
    }
  }

  /// 阅读页被别的路由盖住 → 顶部条交回全局色板。
  @override
  void didPushNext() {
    _readerRouteCovered = true;
    pageTopColor.value = null;
    // 被盖住（点进详情 / 目录）时恢复系统状态栏，供上面的页面使用。
    _leaveReaderFullscreen();
    // 被盖住（点进详情 / 目录）时立刻放弃音量键：那上面按音量该是调音量，
    // 而不是在看不见的阅读页里翻页。
    _syncVolumeKeys(active: false);
    _syncBatteryWatch();
  }

  /// 盖住阅读页的页面退出 → 再上报回当前纸张底色。
  @override
  void didPopNext() {
    if (!mounted) return;
    _readerRouteCovered = false;
    final theme = _themes[_readerThemeIndex(app.settings)];
    pageTopColor.value = theme.bg;
    _enterReaderFullscreen();
    _syncVolumeKeys(active: true);
    _syncBatteryWatch();
  }

  // ---------------- 音量键翻页（v1.26.37） ----------------

  /// 上一次下发给原生侧的接管状态。只在翻转时打通道，避免每帧跨平台调用。
  bool? _volumeCaptured;

  /// 把「是否接管音量键」同步给原生侧，并把回调挂到当前页。
  ///
  /// [active] 是这一页当前**是否可见**：被别的路由盖住、或没开这个开关，
  /// 都不该抢音量键 —— 否则用户在详情页按音量，翻的是背后看不见的书。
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

  /// 音量键回调。`-1` = 音量加 = **上一页**（主流阅读器的约定）。
  ///
  /// 上下滚动模式（pageMode 0）没有「页」的概念，这里按一屏滚动：
  /// 拿当前滚动位置减/加一屏高，不跨章 —— 跨章在这种模式下本来就没有
  /// 明确的边界，硬要跳会让用户丢位置。
  void _onVolumeKey(int dir) {
    if (!mounted || !app.settings.volumeKeyPaging) return;
    if (_pageMode == 0) {
      if (!_scroll.hasClients) return;
      final target = keyScrollTarget(
        offset: _scroll.offset,
        viewport: _scroll.position.viewportDimension,
        maxExtent: _scroll.position.maxScrollExtent,
        dir: dir,
      );
      _markDetached();
      _scroll.animateTo(
        target,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
      return;
    }
    // 翻页模式：正着就是「往前翻一页」，到边界自动换章（_turn 内部处理）
    _turn(-dir);
  }

  /// 滑块拖动会连发几十次；`app.save()` 是整份 state.json 全量序列化 + 写盘，
  /// 每档一次会把 UI 拖死。改内存立刻生效，落盘防抖到手停下来。
  void _saveSettingsSoon() {
    _settingsSaveTimer?.cancel();
    _settingsSaveTimer = Timer(const Duration(milliseconds: 400), () {
      _settingsSaveTimer = null;
      unawaited(app.save());
    });
  }

  String _historyChapterTitle() {
    if (_index < 0 || _index >= _item.chapters.length) return '';
    return _item.chapters[_index].name;
  }

  void _recordHistory({int? pageIndex, int? scrollOffset}) {
    final total = _item.totalChapters;
    final index = total > 0 ? _index.clamp(0, total - 1) : _index;
    AppHistory.instance.recordBook(
      _item.book,
      kind: AppHistory.kindOfBook(_item.book),
      chapterIndex: index,
      pageIndex: pageIndex ?? _pageIndex,
      scrollOffset:
          scrollOffset ??
          (_scroll.hasClients ? _scroll.offset.round() : _item.scrollOffset),
      chapterCount: total,
      chapterTitle: _historyChapterTitle(),
      localCover: _item.localCover ?? '',
    );
  }

  void _persistNow({bool notify = true}) {
    _recordHistory();
    if (_item.chapters.isEmpty) return;
    app.touch(
      notify: notify,
      _item.book,
      chapterIndex: _index,
      offset: _scroll.hasClients ? _scroll.offset.round() : _item.scrollOffset,
      pageIndex: _pageIndex,
      chapters: _item.chapters,
    );
  }

  /// 读图片章的正文图。
  ///
  /// 图的真身不在 `.txt` 缓存里（那里只有一行 `image://`），
  /// 由 [AppState.readChapterImages] 从 `files/chapters/img/<bookKey>_<index>/`
  /// 按页码顺序取。旧缓存里那种「整篇 base64 塞一行」的形态在这里兜住。
  ///
  /// 注意别用漫画的 `readCachedImages`：那是 `files/comic/` 下的另一套目录，
  /// 拿小说的书键去翻只会得到 null，图片章就永久停在「没下载到」。
  Future<void> _loadImages(int index) async {
    final gen = _loadGen;
    if (!mounted) return;
    setState(() {
      _imagesLoading = true;
      _imagesError = null;
    });
    try {
      final files = await app.readChapterImages(_item, index);
      if (!mounted || gen != _loadGen) return;
      if (files != null && files.isNotEmpty) {
        setState(() {
          _images = files;
          _imagesLoading = false;
        });
        // 【v1.26.30】纯图片章同理：先把每页的高宽比问出来，
        // 竖向列表解码前就有确定高度，滑到下一页图时不会突然变长。
        await _primeFigureAspects();
        return;
      }
      // 旧缓存形态：正文那一行本身就是 base64 的 PNG
      final legacy = imageLineBytes(_lines.isEmpty ? '' : _lines.first);
      if (legacy.isNotEmpty) {
        final dir = Directory('${Directory.systemTemp.path}/moyue_img_$index');
        if (!await dir.exists()) await dir.create(recursive: true);
        if (!mounted || gen != _loadGen) return;
        final f = File('${dir.path}/0.png');
        await f.writeAsBytes(legacy, flush: true);
        if (!mounted || gen != _loadGen) return;
        setState(() {
          _images = [f];
          _imagesLoading = false;
        });
        return;
      }
      setState(() {
        _imagesLoading = false;
        _imagesError = '这一章的正文图没有下载到，重新下载本章即可。';
      });
    } catch (e) {
      if (!mounted || gen != _loadGen) return;
      setState(() {
        _imagesLoading = false;
        _imagesError = '$e';
      });
    }
  }

  /// 按当前设置把 [_rawLines] 转成 [_lines]（简繁字形，v1.26.41）。
  ///
  /// 转换表**逐条等长**（单字与词组都是 1:1 字符替换），所以转换前后
  /// 每个段落的字符数、行数都不变 —— 分页偏移、朗读句下标、划线锚点
  /// 全部保持有效，切开关时不需要重算任何索引。
  ///
  /// 默认方向是简体：繁体书进来就转简，简体书原样（[TextVariant.toTarget]
  /// 返回同一个对象，下面的 `identical` 判定会保持 `_lines == _rawLines`）。
  /// 关掉「繁体显示」时不做反向转换 —— 简→繁不可逆，只能从原文重转。
  /// 整章交给 [TextVariant.toTargetLines] 批量转换，避免每段一次跨 FFI。
  void _applyVariant() {
    final traditional = app.settings.traditional;
    _variantActive = traditional;
    if (_rawLines.isEmpty) {
      _lines = _rawLines;
      return;
    }
    // 图片章没有文字可转，直接跳过，避免无谓地扫一遍 `image://` 行。
    if (_rawLines.length == 1 && isImageLine(_rawLines.first)) {
      _lines = _rawLines;
      return;
    }
    _lines = TextVariant.toTargetLines(
      _rawLines,
      traditional: traditional,
      // `image://` 行原样保留（兼容旧缓存里的 base64 图片段，省掉整段扫描）。
      skip: isImageLine,
    );
  }

  // 行数相同的相邻章节也可能有不同的句数和标题。
  void _resetSpeechIndex() {
    _segStarts = const [];
    _segTotal = 0;
    _lineCacheSeg = -2;
  }

  /// 字形开关来回拨之后要让排版 / 段落缓存失效。
  ///
  /// 只在 `_lines` 真的换了对象时才清：同一章里反复进出设置页、
  /// 但开关没动，不该让用户丢掉当前页的分页结果。
  void _onVariantToggled() {
    final before = _lines;
    _applyVariant();
    if (identical(before, _lines)) return;
    _resetSpeechIndex();
    setState(() {
      _contentRev++;
      _pagesKey = '';
      _paraSig = '';
      _paraCache.clear();
      _paraKeys.clear();
      _disposeLineTaps();
      // 句子索引是按段落建的，段落数不变（转换不改行数），但内容变了，
      // 朗读若正在跑要按新文本重建，否则读的是转换前的字形。
      if (_speaking) _ensureSegIndex();
    });
    _rebuildUnderlines();
  }

  Future<void> _load(
    int index, {
    bool restore = false,
    bool toLast = false,
    bool fromSpeech = false,
    int? focusLine,
    int focusChar = 0,
  }) async {
    // 快速翻章 / 目录跳章 / 后台听书换章都会并发调用 _load；只认最后一次。
    // 旧请求晚回来不能把新章的正文、插图、滚动定位和错误提示覆盖掉。
    final gen = ++_loadGen;
    if (_item.chapters.isEmpty) {
      _pendingFollowSpeech = false;
      setState(() {
        _error = '这本书还没有目录';
        _loading = false;
      });
      return;
    }
    // 只有回到「上次在看的那一章」才恢复页码/滚动位置；
    // 跳到别的章时恢复旧位置会翻到驴唇不对马嘴的那一页。
    final doRestore = restore && index == _item.chapterIndex;
    // 初始页号：书签页号（仅书签所在章）> 恢复上次位置 > 第 0 页。
    // 见 [readerInitialPageIndex]。
    final startPage = readerInitialPageIndex(
      chapter: index,
      bookmarkChapter: widget.startIndex,
      startPage: restore ? widget.startPage : null,
      restoreProgress: doRestore,
      savedPage: _item.pageIndex,
    );
    setState(() {
      _loading = true;
      _error = null;
      _index = index;
      _pagesKey = '';
      _pages = const [];
      _pageStarts = const [];
      _lineStarts = const [];
      _pageIndex = startPage;
      _pendingLast = toLast;
      _pendingControllerReset = true;
    });
    _recordHistory(
      pageIndex: startPage,
      scrollOffset: doRestore ? _item.scrollOffset : 0,
    );

    try {
      // 前台要的章如果还在预取队列里等着：直接提走，由前台这笔画完；
      // 同时立刻按新章位置裁掉上一窗口的排队项，不等正文回来才让位。
      final ahead = prefetchChapterIndices(
        current: index,
        total: _item.totalChapters,
        ahead: 3,
      ).toSet();
      _prefetchQueue.removeWhere((i) => !ahead.contains(i));
      // 统一走 chapter_source：前台、预取、听书、下载共享同一笔在途请求。
      // 写盘失败不影响前台继续读这份正文（旧行为如此）。
      final fetched = await fetchChapterLines(_item, index);
      var cached = fetched.lines;
      if (!mounted || gen != _loadGen) return;
      // 【v1.26.31】先取插图、**再**把 `_loading` 放下。
      //
      // 以前是 setState 里先把 `_loading = false`，然后才 `await` 读图 / 补图。
      // 补图是联网操作（`wenku.chapterLines`），一次就要好几秒；这期间界面
      // 已经按「图还没准备好」的这一版 `_lines` 渲染完了 —— `_chapterFigures`
      // 仍是空，每个 `image://` 行都被画成「［插图缺失］」。
      //
      // 用户看到的现象正是：「插图能点进去（其实那是别的章/别的入口留下的文件
      // 才点得开），但当前书页的图不显示」。真相是补图完成得比首帧晚，而
      // `_recoverWenkuFigures` 里那次 setState 只更新了 `_lines/_chapterFigures`，
      // 首帧早已用「缺失」的样子画完并落进了段落缓存 —— 于是一直停在缺失态。
      //
      // 现在把取图 / 补图 / 量高宽比全部排在 `_loading = false` 之前：这一章
      // 的图先备齐，再一次性呈现，不再有「先缺失后补上」的错帧。
      var layout = ChapterImageLayout.of(cached);
      if (layout == ChapterImageLayout.mixed) {
        var figures = const <File>[];
        try {
          figures = await app.readChapterImages(_item, index) ?? const [];
        } catch (_) {
          figures = const [];
        }
        if (!mounted || gen != _loadGen) return;
        if (figures.isEmpty) {
          _chapterFigures = const [];
          // 有标记、没文件 → 按章键回站点补一次（缓存命中不会走 chapterLines）。
          // 补图会重编图片序号并覆盖缓存，正文也要用刚取回来的这份，
          // 否则下面又把旧的 cached 写回 _rawLines，图序号和文件对不上。
          final fresh = await _recoverWenkuFigures(index);
          if (!mounted || gen != _loadGen) return;
          if (fresh != null && fresh.isNotEmpty) {
            cached = fresh;
            layout = ChapterImageLayout.of(fresh);
          }
        } else {
          _chapterFigures = figures;
          await _primeFigureAspects();
          if (!mounted || gen != _loadGen) return;
        }
      } else {
        _chapterFigures = const [];
      }
      if (!mounted || gen != _loadGen) return;
      _rawLines = cached;
      _imageLayout = layout;
      _applyVariant();
      _resetSpeechIndex();
      setState(() {
        _contentRev++;
        _loading = false;
        _pagesKey = '';
        _pageIndex = startPage;
        _images = const [];
        _imagesError = null;
      });
      // 【不再在这里无条件建句子索引】`_rebuildSegIndex` 要把整章每行过一遍
      // `splitForSpeech`（一章 0.5~4ms，超大章十几毫秒），而普通阅读根本不
      // 读 `_segStarts`——`_paragraph` 里 `!_speaking` 直接短路。所以只在
      // 真正要听书时（开播入口 / 听书换章）才建，普通换章这条最热的路径上
      // 省掉这一笔。
      //
      // 听书驱动的换章（`fromSpeech`）必须当场建：服务马上会发新章的句子
      // 事件，高亮要按这张表落位，晚一帧就会错位。
      if (fromSpeech || _speaking) _ensureSegIndex();
      _rebuildUnderlines();
      // 图片章没有文字可排版：图单独从磁盘读，读完再渲染。
      // 混排章的插图已在 `_loading=false` 之前取好（见上面那段），这里不再重复读。
      if (_isImageChapter) {
        await _loadImages(index);
        if (!mounted || gen != _loadGen) return;
      }
      // 换章可能从翻页切到滚动 / 图片章，电量徽标是否需要轮询跟着变。
      _syncBatteryWatch();
      // 朗读驱动换章时不要清掉高亮：服务马上会发新章的句子事件，
      // 清一次会让「正在读哪儿」闪一下空白
      if (!fromSpeech) _activeSegment = -1;
      _paraKeys.clear();
      _paraCache.clear();
      _paraSig = '';
      _disposeLineTaps();

      // 【关键】这里以前会在「听书中手动换章」时调 _speakCurrentChapter()，
      // 让 handler 重新合成整章，直接把正在播的音频打断——那正是
      // 「翻一页播放就停」的根因。后台会话是独立的前台服务，会按自己的
      // chapterLoader 继续连播；界面换章不该碰它。想听当前页，由用户
      // 点底部胶囊「从本页听」显式决定。

      // 恢复滚动位置 / 「原进度」跳回朗读句
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || gen != _loadGen) return;
        if (_pendingFollowSpeech) {
          _pendingFollowSpeech = false;
          setState(() => _activeSegment = tts.activeSegment);
          _followSpeech();
          return;
        }
        // 定位优先级：本次调用传进来的（搜索结果）> 页面打开时带的（划线列表）
        final focus = focusLine ?? (restore ? widget.focusLine : null);
        if (focus != null) {
          _revealLine(focus, charInLine: focusLine != null ? focusChar : 0);
          return;
        }
        if (!_scroll.hasClients) return;
        final target = doRestore ? _item.scrollOffset.toDouble() : 0.0;
        _scroll.jumpTo(target.clamp(0.0, _scroll.position.maxScrollExtent));
      });

      // 读到第 i 章 → 后台把 i+1..i+3 拉进缓存（见 `_enqueuePrefetch`）。
      // 传 index 而不是 index+1：队列内部按「current + 1..3」算，传 +1 会整体偏移一章。
      _prefetch(index);
    } catch (e) {
      if (!mounted || gen != _loadGen) return;
      _pendingFollowSpeech = false;
      setState(() {
        _error = e
            .toString()
            .replaceFirst('Exception: ', '')
            .replaceFirst('Bad state: ', '');
        _loading = false;
      });
    }
  }

  /// 预取接下来 N 章（默认 3）的正文进缓存，翻过去就是本地读、不转圈。
  ///
  /// 【与旧实现的差别】
  /// 旧版只拉 `index+1` 一章、只认网络书源、没有并发上限、也没有取消 ——
  /// 用户连着快翻十几章时会同时发出十几个请求（书源直接限流），退出页面后
  /// 在途请求还会继续写盘，把刚清掉的缓存又写回去。
  ///
  /// 现在：① 队列 + 最多 [_prefetchConcurrency] 个并发；② 三层去重（同一章
  /// 只入队一次 → 命中缓存直接跳过 → 拉起前再查一次缓存防并发重复）；
  /// ③ 文库 / 普通书源走这条路；本地书正文就在本机，不预取也不复制缓存；
  /// ④ dispose 后不再启动、在途的回来后不写盘。
  void _prefetch(int index) {
    _enqueuePrefetch(index);
  }

  /// 以 [index] 为基准入队后面几章。换章时调用（`_load` 末尾）。
  void _enqueuePrefetch(int index) {
    if (_prefetchDisposed) return;
    // 本地书章节正文本来就在设备上，读一章只是一次小文件读取；旧实现仍
    // 给后 3 章复制一份到 chapters 缓存（`_load` 本地分支根本不读它），
    // 既白占空间又每次换章多写 3 个文件。
    if (_item.book.isLocal) return;
    final ids = prefetchChapterIndices(
      current: index,
      total: _item.totalChapters,
      ahead: 3,
    );
    final wanted = ids.toSet();
    // 跳章 / 卷内跳转后，上一章窗口里还排在队尾、没开始拉的那些章不再需要，
    // 直接删掉，腾出并发位给新窗口。
    _prefetchQueue.removeWhere((i) => !wanted.contains(i));
    for (final i in ids) {
      // 第一层去重：正在拉 / 已排队 / 刚拉成功过的章都不再入队
      if (_prefetching.contains(i) || _prefetchQueue.contains(i)) continue;
      _prefetchQueue.add(i);
    }
    _pumpPrefetch();
  }

  /// 消费预取队列：把并发补满。
  void _pumpPrefetch() {
    while (_prefetchQueue.isNotEmpty &&
        _prefetching.length < _prefetchConcurrency &&
        !_prefetchDisposed) {
      final i = _prefetchQueue.removeAt(0);
      if (_prefetching.contains(i)) continue;
      _prefetching.add(i);
      unawaited(
        _prefetchChapter(i).whenComplete(() {
          _prefetching.remove(i);
          // 拉完一章再补下一章；dispose 之后 `_pumpPrefetch` 自己会短路
          if (mounted) _pumpPrefetch();
        }),
      );
    }
  }

  /// 拉一章正文进缓存。命中缓存、或页面已销毁，都直接放弃开始新请求。
  ///
  /// 真正取数与写盘统一交给 chapter_source：和前台/听书/下载共享同一笔
  /// 在途请求；页面退出只停止排队和等待，不取消共享请求，也不影响写盘。
  Future<void> _prefetchChapter(int index) async {
    if (_prefetchDisposed) return;
    if (_item.book.isLocal) return;
    if (_item.chapters.isEmpty || index < 0 || index >= _item.chapters.length) {
      return;
    }
    try {
      // 盘上已经有这一章就跳过，省掉整章读取。
      if (await app.hasCached(_item, index)) return;
      if (_prefetchDisposed) return;
      await fetchChapterLines(_item, index);
    } catch (_) {
      // 预取失败是常态（网络抖、源限流、章节下架），绝不能冒泡成错误页
    }
  }

  /// 提前把下一章捞下来（距章末不到两行时触发）。
  ///
  /// 与 [_enqueuePrefetch] 的分工：那个是「常规 N+3 预取」，这个是**临近边界
  /// 的兜底** —— 用户可能一路不翻页、只在章末狂刷，或者预取早先失败了。
  /// 只补一章、只补紧邻那章，成本可控。
  void _prefetchNextOnEdge() {
    if (_prefetchDisposed) return;
    if (_item.book.isLocal) return;
    final next = _index + 1;
    if (next >= _item.totalChapters) return;
    if (_prefetching.contains(next) || _prefetchQueue.contains(next)) return;
    _prefetchQueue.add(next);
    _pumpPrefetch();
  }

  void _go(int delta, {bool toLast = false}) {
    final next = _index + delta;
    if (next < 0 || next >= _item.chapters.length) return;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    // 手动换章：只脱离跟页，播放继续（绝不重新合成整章打断音频）
    _markDetached();
    _load(next, toLast: toLast);
  }

  /// 工具栏自动隐藏：翻页模式下工具栏是浮层，常驻会挡住正文
  void _scheduleBarsHide() {
    _barsTimer?.cancel();
    if (!_bars) return;
    _barsTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) _setBars(false);
    });
  }

  /// 进入阅读页隐藏顶部系统状态栏（保留底部导航栏）。
  void _enterReaderFullscreen() {
    unawaited(
      SystemChrome.setEnabledSystemUIMode(
        SystemUiMode.manual,
        overlays: const <SystemUiOverlay>[SystemUiOverlay.bottom],
      ).catchError((_) {}),
    );
  }

  /// 离开阅读页 / 被其他路由盖住时恢复系统栏。
  void _leaveReaderFullscreen() {
    unawaited(
      SystemChrome.setEnabledSystemUIMode(
        SystemUiMode.edgeToEdge,
      ).catchError((_) {}),
    );
    final bg = pageTopColor.value ?? AppColors.bg;
    SystemBars.apply(SystemBars.barFor(darkPage: SystemBars.isDarkColor(bg)));
  }

  /// 显隐工具栏的唯一入口：同时把「沉浸式阅读」广播出去，
  /// 全局听书悬浮条据此隐藏（拿不到本页私有的 _bars）。
  void _setBars(bool v) {
    if (_bars == v) return;
    setState(() {
      _bars = v;
      if (v) _topBlurOn = true;
    });
    immersiveReading.value = !v;
    _syncBatteryWatch();
  }

  void _toggleBars() {
    _setBars(!_bars);
    _scheduleBarsHide();
  }

  /// 沉浸阅读时系统顶栏消失，在页脚页码旁补一个实时电量。
  /// 只在「电量徽标真的可见」时轮询：翻页模式、无工具栏、前台、非图片章。
  /// 滚动模式 / 图片章没有页脚，工具栏显示时徽标也被藏起来，这些时段
  /// 不再每 10 秒跨平台通道查询并白白唤醒一次重建。
  bool get _batteryBadgeWanted =>
      !_bars &&
      !_readerRouteCovered &&
      _appForeground &&
      _pageMode != kPageModeScroll &&
      !_isImageChapter;

  void _syncBatteryWatch() {
    if (_batteryBadgeWanted) {
      if (_batteryTimer == null) _startBatteryWatch();
    } else {
      _batteryTimer?.cancel();
      _batteryTimer = null;
    }
  }

  void _startBatteryWatch() {
    _batteryTimer?.cancel();
    unawaited(_refreshBattery());
    _batteryTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      unawaited(_refreshBattery());
    });
  }

  Future<void> _refreshBattery() async {
    if (!_batteryBadgeWanted) return;
    final next = await Native.batteryState();
    if (!mounted || !_batteryBadgeWanted) return;
    final value = (next != null && next.level >= 0) ? next : null;
    if (value == _battery) return;
    setState(() => _battery = value);
  }

  void _onScroll() {
    // 距章末不到两行 → 提前把下一章捞进缓存（见 `_prefetchNextOnEdge`）。
    // 放在落盘节流**之前**：节流那一条会提前 return，放在后面就只在
    // 「手上没排着落盘」时才检查，边界附近恰好漏掉。
    if (!_prefetchDisposed && _scroll.hasClients && _lines.isNotEmpty) {
      final pos = _scroll.position;
      if (nearChapterEnd(
        remaining: pos.maxScrollExtent - pos.pixels,
        lineHeight: app.settings.fontSize * app.settings.lineHeight,
      )) {
        _prefetchNextOnEdge();
      }
    }
    // 已经排着一次落盘了就不重排。`_persistNow` 在**触发时**读当前位置，
    // 所以持续滚动里每 900ms 落一次、停下后最多 900ms 也就落了，语义不变；
    // 而以前每来一帧就 cancel + 新建一个 Timer —— 120Hz 下等于每秒上百次
    // 定时器创建/销毁，全压在同一根滚动回调上。
    if (_saveTimer?.isActive ?? false) return;
    // 静默写：滚动模式下每次停下 900ms 都会来一次，带通知的话等于在用户
    // 读的时候每 900ms 把看不见的书架整页重建一遍（v1.23.80 只把翻页那几
    // 条路径改静默了，这一条漏了）。离开阅读页时 dispose 里那次带通知，
    // 书架那时才刷新。
    _saveTimer = Timer(
      const Duration(milliseconds: 900),
      () => _persistNow(notify: false),
    );
  }

  Future<void> _handleExitRequest() async {
    if (_exitPromptBusy) return;
    _exitPromptBusy = true;
    try {
      try {
        await maybePromptShelfOnExit(
          context,
          book: _item.book,
          chapters: _item.chapters,
          chapterCount: _item.totalChapters,
          chapterIndex: _index,
          pageIndex: _pageIndex < 0 ? 0 : _pageIndex,
          scrollOffset: _scroll.hasClients
              ? _scroll.offset.round()
              : _item.scrollOffset,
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
    // 繁简开关可能在别处被改（设置页是另一个 tab，先退出阅读页才能进去；
    // 但详情页 / 书源页返回等路径也可能带着新设置回来）。这里做一次廉价的
    // 一致性检查：状态不一致就把重排推到帧后，避免 build 期间 setState。
    if (!_loading &&
        _variantActive != app.settings.traditional &&
        _rawLines.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _onVariantToggled();
      });
    }
    final theme = _themes[_readerThemeIndex(app.settings)];
    // 【v1.26.3】按**当前纸张底色**的亮度决定顶部条，而不是按主题索引或系统
    // 暗黑：亮页 → 黑栏白字、暗页 → 白栏黑字。把真实底色上报给全局状态条
    // （main.dart 的 `_StatusBarStrip`），阅读正文区与顶部系统栏一起遵守。
    //
    // 上报放到帧后：build 里直接改 ValueNotifier 会在本帧触发
    // `_StatusBarStrip` 的 setState → 「build 期间 markNeedsBuild」报错。
    final darkPage = SystemBars.isDarkColor(theme.bg);
    if (pageTopColor.value != theme.bg) {
      final bg = theme.bg;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) pageTopColor.value = bg;
      });
    }
    if (_lastDarkPage != darkPage) {
      _lastDarkPage = darkPage;
      SystemBars.apply(SystemBars.barFor(darkPage: darkPage));
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        unawaited(_handleExitRequest());
      },
      child: Scaffold(
        backgroundColor: theme.bg,
        body: Stack(
          children: [
            Positioned.fill(
              // 只有用户手指真的在拖动才算「手动翻页」：
              // 自动跟页的 animateToPage / ensureVisible 的 dragDetails 是 null，
              // 不会误把程序翻页当成「脱离跟页」。
              child: NotificationListener<ScrollNotification>(
                onNotification: (n) {
                  if (n is ScrollStartNotification && n.dragDetails != null) {
                    _markDetached();
                  } else if (n is ScrollUpdateNotification &&
                      n.dragDetails != null) {
                    _markDetached();
                  } else if (n is ScrollEndNotification) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      _maybeReattachToSpeech();
                    });
                  }
                  return false;
                },
                child: _content(theme),
              ),
            ),
            _topBar(theme),
            // 胶囊先画、底栏后画：底栏弹出时盖住胶囊，胶囊位置本身不抬升。
            _detachBar(),
            _bottomBar(theme),
          ],
        ),
      ),
    );
  }

  Widget _content(_RTheme theme) {
    if (_loading) {
      return Center(
        child: SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(
            strokeWidth: 1.8,
            valueColor: AlwaysStoppedAnimation(theme.fg.withValues(alpha: 0.4)),
          ),
        ),
      );
    }
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _error!,
              textAlign: TextAlign.center,
              style: TextStyle(color: theme.fg.withValues(alpha: 0.7)),
            ),
            const SizedBox(height: 16),
            TextButton(onPressed: () => _load(_index), child: const Text('重试')),
          ],
        ),
      );
    }

    final s = app.settings;
    final chapter = _item.chapters[_index];

    // 图片章（刺猬猫 VIP 章）：整章是一页服务端排好的 PNG，
    // 没有段落可排版、没有句子可朗读。翻页/滚动两套排版都不适用，
    // 直接走独立的看图视图，保留顶栏/底栏与换章入口。
    if (_isImageChapter) return _imageContent(theme, s, chapter);

    // 【v1.26.7】文字 + 插图混排的章节强制走滚动模式：左右翻页按字符切片，
    // 切不了图片，硬走会静默丢图。
    if (_pageMode == kPageModeScroll) return _scrollContent(theme, s, chapter);
    return _pagedContent(theme, s, chapter);
  }

  /// 【v1.26.7】正文里的单张插图：整页宽、按原比例，可点开看大图。
  ///
  /// [line] 是 `image://<tag>` 那一行，tag 末段是序号（`epub:0` → 0），
  /// 对应 `app.readChapterImages` 按文件名数字排序后的第几张。
  ///
  /// 【v1.26.30 两个关键改动】
  /// 1. **不再被正文栏宽裁掉**。以前这张图被放在 `s.marginX` 的正文列里，
  ///    左右各缩进二三十像素，整页插图的左右边缘被裁掉一截，看起来就是
  ///    「图按比例缩小塞在书页中间」。现在插图用负 margin 顶到页面左右边，
  ///    文字照旧缩进 —— 与站点排版（图占整页宽）一致。
  /// 2. **解码前就有确定高度**。`Image.file` + `fit: fitWidth` 在解码完成前
  ///    高度是 0，滑到这一行时 ListView 的 extent 会突然变长，手势被吃掉、
  ///    滚动位置回弹（用户说的「到插图位置就滑不动了」）。现在先按
  ///    [_figureAspect] 把高度撑住，图解码完只是把内容画进这块已定好的区域。
  Widget _chapterFigure(_RTheme theme, ReaderSettings s, String line) {
    var file = _figureFile(line);
    // 兜底：`_chapterFigures` 在首帧之后才补齐（补图 / 量比例的 setState 已
    // 修复，但旧版本留下的 `_paraCache` 段落可能仍缓存着「缺失」那一版）。
    // 这里再按「本章实际读到的图」找一次，路径存在就用，不再死守「缺失」。
    if (file == null && _chapterFigures.isNotEmpty) {
      final idx = imageLineIndex(line);
      if (idx != null && idx >= 0 && idx < _chapterFigures.length) {
        file = _chapterFigures[idx];
      }
    }
    // 提升为非空局部变量：闭包里捕获可空变量会丢掉类型提升
    final fig = file;
    if (fig == null) {
      // 图确实没落盘（旧缓存 / 导入时取图失败）：给一行**可点重试**的提示，
      // 不静默吞掉。文库书点一下就回站点再取一次（可能刚才是网络抖了一下）。
      return Padding(
        padding: EdgeInsets.only(bottom: s.fontSize * 0.62),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _recoverWenkuFigures(_index, force: true),
          child: Text(
            '［插图缺失，点此处重试］',
            style: TextStyle(
              color: theme.fg.withValues(alpha: 0.45),
              fontSize: s.fontSize * 0.85,
            ),
          ),
        ),
      );
    }
    // 整页宽：正文列两边各缩进 marginX(+side)，插图要顶到页面左右边缘，
    // 与站点排版一致。用 OverflowBox 把可用宽撑到整屏，而不是改 ListView 的
    // padding —— padding 是整章的，改它会连文字也一起贴边。
    final pageW = MediaQuery.of(context).size.width;
    final aspect = _figureAspect[fig.path];
    Widget image;
    if (aspect != null && aspect > 0) {
      // 有高宽比：先把高度定死，解码前后布局完全一致
      image = SizedBox(
        width: pageW,
        height: pageW / aspect,
        child: Image.file(
          fig,
          fit: BoxFit.contain,
          width: pageW,
          height: pageW / aspect,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => Center(
            child: Text(
              '［插图读取失败］',
              style: TextStyle(color: theme.fg.withValues(alpha: 0.45)),
            ),
          ),
        ),
      );
    } else {
      // 问不出尺寸（极少数异常图）：退回按宽度铺满
      image = Image.file(
        fig,
        fit: BoxFit.fitWidth,
        width: pageW,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => Text(
          '［插图读取失败］',
          style: TextStyle(color: theme.fg.withValues(alpha: 0.45)),
        ),
      );
    }
    return Padding(
      padding: EdgeInsets.only(bottom: s.fontSize * 0.62),
      // 【手势】插图只吃「点按看大图」，不吃纵向拖动：这里**不要**加
      // onVerticalDrag*，否则 ListView 的滚动手势会被这一块吞掉。
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _openFigure(fig),
        child: OverflowBox(
          minWidth: pageW,
          maxWidth: pageW,
          alignment: Alignment.center,
          child: image,
        ),
      ),
    );
  }

  /// 把图片行映射到磁盘上的一张图。
  ///
  /// 三种标记都要认（都走同一套落盘目录、按文件名数字序取）：
  /// `image://epub:0`（EPUB 导入）、`image://wk1234_567:0`（轻小说文库插图）、
  /// `image://107297359`（纯图片章，整章一行）。
  File? _figureFile(String line) {
    if (_chapterFigures.isEmpty) return null;
    final idx = imageLineIndex(line);
    if (idx == null) return null;
    if (idx < 0 || idx >= _chapterFigures.length) return null;
    return _chapterFigures[idx];
  }

  /// 插图缺失时回站点补取一次（只对轻小说文库生效）。
  ///
  /// 为什么需要这个兜底：正文缓存命中时 `_load` 不会调 `wenku.chapterLines`，
  /// 而图恰恰是**那一步**才被下载并落盘的（见 `WenkuRepository._attachImages`）。
  /// 只要某一版曾经取图失败，`.txt` 里就留下一行 `image://wk<bid>_<cid>:0`，
  /// 而 `files/chapters/img/` 下没有对应文件 —— 此后无论重开多少次、重启多少次，
  /// 阅读页都只能画「［插图缺失］」。用户反复报的就是这个。
  ///
  /// 现在改成：有标记、没文件 → 按闸键重新取一次正文（顺带把图取回来），
  /// 用新正文覆盖缓存（序号跟着重建，标记与文件才对得上）。
  Future<List<String>?> _recoverWenkuFigures(
    int index, {
    bool force = false,
  }) async {
    if (!WenkuBinder.isWenku(_item.book)) return null;
    if (index < 0 || index >= _item.chapters.length) return null;
    final ref = WenkuBinder.parseChapterUrl(_item.chapters[index].url);
    if (ref == null) return null;
    // 一次阅读里同一章只自动试一次，避免网络不通时每次 build 都重试。
    // 但用户在「［插图缺失］」上点一下（force=true）时必须能再试 ——
    // 很可能那一瞬间网络刚好没通，不该让它"永久放弃"。
    final key = '${_item.book.id}#$index';
    if (!force && !_figureRecoverTried.add(key)) return null;
    _figureRecoverTried.add(key);
    final gen = _loadGen;
    try {
      // 强制重取这一章（跳过旧正文缓存），同样走共享入口：和并发的前台/
      // 预取/下载共用一次请求；写盘失败或已被更新请求顶掉时不换正文。
      final fresh = await fetchChapterLines(_item, index, force: true);
      if (!mounted || gen != _loadGen || fresh.lines.isEmpty) return null;
      if (!fresh.persisted) return null;
      final lines = fresh.lines;
      final files = await app.readChapterImages(_item, index);
      if (!mounted || gen != _loadGen) return null;
      _chapterFigures = files ?? const [];
      // 自动补图交回 _load 一次性提交。用户手动重试时才在这里替换正文。
      if (force) {
        _rawLines = lines;
        _imageLayout = ChapterImageLayout.of(lines);
        _applyVariant();
        _resetSpeechIndex();
        if (_speaking) _ensureSegIndex();
        setState(() {
          _contentRev++;
          _paraSig = '';
          _paraCache.clear();
          _disposeLineTaps();
        });
      }
      // 补到图了也要量宽高比，否则补出来的图仍走「无比例」老路径、解码前高度为 0
      if (_chapterFigures.isNotEmpty) await _primeFigureAspects();
      return lines;
    } catch (_) {
      // 站点连不上就保持「插图缺失」的提示，不要打断阅读
      return null;
    }
  }

  /// 本次阅读里已经尝试过补图的「书#章」，避免失败后反复联网。
  final Set<String> _figureRecoverTried = <String>{};

  /// 解码前先问出图的原图宽高比，给布局一个确定的高度。
  ///
  /// 只读文件头解析宽高比（不解像素、不占 imageCache）；头解析不出再走
  /// descriptor / 解码兜底。问不出来就跳过 —— 那一张仍走「没比例」的
  /// 老路径，不至于因为一张坏图把整章排版弄崩。
  Future<void> _primeFigureAspects() async {
    if (_chapterFigures.isEmpty) return;
    // 跨章累计会一直涨；读了几十章的插图后清一次，重新问也不会慢
    if (_figureAspect.length > 200) _figureAspect.clear();
    final pending = [
      for (final f in _chapterFigures)
        if (!_figureAspect.containsKey(f.path)) f,
    ];
    if (pending.isEmpty) return;
    // 有界并发：插图按章节顺序排，先取到的就是当前可见范围附近的图；
    // 并发 4 足以摊薄小文件头读取，又不会一上来把磁盘读满。
    const concurrency = 4;
    var cursor = 0;
    var changed = false;
    Future<void> worker() async {
      while (true) {
        final i = cursor++;
        if (i >= pending.length) return;
        final ratio = await _readAspect(pending[i]);
        if (ratio == null) continue;
        _figureAspect[pending[i].path] = ratio;
        changed = true;
      }
    }

    await Future.wait(List.generate(concurrency, (_) => worker()));
    if (changed && mounted) setState(() {});
  }

  static Future<double?> _readAspect(File f) => readAspectFromFile(f);

  void _openFigure(File f) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          backgroundColor: Colors.black,
          body: SafeArea(
            child: Stack(
              children: [
                Positioned.fill(
                  child: InteractiveViewer(
                    maxScale: 5,
                    child: Center(child: Image.file(f, fit: BoxFit.contain)),
                  ),
                ),
                Positioned(
                  top: 4,
                  right: 4,
                  child: NavClose(color: Colors.white, glass: false),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 图片章正文：竖向排、按宽度铺满、可缩放拖动。
  ///
  /// 站点给的是「一页」排版好的长图（871×1874 起，章节长时会分成多张），
  /// 所以这里用竖向滚动 + `InteractiveViewer`：手机屏放不下整页，
  /// 用户要能放大看小字、也能左右拖动看行尾。
  Widget _imageContent(_RTheme theme, ReaderSettings s, Chapter chapter) {
    if (_imagesLoading) {
      return Center(
        child: SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(
            strokeWidth: 1.8,
            valueColor: AlwaysStoppedAnimation(theme.fg.withValues(alpha: 0.4)),
          ),
        ),
      );
    }
    if (_imagesError != null || _images.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 40),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _imagesError ?? '这一章没有正文图',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: theme.fg.withValues(alpha: 0.7),
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 16),
              TextButton(
                onPressed: () async {
                  // 重下本章：`.txt` 与 PNG 一起清掉，否则 `_load` 会命中
                  // 缓存里那行 `image://` 引用，压根不联网。
                  await app.clearChapterCache(_item, _index);
                  await _load(_index);
                },
                child: const Text('重新下载本章'),
              ),
            ],
          ),
        ),
      );
    }

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: _toggleBars,
      child: ListView.builder(
        controller: _scroll,
        padding: EdgeInsets.only(
          top: MediaQuery.of(context).padding.top + (_bars ? 48 : 0),
          bottom: 96,
        ),
        itemCount: _images.length + 1,
        itemBuilder: (context, i) {
          if (i == _images.length) {
            // 章末换章入口：图片章读到底也得能翻下一章
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 28, 20, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: _chapterNav(
                          theme,
                          '上一章',
                          IosIcons.chevron_left_rounded,
                          _index > 0 ? () => _go(-1) : null,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: _chapterNav(
                          theme,
                          '下一章',
                          IosIcons.chevron_right_rounded,
                          _index < _item.chapters.length - 1
                              ? () => _go(1)
                              : null,
                        ),
                      ),
                    ],
                  ),
                ),
                BookRecommendStrip(book: _item.book),
              ],
            );
          }
          final file = _images[i];
          // 【v1.26.30】解码前先占住高度：`Image.file` + `fitWidth` 在首帧
          // 高度为 0，翻到下一页长图时 ListView 的 extent 突变，手指正在
          // 拖的那一下就被吃掉（和混排插图同一个毛病）。
          final aspect = _figureAspect[file.path];
          final w = MediaQuery.of(context).size.width;
          return InteractiveViewer(
            // 2.0 倍足够看清 14px 排版的小字，再大就是满屏马赛克
            maxScale: 2.0,
            minScale: 1.0,
            // 放大后手指横拖不该被 ListView 抢走，所以只在缩放态接管
            panEnabled: false,
            child: aspect != null && aspect > 0
                ? SizedBox(
                    width: w,
                    height: w / aspect,
                    child: Image.file(
                      file,
                      fit: BoxFit.contain,
                      // 站点排版底色是白的（bg_color_name=default），
                      // 夜间主题下也保持图片原样，不做反色——反色会毁掉字形。
                      gaplessPlayback: true,
                      errorBuilder: (_, e, _) => Padding(
                        padding: const EdgeInsets.all(20),
                        child: Text(
                          '第 ${i + 1} 页图片读取失败：$e',
                          style: TextStyle(
                            color: theme.fg.withValues(alpha: 0.7),
                          ),
                        ),
                      ),
                    ),
                  )
                : Image.file(
                    file,
                    fit: BoxFit.fitWidth,
                    width: double.infinity,
                    gaplessPlayback: true,
                    errorBuilder: (_, e, _) => Padding(
                      padding: const EdgeInsets.all(20),
                      child: Text(
                        '第 ${i + 1} 页图片读取失败：$e',
                        style: TextStyle(
                          color: theme.fg.withValues(alpha: 0.7),
                        ),
                      ),
                    ),
                  ),
          );
        },
      ),
    );
  }

  /// 阅读背景用哪一套配色。
  ///
  /// 「跟随外观」开着时，深色外观下自动切到夜间：用户选了纸白/牛皮，
  /// 但整个 App 已经是深色，正文还一片惨白就太刺眼。
  int _readerThemeIndex(ReaderSettings s) {
    var i = s.themeIndex;
    if (s.readerFollowDark && AppColors.isDark && i < 2) i = 2;
    return i % _themes.length;
  }

  // ---------- 上下滚动 ----------

  /// 现在是不是真的有声音在播（可能是在听书面板里点的播放，也可能是
  /// 从通知栏恢复的，`_listening` 未必为真）。
  bool get _speaking =>
      !_detach.detached && (_listening || tts.playing) && _activeSegment >= 0;

  /// 渲染一个正文段落。
  ///
  /// 朗读时按**句**拆成 TextSpan，把当前正在读的那一句反白高亮，
  /// 这样长段落也能精确跟随，而不是整段一起变色。
  /// 同时在段首画一条竖线，一眼看到「读到这儿了」。
  /// 排版签名：这几样一变，缓存里的段落 widget 就全得重做。
  ///
  /// `_underlines` 每次重建都是一个新 Set，所以直接取 identity 就够准
  /// （加了 / 删了一条划线都会换对象）。
  String _paraSigOf(ReaderSettings s) =>
      '${_readerThemeIndex(app.settings)}|${s.fontSize}|${s.lineHeight}|'
      '${s.marginX}|${identityHashCode(_underlines)}|'
      '${identityHashCode(_noted)}|$_speaking|'
      '${_segStarts.length}|${_lines.length}';

  /// 取一段的 widget：命中缓存直接返回**同一个实例**。
  ///
  /// 朗读中的段落要带上当前句下标：同一段里换句时 hot 一直是 true，
  /// 只按 hot 缓存会让高亮永远停在进段时的那一句。
  Widget _cachedPara(_RTheme theme, ReaderSettings s, int i, bool hot) {
    final key = hot ? _activeSegment + 2 : 0;
    final hit = _paraCache[i];
    if (hit != null && hit.$1 == key) return hit.$2;
    final w = Padding(
      key: _paraKeys.putIfAbsent(i, () => GlobalKey()),
      padding: EdgeInsets.only(bottom: s.fontSize * 0.62),
      child: _paragraph(theme, s, _lines[i], i),
    );
    _paraCache[i] = (key, w);
    return w;
  }

  /// 非朗读状态下直接输出一整段 Text，与改造前的排版完全一致。
  Widget _paragraph(
    _RTheme theme,
    ReaderSettings s,
    String line,
    int lineIndex,
  ) {
    final base = TextStyle(
      color: theme.fg,
      fontSize: s.fontSize,
      height: s.lineHeight,
      letterSpacing: 0.1,
    );
    final style = _withUnderline(base, theme, lineIndex);
    final text = Text.rich(
      TextSpan(
        children: [
          TextSpan(text: '\u3000\u3000', style: base),
          _bodySpan(theme, line, style, lineIndex),
        ],
      ),
    );
    return _longPressable(lineIndex, _speakMark(lineIndex, theme, text));
  }

  // 跟读定位和高亮共用当前段的切分结果。切换段落或正文时自动失效。
  String? _speechLine;
  List<(int, int)> _ranges = const [];

  List<(int, int)> _speechRanges(String text) {
    if (!identical(text, _speechLine)) {
      _ranges = speechRanges(text);
      _speechLine = text;
    }
    return _ranges;
  }

  /// 滚动与分页共用。朗读区间相对整段，跨页时只高亮与本页相交的字符。
  TextSpan _bodySpan(
    _RTheme theme,
    String text,
    TextStyle style,
    int line, {
    int from = 0,
  }) {
    if (_speaking &&
        line == _activeLine &&
        line < _segStarts.length &&
        line < _lines.length) {
      final ranges = _speechRanges(_lines[line]);
      final k = _activeSegment - _segStarts[line];
      if (k >= 0 && k < ranges.length) {
        final range = ranges[k];
        final start = (range.$1 - from).clamp(0, text.length);
        final end = (range.$2 - from).clamp(0, text.length);
        if (start < end) {
          final hot = style.copyWith(
            color: theme.bg,
            backgroundColor: theme.fg.withValues(alpha: 0.82),
          );
          return TextSpan(
            style: style,
            children: [
              if (start > 0) TextSpan(text: text.substring(0, start)),
              TextSpan(text: text.substring(start, end), style: hot),
              if (end < text.length) TextSpan(text: text.substring(end)),
            ],
          );
        }
      }
    }
    final links = _linkSpans(text, style);
    return links == null
        ? TextSpan(text: text, style: style)
        : TextSpan(children: links);
  }

  /// 正在朗读的段落在左侧画一条竖线（不影响正文宽度，避免整段抖动）
  Widget _speakMark(int lineIndex, _RTheme theme, Widget child) {
    if (lineIndex != _activeLine) return child;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned(
          left: -12,
          top: 3,
          bottom: 3,
          child: Container(
            width: 3,
            decoration: ShapeDecoration(
              color: AppColors.accent.withValues(alpha: 0.85),
              shape: Ios27Radii.shape(Ios27Radii.xs),
            ),
          ),
        ),
        child,
      ],
    );
  }

  /// 划线样式（写了想法的段落用强调色更粗的下划线）
  TextStyle _withUnderline(TextStyle base, _RTheme theme, int lineIndex) {
    if (!_underlines.contains(lineIndex)) return base;
    final noted = _noted.contains(lineIndex);
    return base.copyWith(
      decoration: TextDecoration.underline,
      decorationColor: (noted ? AppColors.accent : theme.fg).withValues(
        alpha: noted ? 0.85 : 0.55,
      ),
      decorationThickness: noted ? 1.8 : 1.4,
    );
  }

  /// 长按段落 → 在按下的位置弹出小按钮条。
  ///
  /// 以前是底部弹一整张面板：手指要跨半屏再回来看，段落上下文全丢了。
  /// 现在按钮就贴在段落旁边，点空白处即消失。
  Widget _longPressable(int lineIndex, Widget child) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPressStart: (d) => _showParaMenu(d.globalPosition, lineIndex),
      child: child,
    );
  }

  /// 段落旁的小按钮条（挂在 Overlay 上，不参与正文布局）
  OverlayEntry? _paraMenu;

  static const double _paraMenuW = 320;

  void _hideParaMenu() {
    _paraMenu?.remove();
    _paraMenu = null;
  }

  void _showParaMenu(Offset at, int lineIndex) {
    if (!mounted) return;
    if (lineIndex < 0 || lineIndex >= _lines.length) return;
    // 长按段落呼出菜单 = 重档（统一走 AppHaptics，不再直接调 HapticFeedback）。
    AppHaptics.longPress();
    _hideParaMenu();

    final marked = _underlines.contains(lineIndex);
    final text = _lines[lineIndex].trim();
    final overlay = Overlay.of(context, rootOverlay: true);
    final screen = MediaQuery.of(context).size;
    final h = MediaQuery.of(context).padding;
    // 优先放在按下的那一段下方；下面放不开就翻到上方
    final top = at.dy + 14 + 46 > screen.height - h.bottom
        ? (at.dy - 56).clamp(h.top + 8, screen.height - h.bottom - 52)
        : at.dy + 14;
    final left = (at.dx - _paraMenuW / 2).clamp(
      10.0,
      (screen.width - _paraMenuW - 10).clamp(10.0, screen.width),
    );

    final items = <({IconData icon, String label, VoidCallback tap})>[
      (
        icon: IosIcons.headphones_rounded,
        label: '本段听',
        tap: () {
          _hideParaMenu();
          _startFromParagraph(lineIndex);
        },
      ),
      (
        icon: IosIcons.format_underline_rounded,
        label: marked ? '取消划线' : '划线',
        tap: () {
          _hideParaMenu();
          _toggleUnderline(lineIndex);
        },
      ),
      (
        icon: IosIcons.edit_note_rounded,
        label: marked ? (_noted.contains(lineIndex) ? '改想法' : '写想法') : '划线写想法',
        tap: () {
          _hideParaMenu();
          _openUnderlineNote(lineIndex);
        },
      ),
      (
        icon: IosIcons.copy_rounded,
        label: '复制',
        tap: () async {
          _hideParaMenu();
          await Clipboard.setData(ClipboardData(text: text));
          if (mounted) _toast('已复制这一段');
        },
      ),
      (
        icon: IosIcons.cleaning_services_outlined,
        label: 'AI',
        tap: () {
          _hideParaMenu();
          _openParaAi(lineIndex);
        },
      ),
      (
        icon: IosIcons.volume_up_rounded,
        label: '分享音频',
        tap: () {
          _hideParaMenu();
          _shareParagraphAudio(lineIndex);
        },
      ),
    ];

    _paraMenu = OverlayEntry(
      builder: (_) => Stack(
        children: [
          // 点空白处关掉：用不透明命中，避免漏到底下的正文上
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _hideParaMenu,
              child: const SizedBox.expand(),
            ),
          ),
          Positioned(
            left: left,
            top: top,
            child: Material(
              color: AppColors.surface,
              elevation: 0,
              shadowColor: Colors.transparent,
              shape: Ios27Radii.shape(Ios27Radii.md),
              child: Container(
                width: _paraMenuW,
                padding: const EdgeInsets.symmetric(vertical: 2),
                decoration: ShapeDecoration(
                  shape: Ios27Radii.shape(Ios27Radii.md),
                ),
                child: Row(
                  children: [
                    for (final it in items)
                      Expanded(
                        child: InkWell(
                          customBorder: Ios27Radii.shape(Ios27Radii.md),
                          onTap: it.tap,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 9),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(it.icon, size: 19, color: AppColors.ink),
                                const SizedBox(height: 3),
                                Text(
                                  it.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.clip,
                                  style: TextStyle(
                                    fontSize: 10,
                                    height: 1.2,
                                    color: AppColors.inkSoft,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
    overlay.insert(_paraMenu!);
  }

  Future<void> _toggleUnderline(int lineIndex) async {
    if (lineIndex < 0 || lineIndex >= _lines.length) return;
    final text = _lines[lineIndex].trim();
    final now = await app.toggleUnderline(
      UnderlineMark(
        bookId: _item.book.id,
        bookName: _item.book.name,
        chapterIndex: _index,
        chapterName: _item.chapters.isEmpty ? '' : _item.chapters[_index].name,
        lineIndex: lineIndex,
        text: text,
        createdAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    if (!mounted) return;
    setState(_rebuildUnderlines);
    _toast(now ? '已划线，可在书签页查看' : '已取消划线');
  }

  /// 给这一段写想法（没划线会先划上，再弹输入面板）。
  ///
  /// 想法跟划线存在一起（UnderlineMark.note），书签页的「想法」页签里能集中看。
  Future<void> _openUnderlineNote(int lineIndex) async {
    if (lineIndex < 0 || lineIndex >= _lines.length) return;
    final text = _lines[lineIndex].trim();
    var mark = app.underlineAt(_item.book.id, _index, lineIndex);
    if (mark == null) {
      final m = UnderlineMark(
        bookId: _item.book.id,
        bookName: _item.book.name,
        chapterIndex: _index,
        chapterName: _item.chapters.isEmpty ? '' : _item.chapters[_index].name,
        lineIndex: lineIndex,
        text: text,
        createdAt: DateTime.now().millisecondsSinceEpoch,
      );
      final added = await app.toggleUnderline(m);
      if (!added || !mounted) return;
      setState(_rebuildUnderlines);
      mark = m;
    }
    if (!mounted) return;
    final target = mark;
    final ctrl = TextEditingController(text: target.note);
    final keep = '「@text@」'.replaceFirst('@text@', text);
    try {
      final act = await showSheet<String>(
        context,
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 10, 18, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('写想法', style: T.section),
              const SizedBox(height: 6),
              Text(
                keep,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: T.caption,
              ),
              const SizedBox(height: 4),
              TextField(
                controller: ctrl,
                autofocus: true,
                minLines: 2,
                maxLines: 5,
                textInputAction: TextInputAction.newline,
                style: TextStyle(
                  fontSize: 15,
                  height: 1.5,
                  color: AppColors.ink,
                ),
                decoration: InputDecoration(
                  hintText: '这一句让你想到了什么…',
                  hintStyle: TextStyle(fontSize: 15, color: AppColors.inkFaint),
                  border: InputBorder.none,
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  if (target.note.isNotEmpty) ...[
                    GhostButton(
                      label: '清除',
                      dense: true,
                      onTap: () => Navigator.pop(context, 'clear'),
                    ),
                    const SizedBox(width: 10),
                  ],
                  Expanded(
                    child: GhostButton(
                      label: '保存想法',
                      dense: true,
                      onTap: () => Navigator.pop(context, 'save'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
      if (act == null || !mounted) return;
      await app.setUnderlineNote(
        target,
        act == 'clear' ? '' : ctrl.text.trim(),
      );
      if (!mounted) return;
      setState(_rebuildUnderlines);
      _toast(act == 'clear' ? '已清除想法' : '想法已保存');
    } finally {
      ctrl.dispose();
    }
  }

  /// 把这一段合成成一个音频文件再分享出去。
  ///
  /// 用「文字转语音」那条独立通道，不影响正在播的听书进度。
  Future<void> _shareParagraphAudio(int lineIndex) async {
    if (lineIndex < 0 || lineIndex >= _lines.length) return;
    final text = _lines[lineIndex].trim();
    if (text.isEmpty) {
      _toast('这一段没有可朗读的文字');
      return;
    }
    // 音色要按来源取：在线音色名传给系统引擎（或反过来）会直接合成失败。
    final online = tts.source == SpeechSource.edge;
    final voice = online ? tts.edgeVoice : (tts.currentVoice ?? '');
    if (voice.isEmpty) {
      _toast('还没有可用的音色，请先在听书设置里选一个');
      return;
    }
    final progress = ValueNotifier<String>('准备合成…');
    var cancelled = false;
    BuildContext? dlgCtx;

    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) {
          dlgCtx = ctx;
          return PopScope(
            canPop: false,
            child: GlassAlertDialog(
              backgroundColor: AppColors.surface,
              title: Text('分享本段朗读音频', style: T.section),
              content: ValueListenableBuilder<String>(
                valueListenable: progress,
                builder: (_, v, _) => Text(v, style: T.caption),
              ),
              actions: [
                TextButton(
                  onPressed: () => cancelled = true,
                  child: const Text('取消'),
                ),
              ],
            ),
          );
        },
      ),
    );

    File? file;
    String? error;
    try {
      final r = await tts.generateSpeech(
        text,
        source: tts.source,
        voice: voice,
        rate: online ? tts.rate : 1.0,
        pitch: online ? tts.pitch : 1.0,
        onProgress: (done, total) {
          progress.value = '正在合成 $done/$total 句…';
        },
        cancelled: () => cancelled,
      );
      file = r.file;
    } catch (e) {
      error = '$e';
    }
    final c = dlgCtx;
    if (c != null && c.mounted) Navigator.of(c).pop();
    // 对话框退场动画期间 ValueListenableBuilder 还在读它，
    // 这里不能立刻 dispose（会抛 "used after being disposed"）；
    // ValueNotifier 没有计时器，交给 GC 回收即可。
    if (!mounted || cancelled) return;
    if (file == null) {
      _toast('合成失败：${error ?? '未知错误'}');
      return;
    }
    final name = _item.chapters.isEmpty ? '' : _item.chapters[_index].name;
    final ok = await Native.shareFile(
      file.path,
      subject: '${_item.book.name} · $name',
    );
    if (!ok && mounted) _toast('没有找到可以接收音频的应用');
  }

  Widget _paraAction(IconData icon, String label, VoidCallback onTap) {
    return Pressable(
      onTap: onTap,
      scale: 0.99,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 13),
        child: Row(
          children: [
            IosIcon(icon, size: 19, color: AppColors.inkSoft),
            const SizedBox(width: 12),
            Text(label, style: const TextStyle(fontSize: 14)),
          ],
        ),
      ),
    );
  }

  Widget _scrollContent(_RTheme theme, ReaderSettings s, Chapter chapter) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: _toggleBars,
      // 顶栏显示时整体下移，避免章标题被顶栏盖住
      child: AnimatedPadding(
        duration: Motion.base,
        curve: Motion.easeOut,
        padding: EdgeInsets.only(top: _bars ? 48 : 0),
        child: LayoutBuilder(
          builder: (context, box) {
            // 平板横屏把正文拉到 1000+ 宽时，一行 60 多个汉字，眼睛从行尾
            // 折回行首找不到起点。这里给文本列一个上限（见
            // [Layout.readingMaxWidth]），多出来的宽度两边摊平。
            // 手机 / 竖屏可用宽度达不到上限，`side` 为 0，与原样一致。
            final side = Layout.readingExtraInset(
              available: box.maxWidth,
              marginX: s.marginX,
            );
            // 排版签名变了就整份段落缓存作废（换章 / 换字号 / 划线增删 /
            // 开始朗读……），否则沿用上一帧的 widget 实例。
            final sig = _paraSigOf(s);
            if (sig != _paraSig) {
              _paraSig = sig;
              _paraCache.clear();
              _disposeLineTaps();
            }
            final hotLine = _activeLine;
            // 改字号 / 行距 / 边距后回到同一段（滚动模式没有页号，按段落锚点找回）
            if (_pendingAnchorLine >= 0) _restoreScrollAnchor();
            final hasTitle = _chapterTitle.isNotEmpty;
            final lineCount = _lines.length;
            final footerIndex = (hasTitle ? 1 : 0) + lineCount;
            // 【懒构建】原来 ListView(children:) 会把整章所有段落 widget 一次性
            // 构造出来（几千段的导入章一打开就卡一下）；ListView.builder 只在
            // 段落滚进视口时才调用 _cachedPara，长章节打开和滚动的前期开销都
            // 降到 O(可见段数)。段落缓存与 GlobalKey 仍按行号复用，行为不变。
            // 上下滚到边界就停住：关掉 Android 拉伸/回弹 overscroll，
            // 避免手指在极限位置松手时整页弹回造成卡顿；跟页滚动不受影响。
            return ScrollConfiguration(
              behavior: ScrollConfiguration.of(context).copyWith(
                overscroll: false,
                physics: const ClampingScrollPhysics(),
              ),
              child: ListView.builder(
                controller: _scroll,
                physics: const ClampingScrollPhysics(),
                padding: EdgeInsets.fromLTRB(
                  s.marginX + side,
                  MediaQuery.of(context).padding.top + 34,
                  s.marginX + side,
                  // 滚动模式下正文会从胶囊底下滑过（本来就挡不住），但章节末尾
                  // 要留够空白，让最后一段能滚到胶囊上方来看
                  104,
                ),
                itemCount: footerIndex + 1,
                itemBuilder: (context, index) {
                  // 正文首行本身就是这一章的标题时，_chapterTitle 为空串，
                  // 不再顶上再画一遍（否则连续两行一模一样的章名）
                  if (hasTitle && index == 0) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          _chapterTitle,
                          style: TextStyle(
                            color: theme.fg,
                            fontSize: s.fontSize + 3,
                            fontWeight: FontWeight.w600,
                            height: 1.4,
                            letterSpacing: -0.2,
                          ),
                        ),
                        const SizedBox(height: 20),
                      ],
                    );
                  }
                  final i = index - (hasTitle ? 1 : 0);
                  if (i < lineCount) {
                    if (isImageLine(_lines[i])) {
                      return _chapterFigure(theme, s, _lines[i]);
                    }
                    return _cachedPara(theme, s, i, i == hotLine);
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: _chapterNav(
                              theme,
                              '上一章',
                              IosIcons.chevron_left_rounded,
                              _index > 0 ? () => _go(-1) : null,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: _chapterNav(
                              theme,
                              '下一章',
                              IosIcons.chevron_right_rounded,
                              _index < _item.chapters.length - 1
                                  ? () => _go(1)
                                  : null,
                            ),
                          ),
                        ],
                      ),
                      BookRecommendStrip(book: _item.book),
                    ],
                  );
                },
              ),
            );
          },
        ),
      ),
    );
  }

  // ---------- 左右翻页 ----------

  /// 按可视区域切页；同一组参数下不重复计算
  List<PageSlice> _buildPages(Size size, TextStyle style) {
    // 分页必须和渲染用同一个 textScaler（系统字体放大时字号会变，
    // 否则每页末尾会溢出几行，表现为「最后一行被切掉半截」）
    final scaler = MediaQuery.textScalerOf(context);
    final title = _chapterTitle;
    final titleH = _titleBlockHeight(style, scaler, title, size.width);
    final key =
        '$_index|$_contentRev|${size.width.toStringAsFixed(1)}'
        '|${size.height.toStringAsFixed(1)}|${style.fontSize}'
        '|${style.height}|${style.fontFamily}'
        '|${scaler.scale(10).toStringAsFixed(2)}'
        '|${titleH.toStringAsFixed(1)}|${title.length}';
    if (key == _pagesKey) return _pages;
    final text = _lines.map((l) => '\u3000\u3000$l').join('\n');
    final slices = paginateSlices(
      text: text,
      style: style,
      size: size,
      textScaler: scaler,
      // 第一页顶部留给章名；后面每页仍按满高收行，不会整体短一截
      firstPageInset: titleH,
    );
    _pages = slices;
    _pageStarts = [for (final s in slices) s.start];
    // 每段起点 = 2 字缩进 + 段长 + 1 个换行，和 join 的规则一致
    _lineStarts = List<int>.filled(_lines.length, 0);
    var off = 0;
    for (var i = 0; i < _lines.length; i++) {
      _lineStarts[i] = off;
      off += 2 + _lines[i].length + 1;
    }
    _pagesKey = key;
    return _pages;
  }

  /// 本章的章名（目录缺失时退回「第 N 章」），标题块要不要画也看它
  static String _chapterTitleFor(List<Chapter> chapters, int index) {
    if (index < 0 || index >= chapters.length) return '';
    return chapters[index].name.trim();
  }

  /// 要单独渲染的章名；**正文首行已经是同一行时不重复渲染**。
  ///
  /// 很多书源把「第X章 标题」也写进正文首行（本地 TXT 导入、部分盗版源）。
  /// 以前只有正文，重复也看不出来；现在标题单独成一节，不去重就是连续
  /// 两行一模一样的章名。判据与听书（[withSpokenTitle] 用的 [spokenKey]）
  /// 完全一致，所以不会出现「听书念一遍、界面显示两遍」。
  ///
  /// 返回空串 = 不画标题块，分页的 firstPageInset 也随之归零。
  String get _chapterTitle {
    final raw = _chapterTitleFor(_item.chapters, _index);
    if (raw.isEmpty) return '';
    // 判据与听书共用（firstLineIsTitle → spokenKey），不会一边念一边重
    return firstLineIsTitle(_lines, raw) ? '' : raw;
  }

  /// 标题块占掉的高度：标题（可能折行）+ 与正文的间距。
  ///
  /// 用真 TextPainter 量，而不是拿字号乘一个系数——章名常常很长
  /// （「第一百二十三章 那一夜他没说完的话」），折成两行时量错会让
  /// 第一页溢出或留一大块白。
  double _titleBlockHeight(
    TextStyle style,
    TextScaler scaler,
    String title,
    double width,
  ) {
    if (title.isEmpty) return 0;
    // 键里必须带 textScaler：系统字体放大时同一段文字的折行数会变。
    final key =
        '${width.toStringAsFixed(1)}|${style.fontSize}|${style.height}'
        '|${style.fontFamily}|${scaler.scale(10).toStringAsFixed(2)}|$title';
    if (key == _titleHKey) return _titleHCache;
    final tp = TextPainter(
      text: TextSpan(text: title, style: _titleStyle(style)),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
      maxLines: 3,
      ellipsis: '…',
    )..layout(maxWidth: width > 0 ? width : 320);
    final h = tp.height + _titleGap;
    tp.dispose();
    _titleHKey = key;
    _titleHCache = h;
    return h;
  }

  /// 章名样式：比正文大半档、加重，和滚动模式保持一致
  TextStyle _titleStyle(TextStyle body) => TextStyle(
    color: body.color,
    fontSize: (body.fontSize ?? 16.0) + 3,
    height: 1.4,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.2,
  );

  static const double _titleGap = 20;

  /// 分页切片和段落起点使用同一份 UTF-16 原文。二分定位首段后只走本页，
  /// 相同段落、跨页续行和双页右半边都不需要用文字猜下标。
  Widget _pagedText(_RTheme theme, PageSlice page, TextStyle style) {
    final text = page.text;
    final marking = _speaking && _activeLine >= 0;
    if (_lineStarts.isEmpty ||
        (_underlines.isEmpty && !marking && !containsUrl(text))) {
      return Text(text, style: style);
    }
    final spans = <TextSpan>[];
    final limit = page.start + text.length;
    var line = firstLineAtOffset(_lineStarts, page.start);
    var pos = page.start;
    while (pos < limit) {
      final start = _lineStarts[line];
      final next = line + 1 < _lineStarts.length
          ? _lineStarts[line + 1]
          : limit + 1;
      final end = (next - 1).clamp(pos, limit);
      final body = (start + 2).clamp(pos, end);
      if (pos < body) {
        spans.add(
          TextSpan(
            text: text.substring(pos - page.start, body - page.start),
            style: style,
          ),
        );
      }
      if (body < end) {
        spans.add(
          _bodySpan(
            theme,
            text.substring(body - page.start, end - page.start),
            _withUnderline(style, theme, line),
            line,
            from: body - start - 2,
          ),
        );
      }
      if (end == limit) break;
      spans.add(TextSpan(text: '\n', style: style));
      pos = next;
      line++;
    }
    return Text.rich(TextSpan(children: spans));
  }

  /// 分页模式下长按：用和渲染时一样的参数重排一次，算出按到了哪一段
  void _onPagedLongPress(
    PageSlice page,
    TextStyle style,
    Size size,
    Offset local,
    Offset global,
  ) {
    if (_lineStarts.isEmpty) return;
    final tp = TextPainter(
      text: TextSpan(text: page.text, style: style),
      textDirection: TextDirection.ltr,
      // 和正文渲染用同一个缩放，否则系统字体放大后长按会选错段
      textScaler: MediaQuery.textScalerOf(context),
    )..layout(maxWidth: size.width);
    final offset = tp.getPositionForOffset(local).offset;
    tp.dispose();
    final hit = firstLineAtOffset(_lineStarts, page.start + offset);
    if (hit < _lines.length) _showParaMenu(global, hit);
  }

  Widget _pagedContent(_RTheme theme, ReaderSettings s, Chapter chapter) {
    final pad = MediaQuery.of(context).padding;
    final style = TextStyle(
      color: theme.fg,
      fontSize: s.fontSize,
      height: s.lineHeight,
      letterSpacing: 0.1,
    );
    final top = pad.top + 30;
    // 正文底部只留页脚一行的高度：不再叠加系统安全区，也不再为订阅胶囊
    // 预留 76dp。留白会直接把正文区压矮，长段落被切走、最后一行画不出来，
    // 用户看到就是「字不显示」。现在正文一路排到页脚线上，页脚贴着它。
    final bottom = 22.0;
    final dual = _useTwoPage(s);

    return LayoutBuilder(
      builder: (context, box) {
        // 双页时每页只排半屏，左右各自留边；单页沿用平板的
        // 定宽居中，横屏一行不会排到 60+ 个汉字。
        final pageWidth = dual ? box.maxWidth / 2 : box.maxWidth;
        final side = dual
            ? 0.0
            : Layout.readingExtraInset(
                available: box.maxWidth,
                marginX: s.marginX,
              );
        // 手机摊开双页（用户手动开的）时，左右各半屏还要各留 marginX 就太窄了，
        // 内侧留白收一点；平板一直是双页，那边照旧，不动。
        final double halfMargin = dual
            ? (Layout.isTablet(context)
                  ? s.marginX
                  : (s.marginX * .55).clamp(10.0, s.marginX).toDouble())
            : s.marginX + side;
        final size = Size(
          pageWidth - (dual ? halfMargin : s.marginX + side) * 2,
          box.maxHeight - top - bottom,
        );
        final pages = _buildPages(size, style);
        final hasPrev = _index > 0;
        final hasNext = _index < _item.chapters.length - 1;
        final offset = hasPrev ? 1 : 0;
        _pageOffset = offset;
        // 双页时 _pageIndex 始终指向「摊开后的左页」：0、2、4…
        final step = dual ? 2 : 1;
        final viewCount = dual ? (pages.length + 1) ~/ 2 : pages.length;

        // 从上一章跳过来时定位到最后一页
        if (_pendingLast) {
          _pageIndex = dual ? ((pages.length - 1) ~/ 2) * 2 : pages.length - 1;
          _pendingLast = false;
        }
        if (dual) _pageIndex = (_pageIndex ~/ 2) * 2;
        if (_pageIndex >= pages.length) {
          _pageIndex = dual ? ((pages.length - 1) ~/ 2) * 2 : pages.length - 1;
        }
        if (_pageIndex < 0) _pageIndex = 0;

        final total = viewCount + offset + (hasNext ? 1 : 0);
        // 改字号 / 行距 / 边距后回到同一句话（锚点由 `_rememberRelayoutAnchor`
        // 在改设置前记下）。必须在 _ensureController 之前算好，控制器重建时
        // initialPage 就已经是新页号，不会先闪一下旧页。
        if (_pendingAnchor >= 0) _restoreRelayoutAnchor(pages.length);
        _ensureController(
          offset + (dual ? _pageIndex ~/ 2 : _pageIndex),
          total,
        );

        // 页索引 → 具体页面（章节边界用「上一章 / 下一章」占位页）
        final edgeLabel = dual
            ? _spreadPageLabel(_pageIndex, pages.length)
            : '${_pageIndex + 1}/${pages.length}';

        Widget edge(int i) => _edgePage(
          theme,
          chapter,
          i < offset,
          footerLeft: chapter.name,
          footerRight: edgeLabel,
        );

        // i 是含前后章占位的视图序号，p 是本章的实际页号。
        // 卷曲模式独立抓左右页，普通模式直接把同样的两页排进一行。
        Widget paper(int i, {bool right = false, bool curl = false}) {
          final left = (i - offset) * step;
          final p = left + (right ? 1 : 0);
          if (p >= pages.length) return const SizedBox.expand();
          final margin = dual && curl ? s.marginX : halfMargin;
          final showNumber = !dual || right || left + 1 == pages.length;
          return _pageCard(
            theme,
            pages[p],
            style,
            _pageMode,
            i,
            EdgeInsets.fromLTRB(margin, top, margin, bottom),
            size,
            title: p == 0 ? _chapterTitle : '',
            footerLeft: right ? '' : chapter.name,
            footerRight: !showNumber
                ? ''
                : dual
                ? _spreadPageLabel(left, pages.length)
                : '${p + 1}/${pages.length}',
          );
        }

        Widget buildPage(BuildContext ctx, int i) {
          if (i < offset || i >= offset + viewCount) return edge(i);
          if (!dual) return paper(i);
          return ColoredBox(
            color: theme.bg,
            child: Row(
              children: [
                Expanded(child: paper(i)),
                Expanded(child: paper(i, right: true)),
              ],
            ),
          );
        }

        Widget buildCurlPage(BuildContext ctx, int i, bool rightHalf) {
          if (i < offset || i >= offset + viewCount) {
            return ColoredBox(
              color: theme.bg,
              child: SizedBox.expand(child: edge(i)),
            );
          }
          final right = dual && rightHalf;
          if (right && (i - offset) * 2 + 1 >= pages.length) {
            return ColoredBox(color: theme.bg, child: const SizedBox.expand());
          }
          return paper(i, right: right, curl: true);
        }

        void onPageChanged(int i) {
          if (i < offset) {
            _go(-1, toLast: true);
            return;
          }
          if (i >= offset + viewCount) {
            _go(1);
            return;
          }
          final spread = i - offset;
          // 翻页模式也做「临近章末」预取：停在最后一页（双页时最后一屏）时
          // 把下一章捞进缓存，用户再翻一下就是本地读。这里只预取、不预显示。
          if (!dual ? spread >= viewCount - 1 : spread >= viewCount - 2) {
            _prefetchNextOnEdge();
          }
          setState(
            () => _pageIndex = (spread * step).clamp(0, pages.length - 1),
          );
          _persistNow(notify: false);
          // 用户手动翻回正在朗读的那一页：立即恢复高亮与跟页，不用再点「原进度」
          _maybeReattachToSpeech();
        }

        // 卷曲模式会把当前/前后页抓成贴图缓存；朗读高亮、划线、主题或
        // 排版一变就必须换版本号，让 BookCurlView 丢掉旧贴图按新内容重抓。
        final curlContentRevision = [
          _pagesKey,
          _contentRev,
          theme.bg.toARGB32(),
          theme.fg.toARGB32(),
          identityHashCode(_underlines),
          identityHashCode(_noted),
          _activeSegment,
          _activeLine,
          _speaking,
          _chapterTitle,
          chapter.name,
          offset,
          pages.length,
          s.marginX,
          s.fontSize,
          s.lineHeight,
          _bars ? 1 : 0,
          _battery == null
              ? '-'
              : '${_battery!.level}:${_battery!.charging ? 1 : 0}',
        ].join('|');

        return GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTapUp: (d) {
            final x = d.localPosition.dx;
            final w = box.maxWidth;
            if (x < w * 0.3) {
              _turn(-1);
            } else if (x > w * 0.7) {
              _turn(1);
            } else {
              _toggleBars();
            }
          },
          child: Stack(
            children: [
              Positioned.fill(
                // pageMode 4 = 书本翻页（原版 harism/android_page_curl 卷曲：
                // 手机单页用右页那套，平板双页摊开成书）；其余仍用 PageView。
                child: _pageMode == kPageModeBook
                    ? BookCurlView(
                        pageCount: total,
                        index: offset + (dual ? _pageIndex ~/ 2 : _pageIndex),
                        dual: dual,
                        paperColor: theme.bg,
                        pageBuilder: buildCurlPage,
                        controller: _bookCurlCtrl,
                        contentRevision: curlContentRevision,
                        // 只有用户翻页才走这里；换章仍然交给 onPageChanged。
                        onIndexChanged: (i) {
                          _markDetached();
                          onPageChanged(i);
                        },
                      )
                    : PageView.builder(
                        controller: _pageCtrl,
                        physics: _pageMode == 3
                            ? const NeverScrollableScrollPhysics()
                            : const PageScrollPhysics(),
                        itemCount: total,
                        onPageChanged: onPageChanged,
                        itemBuilder: buildPage,
                      ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// 平板 / 折叠屏默认摊开双页，手机默认单页；上下滚动模式始终单页。
  /// 用户在排版面板里选过「单页 / 双页」就按用户的选择来（手机也能摊开）。
  bool _useTwoPage(ReaderSettings s) {
    return readerTwoPageEnabled(
      tablet: Layout.isTablet(context),
      pageMode: _pageMode,
      twoPage: s.twoPage,
    );
  }

  static String _spreadPageLabel(int leftIndex, int total) {
    final start = leftIndex + 1;
    final end = leftIndex + 2 <= total ? leftIndex + 2 : total;
    return end > start ? '$start-$end/$total' : '$start/$total';
  }

  /// 覆盖模式：当前页向左滑走，下一页原地不动
  Widget _pageFooter(_RTheme theme, String left, String right) {
    final muted = theme.fg.withValues(alpha: 0.38);
    final battery = _battery;
    final showBattery = !_bars && right.isNotEmpty && battery != null;
    return Row(
      children: [
        Expanded(
          child: Text(
            left,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 11.5, color: muted),
          ),
        ),
        if (right.isNotEmpty) ...[
          if (showBattery) ...[
            _ReaderBatteryBadge(level: battery.level, color: muted),
            const SizedBox(width: 8),
          ],
          Text(
            right,
            style: TextStyle(fontSize: 11.5, color: muted),
          ),
        ],
      ],
    );
  }

  Widget _pageCard(
    _RTheme theme,
    PageSlice page,
    TextStyle style,
    int mode,
    int index,
    EdgeInsets padding,
    Size pageSize, {
    String title = '',
    String footerLeft = '',
    String footerRight = '',
  }) {
    // 标题块放在 GestureDetector **外面**：长按的 localPosition 必须相对正文
    // 顶部，否则第一章整章都会选错段。高度已在分页时按 firstPageInset 扣过。
    final hasFooter = footerLeft.isNotEmpty || footerRight.isNotEmpty;
    final body = Stack(
      children: [
        Padding(
          padding: padding,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (title.isNotEmpty) ...[
                Text(
                  title,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: _titleStyle(style),
                ),
                const SizedBox(height: _titleGap),
              ],
              Expanded(
                child: Align(
                  alignment: Alignment.topLeft,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onLongPressStart: (d) => _onPagedLongPress(
                      page,
                      style,
                      pageSize,
                      d.localPosition,
                      d.globalPosition,
                    ),
                    child: _pagedText(theme, page, style),
                  ),
                ),
              ),
            ],
          ),
        ),
        // 页脚画在纸页里，跟随页面一起翻/卷曲，不再做屏幕上的悬浮层。
        if (hasFooter)
          Positioned(
            left: padding.left,
            right: padding.right,
            bottom: 5,
            child: IgnorePointer(
              child: _pageFooter(theme, footerLeft, footerRight),
            ),
          ),
      ],
    );
    // 书本翻页：卷曲把当前页掀起来，掀起侧露出下面的页。所以当前页必须自带
    // 不透明底 —— 少了这层 ColoredBox，下一页的字会从当前页的空白处直接透上来
    // （用户报的「翻页过程中下一页内容提前浮现在上一页之上」）。抓图（toImage）
    // 也要求这一层不透明，否则纸背会透。
    if (mode == kPageModeBook) {
      return ColoredBox(
        color: theme.bg,
        child: SizedBox.expand(child: body),
      );
    }
    if (mode != 2) return body;

    return AnimatedBuilder(
      animation: _pageCtrl ?? kAlwaysCompleteAnimation,
      builder: (context, child) {
        final p = (_pageCtrl?.hasClients ?? false)
            ? (_pageCtrl!.page ?? _pageIndex.toDouble())
            : _pageIndex.toDouble();
        final d = index - p;
        // 只让「已经翻过去」的页移动，后面待进入的页保持原位
        final dx = d >= 0 ? 0.0 : d * MediaQuery.of(context).size.width;
        return Transform.translate(offset: Offset(dx, 0), child: child);
      },
      child: ColoredBox(
        color: theme.bg,
        child: SizedBox.expand(child: body),
      ),
    );
  }

  Widget _edgePage(
    _RTheme t,
    Chapter chapter,
    bool prev, {
    String footerLeft = '',
    String footerRight = '',
  }) {
    final target = prev
        ? (_index > 0 ? _item.chapters[_index - 1] : null)
        : (_index < _item.chapters.length - 1
              ? _item.chapters[_index + 1]
              : null);
    final edge = Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              prev
                  ? IosIcons.chevron_left_rounded
                  : IosIcons.chevron_right_rounded,
              size: 26,
              color: t.fg.withValues(alpha: 0.4),
            ),
            const SizedBox(height: 8),
            Text(
              target?.name ?? (prev ? '已经是第一章' : '已经是最后一章'),
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 14,
                height: 1.5,
                color: t.fg.withValues(alpha: 0.6),
              ),
            ),
          ],
        ),
      ),
    );
    if (footerLeft.isEmpty && footerRight.isEmpty) return edge;
    return Stack(
      children: [
        Positioned.fill(child: edge),
        Positioned(
          left: 20,
          right: 20,
          bottom: 5,
          child: IgnorePointer(child: _pageFooter(t, footerLeft, footerRight)),
        ),
      ],
    );
  }

  void _ensureController(int initialPage, int total) {
    final key = '$_pagesKey|$total|${_pendingControllerReset ? 1 : 0}';
    if (_pageCtrl != null && _ctrlKey == key) return;
    final old = _pageCtrl;
    _pageCtrl = PageController(initialPage: initialPage.clamp(0, total - 1));
    _ctrlKey = key;
    if (old != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
  }

  void _turn(int dir) {
    // 手动翻页后把自动阅读的计时重新起算，免得刚翻完又被自动翻走
    if (_autoSec > 0) _armAuto();
    // 点击左右三分之一翻页同样是「手动翻页」，要脱离跟页
    _markDetached();
    // 书本翻页：点击翻页也交给子组件，手感与拖动保持一致
    if (_pageMode == kPageModeBook) {
      _bookCurlCtrl.turn(dir);
      return;
    }
    final dual = _useTwoPage(app.settings);
    final step = dual ? 2 : 1;
    if (dir > 0) {
      if (_pageIndex + step >= _pages.length) {
        _go(1);
        return;
      }
      _gotoPage(_pageIndex + step);
    } else {
      if (_pageIndex <= 0) {
        _go(-1, toLast: true);
        return;
      }
      _gotoPage(_pageIndex - step);
    }
  }

  void _gotoPage(int p) {
    if (_pages.isEmpty) return;
    final dual = _useTwoPage(app.settings);
    var targetPage = p;
    if (dual) targetPage = (targetPage ~/ 2) * 2;
    targetPage = targetPage.clamp(0, _pages.length - 1);
    // 书本翻页没有 PageController 挂在树上，直接改索引即可
    if (_pageMode == kPageModeBook) {
      setState(() => _pageIndex = targetPage);
      _persistNow(notify: false);
      return;
    }
    final c = _pageCtrl;
    if (c == null) return;
    final target = _pageOffset + (dual ? targetPage ~/ 2 : targetPage);
    if (_pageMode == 3) {
      c.jumpToPage(target);
    } else {
      c.animateToPage(
        target,
        duration: const Duration(milliseconds: 260),
        curve: Motion.easeOut,
      );
    }
  }

  Widget _chapterNav(
    _RTheme t,
    String label,
    IconData icon,
    VoidCallback? onTap,
  ) {
    final disabled = onTap == null;
    return Pressable(
      onTap: onTap,
      child: Container(
        height: 44,
        alignment: Alignment.center,
        decoration: ShapeDecoration(shape: Ios27Radii.shape(Ios27Radii.md)),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IosIcon(
              icon,
              size: 17,
              color: t.fg.withValues(alpha: disabled ? 0.25 : 0.8),
            ),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 13.5,
                color: t.fg.withValues(alpha: disabled ? 0.25 : 0.8),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _topBar(_RTheme theme) {
    final top = MediaQuery.of(context).padding.top;
    // 【v1.26.5】顶栏不再铺实心纸张色：状态栏区域要「在模糊的基础上加文字」。
    // 这里把系统安全区 + 48dp 工具条合成一条渐进模糊带，正文从底下滚过去时
    // 被糊掉；文字/图标用 theme.fg 叠在模糊上 —— 亮页浅雾 + 深字、暗页深雾
    // + 浅字，与系统状态栏图标（`SystemBars.barFor`）取同一套明暗。
    //
    // 高度必须把 `PageChrome.frostSupport` 那 34dp 渐隐区一起算进来，否则
    // 模糊在工具条下沿被硬切一刀，露出「糊→清晰」的接缝。多出来的 34dp 只
    // 有 alpha 趋零的雾，且整条带是 IgnorePointer，不吃点击。
    const barH = 48.0;
    final h = top + barH + PageChrome.frostSupport;
    return AnimatedPositioned(
      duration: Motion.base,
      curve: Motion.easeOut,
      top: _bars ? 0 : -h - 4,
      left: 0,
      right: 0,
      height: h,
      onEnd: () {
        // 顶栏已完全滑出屏幕：这时才彻底停掉模糊层，沉浸阅读/滚动不再白耗 GPU。
        if (!_bars && _topBlurOn && mounted) {
          setState(() => _topBlurOn = false);
        }
      },
      child: Stack(
        children: [
          // 模糊带铺满整条（含状态栏与底部渐隐区），不拦截手势。
          Positioned.fill(
            child: IgnorePointer(
              child: ProgressiveBlurBand(
                height: h,
                sigma: PageChrome.frostRadius,
                // 顶栏可见或还在收起动画中才启用；完全离屏后不再保留 BackdropFilter。
                enabled: _bars || _topBlurOn,
              ),
            ),
          ),
          Padding(
            padding: EdgeInsets.only(top: top),
            child: SizedBox(
              height: barH,
              child: Row(
                children: [
                  const SizedBox(width: 2),
                  NavBack(color: theme.fg, glass: false),
                  Expanded(
                    child: Text(
                      _item.book.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w500,
                        color: theme.fg,
                      ),
                    ),
                  ),
                  Pressable(
                    onTap: () {
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => DetailPage(book: _item.book),
                        ),
                      );
                    },
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: Icon(
                        IosIcons.menu_book_outlined,
                        size: 19,
                        color: theme.fg,
                      ),
                    ),
                  ),
                  Pressable(
                    onTap: _shareCurrent,
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: Icon(
                        IosIcons.ios_share_rounded,
                        size: 19,
                        color: theme.fg,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 脱离跟页后的「原进度 / 从本页听」胶囊。
  ///
  /// 边听边读中用户手动翻页：播放继续，正文不再被自动抢回朗读位置，
  /// 底部浮出这个胶囊让用户决定「跳回去」还是「从这儿开始听」。
  /// 脱离跟页后的「原进度 / 从本页听」胶囊。
  ///
  /// 边听边读中用户手动翻页：播放继续，正文不再被自动抢回朗读位置，
  /// 底部浮出这个胶囊让用户决定「跳回去」还是「从这儿开始听」。
  ///
  /// 位置固定在正文下方那条**永久留白**里（见 [_pagedContent] 的 bottom inset），
  /// 所以无论字号怎么调、翻到第几页，胶囊都不会压住正文。
  Widget _detachBar() {
    // 只在「听本书」时显示。用户认定的「关闭听书」= **手动暂停朗读 且
    // 关掉听书面板**，两个条件同时成立才收起胶囊（避免浮在正文上挡字）。
    //
    // 反过来说这些情况都要继续显示：
    //   · 关掉面板但后台还在播（边听边读，靠这个胶囊跳回朗读句）；
    //   · 在面板里暂停一下、面板还开着（马上会继续）。
    final closed = ListenDetach.closedForReading(
      playing: tts.playing,
      building: tts.building,
      sheetOpen: _listenSheetOpen,
    );
    final show = _detach.shouldShow(_speechSessionAlive) && !closed;
    final pad = MediaQuery.of(context).padding;
    return AnimatedPositioned(
      duration: Motion.base,
      curve: Motion.easeOut,
      // 始终沉在底部，不随底栏弹出上移。
      bottom: show ? pad.bottom + 24 : -90,
      left: 0,
      right: 0,
      child: AnimatedOpacity(
        duration: Motion.base,
        opacity: show ? 1 : 0,
        child: IgnorePointer(
          ignoring: !show,
          child: Center(child: _detachPill()),
        ),
      ),
    );
  }

  Widget _detachPill() {
    const h = 40.0;
    // 实色胶囊，跟书架分类条（IosPill）同一套语言：纯填充 + 0.5 细边，
    // 不再套 IosGlass —— 正文上面浮一层模糊玻璃既抢眼又拖帧。
    return Container(
      height: h,
      decoration: ShapeDecoration(
        color: AppColors.surface,
        shape: StadiumBorder(
          side: BorderSide(
            color: AppColors.line.withValues(alpha: 0.55),
            width: 0.5,
          ),
        ),
        shadows: Ios27Shadow.forSurface(AppColors.isDark),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _detachAction(
            icon: IosIcons.undo_rounded,
            label: '原进度',
            onTap: _backToSpeechProgress,
          ),
          Container(width: 0.5, height: 17, color: AppColors.line),
          _detachAction(
            icon: IosIcons.headphones_rounded,
            label: '从本页听',
            onTap: () => unawaited(_listenFromCurrentPage()),
          ),
        ],
      ),
    );
  }

  Widget _detachAction({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return Pressable(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IosIcon(icon, size: 16, color: AppColors.inkSoft),
            const SizedBox(width: 6),
            Text(
              label,
              style: Ios27Type.label.copyWith(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: AppColors.inkSoft,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _bottomBar(_RTheme theme) {
    return AnimatedPositioned(
      duration: Motion.base,
      curve: Motion.easeOut,
      bottom: _bars ? 0 : -140,
      left: 0,
      right: 0,
      child: Container(
        color: theme.bg,
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(context).padding.bottom + 8,
          top: 8,
        ),
        child: Row(
          children: [
            _barItem(
              theme,
              IosIcons.format_list_bulleted_rounded,
              '目录',
              _openToc,
            ),
            _barItem(
              theme,
              _listening
                  ? IosIcons.graphic_eq_rounded
                  : IosIcons.headphones_rounded,
              '听书',
              _openListen,
            ),
            _barItem(theme, IosIcons.text_fields_rounded, '排版', _openStyle),
            _barItem(
              theme,
              _autoSec > 0 ? IosIcons.pause_rounded : IosIcons.timer_outlined,
              _autoSec > 0 ? '自动${_autoSec}s' : '自动',
              _openAuto,
            ),
            _barItem(
              theme,
              IosIcons.bookmark_border_rounded,
              '书签',
              _addBookmark,
            ),
            _barItem(theme, IosIcons.ios_share_rounded, '分享', _shareCurrent),
            _barItem(
              theme,
              IosIcons.cleaning_services_outlined,
              'AI',
              _openChapterAi,
            ),
          ],
        ),
      ),
    );
  }

  Widget _barItem(_RTheme t, IconData icon, String label, VoidCallback onTap) {
    return Expanded(
      child: Pressable(
        onTap: onTap,
        scale: 0.94,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            children: [
              IosIcon(icon, size: 21, color: t.fg.withValues(alpha: 0.82)),
              const SizedBox(height: 5),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  color: t.fg.withValues(alpha: 0.62),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ---------- 目录 ----------

  // ---------------- 听书 ----------------

  /// 标题是否被作为朗读首段插入（正文首行本身已是标题时为 false）。
  bool _titlePrefixed = false;

  List<String> _speechSegments() {
    final out = <String>[];
    for (final line in _lines) {
      if (isImageLine(line)) continue;
      out.addAll(splitForSpeech(line));
    }
    final withTitle = withSpokenTitle(out, _item.chapters[_index].name);
    _titlePrefixed = withTitle.length != out.length;
    return withTitle;
  }

  /// 把某一章的正文切成适合朗读的句子，**不依赖界面状态**。
  ///
  /// 供后台服务在界面已经销毁时取下一章用：只用全局的 [app] / [sources]。
  /// 取内容失败会抛出去——调用方要区分「没有下一章了」和「取内容失败」。
  Future<List<String>> _segmentsOf(int index) async {
    if (index < 0 || index >= _item.chapters.length) {
      throw RangeError('章节越界：$index');
    }
    final lines = await loadChapterLines(_item, index);
    return chapterSpeechSegments(
      lines,
      title: index < _item.chapters.length ? _item.chapters[index].name : '',
    );
  }

  /// 朗读用的封面地址（交给系统播放器当 `artUri`）。
  ///
  /// 【v1.30.5】优先交**本地已缓存的那份文件**（`file://…`）。
  /// 以前直接把 `book.coverUrl`（http 地址）传下去，audio_service 会在系统
  /// 侧再请求一次 —— 盗版站的封面基本都开防盗链，换 UA/无 Referer 就是
  /// 403，拿回来的是错误页，于是通知栏 / 锁屏永远显示默认应用图标。
  /// 本地文件既绕开防盗链，也省一次流量；没缓存时才退回远程地址。
  Future<Uri?> _resolveCoverUri() async {
    final u = _item.book.coverUrl.trim();
    if (u.isEmpty) return null;
    if (u.startsWith('file://')) return Uri.tryParse(u);
    if (u.startsWith('/')) return Uri.file(u);
    try {
      final f = await CoverStore.instance.cachedFile(u);
      if (f != null) return Uri.file(f.path);
      // 还没缓存过（用户没在书架里看到过这本的封面）→ 先取一次落盘。
      // 系统播放器只认「拿得到图」的 artUri；给它一个还没下过的远程地址，
      // 它自己那次请求又会被防盗链挡掉，最后还是默认图标。这里同步取一次
      // （3 秒上限）换一个稳定的本地文件，值的。
      await CoverStore.instance.load(u).timeout(const Duration(seconds: 3));
      final f2 = await CoverStore.instance.cachedFile(u);
      if (f2 != null) return Uri.file(f2.path);
    } catch (_) {}
    return Uri.tryParse(u);
  }

  /// 注入「上一章 / 下一章」的取数回调。
  ///
  /// 通知栏 / 蓝牙耳机的换章按钮由后台服务自己调这个函数拿内容并继续读，
  /// 所以即使界面被销毁朗读也不会停；界面活着时再通过事件同步页码。
  ///
  /// 章号以**服务正在播的会话**为准（不是本页的 _index）：阅读页可能翻到
  /// 别的章甚至已经销毁，「下一章」永远相对正在读的那一章算。
  void _bindChapterLoader() {
    tts.chapterLoader = (delta) async {
      final target = tts.activeChapterIndex + delta;
      if (target < 0 || target >= _item.chapters.length) return null;
      final segs = await _segmentsOf(target);
      // 空内容要**抛错**而不是返回 null：null 意味着「没有下一章」，
      // 会让整本朗读直接停下；这里只是这一章没取到，重试还有机会。
      if (segs.isEmpty) throw StateError('这一章没有可朗读的内容');
      return TtsChapterData(
        chapterIndex: target,
        chapterName: _item.chapters[target].name,
        segments: segs,
        bookName: _item.book.name,
        bookId: _item.book.id,
        coverUri: await _resolveCoverUri(),
      );
    };
  }

  void _toast(String s) {
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(content: Text(s), duration: const Duration(seconds: 2)),
      );
  }

  /// 阅读页的「听书」按钮：打开面板，并**直接开念**（v1.26.41）。
  ///
  /// 以前这里只开面板，用户还要在面板里再点一次播放键 —— 点「听书」的
  /// 意思本来就是「我要听」，多一次点击没有信息量。
  ///
  /// 但不打断正在进行的会话：如果听的就是本章（[_sessionMine] 且正在播 /
  /// 正在合成），只开面板，让用户自己决定暂停或换章；否则（没在播，或者
  /// 播的是别的书）一进来就切到本章开念。
  Future<void> _openListen() async {
    final ok = await tts.init();
    if (!mounted) return;
    // 只有正在听的就是这本书时才重新绑换章回调；
    // 否则会把别的书的后台换章劫走。
    if (_sessionMine) _bindChapterLoader();
    _openListenSheet(available: ok);
    if (!ok) return;
    final alreadyOnThisChapter = _sessionMine && (tts.playing || tts.building);
    if (!alreadyOnThisChapter) unawaited(_onListenToggle());
  }

  /// 面板播放键的「开始」：同一章有旧进度就接着听，否则从本章开头读。
  Future<void> _onListenToggle() async {
    if (!mounted) return;
    // 已经在合成这一章了：别把合成打断重来
    if (_sessionMine && tts.building && tts.activeChapterIndex == _index) {
      return;
    }
    final ok = await tts.init();
    if (!mounted) return;
    if (!ok) {
      // 听书面板还开着，底层 SnackBar 会被挡住；面板会展示 sourceIssue。
      return;
    }
    _bindChapterLoader();
    setState(() => _listening = true);
    // 开始听之前先把句子索引建好，供高亮定位（见 _ensureSegIndex）。
    _ensureSegIndex();
    // 用过听书之后，下载面板才会给出「同时缓存朗读音频」选项
    unawaited(app.markTtsEnabled());
    if (_sessionMine && tts.hasSession && tts.activeChapterIndex == _index) {
      // 停过再进来：从上次那一句继续，不重头
      await tts.resumeLast();
    } else {
      await _speakCurrentChapter();
    }
  }

  Future<void> _speakCurrentChapter() async {
    final segs = _speechSegments();
    if (segs.isEmpty) return;
    tts.speakAll(
      segs,
      chapterIndex: _index,
      chapterName: _item.chapters[_index].name,
      bookName: _item.book.name,
      bookId: _item.book.id,
      coverUri: await _resolveCoverUri(),
    );
  }

  /// 长按某一段：从这一段的第一句开始读。
  ///
  /// 如果这一章已经在听，就只是把播放位置挪过去（同一个音频文件，
  /// 拖一下进度即可，不用重新合成）；否则先打开听书再定位。
  Future<void> _startFromParagraph(int lineIndex) async {
    if (_item.chapters.isEmpty) return;
    if (lineIndex < 0 || lineIndex >= _lines.length) return;
    _ensureSegIndex();
    final seg = lineIndex < _segStarts.length ? _segStarts[lineIndex] : 0;

    if (_sessionMine &&
        tts.hasSession &&
        tts.activeChapterIndex == _index &&
        tts.duration > Duration.zero) {
      // autoPlay：长按选段是「我现在就要听这段」，暂停状态下也要直接出声
      await tts.seekToSegment(seg, autoPlay: true);
      if (!mounted) return;
      // 显式选段 = 用户认领了新的朗读位置，恢复自动跟页
      setState(() {
        _detach.reset();
        _activeSegment = seg;
      });
      if (!_bars) {
        _setBars(true);
        _scheduleBarsHide();
      }
      return;
    }

    final ok = await tts.init();
    if (!mounted) return;
    if (!ok) {
      _toast(tts.lastNotice ?? '这个语音来源当前不可用');
      _openListenSheet(available: false);
      return;
    }
    _bindChapterLoader();
    setState(() {
      _detach.reset();
      _listening = true;
      _activeSegment = seg;
    });
    unawaited(app.markTtsEnabled());
    await tts.startFromSegment(
      _speechSegments(),
      seg,
      chapterIndex: _index,
      chapterName: _item.chapters[_index].name,
      bookName: _item.book.name,
      bookId: _item.book.id,
      coverUri: await _resolveCoverUri(),
    );
    if (!mounted) return;
    _toast('从这里开始朗读');
    _openListenSheet();
  }

  Future<void> _stopListen() async {
    if (!mounted) return;
    setState(() => _listening = false);
    // 睡眠定时归 TtsService 管：stop() 会顺带清掉
    await tts.stop();
  }

  /// 听书面板已打开（听书页面全局只允许一个，重复点不要再叠一层）
  bool _listenSheetOpen = false;

  void _openListenSheet({bool available = true}) {
    if (_listenSheetOpen) return;
    _listenSheetOpen = true;
    showSheet<void>(
      context,
      StatefulBuilder(
        builder: (context, setSheet) {
          void refresh() {
            setSheet(() {});
            setState(() {});
          }

          return ListenPanel(
            tts: tts,
            available: available,
            onClose: () => Navigator.of(context).pop(),
            chapterName: _item.chapters.isEmpty
                ? ''
                : _item.chapters[_index].name,
            chapterNo: '${_index + 1}/${_item.chapters.length}',
            chapterIndex: _index,
            bookId: _item.book.id,
            listening: _listening,
            sleepMinutes: tts.sleepMinutes,
            onToggle: () async {
              await _onListenToggle();
              refresh();
            },
            onStop: () async {
              await _stopListen();
              refresh();
            },
            onSource: (s) async {
              if (tts.source == s) return;
              // 切源时 handler 会按新引擎重新合成整章，并从当前这一句接着播
              await tts.setSource(s);
              app.settings.ttsSource = s == SpeechSource.system
                  ? 'system'
                  : 'edge';
              await app.save();
              // 切源失败不用 toast：面板还开着，底下的 SnackBar 看不见。
              // ListenPanel 会根据 tts.sourceIssue 在面板内常驻显示原因。
              refresh();
            },
            onRate: (r) async {
              // 语速由播放器直接改，不用重新合成，进度和段落位置都不动
              await tts.setRate(r);
              app.settings.ttsRate = r;
              _saveSettingsSoon();
              setSheet(() {}); // 只刷面板，不重建整页正文
            },
            onPitch: (p) async {
              // setPitch 内部已对「整章重合成」做防抖；这里再对全量写盘防抖
              await tts.setPitch(p);
              app.settings.ttsPitch = p;
              _saveSettingsSoon();
              setSheet(() {});
            },
            onVoice: (name) async {
              await tts.setVoice(name);
              if (tts.source == SpeechSource.edge) {
                app.settings.ttsEdgeVoice = name;
              } else {
                app.settings.ttsVoice = name;
              }
              await app.save();
              refresh();
            },
            onSleep: (m) {
              // 定时器在 TtsService 里：退出阅读页后照样生效
              tts.setSleepTimer(m);
              refresh();
            },
            prefetch: app.settings.ttsPrefetchNext,
            onPrefetch: (v) async {
              tts.prefetchNext = v;
              app.settings.ttsPrefetchNext = v;
              await app.save();
              refresh();
            },
            onLangAdaptive: (v) async {
              await tts.setLangAdaptive(v);
              app.settings.ttsLangAdaptive = v;
              await app.save();
              refresh();
            },
            onOpenStudio: () {
              final nav = Navigator.of(context);
              nav.pop();
              nav.push(
                MaterialPageRoute<void>(builder: (_) => const TtsStudioPage()),
              );
            },
            onDownload: () {
              final nav = Navigator.of(context);
              nav.pop();
              showDownloadSheet(
                context,
                item: _item,
                range: DownloadRange(
                  from: _index,
                  to: _index,
                  label: _item.chapters.isEmpty
                      ? '本章'
                      : _item.chapters[_index].name,
                ),
                defaultAudio: true,
                allowAudioToggle: false,
              );
            },
          );
        },
      ),
      // 听书面板必须能拖：抓手那 30dp 只在「整张 sheet 接管下拉」时才动得起来。
      // 之前这里是 false，面板内的滚动列表会把所有竖向手势吃掉，站在拉手上
      // 怎么拉都没反应（用户报的「上方拉条拉不动」就是这条）。
      draggable: true,
    ).whenComplete(() {
      _listenSheetOpen = false;
      // 面板关掉 → 「原进度 / 从本页听」胶囊必须跟着收起；这里不 setState
      // 的话它要等到下一次无关重建才消失，期间一直压在正文上。
      if (mounted) setState(() {});
    });
  }

  // ---------------- 书签 ----------------

  /// 长按段落 → 「AI」：对这一段做概括 / 翻译 / 解析 / 写批注。
  ///
  /// 只在点击时取正文，面板自己管请求与出错，这里不做任何判断。
  void _openParaAi(int lineIndex) {
    if (lineIndex < 0 || lineIndex >= _lines.length) return;
    final text = _lines[lineIndex].trim();
    if (text.isEmpty) {
      _toast('这一段没有文字');
      return;
    }
    if (_item.chapters.isEmpty) return;
    showInlineAiSheet(
      context,
      text: text,
      bookTitle: _item.book.name,
      chapterName: _item.chapters[_index].name,
      chapterIndex: _index,
      lineIndex: lineIndex,
    );
  }

  /// 底栏「AI」：整章总结 / 就本章提问。
  void _openChapterAi() {
    if (_item.chapters.isEmpty) {
      _toast('这本书还没有目录');
      return;
    }
    final body = _lines.where((l) => !isImageLine(l)).join('\n').trim();
    if (body.isEmpty) {
      _toast('这一章没有可读的正文');
      return;
    }
    showChapterAiSheet(
      context,
      bookTitle: _item.book.name,
      chapterName: _item.chapters[_index].name,
      chapterText: body,
    );
  }

  Future<void> _addBookmark() async {
    if (_item.chapters.isEmpty) return;
    final page = _pageMode == 0 ? 0 : _pageIndex;
    final existed = app.hasBookmark(_item.book.id, _index, page);
    await app.toggleBookmark(
      Bookmark(
        bookId: _item.book.id,
        bookName: _item.book.name,
        sourceName: _item.book.sourceName,
        chapterIndex: _index,
        chapterName: _item.chapters[_index].name,
        pageIndex: page,
        createdAt: DateTime.now().millisecondsSinceEpoch,
        isComic: _item.book.isComic,
      ),
    );
    if (mounted) _toast(existed ? '已取消书签' : '已添加书签');
  }

  /// 目录里勾选要缓存的章节
  final Set<int> _tocPicked = <int>{};
  bool _tocPicking = false;

  /// 目录里勾的「顺便缓存音频」，默认不下音频
  bool _tocAudio = false;

  /// 目录列表的滚动控制器。
  ///
  /// **不能每次 build 新建**：`ListView` 换 controller 会把 position 重建成
  /// 新的 initialScrollOffset。勾选模式下每点一下都 setSheet 重建，于是每
  /// 勾一章列表就「跳回当前章」——用户滚到第 800 章勾选，点一下就弹回第 40 章。
  /// 顺带每帧新建的 controller 也从没 dispose 过。
  ScrollController? _tocCtrl;

  /// 目录面板顶部搜词框的控制器。
  ///
  /// 每次打开面板都 `clear()`：留着上次的词，用户一进目录看到的是几张
  /// 搜索结果，会以为整本书只剩这几章。
  TextEditingController? _tocSearchCtrl;

  /// 目录面板顶部的搜词框。
  ///
  /// 不放进目录列表当第一项：滚到第 500 章时搜索框早就滚没了，想搜得先
  /// 滚回顶部。固定在标题下面，任何时候都能直接敲。
  Widget _tocSearchBar(StateSetter setSheet) {
    final ctrl = _tocSearchCtrl!;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 2, 20, 10),
      child: Container(
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: ShapeDecoration(
          color: AppColors.surface,
          shape: Ios27Radii.shape(Ios27Radii.md).copyWith(side: BorderSide(color: AppColors.line)),
        ),
        child: Row(
          children: [
            Icon(IosIcons.search_rounded, size: 16, color: AppColors.inkSoft),
            const SizedBox(width: 6),
            Expanded(
              child: TextField(
                controller: ctrl,
                style: TextStyle(fontSize: 13.5, color: AppColors.ink),
                cursorHeight: 16,
                decoration: InputDecoration(
                  isCollapsed: true,
                  filled: false,
                  border: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  hintText: '搜章名或正文',
                  hintStyle: TextStyle(
                    fontSize: 13.5,
                    color: AppColors.inkSoft,
                  ),
                ),
                onChanged: (_) => setSheet(() {}),
              ),
            ),
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: ctrl,
              builder: (ctx, v, _) {
                if (v.text.isEmpty) return const SizedBox.shrink();
                return Pressable(
                  onTap: () {
                    ctrl.clear();
                    setSheet(() {});
                  },
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(6, 6, 2, 6),
                    child: Icon(
                      IosIcons.close_rounded,
                      size: 15,
                      color: AppColors.inkSoft,
                    ),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  /// 目录列表本体（没在搜索时的那一份）。
  ///
  /// 从 `_openToc` 里抽出来的：加了搜索框之后，这里要能在「清空搜索」的瞬间
  /// 原样回来。留在 sheet 的 builder 闭包里会让这三百多行再深一层缩进。
  Widget _tocList(BuildContext sheetCtx, StateSetter setSheet, int total) {
    return ListView.builder(
      controller: _tocCtrl ??= ScrollController(
        initialScrollOffset:
            (_index - 3).clamp(0, 1 << 30) * (_tocPicking ? 54.0 : 48.0),
      ),
      itemCount: total,
      itemBuilder: (context, i) {
        final active = i == _index;
        final picked = _tocPicked.contains(i);
        return Pressable(
          onTap: () {
            if (_tocPicking) {
              setSheet(() {
                if (!_tocPicked.remove(i)) _tocPicked.add(i);
              });
              return;
            }
            Navigator.pop(sheetCtx);
            if (_scroll.hasClients) _scroll.jumpTo(0);
            _markDetached();
            _load(i);
          },
          scale: 0.995,
          child: Container(
            padding: EdgeInsets.fromLTRB(_tocPicking ? 10 : 20, 13, 20, 13),
            child: Row(
              children: [
                if (_tocPicking)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: Icon(
                      picked
                          ? IosIcons.check_circle_rounded
                          : IosIcons.circle_outlined,
                      size: 20,
                      color: picked ? AppColors.accent : AppColors.line,
                    ),
                  ),
                Expanded(
                  child: Text(
                    _item.chapters[i].name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      color: active ? AppColors.accent : AppColors.ink,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                ),
                if (active)
                  IosIcon(
                    IosIcons.play_arrow_rounded,
                    size: 15,
                    color: AppColors.accent,
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _openToc() {
    _tocPicked.clear();
    _tocPicking = false;
    _tocAudio = false;
    _tocSearchCtrl ??= TextEditingController();
    _tocSearchCtrl!.clear();
    // 每次打开都从「当前章」开始：拆掉上一次的控制器（已 detach 才安全）。
    if (!(_tocCtrl?.hasClients ?? false)) {
      _tocCtrl?.dispose();
      _tocCtrl = null;
    }
    final total = _item.chapters.length;

    showSheet(
      context,
      StatefulBuilder(
        builder: (sheetCtx, setSheet) {
          void cachePicked() {
            if (_tocPicked.isEmpty) return;
            final picks = _tocPicked.toList()..sort();
            Navigator.of(sheetCtx).pop();
            // 下载面板里已经有「同时缓存朗读音频」开关（默认关），
            // 目录这里不再重复一遍，用户看到的就是默认只下 TXT。
            showDownloadSheet(
              context,
              item: _item,
              defaultAudio: _tocAudio,
              range: DownloadRange(
                from: picks.first,
                to: picks.last,
                indexes: picks,
                label:
                    '已选 ${picks.length} 章 · 第 ${picks.first + 1}~${picks.last + 1} 章',
              ),
              alwaysShowAudio: true,
            );
          }

          final vol = _volumeRange(_index);

          return SizedBox(
            height: MediaQuery.of(context).size.height * 0.72,
            child: Column(
              children: [
                const SizedBox(height: 10),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 12, 8),
                  child: Row(
                    children: [
                      Text(
                        _tocPicking
                            ? '已选 ${_tocPicked.length} 章'
                            : '目录 · $total 章',
                        style: T.section,
                      ),
                      const Spacer(),
                      if (!_tocPicking)
                        Pressable(
                          onTap: () {
                            Navigator.of(sheetCtx).pop();
                            _openDownloadOptions();
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            child: Row(
                              children: [
                                IosIcon(
                                  IosIcons.download_rounded,
                                  size: 16,
                                  color: AppColors.accent,
                                ),
                                const SizedBox(width: 3),
                                Text(
                                  '下载',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: AppColors.accent,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      const SizedBox(width: 4),
                      Pressable(
                        onTap: () {
                          setSheet(() {
                            _tocPicking = !_tocPicking;
                            if (!_tocPicking) _tocPicked.clear();
                          });
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          child: Text(
                            _tocPicking ? '完成' : '选择',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: _tocPicking
                                  ? AppColors.inkSoft
                                  : AppColors.accent,
                            ),
                          ),
                        ),
                      ),
                      if (!_tocPicking) ...[
                        const SizedBox(width: 4),
                        // 【v1.32.0 数字滚动】当前章序号逐位滚。
                        RollingText('${_index + 1}', style: T.caption),
                        Text(' / $total', style: T.caption),
                      ],
                    ],
                  ),
                ),
                _tocSearchBar(setSheet),
                const Divider(),
                Expanded(
                  child: ValueListenableBuilder<TextEditingValue>(
                    valueListenable: _tocSearchCtrl!,
                    builder: (ctx, tv, _) {
                      final q = tv.text.trim();
                      if (q.isEmpty) return _tocList(sheetCtx, setSheet, total);
                      return TocSearchPane(
                        item: _item,
                        query: q,
                        activeChapter: _index,
                        onOpen: (i, line, ch) {
                          Navigator.pop(sheetCtx);
                          _markDetached();
                          // 命中的就是当前这一章：直接滚过去，别整章重载 ——
                          // 重载会闪一下白屏，还会把听书跟页状态重置
                          if (i == _index && line >= 0) {
                            _revealLine(line, charInLine: ch);
                            return;
                          }
                          if (_scroll.hasClients) _scroll.jumpTo(0);
                          // 段落与段内位置交给 _load，在首帧后落到命中的那一行
                          _load(
                            i,
                            focusLine: line >= 0 ? line : null,
                            focusChar: ch,
                          );
                        },
                      );
                    },
                  ),
                ),
                if (_tocPicking)
                  Container(
                    padding: EdgeInsets.fromLTRB(
                      14,
                      8,
                      14,
                      10 + MediaQuery.of(context).padding.bottom,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.surface,
                      border: Border(top: BorderSide(color: AppColors.line)),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            _tocQuick('全选', () {
                              setSheet(() {
                                if (_tocPicked.length == total) {
                                  _tocPicked.clear();
                                } else {
                                  _tocPicked
                                    ..clear()
                                    ..addAll(
                                      List<int>.generate(total, (i) => i),
                                    );
                                }
                              });
                            }),
                            const SizedBox(width: 8),
                            if (vol != null)
                              _tocQuick('本卷', () {
                                setSheet(() {
                                  for (var i = vol.from; i <= vol.to; i++) {
                                    _tocPicked.add(i);
                                  }
                                });
                              }),
                            if (vol != null) const SizedBox(width: 8),
                            _tocQuick('清空', () {
                              setSheet(_tocPicked.clear);
                            }, muted: true),
                            const Spacer(),
                            // 【v1.32.0 数字滚动】勾选章数逐位滚。
                            RollingText(
                              '已选 ${_tocPicked.length} 章',
                              style: T.caption,
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        // 「是否顺手缓存音频」就在这儿定：默认关，只下正文
                        Row(
                          children: [
                            Icon(
                              IosIcons.graphic_eq_rounded,
                              size: 16,
                              color: AppColors.inkSoft,
                            ),
                            const SizedBox(width: 6),
                            Text('同时下载朗读音频', style: T.caption),
                            const Spacer(),
                            GlassToggle(
                              value: _tocAudio,
                              onChanged: (v) => setSheet(() => _tocAudio = v),
                            ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        SizedBox(
                          width: double.infinity,
                          height: 42,
                          child: FilledButton(
                            onPressed: _tocPicked.isEmpty ? null : cachePicked,
                            style: FilledButton.styleFrom(
                              backgroundColor: AppColors.accent,
                              disabledBackgroundColor: AppColors.line,
                              shape: Ios27Radii.shape(Ios27Radii.pill),
                            ),
                            child: Text(
                              _tocPicked.isEmpty
                                  ? '勾选要下载的章节'
                                  : '下载所选（${_tocPicked.length} 章）',
                              style: TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w600,
                                color: _tocPicked.isEmpty
                                    ? AppColors.inkSoft
                                    : AppColors.bg,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _tocQuick(String label, VoidCallback onTap, {bool muted = false}) {
    return Pressable(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: ShapeDecoration(shape: Ios27Radii.shape(Ios27Radii.pill)),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            color: muted ? AppColors.inkSoft : AppColors.ink,
          ),
        ),
      ),
    );
  }

  // ---------- 排版 ----------

  void _openStyle() {
    showSheet(
      context,
      StatefulBuilder(
        builder: (context, setSheet) {
          final s = app.settings;
          void apply({
            double? fs,
            double? lh,
            int? ti,
            int? pm,
            double? mx,
            bool? twoPage,
          }) {
            app.updateSettings(
              fontSize: fs,
              lineHeight: lh,
              themeIndex: ti,
              pageMode: pm,
              marginX: mx,
              twoPage: twoPage,
            );
            // 切模式或改字号后分页要重算
            // 先记锚点：改完再记，页码已经是新排版下的，找回的就不是同一句话了
            _rememberRelayoutAnchor();
            _pagesKey = '';
            _pendingControllerReset = true;
            setSheet(() {});
            setState(() {});
          }

          return Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text('字号', style: T.label),
                    const Spacer(),
                    _stepBtn(IosIcons.remove_rounded, () {
                      if (s.fontSize > 14) apply(fs: s.fontSize - 1);
                    }),
                    SizedBox(
                      width: 46,
                      child: RollingText(
                        '${s.fontSize.toInt()}',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    _stepBtn(IosIcons.add_rounded, () {
                      if (s.fontSize < 26) apply(fs: s.fontSize + 1);
                    }),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Text('行距', style: T.label),
                    const Spacer(),
                    _stepBtn(IosIcons.remove_rounded, () {
                      if (s.lineHeight > 1.3) {
                        apply(lh: (s.lineHeight - 0.1).clamp(1.3, 2.4));
                      }
                    }),
                    SizedBox(
                      width: 46,
                      child: RollingText(
                        s.lineHeight.toStringAsFixed(1),
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    _stepBtn(IosIcons.add_rounded, () {
                      if (s.lineHeight < 2.4) {
                        apply(lh: (s.lineHeight + 0.1).clamp(1.3, 2.4));
                      }
                    }),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Text('页边距', style: T.label),
                    const Spacer(),
                    _stepBtn(IosIcons.remove_rounded, () {
                      if (s.marginX > 12) {
                        apply(mx: (s.marginX - 3).clamp(12, 40));
                      }
                    }),
                    SizedBox(
                      width: 46,
                      child: RollingText(
                        '${s.marginX.toInt()}',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    _stepBtn(IosIcons.add_rounded, () {
                      if (s.marginX < 40) {
                        apply(mx: (s.marginX + 3).clamp(12, 40));
                      }
                    }),
                  ],
                ),
                const SizedBox(height: 14),
                Text('翻页方式', style: T.label),
                const SizedBox(height: 9),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (var i = 0; i < _modeLabels.length; i++)
                      _modePill(
                        _modeLabels[i],
                        _preferredPageMode == i,
                        () => apply(pm: i),
                      ),
                  ],
                ),
                // 页宽：平板默认双页，手机默认单页 —— 但两边都能随时切（手机也能摊开
                // 对开）。上下滚动模式没有「页」，这个选项不出现。
                if (_preferredPageMode != kPageModeScroll) ...[
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Text('页宽', style: T.label),
                      const Spacer(),
                      Text(
                        s.twoPage == false ? '单页' : '双页，左右摊开',
                        style: T.caption,
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: [
                      _modePill(
                        '双页',
                        s.twoPage ?? true,
                        () => apply(twoPage: true),
                      ),
                      _modePill(
                        '单页',
                        !(s.twoPage ?? true),
                        () => apply(twoPage: false),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 18),
                Text('背景', style: T.label),
                const SizedBox(height: 10),
                Row(
                  children: [
                    for (var i = 0; i < _themes.length; i++)
                      Padding(
                        padding: EdgeInsets.only(right: 12),
                        child: Pressable(
                          onTap: () => apply(ti: i),
                          child: Container(
                            width: 46,
                            height: 46,
                            decoration: BoxDecoration(
                              color: _themes[i].bg,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: s.themeIndex == i
                                    ? AppColors.accent
                                    : AppColors.line,
                                width: s.themeIndex == i ? 2 : 1,
                              ),
                            ),
                            child: Center(
                              child: Text(
                                '文',
                                style: TextStyle(
                                  fontSize: 15,
                                  color: _themes[i].fg,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  /// 五档。仿真翻页已删，只留「书本翻页」—— 原版 harism/android_page_curl 的移植
  /// （见 reader/page_turn/book_curl_view.dart）：手机单页用右页那套卷曲，
  /// 平板双页摊开成书。
  static const List<String> _modeLabels = [
    '上下滚动',
    '左右滑动',
    '左右覆盖',
    '无动画',
    '书本翻页',
  ];

  Widget _modePill(String label, bool active, VoidCallback onTap) {
    return Pressable(
      onTap: onTap,
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: 13, vertical: 8),
        decoration: ShapeDecoration(
          color: active ? AppColors.accentSoft : Colors.transparent,
          shape: Ios27Radii.shape(Ios27Radii.pill),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13,
            height: 1.2,
            fontWeight: active ? FontWeight.w600 : FontWeight.w400,
            color: active ? AppColors.accent : AppColors.inkSoft,
          ),
        ),
      ),
    );
  }

  Widget _stepBtn(IconData icon, VoidCallback onTap) {
    return Pressable(
      onTap: onTap,
      child: Container(
        width: 34,
        height: 34,
        alignment: Alignment.center,
        decoration: ShapeDecoration(shape: Ios27Radii.shape(Ios27Radii.sm)),
        child: IosIcon(icon, size: 16),
      ),
    );
  }

  // ---------- 分享 ----------

  Future<void> _shareCurrent() async {
    await showSheet<void>(
      context,
      Padding(
        padding: const EdgeInsets.fromLTRB(18, 10, 18, 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _paraAction(IosIcons.description_outlined, '分享本章 TXT', () async {
              Navigator.pop(context);
              await _shareChapterTxt();
            }),
            _paraAction(IosIcons.graphic_eq_rounded, '分享本章朗读音频', () async {
              Navigator.pop(context);
              await _shareChapterAudio();
            }),
            _paraAction(IosIcons.library_books_outlined, '分享整本 TXT', () async {
              Navigator.pop(context);
              await shareBook(context, _item);
            }),
            _paraAction(IosIcons.refresh_rounded, '生成书摘卡片', () async {
              Navigator.pop(context);
              await _openQuoteCard();
            }),
          ],
        ),
      ),
    );
  }

  /// 把当前阅读位置附近的一段排成一张图（微信读书那种书摘卡片）。
  ///
  /// 正文段落整章传过去，卡片页自己让人挑一句 —— 阅读器这边不猜用户
  /// 到底看中哪句，只把起点带过去（[_activeSegment] 是当前朗读/滚动段）。
  Future<void> _openQuoteCard() async {
    if (_lines.isEmpty) {
      _toast('这一章还没有内容');
      return;
    }
    final chapter = _index >= 0 && _index < _item.chapters.length
        ? _item.chapters[_index].name
        : '';
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => QuoteCardPage(
          book: _item.book.name,
          chapter: chapter,
          paragraphs: _lines,
          start: _activeSegment < 0 ? 0 : _activeSegment,
        ),
      ),
    );
  }

  /// 分享本章 TXT。
  ///
  /// 走统一下载 / 分享出口：这一章已经下载就直接发，没下载才取一次。
  Future<void> _shareChapterTxt() async {
    if (_item.chapters.isEmpty) return;
    await shareBook(context, _item, indexes: [_index]);
  }

  /// 把本章合成成一个音频文件再分享（长章节会显示进度，可以取消）
  Future<void> _shareChapterAudio() async {
    if (_exportingChapterAudio) return;
    final segs = _speechSegments();
    if (segs.isEmpty) {
      _toast('这一章还没有内容');
      return;
    }
    if (!await tts.init()) {
      if (mounted) _toast(tts.lastNotice ?? '语音来源当前不可用');
      return;
    }
    if (!mounted) return;
    _exportingChapterAudio = true;

    final ratio = ValueNotifier<double>(0);
    final name = _item.chapters.isEmpty ? '' : _item.chapters[_index].name;
    BuildContext? dlgCtx;
    // 一个不可取消的进度对话框：合成几十秒，光转圈会让人以为卡住了
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) {
          dlgCtx = ctx;
          return PopScope(
            canPop: false,
            child: GlassAlertDialog(
              title: const Text('正在合成本章音频'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ValueListenableBuilder<double>(
                    valueListenable: ratio,
                    builder: (_, v, _) => ClipPath(
                      clipper: Ios27Radii.clipper(Ios27Radii.xs),
                      child: LinearProgressIndicator(
                        value: v == 0 ? null : v,
                        minHeight: 5,
                        backgroundColor: AppColors.line,
                        valueColor: AlwaysStoppedAnimation(AppColors.accent),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );

    File? file;
    String? error;
    try {
      file = await tts.exportChapterAudio(
        segs,
        chapterIndex: _index,
        chapterName: name,
        bookName: _item.book.name,
        onProgress: (d, t) {
          if (t > 0) ratio.value = (d / t).clamp(0.0, 1.0);
        },
      );
    } catch (e) {
      error = '$e';
    } finally {
      _exportingChapterAudio = false;
      final c = dlgCtx;
      if (c != null && c.mounted) Navigator.of(c).pop();
      // 等弹窗退场动画结束再释放，避免退场帧里 ValueListenableBuilder 读到已销毁对象。
      unawaited(
        Future<void>.delayed(const Duration(milliseconds: 500), ratio.dispose),
      );
    }
    if (!mounted) return;
    if (file == null) {
      _toast('合成失败：${error ?? '未知错误'}');
      return;
    }
    final ok = await Native.shareFile(
      file.path,
      mime: tts.source == SpeechSource.edge ? 'audio/mpeg' : 'audio/wav',
      subject: '${_item.book.name} - $name',
    );
    if (!ok && mounted) _toast('没有找到可以接收音频的应用');
  }

  // ---------- 下载 ----------

  /// 当前章所属的「卷」范围（章节名里能看出第 X 卷时才算得出来）
  ({int from, int to})? _volumeRange(int index) {
    // 文库书带 volume 字段，直接按它划；普通书源退化成看章节名里的「第 X 卷」
    final vol = _item.chapters[index].volume;
    if (vol.isNotEmpty) {
      var from = index;
      var to = index;
      while (from > 0 && _item.chapters[from - 1].volume == vol) {
        from--;
      }
      while (to < _item.chapters.length - 1 &&
          _item.chapters[to + 1].volume == vol) {
        to++;
      }
      return (from: from, to: to);
    }
    String? labelOf(String name) => _kVolumeLabelRe.firstMatch(name)?.group(0);

    // 只认「卷名变了」才是新卷：不少书源会把「（第一卷）」写进每一章的
    // 标题里，按 hasMatch 判断的话每章都成了独立的一卷。
    final mine = labelOf(_item.chapters[index].name);
    if (mine == null) return null;
    var start = index;
    while (start > 0 && labelOf(_item.chapters[start - 1].name) == mine) {
      start--;
    }
    var end = index;
    while (end < _item.chapters.length - 1 &&
        labelOf(_item.chapters[end + 1].name) == mine) {
      end++;
    }
    return (from: start, to: end);
  }

  Future<void> _openDownloadOptions() async {
    if (_item.chapters.isEmpty) return;
    final vol = _volumeRange(_index);
    final total = _item.chapters.length;

    await showSheet<void>(
      context,
      Padding(
        padding: const EdgeInsets.fromLTRB(18, 10, 18, 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('下载到本地', style: T.section),
            const SizedBox(height: 8),
            _paraAction(IosIcons.menu_book_rounded, '整本（$total 章）', () async {
              Navigator.pop(context);
              await showDownloadSheet(
                context,
                item: _item,
                alwaysShowAudio: true,
                range: DownloadRange(
                  from: 0,
                  to: total - 1,
                  label: '《${_item.book.name}》整本 · 共 $total 章',
                ),
              );
            }),
            if (vol != null)
              _paraAction(
                IosIcons.auto_stories_rounded,
                '本卷（${_item.chapters[vol.from].name}，'
                '${vol.to - vol.from + 1} 章）',
                () async {
                  Navigator.pop(context);
                  await showDownloadSheet(
                    context,
                    item: _item,
                    alwaysShowAudio: true,
                    allowShare: false,
                    range: DownloadRange(
                      from: vol.from,
                      to: vol.to,
                      label:
                          '${_item.chapters[vol.from].name} · '
                          '${vol.to - vol.from + 1} 章',
                    ),
                  );
                },
              ),
            _paraAction(
              IosIcons.article_outlined,
              '本章（${_item.chapters[_index].name}）',
              () async {
                Navigator.pop(context);
                await showDownloadSheet(
                  context,
                  item: _item,
                  alwaysShowAudio: true,
                  allowShare: false,
                  range: DownloadRange(
                    from: _index,
                    to: _index,
                    label: _item.chapters[_index].name,
                  ),
                );
              },
            ),
            _paraAction(
              IosIcons.download_for_offline_outlined,
              '本章到最新（${total - _index} 章）',
              () async {
                Navigator.pop(context);
                await showDownloadSheet(
                  context,
                  item: _item,
                  alwaysShowAudio: true,
                  allowShare: false,
                  range: DownloadRange(
                    from: _index,
                    to: total - 1,
                    label: '从「${_item.chapters[_index].name}」到最新',
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// AI 助手的阅读器适配层。
///
/// **这是整套集成里唯一新增在旧文件中的业务代码**，而且它只做转发：
///
/// | AI 命令              | 转发到                        |
/// | ------------------- | ---------------------------- |
/// | nextPage/prevPage   | `_turn(±1)`                  |
/// | nextChapter/prevChapter | `_go(±1)`                |
/// | gotoChapter         | `_load(index)`               |
/// | gotoPage            | `_gotoPage(page)`            |
/// | openToc             | `_openToc()`                 |
/// | addBookmark         | `_addBookmark()`             |
/// | addNote             | `app.toggleBookmark(... note)` |
/// | setFontSize/…       | `app.updateSettings(...)` + 重排 |
/// | recordProgress      | `_persistNow()`              |
///
/// 语义解释（「第 3 章」到底落在哪、页数越界提示什么）全在
/// `assistant/bridge/reader_ops.dart`，本类不含任何判断逻辑。
class _ReaderOpsImpl extends ReaderHostOps {
  _ReaderOpsImpl(this._s);
  final _ReaderPageState _s;

  @override
  ReaderState? get snapshot {
    if (!_s.mounted) return null;
    if (_s._item.chapters.isEmpty) return null;
    final idx = _s._index.clamp(0, _s._item.chapters.length - 1);
    final total = _s._item.totalChapters;
    final pageCount = _s._pageMode == 0
        ? 1
        : (_s._pages.isEmpty ? 1 : _s._pages.length);
    return ReaderState(
      bookId: _s._item.book.id,
      bookTitle: _s._item.book.name,
      sourceName: _s._item.book.sourceName,
      chapterIndex: idx,
      chapterCount: total > 0 ? total : _s._item.chapters.length,
      chapterName: _s._item.chapters[idx].name,
      pageIndex: _s._pageIndex,
      pageCount: pageCount,
      fontSize: app.settings.fontSize.round(),
      lineHeight: app.settings.lineHeight,
      pageMode: _s._pageMode,
      progress: _s._item.progress,
    );
  }

  @override
  bool get hasChapters => _s._item.chapters.isNotEmpty;

  @override
  int get chapterCount => _s._item.chapters.isEmpty
      ? _s._item.totalChapters
      : _s._item.chapters.length;

  @override
  int get currentChapter => _s._index;

  @override
  int get currentPage => _s._pageIndex;

  @override
  int get currentPageCount =>
      _s._pageMode == 0 ? 1 : (_s._pages.isEmpty ? 1 : _s._pages.length);

  @override
  String chapterNameAt(int index) {
    final ch = _s._item.chapters;
    if (ch.isEmpty) return '';
    return ch[index.clamp(0, ch.length - 1)].name;
  }

  @override
  int? findChapterByName(String keyword) {
    final k = keyword.trim();
    if (k.isEmpty) return null;
    final ch = _s._item.chapters;
    // 先精确，再包含，最后去掉「第 N 章」这类前缀再试一次
    for (var i = 0; i < ch.length; i++) {
      if (ch[i].name.trim() == k) return i;
    }
    for (var i = 0; i < ch.length; i++) {
      if (ch[i].name.contains(k)) return i;
    }
    final bare = k.replaceAll(_kChapterPrefixRe, '');
    if (bare.isNotEmpty && bare != k) {
      for (var i = 0; i < ch.length; i++) {
        if (ch[i].name.contains(bare)) return i;
      }
    }
    return null;
  }

  @override
  Future<void> jumpToChapter(int index, {bool toLast = false}) async {
    final ch = _s._item.chapters;
    if (index < 0 || index >= ch.length) return;
    _s._markDetached();
    if (_s._scroll.hasClients) _s._scroll.jumpTo(0);
    await _s._load(index, toLast: toLast);
  }

  @override
  Future<void> jumpToPage(int page) async {
    if (!_s.mounted) return;
    _s._markDetached();
    _s._gotoPage(page);
    // animateToPage 是 260ms 动画，等它落地再回报，AI 才不会说错页码
    await Future<void>.delayed(const Duration(milliseconds: 280));
  }

  @override
  Future<void> turnPage(int dir) async {
    if (!_s.mounted) return;
    _s._turn(dir);
    await Future<void>.delayed(const Duration(milliseconds: 280));
  }

  @override
  Future<void> openTocPanel() async {
    if (!_s.mounted) return;
    _s._openToc();
  }

  @override
  Future<OpResult> bookmarkHere() async {
    if (!_s.mounted) return OpResult.fail('阅读页已经不在了。');
    if (_s._item.chapters.isEmpty) return OpResult.fail('这本书还没有目录，加不了书签。');
    await _s._addBookmark();
    final page = _s._pageMode == 0 ? 0 : _s._pageIndex;
    final has = app.hasBookmark(_s._item.book.id, _s._index, page);
    return OpResult.ok(has ? '已在本章当前位置加好书签。' : '已取消本章位置的书签。');
  }

  @override
  Future<OpResult> noteHere(String text) async {
    if (!_s.mounted) return OpResult.fail('阅读页已经不在了。');
    if (_s._item.chapters.isEmpty) return OpResult.fail('这本书还没有目录，写不了批注。');
    final note = text.trim();
    if (note.isEmpty) return OpResult.fail('批注内容不能为空。');
    final page = _s._pageMode == 0 ? 0 : _s._pageIndex;
    final chName = _s._item.chapters[_s._index].name;
    final existed = app
        .bookmarksOf(_s._item.book.id)
        .where((b) => b.chapterIndex == _s._index && b.pageIndex == page)
        .toList();
    if (existed.isNotEmpty) {
      await app.updateBookmarkNote(existed.first, note);
      return OpResult.ok('已更新「$chName」当前位置的批注。');
    }
    await app.toggleBookmark(
      Bookmark(
        bookId: _s._item.book.id,
        bookName: _s._item.book.name,
        sourceName: _s._item.book.sourceName,
        chapterIndex: _s._index,
        chapterName: chName,
        pageIndex: page,
        note: note,
        createdAt: DateTime.now().millisecondsSinceEpoch,
        isComic: _s._item.book.isComic,
      ),
    );
    return OpResult.ok('已新增批注：$chName。');
  }

  @override
  Future<void> persistNow() async => _s._persistNow(notify: false);

  // ---- 排版即时生效 ----
  //
  // 这三条**必须**在阅读页里做：改完设置要清分页缓存、重建 PageController，
  // 光调 app.updateSettings 只会改内存值，屏幕上的分页不会跟着变。
  // 逻辑与 `_openStyle` 里那段 `apply()` 完全一致（只复用，不改动）。

  @override
  Future<void> applyFontSize(double size) async {
    if (!_s.mounted) return;
    await app.updateSettings(fontSize: size);
    _s._assistantRelayout();
  }

  @override
  Future<void> applyLineHeight(double value) async {
    if (!_s.mounted) return;
    await app.updateSettings(lineHeight: value);
    _s._assistantRelayout();
  }

  @override
  Future<void> applyPageMode(int index) async {
    if (!_s.mounted) return;
    // 助手侧仍可能传 4 以上的老值（旧的 5 = 书本翻页），落盘前先收敛到合法档位，
    // 免得旧语义反复写进 settings。
    await app.updateSettings(pageMode: normalizePageMode(index));
    _s._assistantRelayout();
  }
}

/// 页脚里的迷你电池：轮廓 + 按电量比例填充 + 百分比文字。
class _ReaderBatteryBadge extends StatelessWidget {
  const _ReaderBatteryBadge({required this.level, required this.color});

  final int level;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final pct = level.clamp(0, 100);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        CustomPaint(
          size: const Size(18, 10),
          painter: _ReaderBatteryPainter(level: pct, color: color),
        ),
        const SizedBox(width: 4),
        Text(
          '$pct%',
          style: TextStyle(fontSize: 11.5, color: color),
        ),
      ],
    );
  }
}

class _ReaderBatteryPainter extends CustomPainter {
  const _ReaderBatteryPainter({required this.level, required this.color});

  final int level;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1;
    final body = Rect.fromLTWH(0.55, 0.55, size.width - 4.2, size.height - 1.1);
    canvas.drawRRect(
      RRect.fromRectAndRadius(body, const Radius.circular(2.2)),
      stroke,
    );
    final cap = RRect.fromRectAndRadius(
      Rect.fromLTWH(body.right + 0.05, size.height / 2 - 2.1, 2.9, 4.2),
      const Radius.circular(1.0),
    );
    canvas.drawRRect(cap, Paint()..color = color);
    final ratio = level.clamp(0, 100) / 100.0;
    if (ratio <= 0) return;
    const inset = 1.75;
    final trackW = body.width - inset * 2;
    final fillW = (trackW * ratio).clamp(1.0, trackW).toDouble();
    final fill = Rect.fromLTWH(
      body.left + inset,
      body.top + inset,
      fillW,
      body.height - inset * 2,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(fill, const Radius.circular(1.0)),
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(covariant _ReaderBatteryPainter old) =>
      old.level != level || old.color != color;
}
