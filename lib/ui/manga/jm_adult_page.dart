/// 18+ 成人漫画探索页（禁漫 JM 图源）。
///
/// 只有用户在书源/漫画图源管理里输入确认语开启成人源后才从探索页进入。
/// 布局参考解包 JM App 首页：顶部分段（推荐 / 最新 / 热门 / 排行 / 随机），
/// 推荐页按 /promote 专题横滑，其余为 3/6 列封面网格，排行支持日/周/月
/// 与主分类切换，全部数据直接来自 [JmApi]。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/ios27.dart';
import '../../core/theme.dart';
import '../../data/jm_api.dart';
import '../../manga/manga_models.dart';
import '../ios27/components.dart';
import '../ios27/icons.dart';
import '../ios27/page_chrome.dart';
import '../ios27/tablet.dart';
import '../widgets.dart';
import 'jmdw_adult_page.dart';
import '../accounts_page.dart';
import '../adult_novel_page.dart';
import 'manga_detail_page.dart';
import 'manga_search_page.dart';

enum _JmTab { recommend, latest, hot, rank, random, discover }

enum _AdultMode { comic, novel }

const List<(String, String)> _kOrders = [
  ('mv_t', '日榜'),
  ('mv_w', '周榜'),
  ('mv_m', '月榜'),
  ('mv', '最多点阅'),
  ('tf', '最多爱心'),
  ('mr', '最新'),
];

final RegExp _kPromoArrowRe = RegExp(r'[→>]+.*$');

class JmAdultPage extends StatefulWidget {
  const JmAdultPage({super.key});

  @override
  State<JmAdultPage> createState() => _JmAdultPageState();
}

class _JmAdultPageState extends State<JmAdultPage> {
  String get _referer => JmApi.instance.base;

  _AdultMode _mode = _AdultMode.comic;
  _JmTab _tab = _JmTab.recommend;
  bool _loading = true;
  bool _more = false;
  bool _moreError = false;
  String? _error;

  final Map<_JmTab, List<JmBrief>> _grids = <_JmTab, List<JmBrief>>{};
  final Map<_JmTab, int> _totals = <_JmTab, int>{};
  final Map<_JmTab, int> _pages = <_JmTab, int>{};
  List<JmPromoteSection> _promotes = const <JmPromoteSection>[];
  List<JmCategoryInfo> _cats = const <JmCategoryInfo>[];
  String _order = 'mv_w';
  String _cat = '0';
  int _gen = 0;

  // 发现页：热词 + 每周必看
  List<String> _hotTags = const <String>[];
  JmWeekData? _weekData;
  List<JmBrief> _weekItems = const <JmBrief>[];
  String _weekType = 'manga';
  String _weekCat = '';
  int _weekPage = 1;
  int _weekTotal = 0;
  bool _weekLoading = false;
  bool _weekMore = false;
  String? _weekError;
  int _weekGen = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_boot());
  }

  Future<void> _boot() async {
    if (!JmApi.instance.gateEnabled) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = '成人模式未开启，请先在设置中开启';
        });
      }
      return;
    }
    // 每次进入禁漫页强制刷新一次 /setting（图床热更新，失败自动保留本地缓存）。
    await JmApi.instance.ensureSetting(force: true);
    if (!mounted) return;
    unawaited(_loadCats());
    await _load(_tab);
  }

  Future<void> _loadCats() async {
    if (!JmApi.instance.gateEnabled) return;
    try {
      final cs = await JmApi.instance.categories();
      if (!mounted) return;
      setState(() {
        _cats = cs.where((c) => c.id != '0').toList(growable: false);
      });
    } catch (_) {}
  }

  Future<void> _load(_JmTab tab, {bool reset = true}) async {
    if (!JmApi.instance.gateEnabled) {
      if (mounted) {
        setState(() {
          _loading = false;
          _more = false;
          _error = '成人模式未开启，请先在设置中开启';
        });
      }
      return;
    }
    if (tab == _JmTab.discover) {
      await _loadDiscover(reset: reset);
      return;
    }
    final gen = reset ? ++_gen : _gen;
    if (reset) {
      setState(() {
        _loading = true;
        _more = false;
        _moreError = false;
        _error = null;
      });
    } else {
      if (_more) return;
      setState(() {
        _more = true;
        _moreError = false;
      });
    }
    try {
      final api = JmApi.instance;
      var incoming = <JmBrief>[];
      var total = 0;
      int? loadedPage;
      switch (tab) {
        case _JmTab.recommend:
          final ps = await api.promote();
          if (ps.isNotEmpty) {
            if (!mounted || gen != _gen) return;
            setState(() {
              _promotes = ps;
              _loading = false;
              _more = false;
            });
            return;
          }
          incoming = await api.randomRecommend();
          total = incoming.length;
        case _JmTab.latest:
          final page = reset ? 0 : (_pages[tab] ?? 0) + 1;
          incoming = await api.latest(page: page);
          loadedPage = page;
          total = 100000;
        case _JmTab.hot:
          final page = reset ? 1 : (_pages[tab] ?? 1) + 1;
          final p = await api.categoriesFilter(page: page, order: 'mv_w');
          incoming = p.items;
          loadedPage = page;
          total = p.total;
        case _JmTab.rank:
          final page = reset ? 1 : (_pages[tab] ?? 1) + 1;
          final p = await api.categoriesFilter(
            page: page,
            category: _cat,
            order: _order,
          );
          incoming = p.items;
          loadedPage = page;
          total = p.total;
        case _JmTab.random:
          incoming = await api.randomRecommend();
          total = incoming.length;
        case _JmTab.discover:
          return;
      }
      if (!mounted || gen != _gen) return;
      final old = reset ? <JmBrief>[] : (_grids[tab] ?? <JmBrief>[]);
      final seen = old.map((b) => b.id).toSet();
      final merged = <JmBrief>[...old];
      for (final b in incoming) {
        if (seen.add(b.id)) merged.add(b);
      }
      setState(() {
        _grids[tab] = merged;
        _totals[tab] = total;
        // 页码只在请求成功后推进：失败时停留在上一页，重试不会跳过一页。
        if (loadedPage != null) _pages[tab] = loadedPage;
        _loading = false;
        _more = false;
        _moreError = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted || gen != _gen) return;
      setState(() {
        _loading = false;
        _more = false;
        if (reset) {
          _error = e is JmException ? e.toString() : '加载失败：$e';
        } else {
          // 加载更多失败时保留已经显示的列表，只在底部给重试，不整页清空。
          _moreError = true;
        }
      });
    }
  }

  void _setTab(_JmTab t) {
    if (t == _tab) return;
    // 切栏作废上一栏在途请求：旧请求晚回来不能把共享的 _loading/_error
    // 写进新栏，也不能在新栏上弹旧栏的错。
    ++_gen;
    setState(() {
      _tab = t;
      _loading = false;
      _more = false;
      _moreError = false;
      _error = null;
    });
    if (t == _JmTab.discover) {
      unawaited(_loadDiscover(reset: true));
      return;
    }
    final has = t == _JmTab.recommend
        ? (_promotes.isNotEmpty || (_grids[t]?.isNotEmpty ?? false))
        : (_grids[t]?.isNotEmpty ?? false);
    if (!has) unawaited(_load(t));
  }

  String _errText(Object e) => e
      .toString()
      .replaceFirst('JmException: ', '')
      .replaceFirst('Exception: ', '');

  Future<void> _loadDiscover({bool reset = false}) async {
    if (!JmApi.instance.gateEnabled) {
      if (mounted) {
        setState(() {
          _weekLoading = false;
          _weekMore = false;
          _weekError = '成人模式未开启，请先在设置中开启';
        });
      }
      return;
    }
    if (!reset && (_weekLoading || _weekMore)) return;
    final gen = reset ? ++_weekGen : _weekGen;
    final page = reset ? 1 : _weekPage + 1;
    setState(() {
      _weekLoading = reset;
      if (!reset) _weekMore = true;
      if (reset) {
        _weekError = null;
        _weekItems = const <JmBrief>[];
        _weekTotal = 0;
      }
    });
    try {
      final api = JmApi.instance;
      if (reset) {
        try {
          final tags = await api.hotTags();
          if (mounted && gen == _weekGen) setState(() => _hotTags = tags);
        } catch (_) {}
        try {
          final wd = await api.week();
          if (mounted && gen == _weekGen) {
            setState(() {
              _weekData = wd;
              if (wd.types.isNotEmpty &&
                  !wd.types.any((t) => t.id == _weekType)) {
                _weekType = wd.types.first.id;
              }
            });
          }
        } catch (_) {}
      }
      if (!mounted || gen != _weekGen) return;
      final p = await api.weekFilter(
        id: _weekCat,
        type: _weekType,
        page: page,
      );
      if (!mounted || gen != _weekGen) return;
      setState(() {
        if (reset) _weekItems = const <JmBrief>[];
        final seen = _weekItems.map((e) => e.id).toSet();
        final merged = <JmBrief>[..._weekItems];
        for (final b in p.items) {
          if (seen.add(b.id)) merged.add(b);
        }
        _weekItems = merged;
        _weekTotal = p.total;
        _weekPage = page;
        _weekLoading = false;
        _weekMore = false;
        _weekError = null;
      });
    } catch (e) {
      if (!mounted || gen != _weekGen) return;
      setState(() {
        _weekLoading = false;
        _weekMore = false;
        _weekError = _errText(e);
      });
    }
  }

  void _pickWeekType(String t) {
    if (_weekType == t) return;
    setState(() => _weekType = t);
    unawaited(_loadDiscover(reset: true));
  }

  void _pickWeekCat(String id) {
    if (_weekCat == id) return;
    setState(() => _weekCat = id);
    unawaited(_loadDiscover(reset: true));
  }

  Future<void> _openAccount() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const AccountsPage(focus: 'jm'),
      ),
    );
    if (mounted) setState(() {});
  }

  void _pickOrder(String o) {
    if (o == _order) return;
    _order = o;
    unawaited(_load(_JmTab.rank));
  }

  void _pickCat(String c) {
    if (c == _cat) return;
    _cat = c;
    unawaited(_load(_JmTab.rank));
  }

  String _tabLabel(_JmTab t) => switch (t) {
    _JmTab.recommend => '推荐',
    _JmTab.latest => '最新',
    _JmTab.hot => '热门',
    _JmTab.rank => '排行',
    _JmTab.random => '随机',
    _JmTab.discover => '发现',
  };

  MangaBrief _briefOf(JmBrief b) => MangaBrief(
    id: b.id,
    title: b.name,
    cover: b.cover,
    sourceId: 'jm',
    url: '$_referer/album/${b.id}',
    latest: b.category,
  );

  void _open(JmBrief b) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MangaDetailPage(
          brief: _briefOf(b),
          coverHeroTag: 'jm-adult:${b.id}',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final rankExtra = _tab == _JmTab.rank
        ? (_cats.isEmpty ? 31.0 : 64.0)
        : 0.0;
    final headH = 52.0 + 44.0 + (_mode == _AdultMode.novel ? 0.0 : 38.0 + rankExtra);
    final topInset = PageChrome.topInsetOf(context, headH);
    return PageChrome(
      headerHeight: headH,
      background: AppColors.bg,
      header: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _navBar(),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 6, 20, 6),
            child: IosSegmented<_AdultMode>(
              values: _AdultMode.values,
              groupValue: _mode,
              label: (m) => m == _AdultMode.comic ? '漫画' : '小说',
              onChanged: (m) => setState(() => _mode = m),
            ),
          ),
          if (_mode == _AdultMode.comic) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
              child: IosSegmented<_JmTab>(
                values: _JmTab.values,
                groupValue: _tab,
                label: _tabLabel,
                onChanged: _setTab,
              ),
            ),
            if (_tab == _JmTab.rank) _rankFilters(),
          ],
        ],
      ),
      content: _mode == _AdultMode.novel
          ? Padding(
              padding: EdgeInsets.only(top: topInset),
              child: const AdultNovelView(),
            )
          : _body(topInset),
    );
  }

  Widget _navBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 4, 16, 4),
      child: Row(
        children: [
          const NavBack(),
          const SizedBox(width: 4),
          Expanded(child: Text('18+', style: T.display)),
          if (_mode == _AdultMode.comic) ...[
          Pressable(
            scale: 0.95,
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const JmdwAdultPage(),
              ),
            ),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
              decoration: BoxDecoration(
                color: AppColors.danger.withValues(alpha: 0.12),
                borderRadius: Ios27Radii.radius(Ios27Radii.pill),
              ),
              child: Text(
                '禁漫大王',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.danger,
                ),
              ),
            ),
          ),
          Pressable(
            onTap: _openAccount,
            scale: 0.95,
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Icon(
                JmApi.instance.loggedIn
                    ? IosIcons.account_circle
                    : IosIcons.account_circle_outlined,
                size: 21,
                color: JmApi.instance.loggedIn
                    ? AppColors.accent
                    : AppColors.inkSoft,
              ),
            ),
          ),
          Pressable(
            onTap: _loading ? null : () => _load(_tab),
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Icon(
                IosIcons.refresh_rounded,
                size: 20,
                color: AppColors.accent,
              ),
            ),
          ),
          ],
        ],
      ),
    );
  }

  Widget _rankFilters() {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Row(
              children: [
                for (final o in _kOrders)
                  _chip(o.$2, o.$1 == _order, () => _pickOrder(o.$1)),
              ],
            ),
          ),
          if (_cats.isNotEmpty)
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(20, 6, 20, 0),
              child: Row(
                children: [
                  _chip('全部', _cat == '0', () => _pickCat('0')),
                  for (final c in _cats)
                    _chip(c.name, _cat == c.id, () => _pickCat(c.id)),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _chip(String label, bool on, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Pressable(
        scale: 0.96,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: on ? AppColors.accentSoft : AppColors.surfaceAlt,
            borderRadius: Ios27Radii.radius(Ios27Radii.pill),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: on ? FontWeight.w700 : FontWeight.w500,
              color: on ? AppColors.accent : AppColors.inkSoft,
            ),
          ),
        ),
      ),
    );
  }

  Widget _body(double topInset) {
    if (_tab == _JmTab.discover) return _discoverBody(topInset);
    if (_loading) {
      return Padding(
        padding: EdgeInsets.only(top: topInset),
        child: const Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (_error != null && _error!.isNotEmpty) {
      return Padding(
        padding: EdgeInsets.only(top: topInset),
        child: EmptyHint(
          icon: IosIcons.error_outline_rounded,
          title: '加载失败',
          hint: _error,
          action: Pressable(
            onTap: () => _load(_tab),
            child: Text(
              '重试',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: AppColors.accent,
              ),
            ),
          ),
        ),
      );
    }
    if (_tab == _JmTab.recommend && _promotes.isNotEmpty) {
      return ListView.builder(
        padding: EdgeInsets.only(top: topInset + 4, bottom: 28),
        itemCount: _promotes.length,
        itemBuilder: (_, i) => _promoSection(_promotes[i]),
      );
    }
    final items = _grids[_tab] ?? const <JmBrief>[];
    if (items.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(top: topInset),
        child: EmptyHint(
          icon: IosIcons.photo_library_outlined,
          title: '这一栏暂时没有内容',
          hint: '换一栏或点右上角刷新试试',
        ),
      );
    }
    final total = _totals[_tab] ?? items.length;
    final canMore = _tab != _JmTab.random && items.length < total;
    return LayoutBuilder(
      builder: (context, box) {
        final cols = box.maxWidth >= 640 ? 6 : 3;
        const pad = 20.0;
        const gap = 12.0;
        final cellW = (box.maxWidth - pad * 2 - gap * (cols - 1)) / cols;
        final extent = cellW * 1.36 + 48;
        return CustomScrollView(
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(pad, topInset + 8, pad, 12),
              sliver: SliverGrid(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: cols,
                  crossAxisSpacing: gap,
                  mainAxisSpacing: 16,
                  mainAxisExtent: extent,
                ),
                delegate: SliverChildBuilderDelegate(
                  (_, i) => _tile(items[i], cellW),
                  childCount: items.length,
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.only(bottom: 28, top: 2),
                child: Center(
                  child: _more
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : _moreError
                      ? Pressable(
                          onTap: () => _load(_tab, reset: false),
                          child: Text(
                            '加载失败，点此重试',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: AppColors.accent,
                            ),
                          ),
                        )
                      : canMore
                      ? Pressable(
                          onTap: () => _load(_tab, reset: false),
                          child: Text(
                            '加载更多',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: AppColors.accent,
                            ),
                          ),
                        )
                      : Text('没有更多了', style: T.caption),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _discoverBody(double topInset) {
    final wd = _weekData;
    final canMore = _weekItems.length < _weekTotal;
    return ListView(
      padding: EdgeInsets.only(top: topInset, bottom: 28),
      children: [
        if (_hotTags.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 6),
            child: Row(
              children: [
                Container(
                  width: 3,
                  height: 16,
                  decoration: BoxDecoration(
                    color: AppColors.accent,
                    borderRadius: Ios27Radii.radius(Ios27Radii.pill),
                  ),
                ),
                const SizedBox(width: 8),
                Text('热门搜索', style: T.section),
              ],
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(20, 2, 20, 4),
            child: Row(
              children: [
                for (final t in _hotTags)
                  _chip(
                    t,
                    false,
                    () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => MangaSearchPage(
                          initialKeyword: t,
                          sourceId: 'jm',
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
          child: Row(
            children: [
              Container(
                width: 3,
                height: 16,
                decoration: BoxDecoration(
                  color: AppColors.accent,
                  borderRadius: Ios27Radii.radius(Ios27Radii.pill),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(child: Text('每周必看', style: T.section)),
              if (wd != null) Text('发现 · 热词 · 周刊', style: T.caption),
            ],
          ),
        ),
        if (wd != null && wd.types.isNotEmpty)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
            child: Row(
              children: [
                for (final t in wd.types)
                  _chip(t.name, _weekType == t.id, () => _pickWeekType(t.id)),
              ],
            ),
          ),
        if (wd != null && wd.categories.isNotEmpty)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(20, 6, 20, 0),
            child: Row(
              children: [
                _chip('全部期数', _weekCat.isEmpty, () => _pickWeekCat('')),
                for (final c in wd.categories)
                  _chip(c.name, _weekCat == c.id, () => _pickWeekCat(c.id)),
              ],
            ),
          ),
        const SizedBox(height: 6),
        if (_weekLoading && _weekItems.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 36),
            child: Center(
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          )
        else if (_weekError != null && _weekItems.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 10),
            child: Column(
              children: [
                Text(
                  '发现页加载失败：$_weekError',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: AppColors.danger),
                ),
                const SizedBox(height: 8),
                TextButton(
                  onPressed: () => _loadDiscover(reset: true),
                  child: const Text('重试'),
                ),
              ],
            ),
          )
        else if (_weekItems.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 30),
            child: Center(
              child: Text('这一期暂时没有内容', style: T.caption),
            ),
          )
        else
          LayoutBuilder(
            builder: (context, box) {
              final cols = box.maxWidth >= 640 ? 6 : 3;
              const pad = 20.0;
              const gap = 12.0;
              final cellW = (box.maxWidth - pad * 2 - gap * (cols - 1)) / cols;
              return GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(pad, 8, pad, 6),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: cols,
                  crossAxisSpacing: gap,
                  mainAxisSpacing: 16,
                  mainAxisExtent: cellW * 1.36 + 50,
                ),
                itemCount: _weekItems.length,
                itemBuilder: (_, i) => _tile(_weekItems[i], cellW),
              );
            },
          ),
        if (_weekItems.isNotEmpty)
          Center(
            child: _weekMore
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : canMore
                ? TextButton(
                    onPressed: () => _loadDiscover(),
                    child: const Text('加载更多'),
                  )
                : Text('没有更多了', style: T.caption),
          ),
      ],
    );
  }

  Widget _tile(JmBrief b, double w) {
    return Pressable(
      onTap: () => _open(b),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Cover(
            url: b.cover,
            title: b.name,
            width: w,
            height: w * 1.36,
            referer: _referer,
            radius: Ios27Radii.md,
          ),
          const SizedBox(height: 6),
          Text(
            b.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12.5,
              height: 1.3,
              fontWeight: FontWeight.w600,
              color: AppColors.ink,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            b.author.isNotEmpty ? b.author : b.category,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: T.caption,
          ),
        ],
      ),
    );
  }

  Widget _promoSection(JmPromoteSection sec) {
    final title = sec.title.replaceAll(_kPromoArrowRe, '').trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
          child: Row(
            children: [
              Container(
                width: 3,
                height: 16,
                decoration: BoxDecoration(
                  color: AppColors.accent,
                  borderRadius: Ios27Radii.radius(Ios27Radii.pill),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title.isEmpty ? '专题' : title,
                  style: T.section,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Text('${sec.items.length} 部', style: T.caption),
            ],
          ),
        ),
        SizedBox(
          height: 204,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 20),
            itemCount: sec.items.length,
            separatorBuilder: (_, _) => const SizedBox(width: 12),
            itemBuilder: (_, i) {
              final b = sec.items[i];
              return SizedBox(
                width: 108,
                child: Pressable(
                  onTap: () => _open(b),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Cover(
                        url: b.cover,
                        title: b.name,
                        width: 108,
                        height: 147,
                        referer: _referer,
                        radius: Ios27Radii.md,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        b.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.25,
                          fontWeight: FontWeight.w600,
                          color: AppColors.ink,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
