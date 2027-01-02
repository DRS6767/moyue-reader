import 'package:moyue_reader/ui/ios27/icons.dart';
import 'package:flutter/material.dart';

import '../core/bus.dart';
import '../core/ios27.dart';
import '../core/native.dart';
import '../core/theme.dart';
import '../core/undo_ui.dart';
import '../data/cover_store.dart';
import '../data/models.dart';
import '../data/reading_stats.dart';
import '../data/undo_records.dart';
import '../main.dart';
import 'listen_book_page.dart';
import '../shelf/shelf_sync.dart';
import '../shelf/shelf_view.dart';
import '../wenku/wenku_binder.dart';
import 'android/material_search.dart';
import 'cover_flow_gate.dart';
import 'detail_page.dart';
import 'ios27/components.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'motion/rolling_number.dart';
import 'motion/shared_element.dart';
import 'motion/stagger.dart';
import 'comic_page.dart';
import 'reader_page.dart';
import 'download_sheet.dart';
import 'history_page.dart';
import 'lit_detail_page.dart';
import 'reading_report_page.dart';
import 'collections_page.dart';
import 'widgets.dart';

import 'dart:async';

import 'package:moyue_reader/ui/glass/glass_kit.dart';

/// 书架分类：小说 / 轻小说 / 漫画 / 文献。
///
/// 「轻小说」不是独立的数据字段——文库那套书源（[WenkuBinder.sourceUrl]）
/// 的章节 url 是 `bid:gid:cid`，正文走文库接口，跟普通小说源完全是两条链路，
/// 用户也确实是按「轻小说」来理解的，所以按来源判定。
///
/// 「文献」= 文献库加进来的书（`sourceUrl == 'lit'`）：EPUB/TXT 转成本地书
/// 走内置阅读器，PDF/DOC/CAJ 只挂个条目，点开交给系统应用。
enum ShelfKind { novel, light, comic, lit }

/// 书架封面与「继续阅读」封面共用的圆角。
///
/// 书架格子传入 `double.infinity` 宽度时 `Cover` 的 Apple 比例会回落到
/// 72dp 短边，也就是 72 × 0.2237 ≈ 16.1；这里把它提成唯一常量，历史卡
/// 不再自己包一个更小的 10dp ClipRRect。
const double _shelfCoverRadius = 16.1;

ShelfKind shelfKindOf(ShelfItem it) {
  if (it.book.isComic) return ShelfKind.comic;
  if (it.book.sourceUrl == 'lit') return ShelfKind.lit;
  if (WenkuBinder.isWenku(it.book)) return ShelfKind.light;
  return ShelfKind.novel;
}

class ShelfPage extends StatefulWidget {
  const ShelfPage({super.key});

  @override
  State<ShelfPage> createState() => _ShelfPageState();
}

class _ShelfPageState extends State<ShelfPage> {
  ShelfKind _kind = ShelfKind.novel;

  /// 用户是否自己点过分类条。
  ///
  /// 没点过就允许「自动落到有内容的分类」：书架里只有文献（或只有漫画）时，
  /// 默认停在「小说」等于打开就是一句「这里还没有书」，看起来像没导进去。
  bool _pickedByUser = false;

  final ScrollController _scroll = ScrollController();

  /// 【v1.26.2】滑动流畅性优先：滚动期封面只显示内存命中，不取图不解码。
  /// 停稳 80ms 后统一唤醒加载。闸门逻辑在 [CoverFlowGate]，这里只喂状态。
  /// 玻璃模糊完全不受影响——它从来不是卡顿原因，一行未动。
  Timer? _scrollIdle;
  final Stopwatch _scrollWatch = Stopwatch()..start();
  int _lastShelfScrollMs = 0;

  /// 滚动通知：只更新「最后滚动时间」并挂一个复用的空闲检查，不在每个滚动
  /// 帧里 cancel/新建 Timer（120Hz 拖动时每秒上百次分配）。停稳 80ms 后唤醒
  /// 封面加载并预热可见窗口。
  bool _onShelfScroll(ScrollNotification n) {
    if (n is ScrollUpdateNotification ||
        n is ScrollStartNotification ||
        n is ScrollEndNotification) {
      CoverFlowGate.setScrolling(true);
      _lastShelfScrollMs = _scrollWatch.elapsedMilliseconds;
      _scrollIdle ??= Timer(const Duration(milliseconds: 80), _checkScrollIdle);
    }
    return false; // 不拦截，其它监听者照常收到
  }

  void _checkScrollIdle() {
    _scrollIdle = null;
    final remain = 80 - (_scrollWatch.elapsedMilliseconds - _lastShelfScrollMs);
    if (remain > 0) {
      _scrollIdle = Timer(Duration(milliseconds: remain), _checkScrollIdle);
      return;
    }
    CoverFlowGate.setScrolling(false); // 触发所有待加载封面
    if (mounted) _warmVisibleWindow(); // 滚到新位置后补近屏封面/字数
  }

  /// 当前可见/近屏的一小段书（首屏 offset=0 时就是前 24 本）。
  ///
  /// 不追求和真实格子的像素边界完全一致：目的只是让封面读盘与字数估算
  /// 跟着滚动窗口走，滚到底也有一批末尾的书被覆盖。
  List<ShelfItem> _visibleWarmWindow() {
    final items = _arranged;
    if (items == null || items.isEmpty) return const <ShelfItem>[];
    var start = 0;
    var end = items.length < 24 ? items.length : 24;
    if (_scroll.hasClients) {
      final p = _scroll.position;
      if (p.hasContentDimensions && p.maxScrollExtent > 0) {
        final frac = (p.pixels / p.maxScrollExtent).clamp(0.0, 1.0);
        final center = (frac * (items.length - 1)).round();
        start = (center - 6).clamp(0, items.length - 1);
        end = (center + 24).clamp(0, items.length);
      }
    }
    return items.sublist(start, end);
  }

  /// 只把当前窗口里的封面交给 [CoverStore.warmFromDisk]，字数只补窗口里
  /// 还缺的；不再在首帧后无条件扫整架。重复请求由两边的防重入自己收敛。
  void _warmVisibleWindow() {
    final window = _visibleWarmWindow();
    if (window.isEmpty) return;
    final urls = <String>[
      for (final it in window)
        if (it.book.coverUrl.trim().isNotEmpty) it.book.coverUrl.trim(),
    ];
    if (urls.isNotEmpty) unawaited(CoverStore.instance.warmFromDisk(urls));
    if (_filter.wordBucket != null) {
      // 按字数筛必须知道整架的字数，这时才允许把全部缺的排进时间片。
      unawaited(app.ensureWordCounts());
      return;
    }
    final ids = <String>[
      for (final it in window)
        if (shelfWordWan(it.book.wordCount) == null &&
            app.wordFallbackWan(it.book) == null)
          it.book.id,
    ];
    if (ids.isNotEmpty) unawaited(app.ensureWordCounts(onlyIds: ids));
  }

  /// 本帧的格子逻辑宽度（书架网格 / 列表行），传给 `Cover.cellWidth`
  /// 省掉每格一次 `LayoutBuilder` 布局回调。
  double _warmCellW = 0;

  /// 「导入卡片」的固定 key：它不属于任何一本书，但也得有稳定身份。
  static const String _kImportCell = 'shelf:__import__';

  /// 格子的稳定 key。用书 id 而不是下标：下标会随排序 / 筛选变化，
  /// key 跟着下标走等于没有 key。
  static String _cellKeyOf(ShelfItem it) => 'shelf:${it.book.id}';

  /// `findChildIndexCallback`：把一个 key 反查成当前列表里的下标。
  ///
  /// 有了它，排序 / 筛选 / 搜索换一批结果时，Flutter 会把**同一个 element**
  /// 搬到新位置，而不是「拆掉重建」。封面已经解好的位图、占着的解码名额、
  /// 滚动中的按压状态都跟着书走，不会整屏重新取图。
  ///
  /// 每建一个格子 Flutter 都要调一次，几百本书时逐条线性扫会是 O(N²)。
  /// 这里按「本帧的 items 列表实例」缓存一张 key→下标表：同一次 build 内的
  /// 所有回调共用它（items 每帧是新建的 List，identity 一变就重建）。
  List<ShelfItem>? _idxMapFor;
  Map<String, int> _idxMap = const {};

  int? _indexOfKey(Key key, List<ShelfItem> items) {
    if (key is! ValueKey<String>) return null;
    final v = key.value;
    if (v == _kImportCell) return items.length;
    if (!identical(items, _idxMapFor)) {
      _idxMapFor = items;
      _idxMap = {
        for (var i = 0; i < items.length; i++) _cellKeyOf(items[i]): i,
      };
    }
    return _idxMap[v];
  }

  /// 书架列表的排序 / 筛选结果缓存。
  ///
  /// 【为什么要缓存】书架页在 `PageView` 里 keepAlive，而 `AppState` 的通知
  /// 非常密：阅读页每次回写进度都走 `saveSoon()`（260ms 合并），每来一次就
  /// 重建一次书架 —— 于是 `arrangeShelf` 把几百本重排一遍（排序比较器
  /// O(n log n) 次调用 + 每本的日期解析），而书单**一个字都没变**。用户感知
  /// 到的就是「在别的页待一会儿回来，书架要顿一下」。
  ///
  /// 【怎么判「没变」】`app.shelf` 是同一个可变 List，内容原地变，比列表
  /// identity 永远相等；比 `book.id` 又要拼串（几微秒 ×几百本）。这里留住
  /// 上一帧的**元素引用快照**，逐位 `identical` 比 —— 纯指针比较，400 本
  /// 约 400 次，比任何哈希都便宜且不会撞。`ShelfItem` 不可变，任何改动都是
  /// `copyWith` 造新对象，所以「全部 identical」等价于「书单没动过」。
  List<ShelfItem>? _arranged;

  /// 算出 [_arranged] 时用的书单快照（与 `app.shelf` 逐位 identical 才算命中）。
  List<ShelfItem> _snapshot = const <ShelfItem>[];

  /// 上一帧的完整条件指纹（分类 / 排序 / 搜索词 / 四项筛选）。
  String _condKey = '';

  static bool _sameItems(List<ShelfItem> a, List<ShelfItem> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!identical(a[i], b[i])) return false;
    }
    return true;
  }

  List<ShelfItem> _arrangeCached(List<ShelfItem> all, ShelfSort sort) {
    // 视图条件单独一档：换分类 / 排序 / 搜索词 / 任何一项筛选都必须重算，
    // 漏一个就会拿旧结果渲染（书单没变时尤其容易踩到）。
    final cond =
        '${_kind.name}|${sort.name}|$_query|${_filter.status}|'
        '${_filter.staleDays}|${_filter.wordBucket}|${_filter.addedDays}|$_group';
    final cached = _arranged;
    if (cached != null && cond == _condKey && _sameItems(all, _snapshot)) {
      return cached;
    }
    final out = arrangeShelf(
      _candidates(all),
      sort: sort,
      query: _query,
      filter: _filter,
      // 书源没写字数时用「已下载章节」估的字数兜底，否则字数筛选对这类书
      // 永远筛不出结果。估算在 ensureWordCounts 里异步补，补到会 notify。
      fallbackWan: (it) => app.wordFallbackWan(it.book),
    );
    _condKey = cond;
    _snapshot = List<ShelfItem>.of(all);
    return _arranged = out;
  }

  /// 「钉住」用的书单快照（与 [_arrangeCached] 同一套判据）。
  List<ShelfItem> _pinnedSnapshot = const <ShelfItem>[];

  // ── v1.24.3：整页渲染缓存 ──────────────────────────────────────────
  //
  // 【要解决的问题】`AppState` 的通知很密（阅读页回写进度 260ms 一次，
  // 而书架在 `PageView` 里 keepAlive）。v1.24.2 只让 `arrangeShelf` 不重排，
  // 但每次通知仍然会把**整棵页面 widget 树重建一遍**：标题行、分类条 5 颗
  // 胶囊、可见的二十来个格子 …… 而这一切发生在书架根本看不见的时候，
  // 纯粹是白做 + 堆垃圾。用户感知到的就是「在别的页待一会儿回来，书架要
  // 顿一下」。
  //
  // 【怎么省】把上一次 build 出来的那棵 `PageChrome` 整个留住，下一帧先比对
  // 「渲染指纹」：指纹一字不差就直接返回**同一个 widget 实例**。Flutter 的
  // `updateChild` 遇到 `child.widget == newWidget`（同一对象）会直接复用整棵
  // 子树，一个 build 都不跑（已用临时探针反向验证：连推 10 次通知，子组件
  // build 次数纹丝不动；换一个不同实例才 +1）。
  //
  // 【指纹必须覆盖什么】任何会改变这棵树的输入：
  //   * 视图条件：分类 / 搜索词 / 四项筛选 / 排序 / 列表模式（[key] 串）；
  //   * 书单本身：逐位 `identical` 快照（与 [_arrangeCached] 同一套判据）；
  //   * 主题：`ThemeScope.watch` 的 revision（换肤必须重画）；
  //   * 几何：`MediaQuery` 的尺寸 / 内边距 / DPR / 文字缩放（转屏、分屏、
  //     系统字号都会变）；
  //   * 页内临时态：`_checking`（平板速览卡的「检查中…」）。
  //
  // 注意**不**把 `GlassQuality.revision` 放进来：顶部模糊带是
  // `ProgressiveBlurBand` 自己订阅的，它变了那条带自会重建；把玻璃档位塞进
  // 整页指纹只会让每次滚动开始 / 结束都把整页缓存打穿，得不偿失。
  Widget? _pageCache;
  List<ShelfItem> _pageCacheFor = const <ShelfItem>[];
  String _pageCacheKey = '';
  int _pageCacheTheme = -1;
  double _pageCacheDpr = 0;
  TextScaler _pageCacheScaler = TextScaler.noScaling;
  Size _pageCacheSize = Size.zero;
  EdgeInsets _pageCachePad = EdgeInsets.zero;

  /// 预览计数和应用筛选必须限定在同一分类、同一分组内。
  Iterable<ShelfItem> _candidates(List<ShelfItem> all) => all.where(
    (it) => shelfKindOf(it) == _kind && (_group.isEmpty || it.group == _group),
  );

  /// 当前网格的列数（与 [shelfGridDelegate] 的取值规则一致）。
  int _shelfColumns() {
    final s = MediaQuery.sizeOf(context);
    if (s.width >= 720 && s.width > s.height) return 6;
    final cols = ((s.width - 40) / (120 + 18)).ceil();
    return cols < 1 ? 1 : cols;
  }

  /// 当前网格每格的逻辑宽度（封面 `cacheWidth` 就是按它算的）。
  double _shelfCellWidth() {
    final s = MediaQuery.sizeOf(context);
    if (s.width >= 720 && s.width > s.height) {
      return (s.width - 40 - 18 * 5) / 6;
    }
    final cols = _shelfColumns();
    return (s.width - 40 - 18 * (cols - 1)) / cols;
  }

  /// 书架内搜索框的控制器与当前查询词。
  ///
  /// `_query` 只为界面服务（胶囊文案、空状态提示）；真正的筛选在
  /// `arrangeShelf` 里做，纯函数可单测。
  final TextEditingController _findCtrl = TextEditingController();
  String _query = '';

  /// 当前生效的筛选条件（作品状态 / 更新状态 / 字数 / 加入书架时间）。
  /// 只活在页面里，不落盘：下次打开应用回到「全部」，不会莫名少一批书。
  ShelfFilter _filter = ShelfFilter.none;

  /// 当前选中的自定义分组；空串 = 全部分组。只活在页面里，不落盘。
  String _group = '';

  /// 书架批量多选：打开后点书格是勾选，页面里的工具条可对选中的书批量置顶 / 分组 / 移除。
  /// 纯页面状态，不进缓存指纹以外的地方、不落盘。
  bool _selecting = false;
  final Set<String> _picked = <String>{};

  /// 上一次构建时的「视图指纹」：分类 / 排序 / 搜索词 / 筛选 / 列表模式。
  ///
  /// 这几样有一项变了，原来的滚动位置就没有意义了。真实场景：从 200 本里
  /// 滑到最底下，点搜索输入「三体」，命中 3 条 —— offset 还停在 4000，
  /// 会被夹到 3 条列表的底部，屏幕上只剩半张卡片，看着像「搜不到」。
  String _viewKey = '';

  /// 是否平板/展开的折叠屏。宽到能并排放两张卡时才启用平板专属区块。
  bool _wide = false;

  /// 检查更新的进度（平板速览卡上显示）。
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    // 边打边筛：`AndroidSearchBar` 没暴露 onChanged，挂 controller 监听。
    // 面板是 `showSheet` 弹的，底下的书架仍在这个 State 里，所以能看到
    // 结果实时变化——这是「找书」和「筛书」的区别所在。
    _findCtrl.addListener(_onFindChanged);
  }

  void _onFindChanged() {
    if (_findCtrl.text == _query) return;
    setState(() => _query = _findCtrl.text);
  }

  @override
  void dispose() {
    _findCtrl.removeListener(_onFindChanged);
    _findCtrl.dispose();
    _scrollIdle?.cancel();
    _scrollWatch.stop();
    // 页面没了就别把全局闸门卡在 true：那会让整个应用的封面都不加载。
    CoverFlowGate.setScrolling(false);
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        // 渲染指纹：任何会让这棵树变样的输入都必须进来，漏一个就显示旧数据。
        // 【为什么指纹放在这里而不是外层 build】`ListenableBuilder` 的 builder
        // 才是每次 `AppState` 通知都会重跑的那个函数；缓存命中就在这里直接
        // 返回上一帧那棵树的**同一实例**，`updateChild` 见同一对象即整棵跳过。
        final themeRev = ThemeScope.peek();
        final mq = MediaQuery.of(context);
        final key =
            '${_kind.name}|${app.shelfSort}|${app.shelfListMode}|$_query|'
            '${_filter.status}|${_filter.staleDays}|${_filter.wordBucket}|'
            '${_filter.addedDays}|$_group|$_checking|$_selecting|'
            '${_picked.join(",")}';
        final cached = _pageCache;
        if (cached != null &&
            key == _pageCacheKey &&
            themeRev == _pageCacheTheme &&
            mq.devicePixelRatio == _pageCacheDpr &&
            mq.size == _pageCacheSize &&
            mq.padding == _pageCachePad &&
            mq.textScaler == _pageCacheScaler &&
            _sameItems(app.shelf, _pageCacheFor)) {
          return cached;
        }
        _pageCacheKey = key;
        _pageCacheTheme = themeRev;
        _pageCacheDpr = mq.devicePixelRatio;
        _pageCacheSize = mq.size;
        _pageCachePad = mq.padding;
        _pageCacheScaler = mq.textScaler;
        _pageCacheFor = List<ShelfItem>.of(app.shelf);
        final all = app.shelf;
        final groups = app.shelfGroups;
        final counts = <ShelfKind, int>{
          ShelfKind.novel: 0,
          ShelfKind.light: 0,
          ShelfKind.comic: 0,
          ShelfKind.lit: 0,
        };
        for (final it in all) {
          final k = shelfKindOf(it);
          counts[k] = (counts[k] ?? 0) + 1;
        }
        // 没手动选过、当前分类又空着时，落到第一个有内容的分类。
        // build 里只改字段不 setState：这一帧用的就是新值，不会再触发重建。
        if (!_pickedByUser && (counts[_kind] ?? 0) == 0) {
          for (final k in ShelfKind.values) {
            if ((counts[k] ?? 0) > 0) {
              _kind = k;
              break;
            }
          }
        }
        // 先按分类取，再交给 arrangeShelf 排序 + 关键词 + 筛选面板。
        //
        // 顺序不能反：分类是「看哪一类」（决定顶部「继续阅读」要不要出），
        // 排序 / 筛选是「这一类内部怎么排、留哪些」（只影响列表）。
        final sort = shelfSortOf(app.shelfSort);
        final items = _arrangeCached(all, sort);
        // 首帧后只预热可见/近屏窗口，不再无条件扫整架字数或整架封面。
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _warmVisibleWindow();
        });
        // 书架封面「钉住」：把当前书架的全量封面地址交给 [CoverStore]，让它们
        // 的磁盘字节永不参与 LRU 淘汰 —— 「只取一次图，一直保存在书架里」。
        //
        // 增量 diff，key 集合没变就是一次 Set 比较（几百本几微秒），所以每帧调
        // 也没问题；放 here（而不是 postFrame）是为了首帧就钉住，赶在 cover_warm
        // 的回源扫描之前生效。
        //
        // v1.24.2 只在书单**真的**变了才重算：阅读页回写进度走 `saveSoon`
        // 每 260ms 通知一次，书架是 keepAlive 的（在 `PageView` 里），原来每次
        // 通知都要把几百本的 `book.coverUrl` 全取一遍 + 一遍 Set 比较，纯白做。
        // 判据与 [_arrangeCached] 同一套（逐位 identical）。
        if (!_sameItems(all, _pinnedSnapshot)) {
          _pinnedSnapshot = List<ShelfItem>.of(all);
          CoverStore.instance.pin(
            all.map((e) => e.book.coverUrl).where((u) => u.trim().isNotEmpty),
          );
        }
        // 平板 / 展开的折叠屏：短边够宽才把「书架速览」并排放出来。
        // 用宽度而不是 `MediaQuery.padding` 判断，横竖屏切换都能即时生效。
        _wide = MediaQuery.sizeOf(context).width >= 720;
        final pageSize = MediaQuery.sizeOf(context);
        // 格子逻辑宽度：本帧算一次，一屏格子共用。
        _warmCellW = app.shelfListMode ? 44 : _shelfCellWidth();
        // 【v1.26.98 平板】列表模式把整行收到 [Layout.listMaxWidth] 居中：
        // 原来一行「书名 …… 章节状态」在 1200dp 平板上横贯整屏，两端隔了半
        // 个屏。网格模式本身按列自适应（[shelfGridDelegate] 6 列），不需要。
        // [tabletSideInset] 在手机上恒返回 0，故手机端渲染完全不变。
        final listInset = app.shelfListMode ? tabletSideInset(context) : 0.0;
        // 标题 61 + 分类条 46；内容据此留首屏空白，滚动后从标题底下穿过去。
        final headH = all.isEmpty ? 66.0 : 112.0;
        final topInset = PageChrome.topInsetOf(context, headH);
        final filtering = _query.trim().isNotEmpty || _filter.active;
        // 最近读过、且有目录的那本，放到顶部当「继续阅读」卡片。
        //
        // 有筛选词 / 筛选条件时**不出**这张卡：它是「上次看到哪」的续读入口，
        // 跨分类生效，跟当前筛选无关；留着会让用户以为那也是筛选结果之一。
        ShelfItem? recent;
        if (!filtering) {
          for (final it in all) {
            if (it.totalChapters <= 0) continue;
            if (recent == null ||
                (ReadingQueue.started(it) && !ReadingQueue.started(recent)) ||
                (ReadingQueue.started(it) == ReadingQueue.started(recent) &&
                    it.updatedAt > recent.updatedAt)) {
              recent = it;
            }
          }
        }
        final showAside = _wide && items.isNotEmpty && !filtering;
        // 视图换了就回到顶部。放到下一帧做：这一帧的滚动位置还没按新内容
        // 重新夹取，现在就 jump 会和布局抢。
        final vk =
            '${_kind.name}|${app.shelfSort}|$_query|${app.shelfListMode}|'
            '${_filter.status}|${_filter.staleDays}|'
            '${_filter.wordBucket}|${_filter.addedDays}';
        if (vk != _viewKey) {
          final firstBuild = _viewKey.isEmpty;
          _viewKey = vk;
          // 换视图 = 换了一批书。队列里排着的都是「旧视图的下三行」，
          // 现在解它们全是白解（还占着解码名额和 IO）。整队丢掉，
          // 新视图的格子建出来会自己重新排。
          if (!firstBuild && _scroll.hasClients && _scroll.offset > 0) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
            });
          }
        }
        return _pageCache = PageChrome(
          headerHeight: headH,
          header: Column(
            // header 只占自身高度，否则会把整页点击吃掉。
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 10, 20, 12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text('书架', style: T.display),
                    const SizedBox(width: 10),
                    if (all.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 7),
                        child: Text('${all.length} 本', style: T.caption),
                      ),
                    const Spacer(),
                    GlasmioHeaderAction(
                      icon: IosIcons.history_rounded,
                      semanticLabel: '历史记录',
                      onTap: () => Navigator.of(context)
                          .push(
                            MaterialPageRoute<void>(
                              builder: (_) => const HistoryPage(),
                            ),
                          )
                          .then((_) {
                            if (mounted) setState(() {});
                          }),
                    ),
                    const SizedBox(width: 8),
                    // 书架内搜索：筛选面板按参考图只放条件，搜索单独给个入口，
                    // 不然书架里找一本老书就只能靠翻。
                    GlasmioHeaderAction(
                      icon: IosIcons.search_rounded,
                      semanticLabel: '在书架里找',
                      onTap: _openFind,
                    ),
                    const SizedBox(width: 8),
                    // 「＋」改成排序 / 导入 / 列表模式的入口：默认按阅读顺序，
                    // 点开是「按更新排序 / 导入小说 / 列表模式」。
                    GlasmioHeaderAction(
                      icon: IosIcons.swap_vert_rounded,
                      semanticLabel: '排序与更多',
                      onTap: _openShelfMenu,
                    ),
                  ],
                ),
              ),
              if (all.isNotEmpty) _kindBar(counts),
            ],
          ),
          content: items.isEmpty
              ? Padding(
                  padding: EdgeInsets.only(top: topInset),
                  child: all.isEmpty
                      ? EmptyHint(
                          icon: IosIcons.auto_stories_outlined,
                          title: '书架还空着',
                          hint: '可以到「找书」里搜一本，\n也可以直接把手机里的书导进来。',
                          action: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              GhostButton(
                                label: '导入本地书',
                                icon: IosIcons.add_rounded,
                                dense: true,
                                onTap: _import,
                              ),
                              const SizedBox(height: 8),
                              GhostButton(
                                label: '开始找书',
                                icon: IosIcons.search_rounded,
                                dense: true,
                                onTap: () => _jumpToSearch(context),
                              ),
                            ],
                          ),
                        )
                      // 有筛选条件却 0 条：书确实在，只是被自己筛掉了。
                      : filtering
                      ? EmptyHint(
                          icon: _query.trim().isNotEmpty
                              ? IosIcons.search_off_rounded
                              : IosIcons.filter_alt_off_outlined,
                          title: _query.trim().isNotEmpty
                              ? '没有匹配「$_query」'
                              : '筛选后没有书',
                          hint: _query.trim().isNotEmpty
                              ? '书架里没有书名或作者含这串字的书。\n换个词，或清掉筛选看全部。'
                              : '当前分类里没有同时满足这些条件的书。\n放宽一档，或直接重置。',
                          action: GhostButton(
                            label: '清掉筛选',
                            icon: IosIcons.close_rounded,
                            dense: true,
                            onTap: () => setState(() {
                              _findCtrl.clear();
                              _query = '';
                              _filter = ShelfFilter.none;
                            }),
                          ),
                        )
                      : EmptyHint(
                          icon: IosIcons.filter_alt_off_outlined,
                          title: '这里还没有书',
                          hint: _emptyHintOf(_kind),
                          action: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              GhostButton(
                                label: '导入本地书',
                                icon: IosIcons.add_rounded,
                                dense: true,
                                onTap: _import,
                              ),
                              const SizedBox(height: 8),
                              GhostButton(
                                label: '看小说',
                                icon: IosIcons.auto_stories_rounded,
                                dense: true,
                                onTap: () => setState(() {
                                  _pickedByUser = true;
                                  _kind = ShelfKind.novel;
                                }),
                              ),
                            ],
                          ),
                        ),
                )
              : NotificationListener<ScrollNotification>(
                  onNotification: _onShelfScroll,
                  // 【v1.26.58】书架也挂全站那条细滚动条：几百本时拖滑块比反
                  // 复甩快得多。它悬浮绘制，不吃列宽，也不挡书名。
                  child: IosScrollbar(
                    controller: _scroll,
                    child: CustomScrollView(
                      controller: _scroll,
                      slivers: [
                        if (recent != null || showAside)
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: EdgeInsets.fromLTRB(
                                20 + listInset,
                                topInset + 2,
                                20 + listInset,
                                0,
                              ),
                              // 平板上续读卡不要横贯整屏：和上方分类 / 筛选胶囊的
                              // **实际内容宽度**对齐，右边多出来的地方给「书架速览」。
                              child: _topRow(context, counts, recent, items),
                            ),
                          ),
                        if (groups.isNotEmpty)
                          SliverToBoxAdapter(
                            child: _groupBar(listInset, groups),
                          ),
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: EdgeInsets.fromLTRB(
                              20 + listInset,
                              (recent == null && !showAside) ? topInset : 10,
                              20 + listInset,
                              2,
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: RollingText(
                                    '${items.length} 本',
                                    style: T.section,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                IosPressable(
                                  onTap: _selecting ? _endSelect : _beginSelect,
                                  child: Container(
                                    height: Ios27Sizes.button,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: Ios27Spacing.tight,
                                    ),
                                    alignment: Alignment.center,
                                    child: Text(
                                      _selecting ? '完成' : '多选',
                                      style: Ios27Type.label.copyWith(
                                        color: _selecting
                                            ? AppColors.accent
                                            : AppColors.inkSoft,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: Ios27Spacing.tight),
                                if (app.recentDeletes.isNotEmpty && !_selecting) ...[
                                  IosPressable(
                                    onTap: _openRecentDeletes,
                                    child: SizedBox(
                                      height: Ios27Sizes.button,
                                      child: Center(
                                        child: Text(
                                          '最近删除',
                                          style: Ios27Type.label.copyWith(
                                            color: AppColors.inkSoft,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: Ios27Spacing.tight),
                                ],
                                IosPressable(
                                  onTap: _openReadingQueue,
                                  child: SizedBox(
                                    height: Ios27Sizes.button,
                                    child: Center(
                                      child: Text(
                                        '阅读清单',
                                        style: Ios27Type.label.copyWith(
                                          color: _selecting
                                              ? AppColors.inkSoft
                                              : AppColors.accent,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        if (_selecting)
                          SliverToBoxAdapter(child: _selectionBar(listInset)),
                        // 阅读打卡条：今天读了多久、连续多少天，点进阅读报告。
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: EdgeInsets.fromLTRB(
                              20 + listInset,
                              4,
                              20 + listInset,
                              0,
                            ),
                            child: const _ReadingCheckIn(),
                          ),
                        ),
                        if (app.shelfListMode)
                          SliverPadding(
                            padding: EdgeInsets.fromLTRB(
                              20 + listInset,
                              2,
                              20 + listInset,
                              PageChrome.bottomInsetOf(context),
                            ),
                            sliver: SliverList(
                              delegate: SliverChildBuilderDelegate(
                                (context, i) {
                                  if (i == items.length) {
                                    return Padding(
                                      key: const ValueKey<String>(_kImportCell),
                                      padding: const EdgeInsets.only(
                                        bottom: 10,
                                      ),
                                      child: _ImportRow(onTap: _import),
                                    );
                                  }
                                  final it = items[i];
                                  // 【不要自己再套 RepaintBoundary】`SliverChildBuilderDelegate`
                                  // 默认 `addRepaintBoundaries: true`，每个子项外面已经有
                                  // 一层了；这里再套一层等于每格两个边界（多一个 RenderObject
                                  // + 一次额外的图层分割），观感零收益。key 直接挂在最外层
                                  // 的 Padding 上，delegate 才读得到（它读的是 `child.key`）。
                                  final row = _ShelfListCell(
                                    item: it,
                                    order: i,
                                    selected: _picked.contains(it.book.id),
                                    onTap: () {
                                      if (_selecting) {
                                        _togglePick(it);
                                        return;
                                      }
                                      _open(
                                        context,
                                        it,
                                        heroTag: SharedTag.shelfListCover(
                                          it.book.id,
                                        ),
                                        originTag: SharedTag.shelfListCell(
                                          it.book.id,
                                        ),
                                      );
                                    },
                                    onLongPress: () => _menu(context, it),
                                  );
                                  // 头两屏错峰入场（与网格同一条规则）。
                                  return i < 12
                                      ? StaggerItem(
                                          key: ValueKey<String>(_cellKeyOf(it)),
                                          index: i,
                                          group: 'shelf-list:$_condKey',
                                          child: Padding(
                                            padding: const EdgeInsets.only(
                                              bottom: 10,
                                            ),
                                            child: row,
                                          ),
                                        )
                                      : Padding(
                                          key: ValueKey<String>(_cellKeyOf(it)),
                                          padding: const EdgeInsets.only(
                                            bottom: 10,
                                          ),
                                          child: row,
                                        );
                                },
                                childCount: items.length + 1,
                                findChildIndexCallback: (key) =>
                                    _indexOfKey(key, items),
                                // v1.24.6：书架格子全是 Stateless、没有任何子树用
                                // `AutomaticKeepAliveClientMixin`（全仓只有 shell 页面壳用），
                                // delegate 默认会为每个格子包
                                // `AutomaticKeepAlive(child: _SelectionKeepAlive(child: child))`
                                // —— 两个 StatefulWidget + 两个 State + 一个
                                // `NotificationListener<KeepAliveNotification>`，建在
                                // 「新格子滚进视口」这条热路径上，滚出去又整组销毁。
                                // 关掉它：书架不需要任何格子保活，滚动时少两套 State 的
                                // 创建/销毁 + 通知冒泡。
                                addAutomaticKeepAlives: false,
                              ),
                            ),
                          )
                        else
                          SliverPadding(
                            padding: EdgeInsets.fromLTRB(
                              20,
                              4,
                              20,
                              PageChrome.bottomInsetOf(context),
                            ),
                            sliver: SliverGrid.builder(
                              gridDelegate: shelfGridDelegate(pageSize),
                              itemCount: items.length + 1,
                              findChildIndexCallback: (key) =>
                                  _indexOfKey(key, items),
                              // v1.24.6：见列表分支的说明 —— 书架格子都是 Stateless、
                              // 没有任何 `AutomaticKeepAliveClientMixin`，这层
                              // `AutomaticKeepAlive` 纯属白建，且位于滚动建格热路径。
                              addAutomaticKeepAlives: false,
                              itemBuilder: (context, i) {
                                if (i == items.length) {
                                  return StaggerItem(
                                    key: const ValueKey<String>(_kImportCell),
                                    index: i,
                                    group: 'shelf-grid:$_condKey',
                                    child: _ImportCell(onTap: _import),
                                  );
                                }
                                // 入场动画只给头两屏：格子滚出视野会被回收，
                                // 每滚回来一次就重播一遍淡入（每格一个 saveLayer），
                                // 书架几十本时这是纯浪费。
                                //
                                // 【v1.32.0】从 `EnterIn` 换成 [StaggerItem]：
                                // 同样只给头 12 格，但「播过」记进了页面级的表里，
                                // 滚回来不再重播；分类 / 搜索条件一变（`_condKey`）
                                // 换一张表，新的一批书重新错峰入场。
                                final it = items[i];
                                // 【key 必须挂在最外层】`SliverChildBuilderDelegate`
                                // 读的是 `child.key`，它外面还会自己包一层
                                // `RepaintBoundary` + `KeyedSubtree`。以前这里把 key
                                // 挂在内层 `_ShelfCell` 上、外面又套了一个
                                // `RepaintBoundary`，于是 `child.key == null` ——
                                // `findChildIndexCallback` 全应用是**死的**，排序 /
                                // 筛选 / 搜索换一批结果时 Flutter 只能按位置复用
                                // element，封面被复用到了别的书上（每格都
                                // `didUpdateWidget` 换 url → 重新取图），这正是
                                // 「一加载就卡」的一部分。
                                //
                                // 也不要自己再套 RepaintBoundary：delegate 的
                                // `addRepaintBoundaries` 默认就是 true。
                                final cell = _ShelfCell(
                                  key: ValueKey<String>(_cellKeyOf(it)),
                                  item: it,
                                  coverW: _warmCellW,
                                  order: i,
                                  selected: _picked.contains(it.book.id),
                                  onTap: () {
                                    if (_selecting) {
                                      _togglePick(it);
                                      return;
                                    }
                                    _open(
                                      context,
                                      it,
                                      heroTag: SharedTag.shelfCover(it.book.id),
                                      originTag: SharedTag.shelfCell(
                                        it.book.id,
                                      ),
                                    );
                                  },
                                  onLongPress: () => _menu(context, it),
                                );
                                return i < 12
                                    ? StaggerItem(
                                        key: ValueKey<String>(_cellKeyOf(it)),
                                        index: i,
                                        group: 'shelf-grid:$_condKey',
                                        child: cell,
                                      )
                                    : cell;
                              },
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
        );
      },
    );
  }

  /// 顶部「继续阅读」+ 平板专属「书架速览」。
  ///
  /// 手机只有一张续读卡；平板把右侧那片原来空着的地方用统计和检查更新填上，
  /// 这两块只在 `_wide` 为真时出现，手机端布局与以前一致。
  Widget _topRow(
    BuildContext context,
    Map<ShelfKind, int> counts,
    ShelfItem? recent,
    List<ShelfItem> items,
  ) {
    final card = recent == null
        ? null
        : _ContinueCard(
            item: recent,
            onTap: () => _open(
              context,
              recent,
              heroTag: SharedTag.shelfContinueCover(recent.book.id),
              originTag: SharedTag.shelfContinueCell(recent.book.id),
            ),
          );
    // 手机卡片直接跟随内容区，省去每次重建时的五次文本测量。
    if (!_wide) return card ?? const SizedBox.shrink();
    final kindW = _kindBarContentWidth(counts);
    return LayoutBuilder(
      builder: (context, c) {
        const gap = 12.0;
        // 两张卡固定同高。不用 IntrinsicHeight：续读卡里的 `Cover` 走
        // LayoutBuilder 取尺寸，IntrinsicHeight 量它会直接断言失败。
        final rowH =
            112.0 *
            MediaQuery.textScalerOf(context).scale(14).clamp(14, 28) /
            14;
        final cardW = kindW > c.maxWidth * 0.62 ? c.maxWidth * 0.62 : kindW;
        final rest = c.maxWidth - cardW - gap;
        return SizedBox(
          height: rowH,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (card != null) ...[
                SizedBox(width: cardW, child: card),
                SizedBox(width: gap),
              ],
              if (rest >= 180)
                Expanded(
                  child: _ShelfAside(
                    items: items,
                    checking: _checking,
                    onCheck: _checkUpdates,
                    onOpen: (b) => _open(context, b),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  /// 分组条：只有真建过分组才出现，否则书架跟以前完全一样。
  Widget _groupBar(double listInset, List<String> groups) {
    return SizedBox(
      height: 36,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.fromLTRB(20 + listInset, 0, 20, 0),
        children: [
          _groupChip('全部', ''),
          for (final g in groups) _groupChip(g, g),
        ],
      ),
    );
  }

  Widget _groupChip(String label, String value) {
    final on = _group == value;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Pressable(
        onTap: () => setState(() => _group = value),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 13),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: on ? AppColors.accentSoft : AppColors.surfaceAlt,
            borderRadius: Ios27Radii.radius(Ios27Radii.pill),
          ),
          child: Text(
            label,
            style: Ios27Type.label.copyWith(
              color: on ? AppColors.accent : AppColors.inkSoft,
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openReadingQueue() async {
    final item = await showSheet<ShelfItem>(
      context,
      const _ReadingQueueSheet(),
    );
    if (!mounted || item == null) return;
    await _open(context, item);
  }

  /// 手动检查绕过 20 分钟节流。失败时恢复入口，允许重试。
  Future<void> _checkUpdates() async {
    if (_checking) return;
    setState(() => _checking = true);
    final msg = await _refreshShelf();
    if (!mounted) return;
    setState(() => _checking = false);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(msg),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
        ),
      );
  }

  String _emptyHintOf(ShelfKind k) => switch (k) {
    ShelfKind.light => '轻小说来自「文库」那套书源，\n在找书页切到文库源就能加进来。',
    ShelfKind.comic => '漫画来自图源，\n在找书页切到漫画分类搜一本。',
    ShelfKind.lit => '文献来自「文献库」，\n也可以在书架右上角直接导入 PDF / EPUB。',
    _ => '换一个分类看看，\n或者到「找书」里加一本。',
  };

  /// 分类条：小说 / 轻小说 / 漫画 / 文献，带数量，尾巴接「筛选」。
  ///
  /// 数量为 0 的也保留——用户需要知道「这类是空着」而不是「这类不存在」。
  ///
  /// 前四颗是「看哪一类」，分隔线后面是「这一类留哪些」：排序搬到了右上角
  /// 菜单（按更新 / 按阅读），这里只留筛选，语义不再混在一起。
  Widget _kindBar(Map<ShelfKind, int> counts) {
    const labels = {
      ShelfKind.novel: '小说',
      ShelfKind.light: '轻小说',
      ShelfKind.comic: '漫画',
      ShelfKind.lit: '文献',
    };
    final hasQuery = _query.trim().isNotEmpty;
    return SizedBox(
      height: 46,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(20, 2, 20, 8),
        // v1.24.6：这几颗胶囊是固定的（4 分类 + 分隔 + 筛选），没有任何
        // `AutomaticKeepAliveClientMixin`。`ListView(children:)` 走
        // `SliverChildListDelegate`，默认会给每颗都包一层
        // `AutomaticKeepAlive + _SelectionKeepAlive`（两个 StatefulWidget），
        // 纯白建 —— 关掉。
        addAutomaticKeepAlives: false,
        children: [
          for (final k in ShelfKind.values)
            _kindChip(labels[k]!, counts[k] ?? 0, _kind == k, () {
              if (_kind != k) {
                if (_scroll.hasClients) _scroll.jumpTo(0);
                _pickedByUser = true;
                setState(() => _kind = k);
              }
            }),
          // 分隔：前四颗是分类，后面是这一类内部的筛选
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Center(
              child: Container(width: 0.5, height: 18, color: AppColors.line),
            ),
          ),
          IosPill(
            label: _filter.active ? '筛选 ${_filter.activeCount}' : '筛选',
            icon: IosIcons.tune_rounded,
            active: _filter.active,
            onTap: _openFilter,
          ),
          if (hasQuery)
            Padding(
              padding: const EdgeInsets.only(left: 8),
              child: IosPill(
                label: '「$_query」',
                icon: IosIcons.close_rounded,
                active: true,
                onTap: () {
                  // clear() 会走 controller 监听里的 setState。
                  _findCtrl.clear();
                },
              ),
            ),
        ],
      ),
    );
  }

  /// 分类条里那几颗胶囊的**实际内容宽度**（不含左右 20 的页边距）。
  ///
  /// 「继续阅读」卡要和这条胶囊行同宽，不能拍一个 360/400 的魔法数字：
  /// 分类数、胶囊数字、筛选文案都会变，定死就会一会儿长一会儿短。
  double _kindBarContentWidth(Map<ShelfKind, int> counts) {
    const labels = {
      ShelfKind.novel: '小说',
      ShelfKind.light: '轻小说',
      ShelfKind.comic: '漫画',
      ShelfKind.lit: '文献',
    };
    final scaler = MediaQuery.textScalerOf(context);
    // 未选中 500、选中 600；按 600 量取最大值，差一两只差零点几像素。
    final style = Ios27Type.label.copyWith(
      fontSize: 13,
      fontWeight: FontWeight.w600,
    );
    double textW(String text) {
      final tp = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: TextDirection.ltr,
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      final w = tp.width;
      tp.dispose();
      return w;
    }

    var width = 0.0;
    for (final k in ShelfKind.values) {
      final n = counts[k] ?? 0;
      final label = n > 0 ? '${labels[k]} $n' : labels[k]!;
      // IosPill 左右各 15 padding + 分类颗右侧 8 间距
      width += textW(label) + 30 + 8;
    }
    // 分隔线：右 8 间距 + 0.5 线宽
    width += 8.5;
    // 筛选胶囊：图标 15 + 间距 6 + 左右各 15，右侧没有间距
    final filterLabel = _filter.active ? '筛选 ${_filter.activeCount}' : '筛选';
    width += textW(filterLabel) + 30 + 21;
    return width;
  }

  /// 书架右上角菜单：「按更新排序 / 按阅读排序」＋「导入小说」＋「列表模式」。
  ///
  /// 原来这里是个「＋」直接跳文件选择器。用户现在要的是「先给排序入口，
  /// 导入收进菜单」——点一下在两种排序之间翻，标签跟着变。
  Future<void> _openShelfMenu() async {
    final sort = shelfSortOf(app.shelfSort);
    final act = await showSheet<String>(
      context,
      Padding(
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _shelfSheetTile(
              IosIcons.swap_vert_rounded,
              sort.shelfMenuLabel,
              () => Navigator.pop(context, 'sort'),
            ),
            _shelfSheetTile(
              IosIcons.file_upload_outlined,
              '导入小说',
              () => Navigator.pop(context, 'import'),
            ),
            _shelfSheetTile(
              app.shelfListMode
                  ? IosIcons.grid_view_rounded
                  : IosIcons.format_list_bulleted_rounded,
              app.shelfListMode ? '网格模式' : '列表模式',
              () => Navigator.pop(context, 'list'),
              trailing: app.shelfListMode
                  ? Icon(
                      IosIcons.check_rounded,
                      size: 17,
                      color: AppColors.accent,
                    )
                  : null,
            ),
          ],
        ),
      ),
    );
    if (!mounted || act == null) return;
    switch (act) {
      case 'sort':
        app.shelfSort =
            (sort == ShelfSort.updated ? ShelfSort.recent : ShelfSort.updated)
                .index;
        await app.save();
        if (mounted) setState(() {});
        break;
      case 'import':
        await _import();
        break;
      case 'list':
        app.shelfListMode = !app.shelfListMode;
        await app.save();
        if (mounted) setState(() {});
        break;
    }
  }

  /// 书架内搜索：单独一个入口，边打边筛。
  Future<void> _openFind() async {
    await showSheet<void>(
      context,
      Padding(
        // 键盘避让交给 showSheet 统一处理，避免重复抬升。
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 2, 4, 12),
              child: Row(
                children: [
                  Text('在书架里找', style: T.section),
                  const Spacer(),
                  if (_query.trim().isNotEmpty)
                    Pressable(
                      onTap: () => _findCtrl.clear(),
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Text('清掉', style: T.caption),
                      ),
                    ),
                ],
              ),
            ),
            AndroidSearchBar(
              controller: _findCtrl,
              autofocus: true,
              hintText: '书名 / 作者 / 来源',
              // AndroidSearchBar 没有 `onChanged`；挂 controller 监听，
              // 边打边筛（书架就在面板底下，能立刻看到结果变化）。
              onClear: () => setState(() => _query = ''),
            ),
          ],
        ),
      ),
    );
  }

  /// 筛选面板：作品状态 / 更新状态 / 作品字数 / 加入书架时间，四组单选。
  ///
  /// 面板里改的是 [draft]，点「确定(N)本」才落到页面上——用户可以随便点着
  /// 看 N 怎么变，不想要直接下拉关掉，筛选条件不会被动过。
  Future<void> _openFilter() async {
    // 分类、分组、关键词在面板打开期间不变。只做一次快照，点选时只计数，
    // 不再为了取 length 重排整批书或重复匹配关键词。
    final base = matchingShelf(
      _candidates(app.shelf),
      query: _query,
    ).toList(growable: false);
    var draft = _filter;
    final picked = await showSheet<ShelfFilter>(
      context,
      StatefulBuilder(
        builder: (context, setSheet) {
          int countOf(ShelfFilter f) => matchingShelf(
            base,
            filter: f,
            fallbackWan: (it) => app.wordFallbackWan(it.book),
          ).length;
          void pick(ShelfFilter next) => setSheet(() => draft = next);
          return Container(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.66,
            ),
            padding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Text('筛选', style: T.section),
                    const Spacer(),
                    Pressable(
                      onTap: () => pick(ShelfFilter.none),
                      child: Padding(
                        padding: const EdgeInsets.all(6),
                        child: Text('重置', style: T.caption),
                      ),
                    ),
                  ],
                ),
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.only(top: 4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _filterGroup('作品状态', [
                          _filterChip(
                            '连载中',
                            draft.status == ShelfRunStatus.ongoing,
                            () => pick(
                              draft.copyWith(
                                status: draft.status == ShelfRunStatus.ongoing
                                    ? null
                                    : ShelfRunStatus.ongoing,
                              ),
                            ),
                          ),
                          _filterChip(
                            '完结',
                            draft.status == ShelfRunStatus.finished,
                            () => pick(
                              draft.copyWith(
                                status: draft.status == ShelfRunStatus.finished
                                    ? null
                                    : ShelfRunStatus.finished,
                              ),
                            ),
                          ),
                        ]),
                        _filterGroup('更新状态', [
                          for (final d in const [7, 30, 90, 180, 360])
                            _filterChip(
                              '$d天无更新',
                              draft.staleDays == d,
                              () => pick(
                                draft.copyWith(
                                  staleDays: draft.staleDays == d ? null : d,
                                ),
                              ),
                            ),
                        ]),
                        _filterGroup('作品字数', [
                          for (var i = 0; i < kShelfWordBuckets.length; i++)
                            _filterChip(
                              kShelfWordBuckets[i].label,
                              draft.wordBucket == i,
                              () => pick(
                                draft.copyWith(
                                  wordBucket: draft.wordBucket == i ? null : i,
                                ),
                              ),
                            ),
                        ]),
                        _filterGroup('加入书架时间', [
                          for (final o in const [
                            (30, '一个月前'),
                            (180, '6个月前'),
                            (365, '一年前'),
                          ])
                            _filterChip(
                              o.$2,
                              draft.addedDays == o.$1,
                              () => pick(
                                draft.copyWith(
                                  addedDays: draft.addedDays == o.$1
                                      ? null
                                      : o.$1,
                                ),
                              ),
                            ),
                        ]),
                        const SizedBox(height: 4),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Pressable(
                  onTap: () => Navigator.pop(context, draft),
                  scale: 0.98,
                  child: Container(
                    height: 48,
                    alignment: Alignment.center,
                    decoration: ShapeDecoration(
                      color: AppColors.accent,
                      shape: const StadiumBorder(),
                    ),
                    child: Text(
                      '确定(${countOf(draft)})本',
                      style: const TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
    if (!mounted || picked == null) return;
    setState(() => _filter = picked);
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  Widget _filterGroup(String title, List<Widget> chips) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 2, bottom: 8),
            child: Text(
              title,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.2,
                color: AppColors.inkSoft,
              ),
            ),
          ),
          Wrap(spacing: 8, runSpacing: 8, children: chips),
        ],
      ),
    );
  }

  Widget _filterChip(String label, bool active, VoidCallback onTap) =>
      IosPill(label: label, active: active, onTap: onTap);

  Widget _kindChip(String label, int n, bool active, VoidCallback onTap) {
    // 系统胶囊：低饱和填充、无描边、按下有即时弹簧反馈。
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: IosPill(
        label: n > 0 ? '$label $n' : label,
        active: active,
        onTap: onTap,
      ),
    );
  }

  void _jumpToSearch(BuildContext context) {
    // 直接用 Navigator 不合适，这里通过全局回调切换 tab
    switchToTab?.call(2);
  }

  /// 书架标题右边的「＋」：直接从系统文件选择器导入。
  ///
  /// 导入后按文件类型归到对应分类并切过去——用户刚加完就看不到东西是最
  /// 容易以为「没导进去」的情形（文献最常踩，因为它默认不在「小说」页）。
  Future<void> _import() async {
    final picked = await Native.pickFile();
    if (picked == null || !mounted) return;

    // 先抓住 Navigator / Messenger：下面有两段 await，等回来时传进来的这个
    // context 可能已经失效（格子被回收、页面被换掉），再拿它 pop / 弹提示
    // 会抛「looking up a deactivated widget's ancestor」。
    final messenger = ScaffoldMessenger.of(context);

    // 导入一本书要真写几百上千个文件（2500 章实测两三秒，手机上更久）。
    // 一直显示「正在解析…」等于告诉用户「卡住了」；这里把写盘进度接出来，
    // 至少让数字在动。
    final progress = ValueNotifier<String>('正在解析…');
    var live = true;
    void reportWrite(int done, int total) {
      if (!live || total <= 0) return;
      progress.value = '正在写入 $done/$total 章…';
    }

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
              content: Row(
                children: [
                  const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 14),
                  Flexible(
                    child: ValueListenableBuilder<String>(
                      valueListenable: progress,
                      builder: (_, text, _) => Text(text),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );

    void closeDialog() {
      final c = dlgCtx;
      if (c != null && c.mounted) {
        Navigator.of(c).pop();
      } else {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          final c2 = dlgCtx;
          if (c2 != null && c2.mounted) Navigator.of(c2).pop();
        });
      }
    }

    try {
      final r = await app.importLocalFile(picked, onWrite: reportWrite);
      live = false;
      closeDialog();
      if (!mounted) return;
      // 导入的是什么就直接切到那个分类
      final k = shelfKindOf(ShelfItem(book: r.book));
      if (mounted) {
        setState(() {
          _pickedByUser = true;
          _kind = k;
        });
      }
      if (_scroll.hasClients) _scroll.jumpTo(0);
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(r.message),
            behavior: SnackBarBehavior.floating,
            duration: const Duration(seconds: 3),
          ),
        );
    } catch (e) {
      live = false;
      closeDialog();
      if (!mounted) return;
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              '导入失败：${e.toString().replaceFirst('FormatException: ', '')}',
            ),
            behavior: SnackBarBehavior.floating,
          ),
        );
    } finally {
      live = false;
      // 等弹窗退场动画结束再释放，避免退场帧里 ValueListenableBuilder 读到已销毁对象。
      unawaited(
        Future<void>.delayed(
          const Duration(milliseconds: 500),
          progress.dispose,
        ),
      );
    }
  }

  /// 打开书架上的一本书。
  ///
  /// [heroTag] 是「被点的那个封面」的 Hero 标签：进详情页时两边靠它配对。
  /// [originTag] 是同一个封面的 zoom 源标签：进阅读器 / 听书 / 文献详情这类
  /// **目的页没有封面可配对**的页面时，整页从这一块里长出来（iOS 18 zoom）。
  /// 两者都按入口（网格 / 列表 / 续读卡）各带前缀，避免同一页里 tag 撞车。
  Future<void> _open(
    BuildContext context,
    ShelfItem item, {
    String? heroTag,
    String? originTag,
  }) async {
    // 音频源的书（Legado bookSourceType=1）没有正文可读，进阅读器只会报
    // 「书源已被删除」或拿到一页空文本。统一送去听书页。
    if (item.book.mediaType == MediaKind.audio) {
      if (originTag != null) SharedOrigin.mark(originTag);
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => ListenBookPage(
            book: item.book,
            source: sources.sourceByUrl(item.book.sourceUrl),
          ),
        ),
      );
      return;
    }
    // 文献条目：EPUB / TXT 有正文，直接进阅读器；PDF / DOC / CAJ 这类
    // 版式文档没有章节（chapterCount 存的是页数），先看详情页，从那里
    // 决定读 / 加书架 / 分享。
    if (item.book.sourceUrl == 'lit') {
      final ext = item.book.kind.trim().toLowerCase();
      final readable = ext == 'epub' || ext == 'txt';
      if (!readable || item.totalChapters == 0) {
        if (originTag != null) SharedOrigin.mark(originTag);
        await Navigator.of(
          context,
        ).push(MaterialPageRoute(builder: (_) => LitDetailPage(shelf: item)));
        return;
      }
    }
    if (item.totalChapters == 0) {
      // 点封面进详情页：先把详情页那个档位（92dp→288）解好，Hero 飞行帧里
      // 就不必再解一次 —— 否则「飞到了、停在那，又闪一下」。搜索页 / 推荐页
      // 都做了这一步，书架这里以前漏了，是最常走的入口反而没有。
      unawaited(
        prefetchHeroCover(context, item.book.coverUrl, kBookDetailCoverWidth),
      );
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => DetailPage(book: item.book, coverHeroTag: heroTag),
        ),
      );
      return;
    }
    // 阅读器里没有封面可配对：整页从被点的这一块里长出来。
    if (originTag != null) SharedOrigin.mark(originTag);
    await Navigator.of(context).push(
      MaterialPageRoute(
        // 从书架进入必须带上上次读到的章，否则永远从第 0 章开
        builder: (_) => item.book.isComic
            ? ComicPage(item: item, startIndex: item.chapterIndex)
            : ReaderPage(item: item, startIndex: item.chapterIndex),
      ),
    );
  }

  Future<void> _menu(BuildContext context, ShelfItem item) async {
    await showSheet(
      context,
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _shelfSheetTile(IosIcons.menu_book_outlined, '书籍详情', () async {
              Navigator.pop(context);
              if (item.book.sourceUrl == 'lit') {
                await Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => LitDetailPage(shelf: item)),
                );
                return;
              }
              await Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => DetailPage(book: item.book)),
              );
            }),
            _shelfSheetTile(
              item.pinned ? IosIcons.pin_solid_rounded : IosIcons.pin_rounded,
              item.pinned ? '取消置顶' : '置顶到最前',
              () async {
                Navigator.pop(context);
                await app.setShelfPinned(item.book, !item.pinned);
              },
            ),
            _shelfSheetTile(
              IosIcons.folder_open_rounded,
              item.group.isEmpty ? '移动到分组…' : '分组：${item.group}',
              () async {
                Navigator.pop(context);
                await _pickGroup({item.book.id}, single: item);
              },
            ),
            _shelfSheetTile(
              IosIcons.collections_bookmark_rounded,
              '加入书单…',
              () async {
                Navigator.pop(context);
                await showAddToCollectionSheet(context, item.book);
              },
            ),
            if (item.book.sourceUrl != 'lit')
              _shelfSheetTile(IosIcons.download_rounded, '下载 / 分享', () async {
                Navigator.pop(context);
                await _openIo(context, item);
              }),
            _shelfSheetTile(IosIcons.delete_outline_rounded, '移出书架', () async {
              Navigator.pop(context);
              final rec = await app.removeFromShelf(item.book);
              _snackUndo(rec, '已将《${item.book.name}》移出书架');
            }, danger: true),
          ],
        ),
      ),
    );
  }

  /// 下载 / 分享一站式面板。
  ///
  /// 书架长按不再单独给一个「分享」——分享和下载是同一件事的两半：
  /// 面板里看得到「已下载 x/y 章」，点分享已下载的直接发、缺的自动补齐。
  Future<void> _openIo(BuildContext context, ShelfItem item) async {
    await showBookIo(context, item);
  }

  /// 分组选择：已有分组点一下就好，也可以直接敲一个新名字。
  // ── 书架批量多选 ────────────────────────────────────────────────────
  void _beginSelect() {
    setState(() {
      _selecting = true;
      _picked.clear();
    });
  }

  void _endSelect() {
    setState(() {
      _selecting = false;
      _picked.clear();
    });
  }

  void _togglePick(ShelfItem it) {
    setState(() {
      final id = it.book.id;
      if (!_picked.remove(id)) _picked.add(id);
    });
  }

  Future<void> _bulkPin() async {
    if (_picked.isEmpty) return;
    await app.editShelf(_picked, pinned: true);
    if (mounted) _endSelect();
  }

  Future<void> _bulkGroup() => _pickGroup(Set.of(_picked));

  Future<void> _bulkDelete() async {
    // 确认弹窗期间书架仍可能更新，操作仅针对弹窗里确认过的 ID。
    final picked = _picked
        .where((id) => app.shelfItemForId(id) != null)
        .toSet();
    if (picked.isEmpty) return;
    final n = picked.length;
    final ok = await showSheet<bool>(
      context,
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, 4, 10),
              child: Text(
                '把选中的 $n 本从书架移除？',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: AppColors.ink,
                ),
              ),
            ),
            _shelfSheetTile(
              IosIcons.delete_outline_rounded,
              '移除 $n 本',
              () => Navigator.pop(context, true),
              danger: true,
            ),
            _shelfSheetTile(
              IosIcons.close_rounded,
              '算了',
              () => Navigator.pop(context, false),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    final rec = await app.removeShelfItems(picked);
    if (mounted) _endSelect();
    _snackUndo(rec, '已将 $n 本移出书架');
  }

  /// 删除后的「撤销」条：挂在根 ScaffoldMessenger 上，离开书架页也还在；
  /// 同时这条记录会留在「最近删除」里（随 state.json 持久化，重启后仍在）。
  void _snackUndo(UndoRecord? rec, String message) {
    if (rec == null) return;
    showUndoSnack(rec: rec, message: message, onUndo: (r) => app.undoDelete(r));
  }

  String _undoKindLabel(UndoKind k) => switch (k) {
    UndoKind.shelf => '书架',
    UndoKind.bookmark => '书签',
    UndoKind.underline => '划线',
    UndoKind.searchHistory => '搜索历史',
  };

  /// 「最近删除」面板：列出仍可恢复的删除记录，点一条就恢复。
  Future<void> _openRecentDeletes() async {
    await showSheet<void>(
      context,
      StatefulBuilder(
        builder: (sheetCtx, setSheet) {
          final list = app.recentDeletes;
          return Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
                  child: Row(
                    children: [
                      Text('最近删除', style: T.section),
                      const Spacer(),
                      Text('点一条即可恢复', style: T.caption),
                    ],
                  ),
                ),
                if (list.isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 16, 4, 16),
                    child: Text('没有可恢复的内容', style: T.caption),
                  )
                else
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 320),
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final r in list)
                            _shelfSheetTile(
                              IosIcons.undo_rounded,
                              '${_undoKindLabel(r.kind)} · ${r.label}',
                              () async {
                                final done = await app.undoDelete(r);
                                if (sheetCtx.mounted) setSheet(() {});
                                toast(done != null
                                    ? '已恢复：${r.label}'
                                    : '这条已无法恢复');
                              },
                            ),
                        ],
                      ),
                    ),
                  ),
                _shelfSheetTile(
                  IosIcons.close_rounded,
                  '关闭',
                  () => Navigator.of(sheetCtx).pop(),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _selectionBar(double listInset) {
    final n = _picked.length;
    return Padding(
      padding: EdgeInsets.fromLTRB(20 + listInset, 2, 20 + listInset, 2),
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 4, 6, 4),
        decoration: ShapeDecoration(
          color: AppColors.accentSoft,
          shape: Ios27Radii.shape(Ios27Radii.md),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                n == 0 ? '点一下书格来勾选' : '已选 $n 本',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.ink,
                ),
              ),
            ),
            if (n > 0) ...[
              _selAction('置顶', _bulkPin),
              _selAction('分组', _bulkGroup),
              _selAction('移除', _bulkDelete),
            ],
          ],
        ),
      ),
    );
  }

  Widget _selAction(String label, VoidCallback onTap) {
    return Pressable(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: AppColors.accent,
          ),
        ),
      ),
    );
  }

  Future<void> _pickGroup(Set<String> ids, {ShelfItem? single}) async {
    if (ids.isEmpty) return;
    final picked = await showSheet<String>(
      context,
      ShelfGroupSheet(groups: app.shelfGroups, currentGroup: single?.group),
    );
    if (picked == null) return;
    await app.editShelf(ids, group: picked);
    if (single == null && mounted) _endSelect();
  }
}

class ShelfGroupSheet extends StatefulWidget {
  const ShelfGroupSheet({super.key, required this.groups, this.currentGroup});

  /// 已有分组，按首次出现顺序展示。
  final List<String> groups;

  /// 单本移动时传入当前分组（空串表示未分组）；批量移动时传 null。
  final String? currentGroup;

  @override
  State<ShelfGroupSheet> createState() => _ShelfGroupSheetState();
}

const int kShelfGroupNameMaxLength = 40;

class _ShelfGroupSheetState extends State<ShelfGroupSheet> {
  late final TextEditingController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.currentGroup ?? '');
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  bool get _canRemove =>
      widget.currentGroup == null || widget.currentGroup!.isNotEmpty;

  void _finish(String group) => Navigator.of(context).pop(group);

  void _submit(String value) {
    final name = value.trim();
    // 批量移动时，在新分组输入框直接回车但没填名字，按取消处理；
    // 单本移动时清空名称提交则等于移出分组。
    if (widget.currentGroup == null && name.isEmpty) {
      Navigator.of(context).pop();
    } else {
      _finish(name);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.groups.isNotEmpty)
            Flexible(
              // 分组多时只滚动列表本身；输入框和「移出分组」固定留在
              // 面板底部，键盘弹起后仍然看得到、点得到。
              child: SingleChildScrollView(
                key: const ValueKey('shelf-group-list'),
                physics: const ClampingScrollPhysics(),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final g in widget.groups)
                      _shelfSheetTile(
                        IosIcons.folder_open_rounded,
                        g,
                        () => _finish(g),
                        trailing: widget.currentGroup == g
                            ? Text(
                                '当前',
                                style: Ios27Type.label.copyWith(
                                  color: AppColors.accent,
                                ),
                              )
                            : null,
                      ),
                  ],
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
            child: TextField(
              key: const ValueKey('shelf-group-name-field'),
              controller: _ctrl,
              autofocus: widget.groups.isEmpty,
              maxLength: kShelfGroupNameMaxLength,
              textInputAction: TextInputAction.done,
              onSubmitted: _submit,
              decoration: InputDecoration(
                hintText: widget.currentGroup == null
                    ? '新分组名，选中的书都移进去'
                    : '新分组名，比如「睡前」「考据」',
                border: InputBorder.none,
                counterText: '',
                isDense: true,
                hintStyle: TextStyle(fontSize: 14, color: AppColors.inkFaint),
              ),
              style: TextStyle(fontSize: 15, color: AppColors.ink),
            ),
          ),
          if (_canRemove)
            _shelfSheetTile(
              IosIcons.delete_outline_rounded,
              '移出分组',
              () => _finish(''),
              key: const ValueKey('shelf-group-remove'),
              danger: true,
            ),
        ],
      ),
    );
  }
}

Widget _shelfSheetTile(
  IconData icon,
  String label,
  VoidCallback onTap, {
  Key? key,
  bool danger = false,
  Widget? trailing,
}) {
  return Pressable(
    key: key,
    onTap: onTap,
    scale: 0.99,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 15),
      child: Row(
        children: [
          Icon(
            icon,
            size: 20,
            color: danger ? AppColors.danger : AppColors.inkSoft,
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w500,
                color: danger ? AppColors.danger : AppColors.ink,
              ),
            ),
          ),
          if (trailing != null) ...[const SizedBox(width: 12), trailing],
        ],
      ),
    ),
  );
}

Future<String> _refreshShelf() async {
  if (ShelfSync.running) return '书架正在检查更新';
  if (app.shelf.every((it) => it.book.isLocal)) return '本地书籍无需检查更新';
  try {
    final count = await ShelfSync.runOnce(force: true);
    return count > 0 ? '发现 $count 本书有新章节' : '本次未发现新章节';
  } catch (_) {
    return '检查未完成，请稍后重试';
  }
}

String _progressUnit(ShelfItem it) {
  if (it.book.isComic) return '话';
  final ext = it.book.kind.trim().toLowerCase();
  return it.book.sourceUrl == 'lit' && ext != 'epub' && ext != 'txt'
      ? '页'
      : '章';
}

String _shelfSubtitle(ShelfItem it) {
  final n = it.totalChapters;
  final unit = _progressUnit(it);
  if (unit == '页') {
    final ext = it.book.kind.trim().toUpperCase();
    final label = ext.isEmpty ? '文献' : ext;
    return n > 0 ? '$label · $n 页' : '$label · 未打开';
  }
  if (n <= 0) return '未加载目录';
  if (!ReadingQueue.started(it)) return '共 $n $unit';
  return it.currentChapter?.name ??
      '第 ${(it.chapterIndex + 1).clamp(1, n)} $unit · 共 $n $unit';
}

class _ReadingQueueSheet extends StatefulWidget {
  const _ReadingQueueSheet();

  @override
  State<_ReadingQueueSheet> createState() => _ReadingQueueSheetState();
}

class _ReadingQueueSheetState extends State<_ReadingQueueSheet> {
  late ReadingQueue _tab = app.shelf.any(ReadingQueue.started)
      ? ReadingQueue.recent
      : ReadingQueue.waiting;
  bool _busy = false;
  String? _feedback;

  Future<void> _check() async {
    if (_busy) return;
    setState(() => _busy = true);
    final result = await _refreshShelf();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _feedback = result;
    });
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final screen = MediaQuery.sizeOf(context);
    return SizedBox(
      height: (screen.height * .67).clamp(0, 630).toDouble(),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '阅读清单',
                    style: T.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                IosPressable(
                  onTap: _busy ? null : _check,
                  child: SizedBox(
                    height: 44,
                    child: Row(
                      children: [
                        Icon(
                          IosIcons.refresh_rounded,
                          color: AppColors.accent,
                          size: 17,
                        ),
                        const SizedBox(width: 5),
                        Text(
                          _busy ? '检查中…' : '检查更新',
                          style: Ios27Type.label.copyWith(
                            color: AppColors.accent,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            MediaQuery.withClampedTextScaling(
              maxScaleFactor: 1.25,
              child: IosSegmented<ReadingQueue>(
                values: ReadingQueue.values,
                groupValue: _tab,
                label: (tab) => tab.label,
                onChanged: (value) => setState(() => _tab = value),
              ),
            ),
            Expanded(
              child: ListenableBuilder(
                listenable: app,
                builder: (context, _) {
                  final rows = _tab.select(app.shelf);
                  return Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(2, 12, 2, 8),
                        child: Row(
                          children: [
                            Text('共 ${rows.length} 本', style: T.caption),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                _busy ? '' : _feedback ?? '全部分类',
                                style: T.caption,
                                textAlign: TextAlign.end,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: rows.isEmpty
                            ? Center(child: Text(_tab.empty, style: T.caption))
                            : ListView.separated(
                                key: ValueKey(_tab),
                                padding: EdgeInsets.only(
                                  bottom:
                                      16 + MediaQuery.paddingOf(context).bottom,
                                ),
                                itemCount: rows.length,
                                separatorBuilder: (_, _) =>
                                    const SizedBox(height: 8),
                                itemBuilder: (context, i) => _ShelfListCell(
                                  item: rows[i],
                                  sharedCover: false,
                                  order: i,
                                  onTap: () => Navigator.pop(context, rows[i]),
                                ),
                              ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ShelfCell extends StatelessWidget {
  final ShelfItem item;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  /// 多选模式下是否已勾选（右上角画一个实心勾）。
  final bool selected;

  /// 格子逻辑宽度（由外部按网格算好传入，见 `Cover.cellWidth`）。
  final double coverW;

  /// 本格子在书架里的位置（下标）。封面按它升序出图 = 视觉顺序。
  final int order;

  const _ShelfCell({
    super.key,
    required this.item,
    required this.onTap,
    required this.onLongPress,
    this.selected = false,
    this.coverW = 0,
    this.order = 0,
  });

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final kind = shelfKindOf(item);
    final run = shelfRunStatusOf(item);
    // 分类角标：小说不标（占多数，标了反而吵）
    final badge = switch (kind) {
      ShelfKind.comic => '漫画',
      ShelfKind.light => '轻小说',
      ShelfKind.lit => '文献',
      _ => null,
    };
    final subtitle = _shelfSubtitle(item);
    // 第二行：还有几章没读。用户要的是「换行单独一行」，不是挤在章节名后面。
    final tail = _shelfTail(item);
    return Pressable(
      onTap: onTap,
      onLongPress: onLongPress,
      scale: 0.96,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 【v1.32.0 共享元素转场】
          // · 封面本身挂 Hero（tag 带 `shelf:` 前缀，书架 / 搜索 / 探索三页
          //   常驻同一个 PageView，不带前缀会和搜索结果的同 id 封面撞 tag）：
          //   点进详情页时它从格子里飞到详情页的封面位，退出时飞回来。
          // · 整块封面区域登记成 zoom 源：点进阅读器（目的页没有封面可配对）
          //   时，整页从这一块里长出来。
          SharedOrigin(
            tag: SharedTag.shelfCell(item.book.id),
            radius: _shelfCoverRadius,
            child: AspectRatio(
              aspectRatio: 3 / 4,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (kind == ShelfKind.lit &&
                      item.book.coverUrl.trim().isEmpty)
                    _LitCover(item: item)
                  else
                    Hero(
                      tag: SharedTag.shelfCover(item.book.id),
                      flightShuttleBuilder: heroFlightCover,
                      createRectTween: heroCoverRectTween(
                        SharedTag.shelfCover(item.book.id),
                      ),
                      child: Cover(
                        url: item.book.coverUrl,
                        title: item.book.name,
                        width: double.infinity,
                        height: double.infinity,
                        referer: item.book.bookUrl,
                        radius: _shelfCoverRadius,
                        cellWidth: coverW > 0 ? coverW : null,
                        order: order,
                      ),
                    ),
                  if (badge != null)
                    Positioned(
                      left: 6,
                      top: 6,
                      child: _CoverTag(
                        label: badge,
                        color: Colors.black.withValues(alpha: 0.55),
                      ),
                    ),
                  // 多选勾选标记：盖在封面右上角，比「新」红点更高一层。
                  if (selected)
                    Positioned(
                      right: 6,
                      top: 6,
                      child: Container(
                        width: 22,
                        height: 22,
                        decoration: BoxDecoration(
                          color: AppColors.accent,
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white, width: 1.5),
                        ),
                        child: Icon(
                          IosIcons.check_rounded,
                          size: 14,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  // 与勾选共用右上角，取消勾选后恢复「新」，不修改阅读状态。
                  if (item.hasFresh && !selected)
                    const Positioned(right: 6, top: 6, child: _FreshBadge()),
                  // 连载 / 完结 / 断更
                  if (run != null)
                    Positioned(
                      left: 6,
                      bottom: 6,
                      child: _CoverTag(label: run.label, color: _runColor(run)),
                    ),
                  // 进度条贴在封面底部
                  Align(
                    alignment: Alignment.bottomCenter,
                    child: ClipRRect(
                      borderRadius: const BorderRadius.vertical(
                        bottom: Radius.circular(8),
                      ),
                      child: _FlatProgress(
                        value: item.progress,
                        height: 2.5,
                        background: Colors.black.withValues(alpha: 0.06),
                        color: AppColors.accent,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            item.book.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              height: 1.35,
              letterSpacing: -0.1,
            ),
          ),
          SizedBox(height: 3),
          // 章节名 / 「PDF · 128 页」：只有一个数字段时按数字滚动
          //（「第123章」滚动的是章号，「PDF · 128 页」滚动的是页数）。
          RollingText(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 11, color: AppColors.inkFaint),
          ),
          if (tail != null) ...[
            const SizedBox(height: 1),
            // 「N 章未读」：检查更新后数字一跳，逐位滚一下。
            RollingText(
              tail,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10.5,
                height: 1.2,
                fontWeight: item.hasFresh ? FontWeight.w600 : FontWeight.w400,
                color: item.hasFresh ? AppColors.danger : AppColors.inkFaint,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 封面下面第二行的「N 章未读」。
///
/// 文献按页算、没有目录就不出这一行（返回 null），别给用户一个 0 章未读。
String? _shelfTail(ShelfItem it) {
  final total = it.totalChapters;
  if (total <= 0) return null;
  final unread = it.unreadChapters;
  if (!ReadingQueue.started(it)) return '未开读';
  if (unread <= 0) return '已读到最后一${_progressUnit(it)}';
  return '$unread ${_progressUnit(it)}未读';
}

/// 封面角上的小标签（分类 / 连载状态共用一套尺寸）。
/// 书架专用的「已确定比例」进度条。
///
/// 与 [LinearProgressIndicator] 的差别不是外观，是**它没有 State**：
///
/// * `LinearProgressIndicator` 无论 `value` 是否为 null，都在
///   `_LinearProgressIndicatorState.initState` 里无条件 `AnimationController(...vsync: this)`，
///   并借此向 `SchedulerBinding` 注册一个 `Ticker`（Flutter SDK
///   `material/progress_indicator.dart:558-563`）。确定态只是把控制器 `stop()`，
///   对象、Ticker、vsync 注册/释放一样不少。
/// * 书架网格一屏 20+ 格，每格一条；加上「继续阅读」卡，一屏就是二十几个
///   闲置动画控制器。滚动时它们跟着单元格反复 dispose/initState，纯属白烧。
///
/// 书架里这两条进度条的比例永远来自已解析的数据（`chapterIndex / totalChapters`），
/// 不存在不确定态，所以直接用两层 `ColoredBox` + `FractionallySizedBox` 画完，
/// 零动画、零控制器、零 `Padding` 之外的布局回调。
class _FlatProgress extends StatelessWidget {
  final double value;
  final double height;
  final Color background;
  final Color color;

  const _FlatProgress({
    required this.value,
    required this.height,
    required this.background,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    // clamp 在这里做，调用方不必关心越界（progress 理论已在 0..1，但别赌）。
    final v = value.isNaN ? 0.0 : value.clamp(0.0, 1.0).toDouble();
    return SizedBox(
      height: height,
      width: double.infinity,
      child: ColoredBox(
        color: background,
        child: Align(
          alignment: Alignment.centerLeft,
          child: FractionallySizedBox(
            widthFactor: v,
            heightFactor: 1,
            child: ColoredBox(color: color),
          ),
        ),
      ),
    );
  }
}

class _CoverTag extends StatelessWidget {
  final String label;
  final Color color;

  const _CoverTag({required this.label, required this.color});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
    decoration: ShapeDecoration(color: color, shape: Ios27Radii.shape(5)),
    child: Text(
      label,
      style: const TextStyle(
        fontSize: 9.5,
        height: 1.1,
        color: Colors.white,
        letterSpacing: 0.2,
        fontWeight: FontWeight.w500,
      ),
    ),
  );
}

/// 封面右上角的「新」：红底白字，和参考图一致。
class _FreshBadge extends StatelessWidget {
  const _FreshBadge();

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 2),
    // 【v1.24.7：去掉这枚小标签的 BoxShadow】
    //
    // 原来这里挂了一颗 `blurRadius 6 / 20% 黑` 的投影。它不是普通 draw，而是一次
    // **mask blur 离屏**（saveLayer + 高斯），每格「有新章节」的红点每帧重绘都要
    // 跑一遍。书架一屏十几格、其中好些是「有新」，滚动时就是十几个离屏模糊叠在
    // 一起 —— 与「占位块不画投影」是同一条账（那颗 6px 影子在封面上几乎看不见，
    // 去掉观感无差别，滚动期却少一批离屏）。
    //
    // 红底 + 白字本身保留，视觉标识不变，只是不再带软影。
    decoration: ShapeDecoration(
      // 语义状态色统一走 AppColors.danger（不再写死 0xFFFF3B30）。
      color: AppColors.danger,
      shape: Ios27Radii.shape(6),
    ),
    child: const Text(
      '新',
      style: TextStyle(
        fontSize: 10,
        height: 1.1,
        fontWeight: FontWeight.w700,
        color: Colors.white,
      ),
    ),
  );
}

Color _runColor(ShelfRunStatus s) => switch (s) {
  // 进行中 / 已完成 / 受阻：语义令牌（浅/暗自动切换），页面不再写死状态色。
  ShelfRunStatus.ongoing => AppColors.info,
  ShelfRunStatus.finished => AppColors.success,
  ShelfRunStatus.stalled => AppColors.warning,
};

/// 书架顶部的阅读打卡条：今天读了多久、连续多少天，点进阅读报告。
///
/// 只在真的有记录时才有数字，没读过就显示引导语 —— 不编数据。
class _ReadingCheckIn extends StatelessWidget {
  const _ReadingCheckIn();

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final stats = ReadingStats.instance;
    return AnimatedBuilder(
      animation: stats,
      builder: (context, _) {
        final today = stats.todaySeconds;
        final streak = stats.streakDays;
        final goalMet = stats.goalMet;
        return Pressable(
          onTap: () {
            Navigator.of(context, rootNavigator: true).push(
              MaterialPageRoute<void>(
                builder: (_) => const ReadingReportPage(),
              ),
            );
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: ShapeDecoration(
              color: AppColors.surfaceAlt,
              shape: Ios27Radii.shape(Ios27Radii.md),
            ),
            child: Row(
              children: [
                Icon(
                  IosIcons.timer_outlined,
                  size: 16,
                  color: today >= 60 ? AppColors.accent : AppColors.inkFaint,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    goalMet
                        ? '今天已读 ${ReadingStats.human(today)} · 已达标'
                        : (today >= 60
                              ? '今天已读 ${ReadingStats.human(today)} · 目标 ${stats.goalMin} 分钟'
                              : '今天还没读，翻开一本就算'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (streak > 0) ...[
                  Text(
                    '连续 $streak 天',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.accent,
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
                Text('报告', style: T.caption),
                Icon(
                  IosIcons.chevron_right_rounded,
                  size: 13,
                  color: AppColors.inkFaint,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 平板专属的「书架速览」卡。
///
/// 手机端不显示：手机屏幕窄，再塞一张卡会把书往下挤；平板把续读卡右侧
/// 那片原来空着的地方利用上，放当前分类的真实统计 + 一个手动的「检查更新」。
/// 数据全部从书架现算，不编任何阅读时长。
class _ShelfAside extends StatelessWidget {
  final List<ShelfItem> items;
  final bool checking;
  final VoidCallback onCheck;
  final ValueChanged<ShelfItem> onOpen;

  const _ShelfAside({
    required this.items,
    required this.checking,
    required this.onCheck,
    required this.onOpen,
  });

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    // 这一屏统计一次算清：原来 shelfRunStatusOf 有两处各遍历一遍（每遍
    // 内部都 DateTime.now() + 两条正则解析日期），找最近更新那圈又把
    // shelfUpdatedAtMs 对每本书算两遍（一次 it、一次 latest）——几百本
    // 的平板上纯属重复。这里固定一个 now、每本只算一次状态，取时间做
    // 单次遍历择优。
    final now = DateTime.now();
    var reading = 0;
    var done = 0;
    var unread = 0;
    ShelfItem? latest;
    var latestMs = 0;
    var haveLatest = false;
    for (final it in items) {
      if (it.chapterIndex > 0 && it.unreadChapters > 0) reading++;
      if (shelfRunStatusOf(it, now: now) == ShelfRunStatus.finished) done++;
      unread += it.unreadChapters;
      final ms = shelfUpdatedAtMs(it, now: now);
      if (!haveLatest || ms > latestMs) {
        latestMs = ms;
        latest = it;
        haveLatest = true;
      }
    }
    final lt = latest;

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
      decoration: ShapeDecoration(
        color: AppColors.surface,
        shape: Ios27Radii.shape(Ios27Radii.lg),
        shadows: Ios27Shadow.forSurface(AppColors.isDark),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              const Text(
                '书架速览',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.2,
                ),
              ),
              const Spacer(),
              Pressable(
                onTap: onCheck,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 2,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        IosIcons.refresh_rounded,
                        size: 13,
                        color: AppColors.inkSoft,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        checking ? '检查中…' : '检查更新',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: AppColors.inkSoft,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Row(
              children: [
                _stat('$reading', '在读'),
                _stat('$done', '已完结'),
                _stat('$unread', '待读章'),
              ],
            ),
          ),
          if (lt != null)
            Pressable(
              onTap: () => onOpen(lt),
              child: Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Row(
                  children: [
                    Icon(
                      IosIcons.arrow_upward_rounded,
                      size: 12,
                      color: AppColors.accent,
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        lt.hasFresh
                            ? '刚更新：${lt.book.name} · ${lt.unreadChapters} 章未读'
                            : '最近更新：${lt.book.name}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          color: AppColors.inkFaint,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _stat(String value, String label) => Expanded(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          value,
          style: const TextStyle(
            fontSize: 19,
            height: 1.1,
            fontWeight: FontWeight.w600,
            letterSpacing: -0.4,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          label,
          style: TextStyle(fontSize: 10.5, color: AppColors.inkFaint),
        ),
      ],
    ),
  );
}

/// 列表模式的一行：封面 + 书名 + 章节 / 未读 + 连载状态。
///
/// 书架书多的时候，格子一屏只能看四本，列表一屏能看八本。
class _ShelfListCell extends StatelessWidget {
  final ShelfItem item;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final bool sharedCover;

  /// 多选模式下是否已勾选（封面左边画一个实心勾）。
  final bool selected;

  /// 本行在书架里的位置（下标）。封面按它升序出图 = 视觉顺序。
  final int order;

  const _ShelfListCell({
    required this.item,
    required this.onTap,
    this.onLongPress,
    this.sharedCover = true,
    this.selected = false,
    this.order = 0,
  });

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final run = shelfRunStatusOf(item);
    final tail = _shelfTail(item);
    final sub = _shelfSubtitle(item);
    return Pressable(
      onTap: onTap,
      onLongPress: onLongPress,
      scale: 0.99,
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 10, 14, 10),
        decoration: ShapeDecoration(
          color: AppColors.surface,
          shape: Ios27Radii.shape(Ios27Radii.md),
          shadows: Ios27Shadow.forSurface(AppColors.isDark),
        ),
        child: Row(
          children: [
            // 【v1.32.0 共享元素转场】列表模式的封面同样挂 Hero / 登记 zoom 源，
            // tag 换一组前缀（同一页里网格与列表不会同时出现，但续读卡会）。
            if (selected) ...[
              Icon(IosIcons.check_rounded, size: 18, color: AppColors.accent),
              const SizedBox(width: 6),
            ],
            _cover(),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          item.book.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                            height: 1.25,
                            letterSpacing: -0.1,
                          ),
                        ),
                      ),
                      if (item.hasFresh) ...[
                        const SizedBox(width: 6),
                        const _FreshBadge(),
                      ],
                    ],
                  ),
                  const SizedBox(height: 3),
                  RollingText(
                    sub,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: AppColors.inkFaint),
                  ),
                  const SizedBox(height: 5),
                  Row(
                    children: [
                      if (tail != null)
                        Expanded(
                          child: RollingText(
                            tail,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: item.hasFresh
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                              color: item.hasFresh
                                  ? AppColors.danger
                                  : AppColors.inkSoft,
                            ),
                          ),
                        )
                      else
                        const Spacer(),
                      if (run != null) ...[
                        Container(
                          width: 5,
                          height: 5,
                          decoration: BoxDecoration(
                            color: _runColor(run),
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 4),
                        Text(
                          run.label,
                          style: TextStyle(
                            fontSize: 10.5,
                            color: _runColor(run),
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _cover() {
    final cover = Cover(
      url: item.book.coverUrl,
      title: item.book.name,
      width: 44,
      height: 58,
      referer: item.book.bookUrl,
      radius: 8,
      cellWidth: 44,
      order: order,
    );
    // 弹层复用列表行，但不能覆盖底下书架登记的转场起点。
    if (!sharedCover) return cover;
    return SharedOrigin(
      tag: SharedTag.shelfListCell(item.book.id),
      radius: 8,
      child: Hero(
        tag: SharedTag.shelfListCover(item.book.id),
        flightShuttleBuilder: heroFlightCover,
        createRectTween: heroCoverRectTween(
          SharedTag.shelfListCover(item.book.id),
        ),
        child: cover,
      ),
    );
  }
}

/// 列表模式末尾的「导入本地书」一行。
class _ImportRow extends StatelessWidget {
  final VoidCallback onTap;

  const _ImportRow({required this.onTap});

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final dark = AppColors.isDark;
    return Pressable(
      onTap: onTap,
      scale: 0.99,
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 10, 14, 10),
        decoration: ShapeDecoration(
          color: AppColors.surface,
          shape: Ios27Radii.shape(Ios27Radii.md),
          shadows: Ios27Shadow.forSurface(dark),
        ),
        child: Row(
          children: [
            Container(
              width: 44,
              height: 58,
              decoration: ShapeDecoration(
                shape: Ios27Radii.shape(8),
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: dark
                      ? const [Color(0xFF3A3028), Color(0xFF241C18)]
                      : const [Color(0xFFF9EEE2), Color(0xFFF2DDCC)],
                ),
              ),
              child: Center(
                child: Container(
                  width: 26,
                  height: 26,
                  decoration: const BoxDecoration(
                    color: Colors.white,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    IosIcons.add_rounded,
                    size: 17,
                    color: dark
                        ? const Color(0xFF3A3028)
                        : const Color(0xFF5C4636),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    '导入本地书',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                      height: 1.25,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'PDF · EPUB · TXT · CBZ',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: AppColors.inkFaint),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 书架末尾的「导入本地书」格子。
///
/// 不管书架有多少本都固定在最后一格，样式按用户给的参考图：米色书封 +
/// 白色圆形加号 + 「导入本地书」。参考图里的「畅享免费听书」已按用户要求删掉。
class _ImportCell extends StatelessWidget {
  final VoidCallback onTap;

  const _ImportCell({required this.onTap});

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final dark = AppColors.isDark;
    final ink = dark ? const Color(0xFFF1E4D5) : const Color(0xFF5C4636);
    final coverTop = dark ? const Color(0xFF3A3028) : const Color(0xFFF9EEE2);
    final coverBottom = dark
        ? const Color(0xFF241C18)
        : const Color(0xFFF2DDCC);
    return Pressable(
      onTap: onTap,
      scale: 0.96,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: 3 / 4,
            child: DecoratedBox(
              decoration: ShapeDecoration(
                shape: Ios27Radii.shape(_shelfCoverRadius),
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [coverTop, coverBottom],
                ),
                shadows: Ios27Shadow.forSurface(dark),
              ),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  // 书脊的一条浅阴影，让平面色块看起来像一本立着的书。
                  Positioned(
                    left: 0,
                    top: 0,
                    bottom: 0,
                    width: 7,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: [
                            ink.withValues(alpha: 0.10),
                            ink.withValues(alpha: 0.02),
                          ],
                        ),
                      ),
                    ),
                  ),
                  Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Container(
                        width: 56,
                        height: 56,
                        decoration: const BoxDecoration(
                          color: Colors.white,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(IosIcons.add_rounded, size: 27, color: ink),
                      ),
                      const SizedBox(height: 14),
                      Text(
                        '导入本地书',
                        style: TextStyle(
                          fontSize: 15,
                          height: 1.2,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 0.2,
                          color: ink,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'PDF · EPUB · TXT · CBZ',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 11, color: AppColors.inkFaint),
          ),
        ],
      ),
    );
  }
}

/// 文献格子的封面位：没有封面图时按格式染一块底色，写大号格式名。
///
/// 文献入库时没有封面（原文件里的封面要另外解，PDF 第一页当封面会让
/// 书架加载变慢），所以这里必须有东西填，不然格子是全白的。
class _LitCover extends StatelessWidget {
  final ShelfItem item;

  const _LitCover({required this.item});

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final ext = item.book.kind.trim().toUpperCase();
    final color = switch (ext) {
      'PDF' => const Color(0xFFB3261E),
      'EPUB' => const Color(0xFF2E7D32),
      'DOC' || 'DOCX' => const Color(0xFF1A5FB4),
      'CAJ' => const Color(0xFF7A4B00),
      _ => AppColors.inkSoft,
    };
    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: Ios27Radii.shape(_shelfCoverRadius),
        color: AppColors.surfaceAlt,
        shadows: Ios27Shadow.forSurface(AppColors.isDark),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 斜向色带：和书脊上的标签同一个观感，暗底上也能看出「这是文档」。
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            height: 22,
            child: ColoredBox(color: color.withValues(alpha: 0.16)),
          ),
          Center(
            child: Text(
              ext.isEmpty ? '文献' : ext,
              style: TextStyle(
                fontSize: ext.length > 4 ? 12 : 16,
                height: 1.1,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.4,
                color: color,
              ),
            ),
          ),
          Positioned(
            left: 10,
            right: 10,
            bottom: 12,
            child: Text(
              item.book.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 8.5,
                height: 1.3,
                color: AppColors.inkFaint,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 由 Shell 注入的切 tab 回调
void Function(int index)? switchToTab;

/// 顶部「继续阅读」大卡：主色染底 + 封面 + 进度，对应 RiseDiary 的今日状态卡。
class _ContinueCard extends StatelessWidget {
  final ShelfItem item;
  final VoidCallback onTap;

  const _ContinueCard({required this.item, required this.onTap});

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    // 文献按「页」算，其余按「章」算——同一个进度条，单位不能混。
    final unit = _progressUnit(item);
    final total = item.totalChapters;
    final index = item.chapterIndex.clamp(0, total - 1);
    final progress = index / total;
    final started = ReadingQueue.started(item);
    final chapter = started
        ? '第 ${index + 1} $unit  /  共 $total $unit'
        : '共 $total $unit';

    return IosPressable(
      onTap: onTap,
      pressedScale: 0.98,
      child: Container(
        padding: const EdgeInsets.all(16),
        // 平板上和右边的「书架速览」同高，内容居中，不贴着顶上。
        alignment: Alignment.center,
        decoration: ShapeDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Color.alphaBlend(
                AppColors.accent.withValues(alpha: .16),
                AppColors.surface,
              ),
              Color.alphaBlend(
                AppColors.accent.withValues(alpha: .045),
                AppColors.surface,
              ),
            ],
          ),
          shape: Ios27Radii.shape(Ios27Radii.lg),
        ),
        child: Row(
          children: [
            // 【v1.32.0 共享元素转场】续读卡和网格里那本书可能是同一本，
            // tag 必须带自己的前缀，否则同一页里出现两个同 tag 的 Hero。
            SharedOrigin(
              tag: SharedTag.shelfContinueCell(item.book.id),
              radius: _shelfCoverRadius,
              child: Hero(
                tag: SharedTag.shelfContinueCover(item.book.id),
                flightShuttleBuilder: heroFlightCover,
                createRectTween: heroCoverRectTween(
                  SharedTag.shelfContinueCover(item.book.id),
                ),
                child: Cover(
                  url: item.book.coverUrl,
                  title: item.book.name,
                  width: 52,
                  height: 72,
                  referer: item.book.bookUrl,
                  radius: _shelfCoverRadius,
                  // 固定 52dp，直接给档位，省掉一次 LayoutBuilder 回调。
                  cellWidth: 52,
                  // 续读卡永远排在最前：让它的封面先出图。
                  order: -1,
                ),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          started ? '继续阅读' : '开始阅读',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: T.caption.copyWith(
                            color: AppColors.accent,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (started)
                        Text(
                          '${(progress * 100).floor()}%',
                          style: T.caption.copyWith(color: AppColors.accent),
                        ),
                      const SizedBox(width: 4),
                      Icon(
                        IosIcons.chevron_right_rounded,
                        size: 11,
                        color: AppColors.accent,
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    item.book.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Ios27Type.headline,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    chapter,
                    style: T.caption,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: Ios27Radii.radius(2),
                    child: _FlatProgress(
                      value: progress,
                      height: 4,
                      background: AppColors.accent.withValues(alpha: 0.16),
                      color: AppColors.accent,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 书架网格的列数策略。
///
/// 平板横屏（宽 ≥ 720 且宽 > 高）固定 **6 列**：横过来之后可用宽度翻倍，
/// 若继续按 120dp 自适应会排到 9 列，封面缩成邮票、书名全被截断。固定 6 列后
/// 卡片宽度跟着屏宽走，观感与 iPad 书架一致（竖屏短边 800 时自适应也正好 6 列）。
///
/// 高度按「封面 3:4 + 书名两行 + 章节一行 + 未读一行 ≈ 85dp」反算宽高比，
/// 所以列数变化时卡片不会被压扁或拉长。
SliverGridDelegate shelfGridDelegate(Size page, {double side = 20}) {
  const gap = 18.0;
  const textH = 85.0;
  final landscape = page.width >= 720 && page.width > page.height;
  if (landscape) {
    final cellW = (page.width - side * 2 - gap * 5) / 6;
    return SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: 6,
      crossAxisSpacing: gap,
      mainAxisSpacing: 24,
      childAspectRatio: cellW / (cellW * 4 / 3 + textH),
    );
  }
  return const SliverGridDelegateWithMaxCrossAxisExtent(
    maxCrossAxisExtent: 120,
    crossAxisSpacing: gap,
    mainAxisSpacing: 24,
    childAspectRatio: 0.49,
  );
}
