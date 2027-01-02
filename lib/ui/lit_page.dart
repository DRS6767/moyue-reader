///
/// 只说三件事：
/// 1. 检索走 `LitRepo`（Libgen / Sci-Hub / arXiv / 标准电子书），境内可直连；
/// 2. 下到本地后，TXT / EPUB 直接进书架用内置阅读器读，其余格式交给系统；
/// 3. PDF / DOC / CAJ 一律不在应用内解析（产品线约定）。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/ios27.dart';
import '../core/layout.dart';
import '../core/theme.dart';
import '../lit/arxiv_source.dart';
import '../lit/crossref_source.dart';
import '../lit/gutenberg_source.dart';
import '../lit/github_source.dart';
import '../lit/libgen_source.dart';
import '../lit/lit_models.dart';
import '../lit/lit_progress.dart';
import '../lit/lit_repo.dart';
import '../lit/scihub_source.dart';
import '../lit/standard_ebooks_source.dart';
import '../lit/unpaywall_source.dart';
import '../main.dart';
import 'android/material_search.dart';
import 'ios27/icons.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'motion/stagger.dart';
import 'lit_detail_page.dart';
import 'search_disclaimer.dart';
import 'search_feedback.dart';
import 'search_history.dart';
import 'search_sort.dart';
import 'widgets.dart';

class LitPage extends StatefulWidget {
  const LitPage({super.key, this.repo});

  /// 测试可注入受控仓库；正常页面使用 [LitRepo.instance]。
  final LitRepo? repo;

  @override
  State<LitPage> createState() => _LitPageState();
}

class _LitPageState extends State<LitPage> {
  final _controller = TextEditingController();
  final _focus = FocusNode();

  /// 【v1.26.58】文献列表的滚动控制器：传给 PageChrome 好挂细滚动条。
  final _scroll = ScrollController();

  LitRepo get _repo => widget.repo ?? LitRepo.instance;

  /// null = 全部源。
  String? _only;
  String _keyword = '';
  String _searchedQuery = '';
  bool _busy = false;

  /// 当前列表是不是「中文书目」直接翻目录来的（不是关键词搜索）。
  /// 切到别的源 / 清空时必须一起撤掉，否则会把古登堡目录当成新源的结果。
  bool _browsingZh = false;
  List<LitHit> _hits = const [];
  SearchSortMode _sort = SearchSortMode.timeAsc;
  List<String> _errors = const [];

  /// 还在路上的源名。检索是流式的（谁先回谁先显示），所以这里用来告诉用户
  /// 「不是没结果，是还剩这几家没回」—— 慢源（Libgen / Sci-Hub）经常十几秒。
  List<String> _pending = const [];

  /// 本轮检索发出去的源总数。用来判断「一条回音都还没有」。
  int _pendingCount = 0;

  /// 检索序号：慢源的旧结果回来时不能覆盖新一轮的结果。
  int _seq = 0;
  String? _activeSource;

  /// 已经下到本机的条目（列表里显示对勾，不用点进去才发现）。
  final Set<String> _done = {};

  /// 上一次实际编辑过的文本。光标或选区变化也会触发 controller 监听，
  /// 不能把“只是点了一下输入框”误判成改词并清掉当前结果。
  String _lastEditedText = '';

  void _onInputChanged() {
    final text = _controller.text;
    if (text == _lastEditedText) return;
    _lastEditedText = text;
    final query = text.trim();
    if (query == _searchedQuery && !_browsingZh) return;
    ++_seq;
    final visible =
        _keyword.isNotEmpty ||
        _hits.isNotEmpty ||
        _errors.isNotEmpty ||
        _busy ||
        _pending.isNotEmpty ||
        _browsingZh;
    _searchedQuery = '';
    if (!mounted || !visible) return;
    setState(() {
      _browsingZh = false;
      _keyword = '';
      _hits = const [];
      _errors = const [];
      _busy = false;
      _pending = const [];
      _pendingCount = 0;
      _done.clear();
    });
  }

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onInputChanged);
  }

  @override
  void dispose() {
    _controller.removeListener(_onInputChanged);
    _controller.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _search(String q) async {
    final key = q.trim();
    if (key.isEmpty || (_busy && key == _searchedQuery && _activeSource == _only)) return;
    final seq = ++_seq;
    _activeSource = _only;
    _searchedQuery = key;
    setState(() => _busy = true);
    if (!await _disclaimer(seq)) return;
    if (!mounted || seq != _seq) return;
    _focus.unfocus();

    // 只把「这一轮真的会发请求」的源列进「还在等」。Unpaywall 在查询没有
    // DOI 时压根不会被调起，照 allSources 列会让它永远挂在 pending 里。
    final want = LitRepo.sourcesFor(key, only: _only == null ? null : {_only!});
    final pendingNames = <String>[for (final id in want) LitRepo.nameOf(id)];

    setState(() {
      _browsingZh = false;
      _keyword = key;
      _busy = true;
      _hits = const [];
      _errors = const [];
      _pending = pendingNames;
      _pendingCount = pendingNames.length;
    });
    // 历史在**发起时**记，不等结果：搜「量子力学」八个源全空转也是有效输入，
    // 用户下次还要再搜一次那几个字。别的页面（找书 / 漫画 / 文库）同样口径。
    unawaited(app.addHistory(key, scope: SearchScope.lit));

    try {
      // 流式：哪个源先回就先把它的结果摆上屏，不等慢的那几家。
      final r = await _repo.search(
        key,
        only: _only == null ? null : {_only!},
        onPartial: (source, hits, errors) {
          if (!mounted || seq != _seq) return;
          final name = LitRepo.nameOf(source);
          setState(() {
            _hits = hits;
            _errors = errors;
            _pending = _pending.where((n) => n != name).toList(growable: false);
          });
        },
      );
      if (!mounted || seq != _seq) return;
      setState(() {
        _hits = r.hits;
        _errors = r.errors;
        _busy = false;
        _pending = const [];
      });
      // 标记已经下过的条目。本地查文件失败不该把整轮搜索变成未捕获异常。
      try {
        final flags = await Future.wait(
          r.hits.map((h) async => (h.key, await _repo.hasFile(h))),
        );
        if (!mounted || seq != _seq) return;
        setState(() {
          for (final (k, ok) in flags) {
            if (ok) _done.add(k);
          }
        });
      } catch (_) {}
    } catch (e) {
      if (!mounted || seq != _seq) return;
      setState(() {
        _busy = false;
        _pending = const [];
        _errors = ['搜索失败：$e'];
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    // 导航行跟随系统字号长高，源条保持至少 44dp 触控高度。
    final textScale = MediaQuery.textScalerOf(context).scale(1);
    final titleHeight = math.max(
      Ios27Sizes.touchTarget,
      (T.display.fontSize ?? 34) * (T.display.height ?? 1.206) * textScale,
    );
    final chipHeight = math.max(
      Ios27Sizes.touchTarget,
      (12.5 * 1.2 * textScale) + 12,
    );
    final headH = 82 + titleHeight + chipHeight;
    final topInset = PageChrome.topInsetOf(context, headH);
    return PageChrome(
      headerHeight: headH,
      // 压栈进来的二级页：整页必须自带底，否则滑入过程中下层 tab 的内容
      // 会从缝隙里透上来，看着像「几套组件同时出现」。
      background: AppColors.bg,
      // 平板上收窄到 720 居中：文献条目是一行一行的元数据 + 摘要，
      // 拉到整屏宽之后标题与右侧按钮离得太远。
      contentMaxWidth: Layout.listMaxWidth,
      header: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 导航行整屏宽（返回键贴屏幕左边），搜索栏与源条跟着内容列居中：
          // 两条边不一致的话，平板上「搜索框从 240dp 开始、源条从 0 开始」，
          // 看着像两个页面拼起来的。
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 2, 20, 6),
            child: Row(
              children: [
                const NavBack(),
                const SizedBox(width: 6),
                Text('文献库', style: T.display),
              ],
            ),
          ),
          TabletFrame(
            maxWidth: Layout.listMaxWidth,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: AndroidSearchBar(
                    controller: _controller,
                    focusNode: _focus,
                    hintText: '书名 / 作者 / DOI',
                    onSubmit: _search,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
                  child: SizedBox(
                    height: chipHeight,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      children: [
                        _sourceChip(null, '全部'),
                        _sourceChip(LibgenSource.id, LibgenSource.name),
                        _sourceChip(GutenbergSource.id, GutenbergSource.name),
                        _sourceChip(
                          StandardEbooksSource.id,
                          StandardEbooksSource.name,
                        ),
                        _sourceChip(ArxivSource.id, ArxivSource.name),
                        _sourceChip(CrossrefSource.id, CrossrefSource.name),
                        _sourceChip(UnpaywallSource.id, UnpaywallSource.name),
                        _sourceChip(SciHubSource.id, SciHubSource.name),
                        // 【v1.26.40】GitHub 书库：作者自托管书稿 / 开源手册。
                        _sourceChip(GithubSource.id, GithubSource.name),
                        // 中文公版书在古登堡里是繁体（《紅樓夢》），搜简体
                        // 命中 0 条。给一个「中文书目」入口，直接翻 zh 目录。
                        _browseChip(),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
        ],
      ),
      scrollController: _scroll,
      content: _body(topInset),
    );
  }

  /// 单个源筛选按钮。
  Widget _sourceChip(String? id, String label) {
    final active = _only == id;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: Ios27Sizes.touchTarget),
        child: Pressable(
          onTap: () {
            final draft = _controller.text.trim();
            if (draft.isNotEmpty) {
              if (_only == id) return;
              setState(() => _only = id);
              unawaited(_search(draft));
              return;
            }
            // 没有关键词时源切换不清结果：尤其「中文书目」是古登堡的目录，
            // 切到别的源还留着它会让用户误以为那些书来自新选的源。
            if (_browsingZh && id == GutenbergSource.id) return;
            ++_seq;
            setState(() {
              _only = id;
              _browsingZh = false;
              _hits = const [];
              _errors = const [];
              _busy = false;
              _pending = const [];
              _pendingCount = 0;
              _done.clear();
            });
          },
          scale: 0.96,
          child: Center(
            widthFactor: 1,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6),
              decoration: ShapeDecoration(
                color: active
                    ? AppColors.accent
                    : AppColors.surfaceAlt.withValues(alpha: 0.7),
                shape: Ios27Radii.shape(Ios27Radii.pill),
              ),
              child: Text(
                label,
                maxLines: 1,
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.2,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                  color: active ? AppColors.bg : AppColors.inkSoft,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 「中文书目」：直接翻古登堡的 zh 目录，不经过关键词。
  ///
  /// 中文公版书在古登堡目录里是**繁体**（《紅樓夢》《三國志演義》），
  /// gutendex 按原文匹配，搜简体一条都出不来。与其在客户端做繁简转换
  /// （字形一对多，转出来还可能不匹配），不如直接给一个目录入口。
  Widget _browseChip() {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: Ios27Sizes.touchTarget),
        child: Pressable(
          onTap: _browseChinese,
          scale: 0.96,
          child: Center(
            widthFactor: 1,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6),
              decoration: ShapeDecoration(
                color: AppColors.surfaceAlt.withValues(alpha: 0.7),
                shape: Ios27Radii.shape(Ios27Radii.pill),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    IosIcons.menu_book_rounded,
                    size: 13,
                    color: AppColors.inkSoft,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    '中文书目',
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.2,
                      color: AppColors.inkSoft,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<bool> _disclaimer(int seq) async {
    try {
      await ensureSearchDisclaimer(context);
      return mounted && seq == _seq;
    } catch (_) {
      if (mounted && seq == _seq) {
        setState(() {
          _busy = false;
          _pending = const [];
          _errors = ['打开搜索提示失败，请重试'];
        });
      }
      return false;
    }
  }

  Future<void> _browseChinese() async {
    if (_busy && _browsingZh) return;
    // Clear first: the controller listener invalidates the previous sequence.
    _controller.clear();
    final seq = ++_seq;
    setState(() {
      _busy = true;
      _browsingZh = true;
    });
    if (!await _disclaimer(seq)) return;
    if (!mounted || seq != _seq) return;
    _focus.unfocus();

    _searchedQuery = '';
    setState(() {
      _only = GutenbergSource.id;
      _keyword = '';
      _browsingZh = true;
      _busy = true;
      _hits = const [];
      _errors = const [];
      _done.clear();
      // 单源，但仍然走同一套「还在等」语义：切过来时旧搜索的残留不能留着，
      // 否则 `_body` 的转圈条件（pending == 总数）恒假，页面会从空白起步。
      _pending = const [GutenbergSource.name];
      _pendingCount = 1;
    });
    try {
      final hits = await _repo.browseChinese();
      if (!mounted || seq != _seq) return;
      // 先把书目摆上屏，本地「已下载」状态随后异步补齐（D4）：
      // 不等本地文件检查转圈，书目先可见；检查失败按未知处理——不标已下载，
      // 也不会误触发重复下载。
      setState(() {
        _hits = hits;
        _busy = false;
        _pending = const [];
      });
      unawaited(_patchLocalFlags(hits, seq));
    } catch (e) {
      if (!mounted || seq != _seq) return;
      setState(() {
        _busy = false;
        _pending = const [];
        _errors = ['古登堡目录加载失败：$e'];
      });
    }
  }

  /// 异步补齐本地「已下载」角标。任一检查抛异常按未知处理（不标 done），
  /// 旧序号 / 页面已销毁时不回写。
  Future<void> _patchLocalFlags(List<LitHit> hits, int seq) async {
    final flags = await Future.wait(
      hits.map((h) async {
        try {
          return (h.key, await _repo.hasFile(h));
        } catch (_) {
          // 本地文件检查失败只影响角标：书目保留，状态留未知。
          return (h.key, false);
        }
      }),
    );
    if (!mounted || seq != _seq) return;
    setState(() {
      _done
        ..clear()
        ..addAll(flags.where((e) => e.$2).map((e) => e.$1));
    });
  }

  Widget _body(double topInset) {
    // 只有「一条结果都还没有、也还没人回话」时才转圈。
    // 一旦有源落地就立刻摆出来 —— 慢源（Libgen / Sci-Hub）拖十几秒是常态，
    // 以前这里整屏转圈，用户看到的就是「一直在加载」。判据见 lit_progress。
    if (shouldSpin(
      busy: _busy,
      hitCount: _hits.length,
      pendingCount: _pending.length,
      totalSources: _pendingCount,
    )) {
      return Padding(
        padding: EdgeInsets.only(top: topInset),
        child: const Center(
          child: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (_hits.isEmpty) {
      // 没搜过：先摆搜索历史，再摆引导。用户上次搜的「三体」「红楼梦」
      // 比一句「搜文献、论文、公版书」有用得多。
      final hist = app.historyOf(SearchScope.lit);
      if (_keyword.isEmpty && !_browsingZh && hist.isNotEmpty) {
        return ListView(
          controller: _scroll,
          padding: EdgeInsets.fromLTRB(
            20,
            topInset + 4,
            20,
            PageChrome.bottomInsetOf(context),
          ),
          children: [
            SearchHistoryBoard(
              scope: SearchScope.lit,
              onPick: (w) {
                _controller.text = w;
                unawaited(_search(w));
              },
              onChanged: () => setState(() {}),
            ),
            const SizedBox(height: 18),
            EmptyHint(
              icon: IosIcons.library_books_outlined,
              title: '搜文献、论文、公版书',
              hint: emptyHint(
                keyword: _keyword,
                pending: _pending,
                errors: _errors,
              ),
            ),
          ],
        );
      }
      final complete = !_busy && _pending.isEmpty;
      final waiting = !complete;
      final hasErrors = complete && _errors.isNotEmpty;
      final browsingEmpty = _browsingZh && complete && _errors.isEmpty;
      final hint = browsingEmpty
          ? '古登堡目录这次没有返回可展示的中文公版书。'
          : emptyHint(keyword: _keyword, pending: _pending, errors: _errors);
      return SearchFeedback(
        top: topInset,
        bottom: PageChrome.bottomInsetOf(context),
        controller: _scroll,
        icon: hasErrors
            ? IosIcons.wifi_off_rounded
            : (waiting
                  ? IosIcons.travel_explore_rounded
                  : (_browsingZh
                        ? IosIcons.menu_book_rounded
                        : (_keyword.isEmpty
                              ? IosIcons.library_books_outlined
                              : IosIcons.search_off_rounded))),
        title: hasErrors
            ? (_browsingZh ? '中文书目加载失败' : '搜索未完成')
            : (waiting
                  ? '正在查找更多来源'
                  : (_browsingZh
                        ? '中文书目暂无条目'
                        : (_keyword.isEmpty ? '搜文献、论文、公版书' : '没有结果'))),
        hint: hint,
        retry: hasErrors && !_browsingZh && _keyword.isNotEmpty
            ? () => _search(_controller.text)
            : null,
        action: complete && _browsingZh
            ? GhostButton(label: '重新加载目录', onTap: _browseChinese)
            : null,
      );
    }

    // 列表尾部：错误 + 「还在等哪几家」。
    final tail = tailLines(pending: _pending, errors: _errors);
    // 流式阶段保持仓库给出的固定合并顺序，避免慢源落地时把用户刚准备点
    // 的条目挤走；整轮结束后再应用当前排序。
    final sorted = _busy
        ? _hits
        : sortBySearchMode(
            _hits,
            _sort,
            timeOf: (h) => parseSearchTimeMillis(h.year),
          );
    return CustomScrollView(
      controller: _scroll,
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(20, topInset + 2, 16, 4),
            child: SizedBox(
              width: double.infinity,
              child: SearchResultHeader(
                summary: '找到 ${sorted.length} 条结果',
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
          sliver: SliverList.builder(
            itemCount: sorted.length + (tail.isEmpty ? 0 : 1),
            itemBuilder: (_, i) {
              final last = i == sorted.length + (tail.isEmpty ? 0 : 1) - 1;
              final child = i == sorted.length
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
                      child: Text(
                        tail.join(' · '),
                        style: TextStyle(
                          fontSize: 11.5,
                          color: AppColors.inkFaint,
                        ),
                      ),
                    )
                  : StaggerItem.maybe(
                      index: i,
                      group: 'lit-hits',
                      child: _tile(sorted[i]),
                    );
              return Padding(
                padding: EdgeInsets.only(bottom: last ? 0 : 8),
                child: child,
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _tile(LitHit hit) {
    final done = _done.contains(hit.key);
    return Pressable(
      onTap: () => _openDetail(hit),
      scale: 0.99,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 12, 8, 12),
        decoration: ShapeDecoration(
          color: AppColors.surface,
          shape: Ios27Radii.shape(Ios27Radii.md),
          shadows: Ios27Shadow.forSurface(AppColors.isDark),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _formatBadge(hit),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    hit.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14.5,
                      height: 1.3,
                      fontWeight: FontWeight.w600,
                      color: AppColors.ink,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    [
                      if (hit.author.isNotEmpty) hit.author,
                      if (hit.year.isNotEmpty) hit.year,
                      if (hit.language.isNotEmpty) hit.language,
                      if (hit.size.isNotEmpty) hit.size,
                      _sourceLabel(hit.source),
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      height: 1.2,
                      color: AppColors.inkFaint,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            SizedBox(
              width: 34,
              height: 44,
              child: Center(
                child: Icon(
                  done
                      ? IosIcons.check_circle_rounded
                      : IosIcons.chevron_right_rounded,
                  size: 18,
                  color: done ? AppColors.accent : AppColors.inkFaint,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openDetail(LitHit hit) async {
    _focus.unfocus();
    await Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => LitDetailPage(hit: hit)));
    if (!mounted) return;
    try {
      final ok = await _repo.hasFile(hit);
      // 查文件也要等一下；这期间用户可能已经退出文献页，
      // 直接 setState 会撞「setState() called after dispose()」。
      if (!mounted) return;
      if (ok) setState(() => _done.add(hit.key));
    } catch (_) {}
  }

  Widget _formatBadge(LitHit hit) {
    final color = switch (hit.ext) {
      'pdf' => const Color(0xFFB3261E),
      'epub' => const Color(0xFF2E7D32),
      'txt' => const Color(0xFF4A6FA5),
      _ => AppColors.inkSoft,
    };
    return Container(
      width: 42,
      height: 54,
      decoration: ShapeDecoration(
        color: color.withValues(alpha: 0.10),
        shape: Ios27Radii.shape(Ios27Radii.inner(Ios27Radii.md, 12)),
      ),
      alignment: Alignment.center,
      child: Text(
        hit.displayExt,
        style: TextStyle(
          fontSize: 10,
          height: 1.1,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.2,
          color: color,
        ),
      ),
    );
  }

  static String _sourceLabel(String id) => switch (id) {
    LibgenSource.id => 'Libgen',
    SciHubSource.id => 'Sci-Hub',
    ArxivSource.id => 'arXiv',
    StandardEbooksSource.id => '标准电子书',
    UnpaywallSource.id => 'Unpaywall',
    _ => id,
  };
}
