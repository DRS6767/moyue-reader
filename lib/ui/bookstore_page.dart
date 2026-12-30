/// 统一书城：把官方书城（番茄 / 七猫 / 人人）、第三方文库、漫画图源和
/// 全部启用的网络书源收拢到一个入口，用与「找书」相同的源选择器切换。
///
/// 书城内**不聚合**：选中哪个源就只展示该源自己的书城/搜索页；外层「找书」
/// Tab（[SearchPage]）保持原来的多源聚合搜索不变。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../core/ios27.dart';
import '../core/layout.dart';
import '../core/theme.dart';
import '../data/models.dart';
import '../main.dart';
import 'android/material_search.dart';
import 'bookstore_auth.dart';
import 'bookstore_sources.dart';
import 'fanqie_store_page.dart';
import 'ios27/icons.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'widgets.dart';
import 'manga/manga_search_page.dart';
import 'qimao_store_page.dart';
import 'renren_store_page.dart';
import 'search_page.dart';
import 'wenku/wenku_page.dart';

class BookstorePage extends StatefulWidget {
  const BookstorePage({
    super.key,
    this.initialSource = 0,
    this.initialSourceId,
    this.catalogOverride,
    this.onOpenExternal,
  });

  /// 初始官方书城：0 番茄 / 1 七猫 / 2 人人。
  final int initialSource;

  /// 可选：直接指定目录中的某个 id（测试或深链使用）。
  final String? initialSourceId;

  /// 测试可注入完整目录，避免依赖全局初始化的书源仓库。
  final List<BookstoreSourceEntry>? catalogOverride;

  /// 测试可拦截外部源打开（文库/漫画/网络书源）。
  final ValueChanged<BookstoreSourceEntry>? onOpenExternal;

  @override
  State<BookstorePage> createState() => _BookstorePageState();
}

class _BookstorePageState extends State<BookstorePage>
    with WidgetsBindingObserver {
  static const List<String> _officialIds = <String>[
    'store:fanqie',
    'store:qimao',
    'store:renren',
  ];

  late String _selectedId;
  final Set<String> _visited = <String>{};

  bool _fanqieLoggedIn = false;
  bool _wenkuLoggedIn = false;
  bool _renrenLoggedIn = false;
  bool _sfLoggedIn = false;
  bool _cwmLoggedIn = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _selectedId =
        widget.initialSourceId ??
        _officialIds[widget.initialSource.clamp(0, _officialIds.length - 1)];
    _visited.add(_selectedId);
    unawaited(_refreshAuth());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_refreshAuth());
  }

  /// 刷新各平台登录态；失败只影响状态文案，不影响可选源清单。
  Future<void> _refreshAuth() async {
    if (widget.catalogOverride != null) return;
    final auth = await loadBookstoreAuthState();
    if (!mounted) return;
    if (auth.fanqieLoggedIn == _fanqieLoggedIn &&
        auth.wenkuLoggedIn == _wenkuLoggedIn &&
        auth.renrenLoggedIn == _renrenLoggedIn &&
        auth.sfLoggedIn == _sfLoggedIn &&
        auth.cwmLoggedIn == _cwmLoggedIn) {
      return;
    }
    setState(() {
      _fanqieLoggedIn = auth.fanqieLoggedIn;
      _wenkuLoggedIn = auth.wenkuLoggedIn;
      _renrenLoggedIn = auth.renrenLoggedIn;
      _sfLoggedIn = auth.sfLoggedIn;
      _cwmLoggedIn = auth.cwmLoggedIn;
    });
  }

  /// 与「找书」页同源：书源取 [SourceRepo.enabledOf]，漫画取 visibleSources。
  List<BookstoreSourceEntry> _buildCatalog() {
    final override = widget.catalogOverride;
    if (override != null) return override;
    final auth = BookstoreAuthState(
      fanqieLoggedIn: _fanqieLoggedIn,
      wenkuLoggedIn: _wenkuLoggedIn,
      renrenLoggedIn: _renrenLoggedIn,
      sfLoggedIn: _sfLoggedIn,
      cwmLoggedIn: _cwmLoggedIn,
    );
    return buildBookstoreCatalog(
      platforms: <BookstoreSourceEntry>[
        ...buildOfficialStoreEntries(auth),
        ...buildWenkuPlatformEntries(auth),
      ],
      novelSources: sources.enabledOf(MediaKind.novel),
      audioSources: sources.enabledOf(MediaKind.audio),
      mangaSources: manga.visibleSources,
      adultUnlocked: manga.adultUnlocked,
    );
  }

  List<AndroidSourceOption> _pickerOptions(List<BookstoreSourceEntry> catalog) {
    return <AndroidSourceOption>[
      for (final e in catalog)
        AndroidSourceOption(
          id: e.id,
          name: e.name,
          subtitle: e.pickerSubtitle,
          group: e.group,
        ),
    ];
  }

  BookstoreSourceEntry? _findEntry(
    List<BookstoreSourceEntry> catalog,
    String id,
  ) {
    for (final e in catalog) {
      if (e.id == id) return e;
    }
    return null;
  }

  int _officialIndex(String id) {
    return switch (id) {
      'store:fanqie' => 0,
      'store:qimao' => 1,
      'store:renren' => 2,
      _ => 0,
    };
  }

  Future<void> _onPicked(String? id) async {
    if (id == null || id.isEmpty) return;
    final entry = _findEntry(_buildCatalog(), id);
    if (entry == null) return;
    setState(() {
      _selectedId = entry.id;
      if (entry.kind == BookstoreEntryKind.officialStore) {
        _visited.add(entry.id);
      }
    });
    if (entry.kind == BookstoreEntryKind.officialStore) return;
    await _openExternal(entry);
  }

  Future<void> _openExternal(BookstoreSourceEntry entry) async {
    final watcher = widget.onOpenExternal;
    if (watcher != null) {
      watcher(entry);
      return;
    }
    if (!mounted) return;
    final Widget? page = switch (entry.kind) {
      BookstoreEntryKind.officialStore => null,
      BookstoreEntryKind.wenkuPlatform => entry.wenkuPlatform == null
          ? null
          : WenkuPage(initialPlatform: entry.wenkuPlatform),
      BookstoreEntryKind.mangaSource => entry.mangaSourceId == null
          ? null
          : MangaSearchPage(sourceId: entry.mangaSourceId),
      BookstoreEntryKind.bookSource => entry.sourceUrl == null
          ? null
          : SearchPage(
              initialOnlyUrl: entry.sourceUrl,
              initialSourceName: entry.name,
              initialKind: entry.sourceMediaKind,
              lockSingleSource: true,
            ),
    };
    if (page == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => page),
    );
    if (!mounted) return;
    unawaited(_refreshAuth());
  }

  Widget _content(
    List<BookstoreSourceEntry> catalog,
    BookstoreSourceEntry? selected,
  ) {
    if (selected == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            '还没有可用的书城或书源，请先在设置中启用书源。',
            textAlign: TextAlign.center,
            style: T.caption,
          ),
        ),
      );
    }
    if (selected.kind == BookstoreEntryKind.officialStore) {
      return IndexedStack(
        index: _officialIndex(selected.id),
        children: <Widget>[
          _visited.contains('store:fanqie')
              ? const FanqieStorePage(
                  key: ValueKey<String>('store:fanqie'),
                  embedded: true,
                )
              : const SizedBox.shrink(),
          _visited.contains('store:qimao')
              ? const QimaoStorePage(
                  key: ValueKey<String>('store:qimao'),
                  embedded: true,
                )
              : const SizedBox.shrink(),
          _visited.contains('store:renren')
              ? const RenrenStorePage(
                  key: ValueKey<String>('store:renren'),
                  embedded: true,
                )
              : const SizedBox.shrink(),
        ],
      );
    }
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(IosIcons.language_rounded, size: 42, color: AppColors.inkFaint),
            const SizedBox(height: 12),
            Text(selected.name, style: T.section, textAlign: TextAlign.center),
            const SizedBox(height: 6),
            Text(
              '${selected.status} · ${selected.group}\n只展示该源自己的书城/搜索页',
              textAlign: TextAlign.center,
              style: T.caption,
            ),
            const SizedBox(height: 16),
            Pressable(
              scale: 0.96,
              onTap: () => _openExternal(selected),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: AppColors.accent,
                  borderRadius: Ios27Radii.radius(12),
                ),
                child: Text(
                  '打开 ${selected.name}',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final side = tabletSideInset(context);
    const headerHeight = 52.0 + 8 + 38 + 10;
    final topInset = PageChrome.topInsetOf(context, headerHeight);
    final catalog = _buildCatalog();
    final selected =
        _findEntry(catalog, _selectedId) ??
        (catalog.isEmpty ? null : catalog.first);
    final selectedId = selected?.id;

    return PageChrome(
      headerHeight: headerHeight,
      background: AppColors.bg,
      contentMaxWidth: Layout.contentMaxWidthForSize(
        MediaQuery.sizeOf(context),
        dense: true,
      ),
      header: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          SizedBox(
            height: 52,
            child: Row(
              children: <Widget>[
                const NavBack(),
                const SizedBox(width: 4),
                Expanded(child: Text('书城', style: T.title)),
                Padding(
                  padding: EdgeInsets.only(right: 16 + side),
                  child: Text('单源 · 不聚合', style: T.caption),
                ),
              ],
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(16 + side, 0, 16 + side, 10),
            child: Row(
              children: <Widget>[
                AndroidSourcePicker(
                  key: const ValueKey<String>('bookstore:source-picker'),
                  optionsBuilder: () => _pickerOptions(_buildCatalog()),
                  selected: selectedId,
                  selectedName: selected?.name,
                  allLabel: '选择书城/书源',
                  sourceLabel: '书城/书源',
                  showAllOption: false,
                  onChanged: _onPicked,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '${selected?.status ?? '暂无可用书源'} · 只展示该源自己的内容',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: T.caption.copyWith(fontSize: 11.5),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      content: Padding(
        padding: EdgeInsets.only(top: topInset),
        child: _content(catalog, selected),
      ),
    );
  }
}