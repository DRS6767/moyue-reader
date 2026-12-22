/// 应用内网页注册 / 登录（wenku8）。
///
/// 【为什么要有这个页面】
/// 文库首页挂着「本站正式关闭」的公告，但 `/login.php`、`/register.php`
/// 这些 PHP 端点仍然活着，第三方客户端就是靠浏览器/网页表单完成注册登录的。
/// 表单登录要处理 GBK 编码、隐藏字段、验证码、跳转和 HttpOnly Cookie，
/// 任何一个环节猜错都会「点了没反应」。这里直接让站点自己的网页处理，
/// App 只做一件事：登录成功后把 WebView 的 Cookie 同步给 Dio 的
/// [PersistCookieJar]，之后搜索、在线书架、章节缓存全都复用同一份会话。
///
/// 密码由用户在网页里输入，**不经过 App、不落盘、不进日志**。
library;

import 'package:moyue_reader/core/ios27.dart';
import 'package:moyue_reader/ui/ios27/icons.dart';

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../core/theme.dart';
import '../ios27/page_chrome.dart';
import '../../main.dart';
import '../../wenku/wenku_session.dart';
import '../motion/stagger.dart';
import '../ios27/tablet.dart';
import '../widgets.dart';
import 'package:moyue_reader/ui/glass/glass_kit.dart';

enum WenkuWebMode { login, register }

class WenkuWebLoginPage extends StatefulWidget {
  const WenkuWebLoginPage({super.key, this.mode = WenkuWebMode.login});

  final WenkuWebMode mode;

  @override
  State<WenkuWebLoginPage> createState() => _WenkuWebLoginPageState();
}

class _WenkuWebLoginPageState extends State<WenkuWebLoginPage> {
  late final WebViewController _ctrl;
  final WebViewCookieManager _cookies = WebViewCookieManager();
  final TextEditingController _manual = TextEditingController();

  late WenkuWebMode _mode;
  late String _base;
  bool _loading = true;
  bool _synced = false;
  String _status = '正在打开网页…';
  bool _showManual = false;

  @override
  void initState() {
    super.initState();
    _mode = widget.mode;
    _base = wenku.session.baseUrl;
    _ctrl = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (_) {
            if (mounted) {
              setState(() {
                _loading = true;
                _status = '正在加载…';
              });
            }
          },
          onPageFinished: (url) async {
            if (!mounted) return;
            setState(() {
              _loading = false;
              _status = '网页已加载';
            });
            // 登录成功会 302 到首页并下发会话 Cookie，页面加载完就顺手同步一次。
            await _sync(quiet: true);
          },
          onWebResourceError: (e) {
            if (!mounted || !_isMainFrameError(e)) return;
            setState(() {
              _loading = false;
              _status = '网页加载失败：${e.description}';
            });
          },
          onNavigationRequest: (_) => NavigationDecision.navigate,
        ),
      );
    _open();
  }

  bool _isMainFrameError(WebResourceError e) {
    // 子资源（图片/统计脚本）失败很常见，不该刷掉状态栏。
    return e.isForMainFrame ?? true;
  }

  String get _url =>
      _mode == WenkuWebMode.login ? '$_base/login.php' : '$_base/register.php';

  void _open() {
    setState(() {
      _loading = true;
      _status = '正在打开 $_base';
    });
    _ctrl.loadRequest(Uri.parse(_url));
  }

  void _switchMode(WenkuWebMode m) {
    if (m == _mode) return;
    setState(() => _mode = m);
    _open();
  }

  Future<void> _pickBase() async {
    final custom = TextEditingController(text: _base);
    String? chosen = await showDialog<String>(
      context: context,
      builder: (ctx) => GlassAlertDialog(
        backgroundColor: AppColors.surface,
        title: Text('选择站点地址', style: T.title),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '站点常换域名。首页的「本站正式关闭」只是公告，'
                '登录/注册端点一般仍然可用；连不上就换一条线路试试。',
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.6,
                  color: AppColors.inkSoft,
                ),
              ),
              const SizedBox(height: 12),
              for (var i = 0; i < WenkuSession.knownBases.length; i++)
                // 【v1.32.0 错峰入场】线路一条一条落位。
                StaggerItem.maybe(
                  index: i,
                  group: 'wenku-bases',
                  track: false,
                  child: ListTile(
                    dense: true,
                    title: Text(
                      WenkuSession.knownBases[i],
                      style: const TextStyle(fontSize: 13),
                    ),
                    trailing: WenkuSession.knownBases[i] == _base
                        ? Icon(
                            IosIcons.check_rounded,
                            size: 17,
                            color: AppColors.accent,
                          )
                        : null,
                    onTap: () =>
                        Navigator.of(ctx).pop(WenkuSession.knownBases[i]),
                  ),
                ),
              const SizedBox(height: 6),
              TextField(
                controller: custom,
                style: TextStyle(fontSize: 13, color: AppColors.ink),
                decoration: const InputDecoration(
                  labelText: '自定义地址（https://…）',
                  isDense: true,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(custom.text.trim()),
            child: const Text('用自定义地址'),
          ),
        ],
      ),
    );
    custom.dispose();
    final picked = chosen;
    if (picked == null || picked.isEmpty || !picked.startsWith('http')) return;
    final normalized = picked.replaceAll(RegExp(r'/+$'), '');
    wenku.session.setBase(normalized);
    setState(() => _base = normalized);
    _open();
  }

  /// 把 WebView 的 Cookie 搬进 Dio 的 CookieJar。
  ///
  /// Android 的 `CookieManager.getCookie()` 会连 HttpOnly 一起返回，
  /// 这正是 `jieqiUserInfo` 需要的；`document.cookie` 反而读不到它。
  Future<void> _sync({bool quiet = false}) async {
    try {
      final list = await _cookies.getCookies(domain: Uri.parse('$_base/'));
      final raw = list
          .where((c) => c.name.trim().isNotEmpty && c.value.trim().isNotEmpty)
          .map((c) => '${c.name}=${c.value}')
          .join('; ');
      await _apply(raw, from: '网页', quiet: quiet);
    } catch (e) {
      if (!quiet && mounted) {
        setState(() => _status = '读取 Cookie 失败：$e');
      }
    }
  }

  /// 应用一段 Cookie 文本（网页自动同步 / 手动粘贴共用）。
  Future<void> _apply(
    String raw, {
    required String from,
    bool quiet = false,
  }) async {
    if (!wenku.session.hasSessionCookieIn(raw)) {
      if (!quiet && mounted) {
        setState(() => _status = '还没检测到登录 Cookie，请先在网页里完成登录/注册');
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('未检测到会话 Cookie，请先在网页里登录成功'),
            duration: Duration(seconds: 2),
          ),
        );
      }
      return;
    }
    final n = await wenku.session.importCookieHeader(raw, forBase: _base);
    wenku.clearCache();
    if (!mounted) return;
    setState(() {
      _synced = true;
      _status = '已从$from同步 $n 条 Cookie，登录状态已生效';
    });
    if (!quiet) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('登录状态已同步'),
          duration: Duration(seconds: 2),
        ),
      );
    }
  }

  @override
  void dispose() {
    _manual.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    const headH = 84.0;
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: PageChrome(
        headerHeight: headH,
        background: AppColors.bg,
        header: Column(
          mainAxisSize: MainAxisSize.min,
          children: [_header(), _addressBar()],
        ),
        content: Builder(
          builder: (context) => Padding(
            padding: EdgeInsets.only(
              top: PageChrome.topInsetOf(context, headH),
            ),
            child: Stack(
              children: [
                WebViewWidget(controller: _ctrl),
                if (_loading)
                  const Center(
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
              ],
            ),
          ),
        ),
      ),
      // 底部面板里有「手动填 Cookie」输入框，必须跟着键盘上移；
      // bottomNavigationBar 本身不会被 Scaffold 抬到键盘上方。
      bottomNavigationBar: AnimatedPadding(
        duration: const Duration(milliseconds: 100),
        curve: Curves.easeOut,
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SafeArea(top: false, child: _bottom()),
      ),
    );
  }

  Widget _header() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 4, 10, 0),
      child: Row(
        children: [
          const NavBack(),
          const SizedBox(width: 4),
          Expanded(child: Text('网页登录 / 注册', style: T.title)),
          _modeTab('登录', WenkuWebMode.login),
          _modeTab('注册', WenkuWebMode.register),
          IconButton(
            tooltip: '切换站点地址',
            onPressed: _pickBase,
            icon: Icon(
              IosIcons.dns_outlined,
              size: 19,
              color: AppColors.inkSoft,
            ),
          ),
          IconButton(
            tooltip: '刷新',
            onPressed: _ctrl.reload,
            icon: Icon(
              IosIcons.refresh_rounded,
              size: 19,
              color: AppColors.inkSoft,
            ),
          ),
        ],
      ),
    );
  }

  Widget _modeTab(String label, WenkuWebMode m) {
    final on = _mode == m;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Pressable(
        onTap: () => _switchMode(m),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
          decoration: ShapeDecoration(
            color: on ? AppColors.accentSoft : Colors.transparent,
            shape: Ios27Radii.shape(Ios27Radii.sm),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: on ? FontWeight.w600 : FontWeight.w400,
              color: on ? AppColors.accent : AppColors.inkSoft,
            ),
          ),
        ),
      ),
    );
  }

  Widget _addressBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
      child: Row(
        children: [
          Icon(
            IosIcons.lock_outline_rounded,
            size: 12,
            color: AppColors.inkSoft,
          ),
          const SizedBox(width: 5),
          Expanded(
            child: Text(
              _url,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11.5, color: AppColors.inkSoft),
            ),
          ),
        ],
      ),
    );
  }

  Widget _bottom() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border(top: BorderSide(color: AppColors.line)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _status,
            style: TextStyle(
              fontSize: 12,
              height: 1.5,
              color: AppColors.inkSoft,
            ),
          ),
          const SizedBox(height: 9),
          if (_showManual) ...[
            TextField(
              controller: _manual,
              maxLines: 2,
              style: TextStyle(fontSize: 12, color: AppColors.ink),
              decoration: const InputDecoration(
                isDense: true,
                hintText: '粘贴浏览器里的完整 Cookie（含 jieqiUserInfo=…）',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                GhostButton(
                  label: '导入这段 Cookie',
                  dense: true,
                  onTap: () => _apply(_manual.text.trim(), from: '手动输入'),
                ),
                const SizedBox(width: 10),
                GhostButton(
                  label: '收起',
                  dense: true,
                  onTap: () => setState(() => _showManual = false),
                ),
              ],
            ),
            const SizedBox(height: 8),
          ],
          Row(
            children: [
              Expanded(
                child: PrimaryButton(
                  label: _synced ? '完成' : '完成并同步 Cookie',
                  icon: IosIcons.sync_rounded,
                  onTap: () async {
                    await _sync();
                    if (!mounted) return;
                    if (_synced) Navigator.of(context).pop(true);
                  },
                ),
              ),
              const SizedBox(width: 10),
              GhostButton(
                label: '手动填',
                dense: true,
                onTap: () => setState(() => _showManual = !_showManual),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
