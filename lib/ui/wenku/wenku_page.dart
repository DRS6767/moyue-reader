///
/// 文库书城：按平台切换的第三方文库搜索入口（轻小说文库 / 人人书库 /
/// SF 菠萝包 / 刺猬猫），每个平台只搜自己的接口或站点，**不聚合**。
///
/// 轻小说文库数据来自 wenku8，需要登录后才能搜索；网络不通时给的是
/// 「线路探测」而不是一句「加载失败」——因为这个站点在国内部分网络下
/// 确实连不上，用户需要能自己确认到底是「站点挂了」还是「我的网络过不去」。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:moyue_reader/core/ios27.dart';
import 'package:moyue_reader/ui/ios27/icons.dart';

import 'package:flutter/material.dart';

import '../../core/layout.dart';
import '../../core/theme.dart';
import '../../data/book_query.dart';
import '../../data/ciweimao_api.dart';
import '../../data/models.dart';
import '../../data/renren_api.dart';
import '../../data/sf_app_api.dart';
import '../../main.dart';
import '../../wenku/wenku_exception.dart';
import '../../wenku/wenku_models.dart';
import '../../wenku/wenku_platforms.dart';
import '../../wenku/wenku_repository.dart';
import '../../wenku/wenku_rules.dart';
import '../accounts_page.dart';
import '../android/material_search.dart';
import '../bookstore_auth.dart';
import '../bookstore_page.dart';
import '../bookstore_sources.dart';
import '../detail_page.dart';
import '../manga/manga_search_page.dart';
import '../search_disclaimer.dart';
import '../search_feedback.dart';
import '../search_history.dart';
import '../search_page.dart';
import '../ios27/components.dart' show IosScrollbar;
import '../ios27/page_chrome.dart';
import '../ios27/tablet.dart';
import '../widgets.dart';
import 'wenku_detail_page.dart';

class WenkuPage extends StatefulWidget {
  const WenkuPage({
    super.key,
    this.repo,
    this.loginOverride,
    this.initialPlatform,
  });

  /// 测试可注入受控仓库；正常页面使用全局 [wenku]。
  final WenkuRepository? repo;

  /// 测试可替代统一登录入口；正常页面始终推入统一「账号管理」页的对应平台项。
  final Future<void> Function(BuildContext context)? loginOverride;

  /// 从统一书城选择某个文库平台时，直接落到该平台。
  final WenkuPlatform? initialPlatform;

  @override
  State<WenkuPage> createState() => _WenkuPageState();
}

class _WenkuPageState extends State<WenkuPage> {
  WenkuRepository get _repo => widget.repo ?? wenku;

  final _ctrl = TextEditingController();
  final _focus = FocusNode();

  /// 【v1.26.58】检索结果的滚动控制器（挂全站那条细滚动条）。
  final _scroll = ScrollController();

  late WenkuPlatform _platform;
  bool _searching = false;
  int _searchGen = 0;
  String _searchedQuery = '';
  String _lastEditedText = '';
  int _loginGen = 0;
  int _probeGen = 0;

  /// 是否已经搜过一次（v1.26.35）。用来区分「刚进来，该显示历史」
  /// 和「搜过了但没有结果，该显示空态」—— 两者结果列表都是空。
  bool _hasSearched = false;

  BookSearchField _field = BookSearchField.all;
  String? _error;
  String? _errorDetail;
  bool _errorNeedsLogin = false;
  List<WenkuBookBrief> _results = const [];
  List<Book> _books = const [];
  bool _loggedIn = false;
  bool _loggingIn = false;
  bool _probing = false;
  String? _probeMsg;

  /// 统一书城选择器里其它平台的登录态（番茄 / 当前平台之外的文库平台）。
  BookstoreAuthState _sharedAuth = const BookstoreAuthState();

  bool get _isWenku => _platform == WenkuPlatform.wenku;

  String _scopeOf(WenkuPlatform p) => switch (p) {
    WenkuPlatform.wenku => SearchScope.wenku,
    WenkuPlatform.renren => SearchScope.renren,
    WenkuPlatform.sf => SearchScope.sf,
    WenkuPlatform.cwm => SearchScope.cwm,
  };

  String get _historyScope => _scopeOf(_platform);

  bool _syncLoggedIn(WenkuPlatform p) => switch (p) {
    WenkuPlatform.wenku => false,
    WenkuPlatform.renren => RenrenApi.instance.loggedIn,
    WenkuPlatform.sf => SfApi.instance.session != null,
    WenkuPlatform.cwm => CwmApi.instance.session != null,
  };

  @override
  void initState() {
    super.initState();
    _platform = widget.initialPlatform ?? WenkuPlatform.wenku;
    _ctrl.addListener(_onInputChanged);
    _refreshLogin();
    unawaited(_refreshSharedAuth());
  }

  Future<void> _refreshSharedAuth() async {
    final next = await loadBookstoreAuthState();
    if (!mounted) return;
    final same =
        next.fanqieLoggedIn == _sharedAuth.fanqieLoggedIn &&
        next.wenkuLoggedIn == _sharedAuth.wenkuLoggedIn &&
        next.renrenLoggedIn == _sharedAuth.renrenLoggedIn &&
        next.sfLoggedIn == _sharedAuth.sfLoggedIn &&
        next.cwmLoggedIn == _sharedAuth.cwmLoggedIn;
    if (same) return;
    setState(() => _sharedAuth = next);
  }

  void _onInputChanged() {
    final text = _ctrl.text;
    if (text == _lastEditedText) return;
    _lastEditedText = text;
    final query = text.trim();
    if (query == _searchedQuery) return;
    ++_searchGen;
    final visible =
        _searching || _hasSearched || _results.isNotEmpty || _books.isNotEmpty || _error != null;
    _searchedQuery = '';
    if (!mounted || !visible) return;
    setState(() {
      _searching = false;
      _hasSearched = false;
      _error = null;
      _errorDetail = null;
      _errorNeedsLogin = false;
      _results = const [];
      _books = const [];
    });
  }

  @override
  void dispose() {
    _ctrl.removeListener(_onInputChanged);
    _ctrl.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<bool> _refreshLogin() async {
    // 只看 Cookie 会把游客判成已登录（站点对游客也下发 jieqiUserInfo），
    // 结果是「显示已登录、搜索却被踢到登录页」。这里问站点要一次真实答案。
    final gen = ++_loginGen;
    final platform = _platform;
    bool ok;
    if (platform == WenkuPlatform.wenku) {
      ok = await _repo.session.verifyLoggedIn();
    } else {
      ok = _syncLoggedIn(platform);
    }
    if (!mounted || gen != _loginGen || platform != _platform) return false;
    setState(() => _loggedIn = ok);
    return ok;
  }

  /// 过滤链：轻小说文库按字段搜，其它平台固定全字段/关键词。
  String get _hint {
    if (!_isWenku) return _platform.searchHint;
    return switch (_field) {
      BookSearchField.all => '书名 / 作者 / 书籍 ID，空格分隔多词',
      BookSearchField.title => '输入书名',
      BookSearchField.author => '输入作者名',
      BookSearchField.tags => '输入标签',
      BookSearchField.id => '输入完整书籍 ID',
    };
  }

  /// 切换平台：取消旧平台请求、清空搜索框/结果/错误/线路提示，
  /// 按新平台刷新登录态与历史栏。
  void _switchPlatform(WenkuPlatform platform) {
    if (platform == _platform) return;
    ++_searchGen;
    ++_loginGen;
    ++_probeGen;
    _ctrl.removeListener(_onInputChanged);
    _ctrl.clear();
    _ctrl.addListener(_onInputChanged);
    _lastEditedText = '';
    _searchedQuery = '';
    setState(() {
      _platform = platform;
      _searching = false;
      _hasSearched = false;
      _error = null;
      _errorDetail = null;
      _errorNeedsLogin = false;
      _results = const [];
      _books = const [];
      _field = BookSearchField.all;
      _probing = false;
      _probeMsg = null;
      _loggedIn = platform == WenkuPlatform.wenku
          ? false
          : _syncLoggedIn(platform);
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
    unawaited(_refreshLogin());
  }

  Future<void> _search() async {
    final platform = _platform;
    final kw = _ctrl.text.trim();
    if (kw.isEmpty) return;
    // 同一个词还在路上：重复点「搜索」或键盘提交不再发第二轮请求。
    if (_searching && kw == _searchedQuery) return;
    final field = _field;
    final gen = ++_searchGen;
    _searchedQuery = kw;
    await ensureSearchDisclaimer(context);
    if (!mounted || gen != _searchGen || platform != _platform) return;
    _focus.unfocus();
    if (!_isWenku && !_loggedIn) {
      setState(() {
        _searching = false;
        _hasSearched = true;
        _error = '登录后才能搜索${platform.label}';
        _errorDetail = platform.loginRequiredHint;
        _errorNeedsLogin = true;
        _results = const [];
        _books = const [];
      });
      return;
    }
    // 【v1.26.35】各平台历史分开存放；当前平台只在当前平台自己的历史里。
    unawaited(app.addHistory(kw, scope: _scopeOf(platform)));
    setState(() {
      _searching = true;
      _hasSearched = true;
      _error = null;
      _errorDetail = null;
      _errorNeedsLogin = false;
      _results = const [];
      _books = const [];
    });
    if (platform == WenkuPlatform.wenku) {
      try {
        final list = await _repo.search(kw, field: field);
        if (!mounted || gen != _searchGen || platform != _platform) return;
        setState(() {
          _results = list;
          _searching = false;
        });
      } on WenkuException catch (e) {
        if (!mounted || gen != _searchGen || platform != _platform) return;
        setState(() {
          _searching = false;
          _error = e.message;
          _errorDetail = e.detail;
          _errorNeedsLogin = e.kind == WenkuErrorKind.notLoggedIn;
          _loggedIn = e.kind != WenkuErrorKind.notLoggedIn && _loggedIn;
        });
      } catch (e) {
        if (!mounted || gen != _searchGen || platform != _platform) return;
        setState(() {
          _searching = false;
          _error = '搜索失败：$e';
          _errorNeedsLogin = false;
        });
      }
      return;
    }
    try {
      final List<Book> out;
      switch (platform) {
        case WenkuPlatform.renren:
          out = await searchRenrenPlatform(kw);
        case WenkuPlatform.sf:
        case WenkuPlatform.cwm:
          out = await searchGoSitePlatform(
            goSite: platform.goSite,
            label: platform.label,
            keyword: kw,
            sourcePool: sources.all,
          );
        case WenkuPlatform.wenku:
          out = const <Book>[];
      }
      if (!mounted || gen != _searchGen || platform != _platform) return;
      setState(() {
        _books = out;
        _searching = false;
      });
    } on WenkuPlatformSearchException catch (e) {
      if (!mounted || gen != _searchGen || platform != _platform) return;
      setState(() {
        _searching = false;
        _error = e.message;
        _errorDetail = '只搜索 ${platform.label} 自己的内容，不聚合其它平台。';
        _errorNeedsLogin = false;
      });
    } catch (e) {
      if (!mounted || gen != _searchGen || platform != _platform) return;
      setState(() {
        _searching = false;
        _error = '${platform.label}搜索失败：$e';
        _errorNeedsLogin = false;
      });
    }
  }

  void _setField(BookSearchField field) {
    if (_field == field) return;
    final query = _ctrl.text.trim();
    ++_searchGen;
    _searchedQuery = '';
    setState(() {
      _field = field;
      _searching = false;
      _hasSearched = false;
      _error = null;
      _errorDetail = null;
      _errorNeedsLogin = false;
      _results = const [];
      _books = const [];
      _probeMsg = null;
    });
    if (query.isNotEmpty) unawaited(_search());
  }

  /// 搜索框跟着系统字号长高，避免大字体下文字被固定 44dp 的高度裁掉。
  double _searchHeight(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(1);
    return math.max(44, (14.5 * 1.35 * scale) + 16);
  }

  double _chipHeight(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(1);
    return math.max(Ios27Sizes.touchTarget, (12 * 1.25 * scale) + 10);
  }

  double _probeExtraHeight(BuildContext context) {
    if (_probeMsg == null) return 0;
    // header 在 PageChrome 里包了一层 SafeArea：横屏刘海会让实际可用宽度
    // 比屏幕宽度窄，这里要扣掉，否则长提示会少算一行、盖住第一本书。
    final screen =
        MediaQuery.sizeOf(context).width -
        MediaQuery.paddingOf(context).horizontal;
    final cap = math.min(screen, Layout.listMaxWidth);
    final maxTextWidth = math.max(80.0, cap - 32 - 22);
    final painter = TextPainter(
      text: TextSpan(
        text: _probeMsg,
        style: DefaultTextStyle.of(context).style
            .merge(const TextStyle(fontSize: 12.2, height: 1.5)),
      ),
      maxLines: null,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout(maxWidth: maxTextWidth);
    return math.max(44, painter.height + 26);
  }

  static const double _bookstorePickerRowHeight = 38 + 8;

  double _headerHeight(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(1);
    final titleHeight = math.max(
      Ios27Sizes.touchTarget,
      (T.title.fontSize ?? 22) * (T.title.height ?? 1.273) * scale,
    );
    final chipHeight = _chipHeight(context);
    final searchExtras = _isWenku ? (9 + chipHeight) : 0.0;
    final probeExtra = _isWenku ? _probeExtraHeight(context) : 0.0;
    return 8 +
        titleHeight +
        8 +
        _bookstorePickerRowHeight +
        chipHeight +
        8 +
        _searchHeight(context) +
        searchExtras +
        10 +
        probeExtra;
  }

  Future<void> _probe() async {
    if (!_isWenku) return;
    final platform = _platform;
    final gen = ++_probeGen;
    setState(() {
      _probing = true;
      _probeMsg = null;
    });
    final ok = await _repo.probeMirror();
    if (!mounted || gen != _probeGen || platform != _platform) return;
    setState(() {
      _probing = false;
      _probeMsg = ok == null
          ? '所有线路都不通。这台设备的网络访问不了文库站点，'
                '可以换个网络（比如手机流量）再试，或者用代理。'
          : '线路可用：$ok';
    });
  }

  Future<void> _openLogin() async {
    if (_loggingIn) return;
    final platform = _platform;
    final retryQuery = _errorNeedsLogin ? _ctrl.text.trim() : '';
    _loggingIn = true;
    try {
      final override = widget.loginOverride;
      if (override != null) {
        await override(context);
      } else {
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => AccountsPage(
              focus: platform.loginFocus,
              popOnLogin: true,
            ),
          ),
        );
      }
      final ok = await _refreshLogin();
      unawaited(_refreshSharedAuth());
      if (!mounted ||
          !ok ||
          !_errorNeedsLogin ||
          retryQuery.isEmpty ||
          platform != _platform) {
        return;
      }
      // 登录成功并返回原页后，旧的「未登录/会话失效」错误已经失效；
      // 若关键词没变，直接续跑刚才的搜索，用户不必再手动点一次。
      setState(() {
        _error = null;
        _errorDetail = null;
        _errorNeedsLogin = false;
      });
      await _search();
    } finally {
      _loggingIn = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final headH = _headerHeight(context);
    return PageChrome(
      headerHeight: headH,
      background: AppColors.bg,
      header: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _header(),
          TabletFrame(
            maxWidth: Layout.listMaxWidth,
            child: _bookstorePickerRow(),
          ),
          TabletFrame(maxWidth: Layout.listMaxWidth, child: _platformSwitcher()),
          TabletFrame(maxWidth: Layout.listMaxWidth, child: _searchBar()),
        ],
      ),
      content: Builder(
        builder: (context) {
          final topInset = PageChrome.topInsetOf(context, headH);
          return TabletFrame(
            maxWidth: Layout.listMaxWidth,
            child: IosScrollbar(controller: _scroll, child: _body(topInset)),
          );
        },
      ),
    );
  }

  Widget _header() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(NavBack.leading, 6, 8, 2),
      child: Row(
        children: [
          const NavBack(),
          const SizedBox(width: 2),
          Expanded(
            child: Text(
              '文库书城',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: T.title,
            ),
          ),
          const SizedBox(width: 8),
          Pressable(
            onTap: _openLogin,
            scale: 0.94,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              decoration: ShapeDecoration(
                color: _loggedIn ? AppColors.accentSoft : AppColors.surface,
                shape: Ios27Radii.shape(Ios27Radii.sm),
              ),
              child: Row(
                children: [
                  Icon(
                    _loggedIn
                        ? IosIcons.person_rounded
                        : IosIcons.login_rounded,
                    size: 15,
                    color: _loggedIn ? AppColors.accent : AppColors.inkSoft,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    _loggedIn ? '已登录' : '登录',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                      color: _loggedIn ? AppColors.accent : AppColors.inkSoft,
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

  BookstoreAuthState _pickerAuth() {
    return BookstoreAuthState(
      fanqieLoggedIn: _sharedAuth.fanqieLoggedIn,
      wenkuLoggedIn: _platform == WenkuPlatform.wenku
          ? _loggedIn
          : _sharedAuth.wenkuLoggedIn,
      renrenLoggedIn: _platform == WenkuPlatform.renren
          ? _loggedIn
          : _sharedAuth.renrenLoggedIn,
      sfLoggedIn: _platform == WenkuPlatform.sf
          ? _loggedIn
          : _sharedAuth.sfLoggedIn,
      cwmLoggedIn: _platform == WenkuPlatform.cwm
          ? _loggedIn
          : _sharedAuth.cwmLoggedIn,
    );
  }

  /// 与书城页 / 找书页同源：列出全部官方书城、文库平台、漫画图源与启用书源。
  /// 读取全局仓库失败时（如页面单测未初始化全局）退回平台清单，不影响已有功能。
  List<AndroidSourceOption> _bookstoreOptions() {
    final auth = _pickerAuth();
    List<BookstoreSourceEntry> entries;
    try {
      entries = buildBookstoreCatalog(
        platforms: <BookstoreSourceEntry>[
          ...buildOfficialStoreEntries(auth),
          ...buildWenkuPlatformEntries(auth),
        ],
        novelSources: sources.enabledOf(MediaKind.novel),
        audioSources: sources.enabledOf(MediaKind.audio),
        mangaSources: manga.visibleSources,
        adultUnlocked: manga.adultUnlocked,
      );
    } catch (_) {
      entries = <BookstoreSourceEntry>[
        ...buildOfficialStoreEntries(auth),
        ...buildWenkuPlatformEntries(auth),
      ];
    }
    return <AndroidSourceOption>[
      for (final e in entries)
        AndroidSourceOption(
          id: e.id,
          name: e.name,
          subtitle: e.pickerSubtitle,
          group: e.group,
        ),
    ];
  }

  Future<void> _openStoreRoute(Widget page) async {
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => page));
    if (!mounted) return;
    unawaited(_refreshSharedAuth());
    unawaited(_refreshLogin());
  }

  void _onBookstorePicked(String? id) {
    if (id == null || id.isEmpty) return;
    if (id.startsWith('wenku:')) {
      final key = id.substring('wenku:'.length);
      for (final p in WenkuPlatform.values) {
        if (p.key != key) continue;
        if (p != _platform) _switchPlatform(p);
        return;
      }
      return;
    }
    if (id.startsWith('store:')) {
      final source = switch (id) {
        'store:fanqie' => 0,
        'store:qimao' => 1,
        'store:renren' => 2,
        _ => -1,
      };
      if (source >= 0) {
        unawaited(_openStoreRoute(BookstorePage(initialSource: source)));
      }
      return;
    }
    if (id.startsWith('manga:')) {
      final sourceId = id.substring('manga:'.length);
      if (sourceId.isNotEmpty) {
        unawaited(_openStoreRoute(MangaSearchPage(sourceId: sourceId)));
      }
      return;
    }
    if (id.startsWith('source:')) {
      final url = id.substring('source:'.length);
      if (url.isNotEmpty) {
        unawaited(
          _openStoreRoute(
            SearchPage(initialOnlyUrl: url, lockSingleSource: true),
          ),
        );
      }
    }
  }

  Widget _platformSwitcher() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (final p in WenkuPlatform.values) ...[
              _platformChip(
                p,
                p == _platform,
                () => _switchPlatform(p),
              ),
              if (p != WenkuPlatform.values.last) const SizedBox(width: 8),
            ],
          ],
        ),
      ),
    );
  }

  /// 完整书城选择器行：与统一书城 / 找书页同一份源目录，额外固定在平台
  /// 切换栏上方，不挤占原有四个文库平台 chip 的横向滚动位置。
  Widget _bookstorePickerRow() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Row(
        children: [
          AndroidSourcePicker(
            key: const ValueKey<String>('wenku:all-sources'),
            optionsBuilder: _bookstoreOptions,
            selected: 'wenku:${_platform.key}',
            selectedName: '全部书城/书源',
            allLabel: '选择书城/书源',
            sourceLabel: '书城/书源',
            showAllOption: false,
            onChanged: _onBookstorePicked,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '番茄 / 七猫 / 漫画与全部已启用书源',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: T.caption.copyWith(fontSize: 11.5),
            ),
          ),
        ],
      ),
    );
  }

  Widget _platformChip(WenkuPlatform p, bool on, VoidCallback tap) {
    return Pressable(
      key: ValueKey<String>('wenku:platform:${p.key}'),
      onTap: tap,
      scale: 0.96,
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: _chipHeight(context)),
        child: Center(
          widthFactor: 1,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6),
            decoration: ShapeDecoration(
              color: on ? AppColors.accent : AppColors.surface,
              shape: Ios27Radii.shape(Ios27Radii.md),
            ),
            child: Text(
              p.label,
              maxLines: 1,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: on ? FontWeight.w600 : FontWeight.w500,
                color: on ? AppColors.bg : AppColors.inkSoft,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _searchBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
      child: Column(
        children: [
          Container(
            height: _searchHeight(context),
            decoration: ShapeDecoration(
              color: AppColors.surface,
              shape: Ios27Radii.shape(Ios27Radii.md),
            ),
            child: Row(
              children: [
                const SizedBox(width: 12),
                Icon(
                  IosIcons.search_rounded,
                  size: 19,
                  color: AppColors.inkSoft,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _ctrl,
                    focusNode: _focus,
                    textInputAction: TextInputAction.search,
                    onSubmitted: (_) => _search(),
                    style: const TextStyle(fontSize: 14.5),
                    decoration: InputDecoration(
                      isDense: true,
                      filled: false,
                      border: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      hintText: _hint,
                      hintStyle: TextStyle(
                        color: AppColors.inkSoft,
                        fontSize: 14.5,
                      ),
                    ),
                  ),
                ),
                Pressable(
                  onTap: _search,
                  scale: 0.94,
                  child: Container(
                    margin: const EdgeInsets.all(5),
                    padding: const EdgeInsets.symmetric(horizontal: 13),
                    alignment: Alignment.center,
                    decoration: ShapeDecoration(
                      color: AppColors.accent,
                      shape: Ios27Radii.shape(Ios27Radii.inner(Ios27Radii.md, 5)),
                    ),
                    child: Text(
                      '搜索',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (_isWenku) ...[
            const SizedBox(height: 9),
            Row(
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final f in const [
                          BookSearchField.all,
                          BookSearchField.title,
                          BookSearchField.author,
                          BookSearchField.id,
                        ]) ...[
                          _tab(f.label, _field == f, () => _setField(f)),
                          const SizedBox(width: 8),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Pressable(
                  onTap: _probing ? null : _probe,
                  child: Row(
                    children: [
                      if (_probing)
                        SizedBox(
                          width: 11,
                          height: 11,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.6,
                            color: AppColors.inkSoft,
                          ),
                        )
                      else
                        Icon(
                          IosIcons.wifi_tethering_rounded,
                          size: 13,
                          color: AppColors.inkSoft,
                        ),
                      const SizedBox(width: 4),
                      Text('检测线路', style: T.caption),
                    ],
                  ),
                ),
              ],
            ),
            if (_probeMsg != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 9,
                  ),
                  decoration: ShapeDecoration(
                    color: AppColors.accentSoft,
                    shape: Ios27Radii.shape(Ios27Radii.sm),
                  ),
                  child: Text(
                    _probeMsg!,
                    style: TextStyle(
                      fontSize: 12.2,
                      height: 1.5,
                      color: AppColors.inkSoft,
                    ),
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _tab(String label, bool on, VoidCallback tap) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: Ios27Sizes.touchTarget),
      child: Center(
        widthFactor: 1,
        child: Pressable(
          onTap: tap,
          scale: 0.96,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
            decoration: ShapeDecoration(
              color: on ? AppColors.accent : AppColors.surface,
              shape: Ios27Radii.shape(Ios27Radii.md),
            ),
            child: Text(
              label,
              maxLines: 1,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: on ? AppColors.bg : AppColors.inkSoft,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _body(double topInset) {
    if (_searching) {
      return Padding(
        padding: EdgeInsets.only(top: topInset),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: AppColors.accent,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                _isWenku ? '正在检索文库…' : '正在检索${_platform.label}…',
                style: T.caption,
              ),
            ],
          ),
        ),
      );
    }

    if (_error != null) {
      return _errorView(topInset);
    }

    final count = _isWenku ? _results.length : _books.length;
    if (count == 0) {
      // 【v1.26.35】还没搜过时，搜索框下面先铺当前平台的历史记录（和「找书」
      // 同一套观感）。搜过了但没结果就老老实实给空态 —— 那种时候把历史顶上来
      // 会让人以为「刚才那次搜索根本没发生」。
      if (!_hasSearched) {
        final hist = app.historyOf(_historyScope);
        if (hist.isNotEmpty) {
          return ListView(
            controller: _scroll,
            padding: EdgeInsets.fromLTRB(
              16,
              topInset + 4,
              16,
              PageChrome.bottomInsetOf(context),
            ),
            children: [
              SearchHistoryBoard(
                scope: _historyScope,
                onPick: (k) {
                  _ctrl.text = k;
                  _search();
                },
                onChanged: () {
                  if (mounted) setState(() {});
                },
              ),
            ],
          );
        }
      }
      return SearchFeedback(
        top: topInset,
        bottom: PageChrome.bottomInsetOf(context),
        controller: _scroll,
        icon: _hasSearched
            ? IosIcons.search_off_rounded
            : IosIcons.auto_stories_outlined,
        title: !_loggedIn
            ? _platform.loginRequiredTitle
            : (_hasSearched ? '没有找到相关书籍' : _platform.idleTitle),
        hint: !_loggedIn
            ? _platform.loginRequiredHint
            : (_hasSearched
                  ? (_isWenku ? '换个关键词或搜索字段再试。' : '换个关键词再试。')
                  : (_isWenku
                        ? null
                        : '只搜索 ${_platform.label} 自己的内容，不聚合其它平台。')),
        retry: _loggedIn && _hasSearched ? _search : null,
        action: !_loggedIn
            ? PrimaryButton(label: '去登录', onTap: _openLogin)
            : null,
      );
    }

    if (_isWenku) {
      // 文库搜索结果只有书名和封面，站点不返回更新时间/评分：排序控件无论选
      // 哪档都不会变，所以不给假入口，保留站点默认顺序并把这件事写出来。
      return ListView.builder(
        controller: _scroll,
        padding: EdgeInsets.only(
          top: topInset,
          bottom: PageChrome.bottomInsetOf(context),
        ),
        itemCount: _results.length + 1,
        itemBuilder: (context, i) {
          if (i == 0) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(20, 2, 16, 6),
              child: Text('找到 ${_results.length} 本 · 按文库默认顺序', style: T.caption),
            );
          }
          final b = _results[i - 1];
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: EnterIn(index: (i - 1).clamp(0, 6), child: _resultRow(b)),
          );
        },
      );
    }

    return ListView.builder(
      controller: _scroll,
      padding: EdgeInsets.only(
        top: topInset,
        bottom: PageChrome.bottomInsetOf(context),
      ),
      itemCount: _books.length + 1,
      itemBuilder: (context, i) {
        if (i == 0) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(20, 2, 16, 6),
            child: Text(
              '找到 ${_books.length} 本 · 仅来自${_platform.label}',
              style: T.caption,
            ),
          );
        }
        final b = _books[i - 1];
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: EnterIn(index: (i - 1).clamp(0, 6), child: _bookRow(b)),
        );
      },
    );
  }

  Widget _errorView(double topInset) {
    final hint = _errorDetail?.trim().isNotEmpty == true ? _errorDetail : null;
    if (!_isWenku) {
      return SearchFeedback(
        top: topInset,
        bottom: PageChrome.bottomInsetOf(context),
        controller: _scroll,
        icon: _errorNeedsLogin
            ? IosIcons.lock_outline_rounded
            : IosIcons.cloud_off_rounded,
        title: _error!,
        hint: hint,
        retry: _errorNeedsLogin ? null : _search,
        action: _errorNeedsLogin
            ? PrimaryButton(label: '去登录', onTap: _openLogin)
            : null,
      );
    }
    final probe = GhostButton(
      label: _probing ? '正在检测线路…' : '检测线路',
      onTap: _probing ? null : _probe,
    );
    return SearchFeedback(
      top: topInset,
      bottom: PageChrome.bottomInsetOf(context),
      controller: _scroll,
      icon: _errorNeedsLogin
          ? IosIcons.lock_outline_rounded
          : IosIcons.cloud_off_rounded,
      title: _error!,
      hint: hint,
      // 会话失效时“重新搜索”必然再次撞到登录页；直接给出登录入口。
      retry: _errorNeedsLogin ? null : _search,
      action: _errorNeedsLogin
          ? Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                PrimaryButton(label: '去登录', onTap: _openLogin),
                const SizedBox(height: Ios27Spacing.tight),
                probe,
              ],
            )
          : probe,
    );
  }

  Widget _bookRow(Book b) {
    final meta = <String>[
      if (b.author.isNotEmpty) b.author,
      if (b.status.isNotEmpty) b.status,
      if (b.lastChapter.isNotEmpty) '最新：${b.lastChapter}',
    ].join(' · ');
    return Pressable(
      onTap: () {
        Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => DetailPage(book: b)),
        );
      },
      scale: 0.99,
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(10),
        decoration: ShapeDecoration(
          color: AppColors.surface,
          shape: Ios27Radii.shape(Ios27Radii.md),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Cover(
                  radius: Ios27Radii.inner(Ios27Radii.md, 10),
              url: b.coverUrl,
              title: b.name,
              width: 54,
              height: 74,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(height: 2),
                  Text(
                    b.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      height: 1.35,
                    ),
                  ),
                  if (meta.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      meta,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: T.caption,
                    ),
                  ],
                  const SizedBox(height: 4),
                  Text(
                    '仅来自${_platform.label}',
                    style: T.caption.copyWith(fontSize: 11),
                  ),
                ],
              ),
            ),
            Icon(
              IosIcons.chevron_right_rounded,
              size: 18,
              color: AppColors.inkSoft,
            ),
          ],
        ),
      ),
    );
  }

  Widget _resultRow(WenkuBookBrief b) {
    return Pressable(
      onTap: () async {
        await Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => WenkuDetailPage(bookId: b.id, title: b.name),
          ),
        );
      },
      scale: 0.99,
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(10),
        decoration: ShapeDecoration(
          color: AppColors.surface,
          shape: Ios27Radii.shape(Ios27Radii.md),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Cover(
                  radius: Ios27Radii.inner(Ios27Radii.md, 10),
              url: b.cover ?? '',
              title: b.name,
              width: 54,
              height: 74,
              referer: '${WenkuRules.defaultBase}/',
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(height: 2),
                  Text(
                    b.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      height: 1.35,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text('文库 Book ID ${b.id}', style: T.caption),
                ],
              ),
            ),
            Icon(
              IosIcons.chevron_right_rounded,
              size: 18,
              color: AppColors.inkSoft,
            ),
          ],
        ),
      ),
    );
  }
}