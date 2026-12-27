///
/// 数据来自 wenku8，需要登录后才能搜索；网络不通时给的是「线路探测」而不是
/// 一句「加载失败」——因为这个站点在国内部分网络下确实连不上，
/// 用户需要能自己确认到底是「站点挂了」还是「我的网络过不去」。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:moyue_reader/core/ios27.dart';
import 'package:moyue_reader/ui/ios27/icons.dart';

import 'package:flutter/material.dart';

import '../../core/layout.dart';
import '../../core/theme.dart';
import '../../data/book_query.dart';
import '../../main.dart';
import '../../wenku/wenku_exception.dart';
import '../../wenku/wenku_models.dart';
import '../../wenku/wenku_repository.dart';
import '../../wenku/wenku_rules.dart';
import '../accounts_page.dart';
import '../search_disclaimer.dart';
import '../search_feedback.dart';
import '../search_history.dart';
import '../ios27/components.dart' show IosScrollbar;
import '../ios27/page_chrome.dart';
import '../ios27/tablet.dart';
import '../widgets.dart';
import 'wenku_detail_page.dart';

class WenkuPage extends StatefulWidget {
  const WenkuPage({super.key, this.repo, this.loginOverride});

  /// 测试可注入受控仓库；正常页面使用全局 [wenku]。
  final WenkuRepository? repo;

  /// 测试可替代统一登录入口；正常页面始终推入统一「账号管理」页的文库项。
  final Future<void> Function(BuildContext context)? loginOverride;

  @override
  State<WenkuPage> createState() => _WenkuPageState();
}

class _WenkuPageState extends State<WenkuPage> {
  WenkuRepository get _repo => widget.repo ?? wenku;

  final _ctrl = TextEditingController();
  final _focus = FocusNode();

  /// 【v1.26.58】检索结果的滚动控制器（挂全站那条细滚动条）。
  final _scroll = ScrollController();

  bool _searching = false;
  int _searchGen = 0;
  String _searchedQuery = '';
  String _lastEditedText = '';
  int _loginGen = 0;
  int _probeGen = 0;

  /// 是否已经搜过一次（v1.26.35）。用来区分「刚进来，该显示历史」
  /// 和「搜过了但没有结果，该显示空态」—— 两者 `_results` 都是空。
  bool _hasSearched = false;

  BookSearchField _field = BookSearchField.all;
  String? _error;
  String? _errorDetail;
  bool _errorNeedsLogin = false;
  List<WenkuBookBrief> _results = const [];
  bool _loggedIn = false;
  bool _loggingIn = false;
  bool _probing = false;
  String? _probeMsg;

  @override
  void initState() {
    super.initState();
    _ctrl.addListener(_onInputChanged);
    _refreshLogin();
  }

  void _onInputChanged() {
    final text = _ctrl.text;
    if (text == _lastEditedText) return;
    _lastEditedText = text;
    final query = text.trim();
    if (query == _searchedQuery) return;
    ++_searchGen;
    final visible =
        _searching || _hasSearched || _results.isNotEmpty || _error != null;
    _searchedQuery = '';
    if (!mounted || !visible) return;
    setState(() {
      _searching = false;
      _hasSearched = false;
      _error = null;
      _errorDetail = null;
      _errorNeedsLogin = false;
      _results = const [];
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
    final ok = await _repo.session.verifyLoggedIn();
    if (!mounted || gen != _loginGen) return false;
    setState(() => _loggedIn = ok);
    return ok;
  }

  String get _hint => switch (_field) {
    BookSearchField.all => '书名 / 作者 / 书籍 ID，空格分隔多词',
    BookSearchField.title => '输入书名',
    BookSearchField.author => '输入作者名',
    BookSearchField.tags => '输入标签',
    BookSearchField.id => '输入完整书籍 ID',
  };

  Future<void> _search() async {
    final kw = _ctrl.text.trim();
    if (kw.isEmpty) return;
    // 同一个词还在路上：重复点「搜索」或键盘提交不再发第二轮请求。
    if (_searching && kw == _searchedQuery) return;
    final field = _field;
    final gen = ++_searchGen;
    _searchedQuery = kw;
    await ensureSearchDisclaimer(context);
    if (!mounted || gen != _searchGen) return;
    _focus.unfocus();
    // 【v1.26.35】文库也有自己的一栏历史：这里搜的是「文库八万本」，
    // 与通用书源搜到的东西完全不同，混在一起会误导用户。
    unawaited(app.addHistory(kw, scope: SearchScope.wenku));
    setState(() {
      _searching = true;
      _hasSearched = true;
      _error = null;
      _errorDetail = null;
      _errorNeedsLogin = false;
      _results = const [];
    });
    try {
      final list = await _repo.search(kw, field: field);
      if (!mounted || gen != _searchGen) return;
      setState(() {
        _results = list;
        _searching = false;
      });
    } on WenkuException catch (e) {
      if (!mounted || gen != _searchGen) return;
      setState(() {
        _searching = false;
        _error = e.message;
        _errorDetail = e.detail;
        _errorNeedsLogin = e.kind == WenkuErrorKind.notLoggedIn;
        _loggedIn = e.kind != WenkuErrorKind.notLoggedIn && _loggedIn;
      });
    } catch (e) {
      if (!mounted || gen != _searchGen) return;
      setState(() {
        _searching = false;
        _error = '搜索失败：$e';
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
      _probeMsg = null;
    });
    if (query.isNotEmpty) unawaited(_search());
  }

  /// 搜索框跟着系统字号长高，避免大字体下文字被固定 44dp 的高度裁掉。
  double _searchHeight(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(1);
    return math.max(44, (14.5 * 1.35 * scale) + 16);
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

  double _headerHeight(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(1);
    final titleHeight = math.max(
      Ios27Sizes.touchTarget,
      (T.title.fontSize ?? 22) * (T.title.height ?? 1.273) * scale,
    );
    final tabHeight = math.max(
      Ios27Sizes.touchTarget,
      (12 * 1.25 * scale) + 10,
    );
    return 8 +
        titleHeight +
        8 +
        _searchHeight(context) +
        9 +
        tabHeight +
        10 +
        _probeExtraHeight(context);
  }

  Future<void> _probe() async {
    final gen = ++_probeGen;
    setState(() {
      _probing = true;
      _probeMsg = null;
    });
    final ok = await _repo.probeMirror();
    if (!mounted || gen != _probeGen) return;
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
    final retryQuery = _errorNeedsLogin ? _ctrl.text.trim() : '';
    _loggingIn = true;
    try {
      final override = widget.loginOverride;
      if (override != null) {
        await override(context);
      } else {
        await Navigator.of(
          context,
        ).push(
          MaterialPageRoute<void>(
            builder: (_) => const AccountsPage(
              focus: 'wenku',
              popOnLogin: true,
            ),
          ),
        );
      }
      final ok = await _refreshLogin();
      if (!mounted || !ok || !_errorNeedsLogin || retryQuery.isEmpty) return;
      // 登录成功并返回原页后，旧的“会话失效”错误已经失效；若关键词没变，
      // 直接续跑刚才的搜索，用户不必再手动点一次。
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
              '轻小说文库',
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
                      border: InputBorder.none,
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
                      shape: Ios27Radii.shape(Ios27Radii.sm),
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
              Text('正在检索文库…', style: T.caption),
            ],
          ),
        ),
      );
    }

    if (_error != null) {
      return _errorView(topInset);
    }

    if (_results.isEmpty) {
      // 【v1.26.35】还没搜过时，搜索框下面先铺历史记录（和「找书」同一套观感）。
      // 搜过了但没结果就老老实实给空态 —— 那种时候把历史顶上来会让人以为
      // 「刚才那次搜索根本没发生」。
      if (!_hasSearched) {
        final hist = app.historyOf(SearchScope.wenku);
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
                scope: SearchScope.wenku,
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
            ? '文库要求登录后才能搜索'
            : (_hasSearched ? '没有找到相关书籍' : '输入书名或作者，从文库八万本里找'),
        hint: !_loggedIn
            ? '先登录文库账号，再开始搜索。'
            : (_hasSearched ? '换个关键词或搜索字段再试。' : null),
        retry: _loggedIn && _hasSearched ? _search : null,
        action: !_loggedIn
            ? PrimaryButton(label: '去登录', onTap: _openLogin)
            : null,
      );
    }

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

  Widget _errorView(double topInset) {
    final hint = _errorDetail?.trim().isNotEmpty == true ? _errorDetail : null;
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
