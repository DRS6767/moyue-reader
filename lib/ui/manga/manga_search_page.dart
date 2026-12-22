/// 漫画书城：图源切换 + 搜索 + 图片代理设置。
///
/// 页面结构与 wenku_page 保持一致（头部 / 搜索条 / 结果区），
/// 复用 Cover（自带字节缓存与 Referer）、EnterIn（列表淡入）、
/// Pressable（点击缩放反馈），不引入任何新 UI 依赖。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:moyue_reader/core/ios27.dart';
import 'package:moyue_reader/ui/ios27/icons.dart';
import 'package:moyue_reader/ui/ios27/components.dart';
import 'package:moyue_reader/ui/ios27/page_chrome.dart';

import 'package:flutter/material.dart';

import '../../core/layout.dart';
import '../../core/theme.dart';
import '../../main.dart';
import '../../manga/manga_models.dart';
import '../../manga/manga_source.dart';
import '../../manga/manga_rating.dart';
import '../../data/adult_gate.dart';
import '../../data/jm_api.dart';
import '../search_disclaimer.dart';
import '../search_feedback.dart';
import '../search_history.dart';
import '../search_sort.dart';
import '../ios27/tablet.dart';
import '../widgets.dart';
import 'manga_detail_page.dart';
import 'manga_result_order.dart';

import 'package:moyue_reader/ui/glass/glass_kit.dart';

class MangaSearchPage extends StatefulWidget {
  /// 作为底部 Dock 的 tab 嵌入时隐藏返回箭头（shell 里无法 pop）。
  final bool asTab;

  /// 打开后自动弹出「图源管理」面板（设置页 → 漫画图源 直达）。
  final bool openSourceManager;

  /// 从标签等入口传入的初始关键词：打开后自动填入并立刻搜索。
  final String initialKeyword;

  /// 指定只搜某个图源（如标签跳转时只搜禁漫 jm）；null = 聚合全部图源。
  final String? sourceId;

  const MangaSearchPage({
    super.key,
    this.asTab = false,
    this.openSourceManager = false,
    this.initialKeyword = '',
    this.sourceId,
  });

  @override
  State<MangaSearchPage> createState() => _MangaSearchPageState();
}

class _MangaSearchPageState extends State<MangaSearchPage> {
  @override
  void initState() {
    super.initState();
    if (widget.openSourceManager) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _openSourceManager();
      });
    }
    _ctrl.addListener(_onInputChanged);
    if (widget.initialKeyword.trim().isNotEmpty) {
      _ctrl.text = widget.initialKeyword.trim();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _search();
      });
    }
    if (_isJmActive) {
      unawaited(_loadHotTags());
    }
  }

  /// 只有当前就是禁漫源时才显示禁漫热词（标签跳转指定 jm，或用户在图源管理里手动切到 jm）。
  bool get _isJmActive =>
      widget.sourceId == 'jm' ||
      (widget.sourceId == null && manga.activeId == 'jm');

  int _hotGen = 0;
  bool _hotAttempted = false;
  List<String> _hotTags = const <String>[];

  Future<void> _loadHotTags() async {
    if (!_isJmActive || !manga.adultUnlocked || !JmApi.instance.gateEnabled) {
      return;
    }
    _hotAttempted = true;
    final gen = ++_hotGen;
    try {
      final tags = await JmApi.instance.hotTags();
      if (!mounted || gen != _hotGen || !_isJmActive) return;
      setState(() => _hotTags = tags);
    } catch (_) {
      // 热词失败不影响搜索主流程
    }
  }

  void _syncHotTags() {
    final want =
        _isJmActive && manga.adultUnlocked && JmApi.instance.gateEnabled;
    if (!want) {
      _hotGen++;
      _hotAttempted = false;
      if (_hotTags.isNotEmpty) {
        setState(() => _hotTags = const <String>[]);
      }
      return;
    }
    if (_hotTags.isEmpty && !_hotAttempted) unawaited(_loadHotTags());
  }

  final _ctrl = TextEditingController();
  final _focus = FocusNode();

  /// 【v1.26.58】结果网格的滚动控制器（交给 PageChrome 挂滚动条）。
  final _scroll = ScrollController();

  bool _searching = false;
  bool _searchGate = false;
  int _searchGen = 0;
  String _searchedQuery = '';
  String? _error;
  String? _errorDetail;
  List<MangaBrief> _results = const [];
  bool _searched = false;
  bool _sourceManagerOpen = false;
  bool _sourceManagerChanged = false;
  SearchSortMode _sort = SearchSortMode.timeAsc;
  bool _slow = false;
  DateTime? _startedAt;
  int _targetSources = 0;
  int _completedSources = 0;
  Timer? _elapsedTimer;
  Timer? _slowTimer;
  String _lastEditedText = '';

  /// 结果网格的展示顺序与稳定键（性能卡 A1，见 [MangaResultOrder]）。
  final _order = MangaResultOrder();
  final _anchor = MangaGridAnchor();
  final _gridKey = GlobalKey();

  int? _mangaTimeOf(MangaBrief b) {
    if (b.updateAt <= 0) return null;
    return b.updateAt > 100000000000 ? b.updateAt : b.updateAt * 1000;
  }

  bool get _showHotTags =>
      _isJmActive && manga.adultUnlocked && _hotTags.isNotEmpty;

  double _headHeight(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(1);
    final titleHeight = math.max(
      Ios27Sizes.touchTarget,
      (T.display.fontSize ?? 34) * (T.display.height ?? 1.206) * scale,
    );
    final searchHeight = math.max(
      Ios27Sizes.searchBar,
      (15 * 1.25 * scale) + 18,
    );
    final hotHeight = _showHotTags
        ? math.max(32.0, (12 * 1.25 * scale) + 12) + 8
        : 0;
    final metaHeight = math.max(
      Ios27Sizes.capsule,
      (T.caption.fontSize ?? 12.5) * (T.caption.height ?? 1.25) * scale,
    );
    return 12 + titleHeight + 20 + searchHeight + 10 + hotHeight + metaHeight;
  }

  /// 封面格子的列数。
  ///
  /// 原先是写死的 3 列：手机上刚好，平板上每张封面会拉到 300dp 宽，
  /// 一屏只剩两行，看着像"图片放大了"而不是"列表变宽了"。
  /// 现在按「一格至少多宽」反推：[Layout.gridColumnsFor] 只认内容宽度，
  /// 手机 328 宽仍是 3 列，行为不变；小平板 568 宽得 5 列，大平板封顶 8 列。
  int _columns = 3;

  void _onInputChanged() {
    final text = _ctrl.text;
    if (text == _lastEditedText) return;
    _lastEditedText = text;
    final query = text.trim();
    if (query == _searchedQuery) return;
    ++_searchGen;
    _stopSearchProgress();
    final visible =
        _searching || _searched || _results.isNotEmpty || _error != null;
    _searchedQuery = '';
    if (!mounted || !visible) return;
    setState(() {
      _searching = false;
      _searched = false;
      _error = null;
      _errorDetail = null;
      _results = const [];
      _startedAt = null;
      _targetSources = 0;
      _completedSources = 0;
    });
  }

  void _stopSearchProgress() {
    _elapsedTimer?.cancel();
    _elapsedTimer = null;
    _slowTimer?.cancel();
    _slowTimer = null;
    _slow = false;
  }

  void _startSearchProgress() {
    _stopSearchProgress();
    _elapsedTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      // 秒数只画在骨架上；结果已经出来了就别再每秒重建一次整页。
      if (mounted && _searching && _results.isEmpty) {
        setState(() {});
      } else {
        _elapsedTimer?.cancel();
        _elapsedTimer = null;
      }
    });
    _slowTimer = Timer(const Duration(milliseconds: 2500), () {
      if (mounted && _searching) setState(() => _slow = true);
    });
  }

  @override
  void dispose() {
    _ctrl.removeListener(_onInputChanged);
    _stopSearchProgress();
    _ctrl.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final kw = _ctrl.text.trim();
    if (kw.isEmpty || _searchGate) return;
    // 同一关键词的请求还在跑时，连点搜索不让多轮网络任务同时并发。
    if (_searching && kw == _searchedQuery) return;
    // 改词监听会递增代次；以 await 前捕获的代次为准，避免免责声明期间
    // 用户改了词，旧请求返回后仍把旧结果贴回来。
    final gen = ++_searchGen;
    _searchedQuery = kw;
    _searchGate = true;
    try {
      await ensureSearchDisclaimer(context);
    } finally {
      _searchGate = false;
    }
    if (!mounted || gen != _searchGen) return;
    _focus.unfocus();

    final sid = widget.sourceId;
    final single = sid == null ? null : manga.sources[sid];
    final searchable = manga.visibleSources.where((s) => s.canSearch).toList();
    String? preError;
    String? preDetail;
    if (sid != null) {
      final fixedExitHint = Navigator.of(context).canPop()
          ? '请返回上一页重新选择漫画入口。'
          : '请重新进入漫画搜索并选择一个可用图源。';
      if (single == null) {
        preError = '找不到这个图源';
        preDetail = '对应图源已不存在。$fixedExitHint';
      } else if (single.ageRating == MangaAgeRating.adult &&
          !manga.adultUnlocked) {
        preError = '成人模式未开启';
        preDetail = '请先在设置中开启成人图源，再回来搜索。';
      } else if (!single.canSearch) {
        preError = '这个图源不支持搜索';
        preDetail = fixedExitHint;
      }
    } else if (searchable.isEmpty) {
      preError = '还没有可用的漫画图源';
      preDetail = '请到「图源管理」启用或导入一个支持搜索的图源。';
    }

    // 【v1.26.35】书城有自己的一栏搜索历史（与「找书」/ 文库各算各的）。
    unawaited(app.addHistory(kw, scope: SearchScope.comic));
    _stopSearchProgress();
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() {
      _searching = preError == null;
      _startedAt = DateTime.now();
      _targetSources = sid == null
          ? searchable.length
          : (preError == null ? 1 : 0);
      _completedSources = 0;
      _error = preError;
      _errorDetail = preDetail;
      _results = const [];
      _searched = true;
    });
    if (preError != null) return;
    _startSearchProgress();
    try {
      // 指定图源（标签跳转）只搜该源；否则聚合全部可用图源。
      final list = sid != null
          ? await single!.search(kw).timeout(const Duration(seconds: 10))
          : await manga.searchAllLive(
              kw,
              // 本轮是否仍然有效：改词、退出、图源管理里改了范围都会让代次变。
              isLive: () => mounted && gen == _searchGen,
              onProgress: (partial, done, total) =>
                  _onSearchProgress(gen, partial, done, total),
            );
      if (!mounted || gen != _searchGen) return;
      _stopSearchProgress();
      // 最终提交用的是与旧版完全一致的合并结果；提交之后不会再有分批回调
      // （轮次里的图源都已结算），过期的回调也过不了上面的代次检查。
      setState(() {
        _results = list;
        _searching = false;
        _completedSources = _targetSources;
      });
    } on TimeoutException {
      if (!mounted || gen != _searchGen) return;
      _stopSearchProgress();
      setState(() {
        _searching = false;
        _error = '搜索超时';
        _errorDetail = '图源 10 秒内没有返回，请重试或换一个图源。';
      });
    } on MangaException catch (e) {
      if (!mounted || gen != _searchGen) return;
      _stopSearchProgress();
      setState(() {
        _searching = false;
        _error = e.message;
        _errorDetail = e.detail;
      });
    } catch (e) {
      if (!mounted || gen != _searchGen) return;
      _stopSearchProgress();
      setState(() {
        _searching = false;
        _error = '搜索失败：$e';
      });
    }
  }

  /// 流式进度：先回来的图源先上屏，不必等最慢的源（性能卡 A1）。
  ///
  /// 过期的轮次直接丢弃。同帧到的多批由框架合并成一次重建；这里只做
  /// 「新顺序算好 → 滚动锚点校正」，已经滚下去的人看到的还是原来那一本。
  void _onSearchProgress(int gen, List<MangaBrief> list, int done, int total) {
    if (!mounted || gen != _searchGen || !_searching) return;
    _anchor.capture(_gridKey, _order);
    _order.update(list, _sort, _mangaTimeOf);
    setState(() {
      _results = list;
      _completedSources = done;
    });
    _anchor.restore(_gridKey, _order);
  }

  /// 图源管理：导入订阅 / 粘贴规则 / 删除 / 逐个体检。
  void _applySourceManagerChanges() {
    if (!mounted) return;
    // 图源被增删、成人开关变化或默认图源改变后，上一轮结果与在途请求都
    // 对应旧范围，必须作废并按新范围重搜。
    ++_searchGen;
    _stopSearchProgress();
    setState(() {
      _searching = false;
      _error = null;
      _errorDetail = null;
      _results = const [];
    });
    _syncHotTags();
    if (_searched && _ctrl.text.trim().isNotEmpty) {
      unawaited(_search());
    }
  }

  void _onSourceManagerChanged() {
    if (!mounted) return;
    if (_sourceManagerOpen) {
      _sourceManagerChanged = true;
      return;
    }
    // 异步导入可能在弹层已经关闭后才完成；此时直接刷新父页面，避免实际
    // 已入库但页头、默认源和搜索结果仍停在旧状态。
    _applySourceManagerChanges();
  }

  Future<void> _openSourceManager() async {
    _sourceManagerChanged = false;
    _sourceManagerOpen = true;
    try {
      await showSheet<void>(
        context,
        _SourceManagerSheet(
          fixedSourceId: widget.sourceId,
          onChanged: _onSourceManagerChanged,
        ),
      );
    } finally {
      _sourceManagerOpen = false;
    }
    if (!mounted) return;
    if (_sourceManagerChanged) {
      _sourceManagerChanged = false;
      _applySourceManagerChanges();
      return;
    }
    setState(() {}); // 刷新头部源名与状态
    _syncHotTags();
  }

  /// 图片代理设置：防盗链被拦或 CDN 不通时，可填自建代理前缀。
  Future<void> _editProxy() async {
    final ctrl = TextEditingController(text: manga.imageProxy);
    try {
      final ok = await showDialog<bool>(
        context: context,
        builder: (_) => GlassAlertDialog(
          backgroundColor: AppColors.surface,
          title: Text('图片代理', style: T.section),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '可填完整前缀，或用 {url} 占位：\n'
                'https://your-proxy.example/image?url=',
                style: T.caption,
              ),
              const SizedBox(height: 10),
              TextField(
                controller: ctrl,
                style: const TextStyle(fontSize: 13),
                decoration: InputDecoration(
                  hintText: '留空 = 直连图片 CDN',
                  hintStyle: TextStyle(
                    fontSize: 12.5,
                    color: AppColors.inkFaint,
                  ),
                  filled: true,
                  fillColor: AppColors.bg,
                  border: OutlineInputBorder(
                    borderRadius: Ios27Radii.radius(Ios27Radii.sm),
                    borderSide: BorderSide(color: AppColors.line),
                  ),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text('取消', style: TextStyle(color: AppColors.inkSoft)),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text('保存', style: TextStyle(color: AppColors.accent)),
            ),
          ],
        ),
      );
      if (ok == true) {
        await manga.setImageProxy(ctrl.text);
        manga.clearCache();
        if (mounted) setState(() {});
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('保存图片代理失败：$e')));
      }
    } finally {
      ctrl.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    // 【v1.26.39】平板适配：本页原来**完全没有**定宽 —— 无论从「找书 → 漫画」
    // 还是设置页 push 进来，整页都拉到平板整屏，网格列数按 1208 宽算出一堆
    // 邮票封面，搜索框也横贯全屏。改成和找书 / 文献库同一套：导航行整屏宽
    // （返回键贴左），搜索条与结果网格收到内容上限内居中。
    //
    // 列数必须按**内容列宽**算（不是屏宽）：减掉的 32 是 `_body` 左右各 16
    // 内边距，必须和那边一致，否则会多算一列、最后一列被裁半个。
    final size = MediaQuery.sizeOf(context);
    final cap = Layout.contentMaxWidthForSize(size, dense: true);
    final contentW = (cap == null || cap >= size.width ? size.width : cap) - 32;
    _columns = Layout.gridColumnsForGaps(
      contentW,
      minCell: 104,
      gap: 12,
      max: 8,
    );

    // 独立 push 打开时保留系统底色，避免与推入动画/返回手势背景不一致。
    if (!widget.asTab) {
      return Scaffold(
        backgroundColor: AppColors.bg,
        body: SafeArea(
          bottom: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _header(),
              TabletFrame(maxWidth: cap, child: _searchBar()),
              Expanded(
                child: TabletFrame(maxWidth: cap, child: _body(0)),
              ),
            ],
          ),
        ),
      );
    }
    // Dock tab：标题与搜索框浮在渐进模糊上，书封从上面滑过去。
    final headH = _headHeight(context);
    final topInset = PageChrome.topInsetOf(context, headH);
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: PageChrome(
        headerHeight: headH,
        contentMaxWidth: cap,
        header: Column(
          // header 只占自身高度，否则会把整页点击吃掉。
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _header(),
            TabletFrame(maxWidth: cap, child: _searchBar()),
          ],
        ),
        scrollController: _scroll,
        content: _body(topInset),
      ),
    );
  }

  Widget _header() {
    return Padding(
      // 【v1.26.38】返回键统一成 NavBack，位置与详情页 / 文献库一致；
      // 作为 tab 嵌进书架时（asTab）没有返回键，保留原来的 20 左边距。
      padding: EdgeInsets.fromLTRB(
        widget.asTab ? 20 : NavBack.leading,
        10,
        16,
        2,
      ),
      child: Row(
        children: [
          if (!widget.asTab) ...[const NavBack(), const SizedBox(width: 8)],
          Expanded(
            child: Text(
              '漫画书城',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: T.display,
            ),
          ),
          const SizedBox(width: 8),
          GlasmioHeaderAction(
            icon: IosIcons.extension_outlined,
            size: 40,
            semanticLabel: '图源管理',
            onTap: _openSourceManager,
          ),
          const SizedBox(width: 8),
          GlasmioHeaderAction(
            icon: IosIcons.tune_rounded,
            size: 40,
            semanticLabel: '图片代理',
            iconColor: manga.imageProxy.isEmpty ? null : AppColors.accent,
            onTap: _editProxy,
          ),
        ],
      ),
    );
  }

  Widget _searchBar() {
    final scale = MediaQuery.textScalerOf(context).scale(1);
    final searchHeight = math.max(
      Ios27Sizes.searchBar,
      (15 * 1.25 * scale) + 18,
    );
    final hotHeight = math.max(32.0, (12 * 1.25 * scale) + 12);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: GlasmioSearchBar(
                  controller: _ctrl,
                  focusNode: _focus,
                  hintText: '搜索漫画名，例如「航海王」',
                  onSubmit: (_) => _search(),
                ),
              ),
              const SizedBox(width: 8),
              IosPressable(
                onTap: _search,
                pressedScale: 0.94,
                child: Container(
                  width: 68,
                  height: searchHeight,
                  alignment: Alignment.center,
                  decoration: ShapeDecoration(
                    color: AppColors.accent,
                    shape: Ios27Radii.shape(Ios27Radii.pill),
                  ),
                  child: const Text(
                    '搜索',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (_showHotTags) ...[
            SizedBox(
              height: hotHeight,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: 8, top: 5),
                    child: Text('禁漫热词', style: T.caption),
                  ),
                  for (final t in _hotTags)
                    Padding(
                      padding: const EdgeInsets.only(right: 7),
                      child: Pressable(
                        scale: 0.96,
                        onTap: () {
                          _ctrl.text = t;
                          _search();
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.surfaceAlt,
                            borderRadius: Ios27Radii.radius(Ios27Radii.pill),
                          ),
                          child: Text(
                            t,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                              color: AppColors.inkSoft,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
          ],
          LayoutBuilder(
            builder: (context, constraints) {
              final compact = constraints.maxWidth < 400 || scale > 1.25;
              final fixedMode = widget.sourceId != null;
              final fixedSource = widget.sourceId == null
                  ? null
                  : manga.sources[widget.sourceId];
              final scopeText = fixedMode
                  ? '${fixedSource?.name ?? widget.sourceId} · 仅供本地个人学习研究'
                  : '仅供本地个人学习研究';
              return Row(
                children: [
                  GlasmioCapsuleAction(
                    label: fixedMode
                        ? '单源'
                        : (compact
                              ? '图源 · ${manga.visibleSources.length}'
                              : '全部图源 · ${manga.visibleSources.length}'),
                    icon: IosIcons.auto_stories_rounded,
                    onTap: _openSourceManager,
                  ),
                  if (manga.imageProxy.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    Semantics(
                      label: '图片代理已开启',
                      child: Icon(
                        IosIcons.vpn_key_rounded,
                        size: 12,
                        color: AppColors.accent,
                      ),
                    ),
                    if (!compact) ...[
                      const SizedBox(width: 3),
                      Text('图片代理已开启', style: T.caption),
                    ],
                  ],
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      scopeText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.end,
                      style: T.caption,
                    ),
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _historyBoard() {
    return SearchHistoryBoard(
      scope: SearchScope.comic,
      onPick: (k) {
        // 点历史 = 填词 + 立刻搜，和「找书」一致：用户点它就是想看结果，
        // 不是想把词填好后自己再按一次搜索。
        _ctrl.text = k;
        _search();
      },
      onChanged: () {
        if (mounted) setState(() {});
      },
    );
  }

  Widget _body(double topInset) {
    // 只有「还在搜且一条结果都没有」才铺骨架；先回来的图源已经带回结果
    // 就先把列表亮出来，搜索照旧在后台收尾。
    if (_searching && _results.isEmpty) return _skeleton(topInset);
    if (_error != null) return _errorView(topInset);
    if (_results.isEmpty) {
      // 【v1.26.35】没搜过时，搜索框下面先铺历史记录（和「找书」同一套观感）；
      // 搜过了但没结果，才是「没有找到」。
      if (!_searched && app.historyOf(SearchScope.comic).isNotEmpty) {
        return ListView(
          controller: _scroll,
          padding: EdgeInsets.fromLTRB(
            20,
            topInset + 2,
            20,
            PageChrome.bottomInsetOf(context),
          ),
          children: [_historyBoard()],
        );
      }
      return SearchFeedback(
        top: topInset,
        bottom: PageChrome.bottomInsetOf(context),
        controller: _scroll,
        icon: _searched
            ? IosIcons.search_off_rounded
            : IosIcons.menu_book_rounded,
        title: _searched ? '没有找到漫画' : '搜一搜想看的漫画',
        hint: _searched ? '换个关键词，或在图源管理里添加可用图源。' : null,
        retry: _searched ? _search : null,
        action: _searched
            ? GhostButton(label: '图源管理', onTap: _openSourceManager)
            : null,
      );
    }
    _order.update(_results, _sort, _mangaTimeOf);
    final sorted = _order.sorted;
    final keys = _order.keys;
    final keyIndex = _order.indexByKey;
    return CustomScrollView(
      controller: _scroll,
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(20, topInset + 2, 16, 6),
            child: SizedBox(
              width: double.infinity,
              child: SearchResultHeader(
                summary: _searching
                    ? '已找到 ${sorted.length} 部漫画 · 已查 $_completedSources/$_targetSources 个图源'
                    : '找到 ${sorted.length} 部漫画 · 已查 $_completedSources 个图源',
                value: _sort,
                allowHot: false,
                onChanged: (m) => setState(() => _sort = m),
              ),
            ),
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            16,
            0,
            16,
            PageChrome.bottomInsetOf(context),
          ),
          sliver: SliverGrid(
            key: _gridKey,
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: _columns,
              mainAxisSpacing: 14,
              crossAxisSpacing: 12,
              childAspectRatio: 0.52,
            ),
            // 稳定键：流式阶段新结果插进来，已在屏上的卡片跟着键挪位置，
            // 不会「第 i 格换了一本书」，封面也不重新闪。
            delegate: SliverChildBuilderDelegate(
              (_, i) => EnterIn(key: keys[i], index: i, child: _card(sorted[i])),
              childCount: sorted.length,
              findChildIndexCallback: (k) => keyIndex[k],
            ),
          ),
        ),
      ],
    );
  }

  Widget _card(MangaBrief b) {
    return Pressable(
      onTap: () {
        unawaited(prefetchHeroCover(context, b.cover, kMangaDetailCoverWidth));
        Navigator.of(context)
            .push(MaterialPageRoute(builder: (_) => MangaDetailPage(brief: b)));
      },
      scale: 0.96,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Hero(
              tag: 'manga-cover:${b.id}',
              flightShuttleBuilder: heroFlightCover,
              createRectTween: heroCoverRectTween('manga-cover:${b.id}'),
              child: ClipRRect(
                borderRadius: Ios27Radii.radius(Ios27Radii.sm),
                child: Cover(
                  url: b.cover,
                  title: b.title,
                  width: double.infinity,
                  height: double.infinity,
                  referer:
                      manga.sources[b.sourceId]?.baseUrl ??
                      manga.active.baseUrl,
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            b.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12.8,
              fontWeight: FontWeight.w600,
              color: AppColors.ink,
            ),
          ),
          if (b.latest.isNotEmpty)
            Text(
              b.latest,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: T.caption,
            ),
        ],
      ),
    );
  }

  /// 轻量骨架：不引入 shimmer 包，用透明度呼吸动画替代；顶部同时给出
  /// 图源总数、耗时与慢响应提示，和主搜索页的漫画分段保持一致。
  Widget _skeleton(double topInset) {
    final secs = _startedAt == null
        ? 0.0
        : DateTime.now().difference(_startedAt!).inMilliseconds / 1000;
    final elapsed = secs >= 1 ? ' · ${secs.toStringAsFixed(1)}s' : '';
    return CustomScrollView(
      controller: _scroll,
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(16, topInset + 4, 16, 12),
            child: Wrap(
              spacing: Ios27Spacing.tight,
              runSpacing: Ios27Spacing.unit,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.7,
                    valueColor: AlwaysStoppedAnimation(AppColors.inkFaint),
                  ),
                ),
                Text('正在同时查找 $_targetSources 个图源$elapsed…', style: T.caption),
                if (_slow)
                  Text(
                    '部分图源响应较慢，找到后会立即显示',
                    style: T.caption.copyWith(color: AppColors.inkSoft),
                  ),
              ],
            ),
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            16,
            0,
            16,
            PageChrome.bottomInsetOf(context),
          ),
          sliver: SliverGrid(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: _columns,
              mainAxisSpacing: 14,
              crossAxisSpacing: 12,
              childAspectRatio: 0.52,
            ),
            delegate: SliverChildBuilderDelegate(
              (_, i) => TweenAnimationBuilder<double>(
                tween: Tween(begin: 0.35, end: 0.75),
                duration: Duration(milliseconds: 700 + (i % 3) * 130),
                curve: Curves.easeInOut,
                builder: (_, v, child) => Opacity(opacity: v, child: child),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Container(
                        decoration: ShapeDecoration(
                          color: AppColors.surfaceAlt,
                          shape: Ios27Radii.shape(Ios27Radii.sm),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Container(
                      height: 10,
                      width: double.infinity,
                      color: AppColors.surfaceAlt,
                    ),
                    const SizedBox(height: 5),
                    Container(
                      height: 9,
                      width: 48,
                      color: AppColors.surfaceAlt,
                    ),
                  ],
                ),
              ),
              childCount: 9,
            ),
          ),
        ),
      ],
    );
  }

  Widget _errorView(double topInset) {
    return SearchFeedback(
      top: topInset,
      bottom: PageChrome.bottomInsetOf(context),
      controller: _scroll,
      icon: IosIcons.wifi_off_rounded,
      title: _error!,
      hint: _errorDetail == null || _errorDetail!.trim().isEmpty
          ? '检查图源设置或网络后再试。'
          : _errorDetail,
      retry: _search,
      action: GhostButton(label: '图源管理', onTap: _openSourceManager),
    );
  }
}

/// 图源管理面板：对应 Mihon 的「扩展仓库 / 浏览源」与 Cimoc 的「图源管理」。
class _SourceManagerSheet extends StatefulWidget {
  const _SourceManagerSheet({this.fixedSourceId, this.onChanged});

  final String? fixedSourceId;
  final VoidCallback? onChanged;

  @override
  State<_SourceManagerSheet> createState() => _SourceManagerSheetState();
}

class _SourceManagerSheetState extends State<_SourceManagerSheet> {
  final TextEditingController _url = TextEditingController();
  final TextEditingController _json = TextEditingController();
  final Map<String, String> _probe = {};
  bool _probing = false;
  bool _busy = false;
  String? _msg;

  @override
  void dispose() {
    _url.dispose();
    _json.dispose();
    super.dispose();
  }

  Future<void> _importUrl() async {
    if (_busy) return;
    final u = _url.text.trim();
    if (u.isEmpty) return;
    final onChanged = widget.onChanged;
    setState(() {
      _busy = true;
      _msg = '正在下载图源列表…';
    });
    try {
      final n = await manga.importSourcesFromUrl(u);
      if (n > 0) onChanged?.call();
      if (!mounted) return;
      setState(() => _msg = '已导入 $n 个图源');
    } on MangaException catch (e) {
      if (!mounted) return;
      setState(() => _msg = '导入失败：${e.message}');
    } catch (e) {
      if (!mounted) return;
      setState(() => _msg = '导入失败：$e');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      } else {
        _busy = false;
      }
    }
  }

  Future<void> _importJson() async {
    if (_busy) return;
    final t = _json.text.trim();
    if (t.isEmpty) return;
    final onChanged = widget.onChanged;
    setState(() {
      _busy = true;
      _msg = '正在导入图源…';
    });
    try {
      final n = await manga.importSources(t);
      if (n > 0) onChanged?.call();
      if (!mounted) return;
      setState(() => _msg = '已导入 $n 个图源');
      _json.clear();
    } on MangaException catch (e) {
      if (!mounted) return;
      setState(() => _msg = '导入失败：${e.message}');
    } catch (e) {
      if (!mounted) return;
      setState(() => _msg = '导入失败：$e');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      } else {
        _busy = false;
      }
    }
  }

  Future<void> _probeAll() async {
    if (_probing) return;
    setState(() {
      _probing = true;
      _probe.clear();
      _msg = '正在逐个请求站点首页…';
    });
    try {
      // 与聚合搜索保持同一可见范围：成人模式未开启时不探测成人站点。
      final all = List<MangaSource>.of(manga.visibleSources);
      for (final s in all) {
        if (!mounted) return;
        String r;
        try {
          r = await manga.probe(s);
        } catch (e) {
          r = '失败：$e';
        }
        if (mounted) setState(() => _probe[s.id] = r);
      }
      if (mounted) {
        setState(() {
          _msg = '体检完成';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _probing = false);
      } else {
        _probing = false;
      }
    }
  }

  Future<void> _select(String id) async {
    if (_busy) return;
    final onChanged = widget.onChanged;
    _busy = true;
    try {
      final old = manga.activeId;
      await manga.switchSource(id);
      manga.registerBuiltins(sources.registerBuiltin);
      if (manga.activeId != old) onChanged?.call();
      if (mounted) setState(() => _msg = null);
    } on MangaException catch (e) {
      if (mounted) setState(() => _msg = e.message);
    } catch (e) {
      if (mounted) setState(() => _msg = '切换失败：$e');
    } finally {
      _busy = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _toggleAdult() async {
    if (_busy) return;
    final onChanged = widget.onChanged;
    _busy = true;
    try {
      final on = manga.adultUnlocked;
      if (on) {
        await setAdultGateUnlocked(false);
        onChanged?.call();
        return;
      }
      final ctrl = TextEditingController();
      try {
        var ok = false;
        final confirm = await showDialog<bool>(
          context: context,
          builder: (ctx) => StatefulBuilder(
            builder: (ctx, setLocal) => GlassAlertDialog(
              title: const Text('开启成人图源'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      kAdultGateNotice,
                      style: TextStyle(fontSize: 12.5, height: 1.5),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: ctrl,
                      style: const TextStyle(fontSize: 13),
                      decoration: const InputDecoration(
                        hintText: kAdultGateConfirmPhrase,
                      ),
                      onChanged: (v) => setLocal(
                        () => ok = v.trim() == kAdultGateConfirmPhrase,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '请输入：$kAdultGateConfirmPhrase',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: AppColors.inkSoft,
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: ok ? () => Navigator.pop(ctx, true) : null,
                  child: const Text('确认开启'),
                ),
              ],
            ),
          ),
        );
        if (confirm == true) {
          await setAdultGateUnlocked(true);
          onChanged?.call();
        }
      } finally {
        ctrl.dispose();
      }
    } catch (e) {
      if (mounted) setState(() => _msg = '切换成人源失败：$e');
    } finally {
      _busy = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _remove(String id) async {
    if (_busy) return;
    final onChanged = widget.onChanged;
    _busy = true;
    try {
      await manga.removeSource(id);
      manga.registerBuiltins(sources.registerBuiltin);
      onChanged?.call();
      if (mounted) setState(() => _msg = '已删除图源 $id');
    } on MangaException catch (e) {
      if (mounted) setState(() => _msg = e.message);
    } catch (e) {
      if (mounted) setState(() => _msg = '删除失败：$e');
    } finally {
      _busy = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _showFormat() async {
    const sample = '''{
  "id": "demo", "name": "示例图源", "baseUrl": "https://example.com",
  "searchUrl": "https://example.com/search?kw={keyword}",
  "searchItem": ".book-item",
  "searchTitle": "a.title", "searchCover": "img@data-src|src",
  "searchLink": "a@href",
  "detailIntro": ".intro", "detailAuthor": ".author",
  "chapterItem": ".chapter-list a",
  "pageImage": "#viewer img@data-src|src"
}''';
    await showDialog<void>(
      context: context,
      builder: (_) => GlassAlertDialog(
        backgroundColor: AppColors.surface,
        title: Text('图源 JSON 格式', style: T.section),
        content: SingleChildScrollView(
          child: SelectableText(
            sample,
            style: const TextStyle(fontSize: 11.5, height: 1.5),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    // 键盘避让由 GlassSheetSurface 统一处理（底部留白 = max(键盘, 手势条) + 8），
    // 这里再叠加 viewInsets 会导致面板内容被键盘高度挤压两次。
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text('图源管理', style: T.title),
                const Spacer(),
                Text('${manga.all.length} 个源', style: T.caption),
              ],
            ),
            const SizedBox(height: 14),
            if (widget.fixedSourceId != null) ...[
              Text('当前页面固定只搜索指定图源，切换默认源不会改变本页范围。', style: T.caption),
              const SizedBox(height: 8),
            ],
            for (final s in manga.all) _sourceRow(s),
            const Divider(height: 22),
            Text('从 URL 导入图源列表', style: T.section),
            const SizedBox(height: 7),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _url,
                    style: TextStyle(fontSize: 12, color: AppColors.ink),
                    decoration: const InputDecoration(
                      isDense: true,
                      hintText: 'https://…/sources.json',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                GhostButton(label: '导入', dense: true, onTap: _importUrl),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(child: Text('粘贴图源 JSON', style: T.section)),
                const SizedBox(width: 8),
                Pressable(
                  onTap: _showFormat,
                  child: Text(
                    '查看格式',
                    maxLines: 1,
                    style: TextStyle(fontSize: 12, color: AppColors.accent),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 7),
            TextField(
              controller: _json,
              maxLines: 3,
              style: TextStyle(fontSize: 11.5, color: AppColors.ink),
              decoration: const InputDecoration(
                isDense: true,
                hintText: '单个 {...} 或 [{...},{...}] 或 {"sources":[...]}',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 9),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                GhostButton(
                  label: '导入这段 JSON',
                  dense: true,
                  onTap: _importJson,
                ),
                GhostButton(
                  label: _probing ? '体检中…' : '图源体检',
                  dense: true,
                  onTap: _probing ? null : _probeAll,
                ),
              ],
            ),
            if (_msg != null) ...[
              const SizedBox(height: 12),
              Text(
                _msg!,
                style: TextStyle(fontSize: 12, color: AppColors.inkSoft),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _sourceRow(MangaSource s) {
    final fixed = widget.fixedSourceId != null;
    final active = fixed
        ? s.id == widget.fixedSourceId
        : s.id == manga.activeId;
    final custom = manga.customRules.containsKey(s.id);
    final adult = s.ageRating == MangaAgeRating.adult;
    final probe = _probe[s.id];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Container(
        padding: const EdgeInsets.all(11),
        decoration: ShapeDecoration(
          color: active ? AppColors.accentSoft : AppColors.surfaceAlt,
          shape: Ios27Radii.shape(Ios27Radii.sm),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    s.name,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppColors.ink,
                    ),
                  ),
                ),
                Text(
                  '${custom ? '自定义' : '内置'}${adult ? ' · 成人' : ''}',
                  style: TextStyle(
                    fontSize: 11,
                    color: adult ? AppColors.danger : AppColors.inkFaint,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(s.baseUrl, style: T.caption),
            if (adult) ...[
              const SizedBox(height: 5),
              Text(
                manga.adultUnlocked ? '成人图源已开启' : '成人图源已锁定',
                style: TextStyle(fontSize: 11.5, color: AppColors.inkSoft),
              ),
            ],
            if (probe != null) ...[
              const SizedBox(height: 4),
              Text(
                probe == '可达' ? '✓ 可达' : '✗ $probe',
                style: TextStyle(
                  fontSize: 11.5,
                  color: probe == '可达' ? AppColors.accent : AppColors.danger,
                ),
              ),
            ],
            const SizedBox(height: 7),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                GhostButton(
                  label: active ? '当前使用' : (fixed ? '固定单源页面' : '切换到此源'),
                  dense: true,
                  onTap: active || fixed || (adult && !manga.adultUnlocked)
                      ? null
                      : () => _select(s.id),
                ),
                if (adult)
                  GhostButton(
                    label: manga.adultUnlocked ? '关闭成人图源' : '开启成人图源',
                    dense: true,
                    onTap: _toggleAdult,
                  ),
                if (custom)
                  GhostButton(
                    label: '删除',
                    dense: true,
                    onTap: () => _remove(s.id),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
