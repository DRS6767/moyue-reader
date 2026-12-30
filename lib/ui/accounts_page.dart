/// 统一的「账号管理」页：集中管理所有需要登录的平台。
///
/// - 番茄小说（番茄书城）：App 扫码登录 / 退出，Cookie 仍保存在原
///   `fanqie_account.json`，登录逻辑复用 [FanqieStoreApi] 不变；
/// - 禁漫（JM）：跳转原账号页登录/管理，或在本页直接退出；
/// - 轻小说文库、人人书库、SF 菠萝包、刺猬猫：状态 + 登录/管理 + 退出；
/// - 书源网站 Cookie：显示已登录站点数量，进入「书源管理」做单站登录或清空。
///
/// 业务页面（书城、阅读、下载等）不再各自维护扫码/登录表单，只显示登录
/// 状态并跳到这里；`focus` + `popOnLogin` 用于原来的「登录后继续」闸门。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import '../core/ios27.dart';
import '../core/layout.dart';
import '../core/native.dart';
import '../core/theme.dart';
import '../data/ciweimao_api.dart';
import '../data/fanqie_store_api.dart';
import '../data/jm_api.dart';
import '../data/models.dart';
import '../data/renren_api.dart';
import '../data/sf_app_api.dart';
import '../data/source_cookies.dart';
import '../main.dart';
import 'cwm_login_page.dart';
import 'glass/glass_kit.dart';
import 'ios27/icons.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'manga/jm_account_page.dart';
import 'renren_account_page.dart';
import 'sf_login_page.dart';
import 'settings_page.dart' show SourcesPage;
import 'source_login_page.dart';
import 'wenku/wenku_login_page.dart';
import 'widgets.dart';

class AccountsPage extends StatefulWidget {
  const AccountsPage({
    super.key,
    this.focus,
    this.popOnLogin = false,
    this.hint = '',
    this.source,
  });

  /// 打开后聚焦的平台：`fanqie` / `jm` / `wenku` / `renren` / `sf` / `cwm` / `source`。
  final String? focus;

  /// 登录/管理页成功返回后，本页也立即 `pop(true)`，供业务页「登录后继续」。
  final bool popOnLogin;

  /// 业务页带来的说明（例如「登录后才能发书评」）。
  final String hint;

  /// 书源下载等需要单站 Cookie 登录时传入；会直接跳到该源的网页登录。
  final BookSource? source;

  @override
  State<AccountsPage> createState() => _AccountsPageState();
}

class _AccountsPageState extends State<AccountsPage> {
  bool? _wenkuLoggedIn;

  // 番茄
  FanqieStoreApi? _fqApi;
  String? _fqInitError;
  bool _fqLoading = true;
  bool _fqLoggedIn = false;
  bool _fqQrBusy = false;
  FanqieQrSession? _fqSession;
  String _fqStatus = '请使用番茄小说 App 扫码登录';
  Timer? _fqTimer;

  @override
  void initState() {
    super.initState();
    _initFanqie();
    _refreshWenku();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_autoOpenFocus());
    });
  }

  @override
  void dispose() {
    _fqTimer?.cancel();
    super.dispose();
  }

  Future<void> _initFanqie() async {
    try {
      final filesDir = await Native.filesDir();
      final api = FanqieStoreApi(
        accountFile: File('$filesDir${Platform.pathSeparator}fanqie_account.json'),
      );
      final loggedIn = await api.restoreSession();
      if (!mounted) return;
      setState(() {
        _fqApi = api;
        _fqLoggedIn = loggedIn;
        _fqLoading = false;
        _fqStatus = loggedIn ? '已登录' : '请使用番茄小说 App 扫码登录';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _fqInitError = '$e';
        _fqLoading = false;
      });
    }
  }

  Future<void> _refreshWenku() async {
    final ok = await wenku.session.checkLoggedIn();
    if (!mounted) return;
    setState(() => _wenkuLoggedIn = ok);
  }

  // ---------------------------------------------------------------------------
  // 自动打开（原业务页「登录后继续」闸门统一走这里）
  // ---------------------------------------------------------------------------

  Future<void> _autoOpenFocus() async {
    if (!mounted) return;
    switch (widget.focus) {
      case 'fanqie':
        if (!_fqLoading && !_fqLoggedIn && _fqSession == null) {
          await _startFqQr();
        }
      case 'jm':
        await _openJm(auto: true);
      case 'renren':
        await _openRenren(auto: true);
      case 'sf':
        await _openSf(auto: true);
      case 'cwm':
        await _openCwm(auto: true);
      case 'wenku':
        await _openWenku(auto: true);
      case 'source':
        await _openSource(auto: true);
    }
  }

  void _finishGate(bool ok) {
    if (!ok || !widget.popOnLogin || !mounted) return;
    Navigator.of(context).pop(true);
  }

  // ---------------------------------------------------------------------------
  // 各平台操作
  // ---------------------------------------------------------------------------

  Future<void> _startFqQr() async {
    final api = _fqApi;
    if (api == null || _fqQrBusy) return;
    setState(() {
      _fqQrBusy = true;
      _fqStatus = '正在获取二维码…';
      _fqSession = null;
    });
    try {
      final session = await api.startLogin();
      if (!mounted) return;
      setState(() {
        _fqSession = session;
        _fqStatus = session.tip;
        _fqQrBusy = false;
      });
      _fqTimer?.cancel();
      _fqTimer = Timer.periodic(
        const Duration(seconds: 3),
        (_) => unawaited(_pollFqQr()),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _fqQrBusy = false;
        _fqStatus = '二维码获取失败：${_friendly(e)}';
      });
    }
  }

  Future<void> _pollFqQr() async {
    final token = _fqSession?.token;
    if (token == null || token.isEmpty || !mounted || _fqQrBusy) return;
    setState(() => _fqQrBusy = true);
    try {
      final result = await _fqApi!.pollLogin(token);
      if (!mounted) return;
      if (result.loggedIn) {
        _fqTimer?.cancel();
        setState(() {
          _fqQrBusy = false;
          _fqLoggedIn = true;
          _fqSession = null;
          _fqStatus = '登录成功';
        });
        return;
      }
      setState(() {
        _fqQrBusy = false;
        _fqStatus = result.message.isNotEmpty
            ? result.message
            : _fqStatusFor(result.status);
        if (result.status == 'expired' ||
            result.status == 'cancelled' ||
            result.status == 'error') {
          _fqTimer?.cancel();
          _fqSession = null;
        } else if (result.isTerminal) {
          _fqTimer?.cancel();
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _fqQrBusy = false;
        _fqStatus = '网络异常，请稍后重试';
      });
    }
  }

  String _fqStatusFor(String status) {
    switch (status) {
      case 'scanned':
        return '已扫码，请在手机上确认';
      case 'confirming':
      case 'confirmed':
        return '正在确认登录…';
      case 'expired':
        return '二维码已过期，请刷新';
      case 'cancelled':
        return '登录已取消，请刷新二维码';
      default:
        return '等待扫码…';
    }
  }

  Future<void> _logoutFq() async {
    final api = _fqApi;
    if (api == null) return;
    final ok = await showGlassConfirm(
      context,
      title: '退出番茄账号？',
      message: '仅清除本机保存的登录 Cookie；书架、进度和划线仍保存在番茄账号中。',
      confirmLabel: '退出',
      destructive: true,
    );
    if (ok != true || !mounted) return;
    await api.logout();
    _fqTimer?.cancel();
    if (!mounted) return;
    setState(() {
      _fqLoggedIn = false;
      _fqSession = null;
      _fqStatus = '已退出，扫码可重新登录';
    });
  }

  Future<void> _openJm({bool auto = false}) async {
    if (!JmApi.instance.gateEnabled) {
      if (auto) return;
      _toast('请先在 设置 → 漫画 开启成人内容，再登录禁漫账号');
      return;
    }
    final ok = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => JmAccountPage(
          hint: widget.hint.isEmpty ? null : widget.hint,
          popOnLogin: true,
        ),
      ),
    );
    if (!mounted) return;
    setState(() {});
    if (ok == true && JmApi.instance.loggedIn) _finishGate(true);
  }

  Future<void> _logoutJm() async {
    final ok = await showGlassConfirm(
      context,
      title: '退出禁漫账号？',
      message: '仅清除本机保存的登录态；退出后仍可匿名搜索与看图。',
      confirmLabel: '退出',
      destructive: true,
    );
    if (ok != true || !mounted) return;
    await JmApi.instance.logout();
    if (mounted) setState(() {});
  }

  Future<void> _openWenku({bool auto = false}) async {
    final already = await wenku.session.checkLoggedIn();
    if (!mounted) return;
    if (!already) {
      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(builder: (_) => const WenkuLoginPage()),
      );
    }
    final now = await wenku.session.checkLoggedIn();
    if (!mounted) return;
    setState(() => _wenkuLoggedIn = now);
    if (now) {
      _finishGate(true);
    } else if (auto && widget.popOnLogin && widget.focus == 'wenku') {
      // 用户没登录就退出登录页：留在统一账号页，不再强制返回。
    }
  }

  Future<void> _logoutWenku() async {
    final ok = await showGlassConfirm(
      context,
      title: '退出文库账号？',
      message: '仅退出轻小说文库账号，不影响其他平台。',
      confirmLabel: '退出',
      destructive: true,
    );
    if (ok != true || !mounted) return;
    await wenku.session.logout();
    wenku.clearCache();
    await _refreshWenku();
  }

  Future<void> _openRenren({bool auto = false}) async {
    final ok = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => RenrenAccountPage(
          hint: widget.hint.isEmpty ? null : widget.hint,
        ),
      ),
    );
    if (!mounted) return;
    setState(() {});
    if ((ok == true || RenrenApi.instance.loggedIn) &&
        RenrenApi.instance.loggedIn) {
      _finishGate(true);
    }
  }

  Future<void> _logoutRenren() async {
    final ok = await showGlassConfirm(
      context,
      title: '退出人人书库账号？',
      message: '书评、求书等写操作需要重新登录。',
      confirmLabel: '退出',
      destructive: true,
    );
    if (ok != true || !mounted) return;
    await RenrenApi.instance.authLogout();
    if (mounted) setState(() {});
  }

  Future<void> _openSf({bool auto = false}) async {
    final ok = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(builder: (_) => const SfLoginPage()),
    );
    if (!mounted) return;
    setState(() {});
    if ((ok == true || SfApi.instance.session != null) &&
        SfApi.instance.session != null) {
      _finishGate(true);
    }
  }

  Future<void> _logoutSf() async {
    final ok = await showGlassConfirm(
      context,
      title: '退出菠萝包账号？',
      message: '仅清除本机保存的菠萝包会话。',
      confirmLabel: '退出',
      destructive: true,
    );
    if (ok != true || !mounted) return;
    await SfApi.instance.logout();
    if (mounted) setState(() {});
  }

  Future<void> _openCwm({bool auto = false}) async {
    final ok = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(builder: (_) => const CwmLoginPage()),
    );
    if (!mounted) return;
    setState(() {});
    if ((ok == true || CwmApi.instance.session != null) &&
        CwmApi.instance.session != null) {
      _finishGate(true);
    }
  }

  Future<void> _logoutCwm() async {
    final ok = await showGlassConfirm(
      context,
      title: '退出刺猬猫账号？',
      message: '仅清除本机保存的刺猬猫会话。',
      confirmLabel: '退出',
      destructive: true,
    );
    if (ok != true || !mounted) return;
    await CwmApi.instance.logout();
    if (mounted) setState(() {});
  }

  Future<void> _openSource({bool auto = false}) async {
    final src = widget.source;
    if (src == null) {
      if (auto) return;
      await Navigator.of(context)
          .push(MaterialPageRoute<void>(builder: (_) => SourcesPage()))
          .then((_) {
        if (mounted) setState(() {});
      });
      return;
    }
    final ok = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(builder: (_) => SourceLoginPage(src: src)),
    );
    if (!mounted) return;
    setState(() {});
    if (ok == true) _finishGate(true);
  }

  Future<void> _clearAllSourceCookies() async {
    final n = SourceCookies.hosts.length;
    if (n == 0) return;
    final ok = await showGlassConfirm(
      context,
      title: '清空全部书源 Cookie？',
      message: '将清除 $n 个站点的网页登录态，需要时可在「书源管理」里重新登录。',
      confirmLabel: '清空',
      destructive: true,
    );
    if (ok != true || !mounted) return;
    await SourceCookies.clearAll();
    if (mounted) setState(() {});
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
    );
  }

  String _friendly(Object e) => '$e'
      .replaceAll('FanqieApiException(', '')
      .replaceAll('FanqieAuthException(', '')
      .replaceAll('FanqieFormatException(', '')
      .replaceAll('Exception: ', '')
      .replaceAll(')', '');

  // ---------------------------------------------------------------------------
  // UI
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final side = tabletSideInset(context);
    final topInset = PageChrome.topInsetOf(context, 56);
    final jmGate = JmApi.instance.gateEnabled;
    return PageChrome(
      headerHeight: 56,
      background: AppColors.bg,
      contentMaxWidth: Layout.contentMaxWidthForSize(
        MediaQuery.sizeOf(context),
        dense: true,
      ),
      header: SizedBox(
        height: 56,
        child: Row(
          children: <Widget>[
            const NavBack(),
            const SizedBox(width: 4),
            Expanded(child: Text('账号管理', style: T.title)),
          ],
        ),
      ),
      content: ListView(
        padding: EdgeInsets.fromLTRB(16 + side, topInset + 8, 16 + side, 36),
        children: <Widget>[
          if (widget.hint.isNotEmpty && widget.focus != null) ...<Widget>[
            _HintBanner(text: widget.hint),
            const SizedBox(height: 12),
          ],
          _fanqieCard(),
          const SizedBox(height: 12),
          if (widget.source != null) ...<Widget>[
            _sourceLoginCard(widget.source!),
            const SizedBox(height: 12),
          ],
          _jmCard(jmGate),
          const SizedBox(height: 12),
          _simpleCard(
            icon: IosIcons.auto_stories_rounded,
            title: '轻小说文库',
            status: _wenkuLoggedIn == null
                ? '查询中…'
                : (_wenkuLoggedIn! ? '已登录' : '未登录'),
            loggedIn: _wenkuLoggedIn == true,
            actions: <Widget>[
              GhostButton(
                label: _wenkuLoggedIn == true ? '账号管理' : '登录',
                icon: IosIcons.login_rounded,
                onTap: () => _openWenku(),
              ),
              if (_wenkuLoggedIn == true)
                _destructiveButton('退出登录', _logoutWenku),
            ],
          ),
          const SizedBox(height: 12),
          _simpleCard(
            icon: IosIcons.person_rounded,
            title: '人人书库',
            status: RenrenApi.instance.loggedIn
                ? (RenrenApi.instance.nickname.isEmpty
                      ? '已登录'
                      : RenrenApi.instance.nickname)
                : '未登录（仅书评、求书等写操作需要）',
            loggedIn: RenrenApi.instance.loggedIn,
            actions: <Widget>[
              GhostButton(
                label: RenrenApi.instance.loggedIn ? '账号管理' : '登录 / 注册',
                icon: IosIcons.login_rounded,
                onTap: () => _openRenren(),
              ),
              if (RenrenApi.instance.loggedIn)
                _destructiveButton('退出登录', _logoutRenren),
            ],
          ),
          const SizedBox(height: 12),
          _simpleCard(
            icon: IosIcons.auto_awesome_rounded,
            title: 'SF 菠萝包',
            status: SfApi.instance.session != null ? '已登录' : '未登录',
            loggedIn: SfApi.instance.session != null,
            actions: <Widget>[
              GhostButton(
                label: SfApi.instance.session != null ? '切换账号' : '登录',
                icon: IosIcons.login_rounded,
                onTap: () => _openSf(),
              ),
              if (SfApi.instance.session != null)
                _destructiveButton('退出登录', _logoutSf),
            ],
          ),
          const SizedBox(height: 12),
          _simpleCard(
            icon: IosIcons.menu_book_rounded,
            title: '刺猬猫',
            status: CwmApi.instance.session != null ? '已登录' : '未登录',
            loggedIn: CwmApi.instance.session != null,
            actions: <Widget>[
              GhostButton(
                label: CwmApi.instance.session != null ? '切换账号' : '登录',
                icon: IosIcons.login_rounded,
                onTap: () => _openCwm(),
              ),
              if (CwmApi.instance.session != null)
                _destructiveButton('退出登录', _logoutCwm),
            ],
          ),
          const SizedBox(height: 12),
          _sourceCookieCard(),
          const SizedBox(height: 18),
          Text(
            '各平台登录态只保存在本机应用私有目录；退出登录只清除对应平台的会话，'
            '不会上传或影响其他平台。七猫免费小说暂无可用的官方账号接口，'
            '其书架与阅读进度由本 App 本地管理。',
            style: T.caption.copyWith(height: 1.5),
          ),
        ],
      ),
    );
  }

  Widget _fanqieCard() {
    final stateText = _fqLoading
        ? '正在恢复本机登录状态…'
        : _fqInitError != null
        ? '账号模块初始化失败：$_fqInitError'
        : (_fqLoggedIn ? '已登录' : '未登录');
    return _card(
      icon: IosIcons.qr_code_2_rounded,
      title: '番茄小说 · 番茄书城',
      status: stateText,
      loggedIn: _fqLoggedIn,
      actions: <Widget>[
        if (_fqInitError != null)
          GhostButton(
            label: '重试',
            icon: IosIcons.refresh_rounded,
            onTap: () {
              setState(() {
                _fqInitError = null;
                _fqLoading = true;
              });
              unawaited(_initFanqie());
            },
          )
        else if (_fqLoggedIn)
          _destructiveButton('退出登录', _logoutFq)
        else if (!_fqLoading)
          GhostButton(
            label: _fqSession == null ? '扫码登录' : '刷新二维码',
            icon: IosIcons.qr_code_scanner_rounded,
            onTap: _startFqQr,
          ),
      ],
      child: _fqLoggedIn
          ? Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                '可同步番茄书架、阅读进度与划线；Cookie 仅保存在本机。',
                style: T.caption.copyWith(height: 1.45),
              ),
            )
          : _fqLoading
          ? const SizedBox.shrink()
          : Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Column(
                children: <Widget>[
                  if (_fqSession != null)
                    Container(
                      width: 188,
                      height: 188,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: Ios27Radii.radius(20),
                      ),
                      child: Image.memory(
                        base64Decode(_fqSession!.qrBase64),
                        fit: BoxFit.contain,
                        errorBuilder: (_, _, _) => const Center(
                          child: Icon(IosIcons.broken_image_outlined),
                        ),
                      ),
                    )
                  else if (_fqQrBusy)
                    const SizedBox(
                      width: 188,
                      height: 188,
                      child: Center(child: CircularProgressIndicator()),
                    ),
                  if (_fqSession != null || _fqQrBusy) ...<Widget>[
                    const SizedBox(height: 10),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: <Widget>[
                        if (_fqQrBusy) ...<Widget>[
                          const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                          const SizedBox(width: 8),
                        ],
                        Flexible(
                          child: Text(
                            _fqStatus,
                            textAlign: TextAlign.center,
                            style: T.caption,
                          ),
                        ),
                      ],
                    ),
                  ] else
                    Text(
                      _fqStatus,
                      textAlign: TextAlign.center,
                      style: T.caption,
                    ),
                  const SizedBox(height: 6),
                  Text(
                    '使用番茄小说 App 扫码；扫码后可同步书架、进度与划线。',
                    textAlign: TextAlign.center,
                    style: T.caption.copyWith(height: 1.45),
                  ),
                ],
              ),
            ),
    );
  }

  Widget _jmCard(bool gate) {
    final logged = JmApi.instance.loggedIn;
    final status = !gate
        ? '未开启成人内容开关（设置 → 漫画）'
        : logged
        ? (JmApi.instance.nickname.isEmpty
              ? JmApi.instance.username
              : JmApi.instance.nickname)
        : '未登录（点赞、收藏、评论、追更需要）';
    return _simpleCard(
      icon: IosIcons.photo_library_outlined,
      title: '禁漫（JM）',
      status: status,
      loggedIn: gate && logged,
      actions: <Widget>[
        if (gate)
          GhostButton(
            label: logged ? '账号管理' : '登录',
            icon: IosIcons.login_rounded,
            onTap: () => _openJm(),
          ),
        if (gate && logged) _destructiveButton('退出登录', _logoutJm),
      ],
    );
  }

  Widget _sourceLoginCard(BookSource src) {
    final logged = SourceCookies.canUseSource(src.url) ||
        (src.goSite == 'sfacg' && SfApi.instance.session != null) ||
        (src.goSite == 'ciweimao' && CwmApi.instance.session != null);
    return _simpleCard(
      icon: IosIcons.link_rounded,
      title: '书源登录 · ${src.name}',
      status: logged ? '已登录' : '需要登录后继续',
      loggedIn: logged,
      actions: <Widget>[
        GhostButton(
          label: logged ? '重新登录 / 切换账号' : '登录书源',
          icon: IosIcons.login_rounded,
          onTap: () => _openSource(),
        ),
      ],
    );
  }

  Widget _sourceCookieCard() {
    final n = SourceCookies.hosts.length;
    return _simpleCard(
      icon: IosIcons.public_rounded,
      title: '书源网站 Cookie',
      status: n == 0 ? '暂无已登录站点' : '已保存 $n 个站点的网页登录',
      loggedIn: n > 0,
      actions: <Widget>[
        GhostButton(
          label: '书源管理',
          icon: IosIcons.hub_outlined,
          onTap: () => _openSource(),
        ),
        if (n > 0) _destructiveButton('清空全部', _clearAllSourceCookies),
      ],
    );
  }

  Widget _simpleCard({
    required IconData icon,
    required String title,
    required String status,
    required bool loggedIn,
    required List<Widget> actions,
  }) {
    return _card(
      icon: icon,
      title: title,
      status: status,
      loggedIn: loggedIn,
      actions: actions,
    );
  }

  Widget _card({
    required IconData icon,
    required String title,
    required String status,
    required bool loggedIn,
    required List<Widget> actions,
    Widget? child,
  }) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: Ios27Radii.radius(18),
        border: Border.all(color: AppColors.line.withValues(alpha: 0.42)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: AppColors.accentSoft,
                  borderRadius: Ios27Radii.radius(14),
                ),
                child: Icon(icon, color: AppColors.accent, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(title, style: T.section),
                    const SizedBox(height: 3),
                    Text(
                      status,
                      style: T.caption.copyWith(
                        color: loggedIn
                            ? AppColors.accent
                            : AppColors.inkSoft,
                        fontWeight: loggedIn ? FontWeight.w600 : null,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: loggedIn ? AppColors.accentSoft : AppColors.surfaceAlt,
                  borderRadius: Ios27Radii.radius(999),
                ),
                child: Text(
                  loggedIn ? '已登录' : '未登录',
                  style: T.caption.copyWith(
                    fontSize: 11,
                    color: loggedIn ? AppColors.accent : AppColors.inkFaint,
                  ),
                ),
              ),
            ],
          ),
          if (child != null) child,
          if (actions.isNotEmpty) ...<Widget>[
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: actions),
          ],
        ],
      ),
    );
  }

  Widget _destructiveButton(String label, VoidCallback onTap) {
    return Pressable(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
        decoration: BoxDecoration(
          color: AppColors.danger.withValues(alpha: 0.1),
          borderRadius: Ios27Radii.radius(999),
        ),
        child: Text(
          label,
          style: T.caption.copyWith(
            fontSize: 13,
            color: AppColors.danger,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

class _HintBanner extends StatelessWidget {
  const _HintBanner({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: AppColors.accentSoft,
        borderRadius: Ios27Radii.radius(14),
      ),
      child: Row(
        children: <Widget>[
          Icon(IosIcons.info_outline_rounded, size: 18, color: AppColors.accent),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              text,
              style: T.caption.copyWith(color: AppColors.accent, height: 1.45),
            ),
          ),
        ],
      ),
    );
  }
}