/// 书源 / 图源的站内登录页（应用内 WebView）。
///
/// 【为什么需要】
/// 批量导入的源里有一部分站点要求登录后才给搜索、目录或图片。
/// 这些站点没有统一登录协议（有的走表单 + 验证码，有的走扫码），
/// 唯一稳的做法是让站点自己的网页去处理，App 只负责把登录后的
/// Cookie 搬出来复用——和文库书城 [WenkuWebLoginPage] 同一套思路。
///
/// 密码由用户在网页里直接输入，**不经过 App、不落盘、不进日志**。
library;

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

import '../core/theme.dart';
import '../data/go_web_channel.dart';
import '../data/models.dart';
import '../data/net.dart';
import '../data/source_cookies.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'widgets.dart';
import 'package:moyue_reader/ui/glass/glass_kit.dart';

/// 启用一个「需要登录」的源之前调它。
///
/// 已经确认登录过（且 Cookie 还在）就直接返回 true，不再打扰用户。
/// 注意用 [SourceCookies.canUseSource] 而不是 `hasLogin`：网页一打开就会
/// 下发匿名会话 Cookie，只看「有没有 Cookie」等于永远不再引导登录。
Future<bool> ensureSourceLogin(BuildContext context, BookSource src) async {
  if (SourceCookies.canUseSource(src.url)) return true;
  final ok = await Navigator.of(context)
      .push<bool>(MaterialPageRoute(builder: (_) => SourceLoginPage(src: src)));
  return ok == true;
}

class SourceLoginPage extends StatefulWidget {
  const SourceLoginPage({super.key, required this.src});

  final BookSource src;

  @override
  State<SourceLoginPage> createState() => _SourceLoginPageState();
}

class _SourceLoginPageState extends State<SourceLoginPage> {
  late final WebViewController _ctrl;
  final WebViewCookieManager _cookies = WebViewCookieManager();
  final TextEditingController _manual = TextEditingController();

  late String _home;
  bool _loading = true;
  bool _synced = false;
  String _status = '正在打开网页…';

  @override
  void initState() {
    super.initState();
    _home = _loginOf(widget.src);
    _ctrl = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (_) {
            if (!mounted) return;
            setState(() {
              _loading = true;
              _status = '正在加载…';
            });
          },
          onPageFinished: (url) async {
            if (!mounted) return;
            setState(() {
              _loading = false;
              _status = '网页已加载 · 登录完成后点底部按钮';
            });
            // 登录成功通常 30x 回首页并下发会话 Cookie，顺手同步一次，
            // 用户不用再点按钮。
            await _sync(quiet: true);
          },
          onWebResourceError: (e) {
            if (!mounted) return;
            if (!(e.isForMainFrame ?? true)) return;
            setState(() {
              _loading = false;
              _status = '网页加载失败：${e.description}';
            });
          },
          onNavigationRequest: (_) => NavigationDecision.navigate,
        ),
      );
    _ctrl.loadRequest(Uri.parse(_home));
    _enableThirdPartyCookies(_ctrl);
  }

  /// 打开 WebView 的第三方 Cookie 接收。
  ///
  /// 【为什么必须开】SF 的登录表单在 `m.sfacg.com/login/`，实际提交到
  /// `passport.sfacg.com/Ajax/QuickLoginCross.ashx`，会话 Cookie 由
  /// `passport.sfacg.com` 以 `Domain=.sfacg.com` 写下来。
  /// Android WebView 默认拒收第三方 Cookie，这一条会被静默丢弃：
  /// 页面看起来「登录成功」、`CookieManager.getCookie()` 也读得回一堆
  /// appNav 之类的杂项，但真正能读付费章的会话票据根本没落盘 —
  /// 于是搜索/目录/免费章都正常，只有付费章一直读不到。
  static void _enableThirdPartyCookies(WebViewController ctrl) {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    final platform = ctrl.platform;
    if (platform is! AndroidWebViewController) return;
    AndroidWebViewCookieManager(
      const PlatformWebViewCookieManagerCreationParams(),
    ).setAcceptThirdPartyCookies(platform, true);
  }

  /// 源的登录入口地址。
  ///
  /// 优先用源里显式写的 [BookSource.loginUrl]：SF 的 `bookSourceUrl` 是搜索域
  /// `s.sfacg.com`，但登录表单在 `m.sfacg.com/login/`，回到根域只会看到
  /// 一个没有登录按钮的首页，用户会以为「这个源不支持登录」。
  /// 没写才退回到根域。
  static String _loginOf(BookSource src) {
    final explicit = src.loginUrl.trim();
    if (explicit.isNotEmpty) return explicit;
    return _rootOf(src.url);
  }

  /// 源的站点根地址：`https://a.com/list/1.html` → `https://a.com`
  ///
  /// 直接打开 bookSourceUrl 常常是某个具体列表页，登录入口在那里找不到；
  /// 回到根域再让用户自己点「登录」更可靠。
  static String _rootOf(String url) {
    final u = Uri.tryParse(url);
    if (u == null || u.host.isEmpty) return url;
    return '${u.scheme}://${u.host}/';
  }

  Future<void> _sync({bool quiet = false}) async {
    try {
      // Android 的 CookieManager.getCookie() 连 HttpOnly 一起返回，
      // document.cookie 读不到 HttpOnly，所以走原生接口。
      //
      // 要查多个入口：SF 的登录表单在 m.sfacg.com，会话 Cookie 常被写成
      // `.sfacg.com` 的域 Cookie，只查登录页那个 host 在部分机型上取不全；
      // 主域名与登录域名都查一遍再按 cookie 名去重，才不会漏掉真正的会话。
      final seen = <String>{};
      final parts = <String>[];
      for (final entry in _cookieEntryUrls()) {
        final list = await _cookies.getCookies(domain: Uri.parse(entry));
        for (final c in list) {
          final name = c.name.trim();
          final value = c.value.trim();
          if (name.isEmpty || value.isEmpty || !seen.add(name)) continue;
          parts.add('$name=$value');
        }
      }
      final raw = parts.join('; ');
      // 页面加载完的自动同步（quiet）只存 Cookie，不算「已确认登录」——
      // 那时的会话往往是站点发的匿名 sessid，没有权限。
      await _apply(raw, from: '网页', quiet: quiet, confirm: !quiet);
    } catch (e) {
      if (!quiet && mounted) {
        setState(() => _status = '读取 Cookie 失败：$e');
      }
    }
  }

  /// 该去哪些 URL 上读 Cookie：登录页、源的搜索域、源主域。
  List<String> _cookieEntryUrls() {
    final out = <String>[];
    void add(String url) {
      final u = Uri.tryParse(url.trim());
      if (u == null || u.host.isEmpty) return;
      final key = '${u.scheme}://${u.host}/';
      if (!out.contains(key)) out.add(key);
    }

    add(_home);
    add(widget.src.url);
    add(widget.src.effectiveUrl);
    return out;
  }

  Future<void> _apply(
    String raw, {
    required String from,
    bool quiet = false,
    bool confirm = true,
  }) async {
    final n = await SourceCookies.importHeader(
      widget.src.url,
      raw,
      confirm: confirm,
    );
    if (n == 0) {
      if (!quiet && mounted) {
        setState(() => _status = '还没读到 Cookie，请先在网页里登录成功');
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('未读到 Cookie，请先在网页里完成登录'),
            duration: Duration(seconds: 2),
          ),
        );
      }
      return;
    }
    if (!mounted) return;
    // quiet（页面加载完的自动同步）**不能**置 _synced：
    // 那时网页还没登录，读到的是站点下发的匿名会话。
    // 一旦把 _synced 置成 true，用户登录成功后点「我已登录，同步」
    // 会以为已经同步过而直接返回，登录 Cookie 永远进不来
    // ——付费章节读不到就是这个原因。
    final ok = quiet ? true : await _verify();
    if (!mounted) return;
    // 登录态变了，浏览器通道里缓存的「已在哪个 host 上」要作废，
    // 否则它可能还停在登录前那个页面上。
    if (!quiet) GoWebChannel.instance.invalidate();
    setState(() {
      if (!quiet) _synced = true;
      _status = quiet
          ? '已读取当前网页 Cookie（$n 条，登录后再点「同步」覆盖）'
          : (ok
                ? '已同步 $n 条 Cookie，站点已认可登录态'
                : '已同步 $n 条 Cookie，但站点仍当成未登录：'
                      '请确认网页里已显示账号昵称（右上角不是「登录」）');
    });
    if (!quiet) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(ok ? '登录状态已同步' : 'Cookie 已保存，但站点仍未认可登录'),
          duration: const Duration(seconds: 3),
        ),
      );
    }
  }

  /// 用存下来的 Cookie 回站点验一次「到底登录没登录」。
  ///
  /// 为什么必须有这一步：WebView 的 CookieManager 常常能读到一堆
  /// `appNav` / `_ga` 之类的非会话 Cookie，条数看着挺多，里面偏偏
  /// 没有真正的登录票据。不验的话用户以为登录好了，
  /// 读付费章时才发现站点还是当匿名处理。
  ///
  /// 判据：SF 的 `/my/` 匿名访问会 302 到 `/login`，有登录态才留在
  /// 个人中心页；其它站点没有这个约定，只要不再落到登录页就算通过。
  ///
  /// **必须从 WebView 里验，不能用 Dart 的 HTTP 验**：站点的会话票据是
  /// HttpOnly Cookie，HttpClient 永远带不上，那样验出来永远是「未登录」，
  /// 用户明明登录成功却被告知失败。
  Future<bool> _verify() async {
    try {
      final probe = _verifyUrlOf(widget.src);
      if (probe == null) return true;
      final viaBrowser = await GoWebChannel.instance.fetch(probe, _home);
      if (viaBrowser != null) {
        // 站点自己给了判据（目前只有刺猬猫和 SF 有），优先用它：
        // 「首页不是登录页」这种通用判据对它们没用 —— 刺猬猫的首页
        // 匿名也能 200 打开，按 path 含不含 login 判会永远「已登录」。
        final own = _siteLoggedIn(widget.src, viaBrowser.text);
        if (own != null) return own;
        final path = (Uri.tryParse(viaBrowser.finalUrl)?.path ?? '')
            .toLowerCase();
        if (path.contains('login')) return false;
        return !viaBrowser.text.contains('id="LoginName"') &&
            !viaBrowser.text.contains('用户登录');
      }
      // 通道还没就绪（极少见）：退回 Dart 请求，聊胜于无。
      final r = await Net.get(
        probe,
        referer: _home,
        cookies: true,
        timeout: const Duration(seconds: 12),
      );
      final own = _siteLoggedIn(widget.src, r.body);
      if (own != null) return own;
      final path = (Uri.tryParse(r.finalUrl)?.path ?? '').toLowerCase();
      return !(path.contains('login') ||
          r.body.contains('用户登录') ||
          r.body.contains('id="LoginName"'));
    } catch (_) {
      // 网络抖动不该把已保存的 Cookie 判死。
      return true;
    }
  }

  /// 站点专属的登录态判据；不认识的站点返回 null，交给通用判据。
  ///
  /// 刺猬猫：首页页头 `login-info` 区块里匿名是「登录 | 注册」两个跳转
  /// 链接，登录后换成昵称/书架/退出。**不能看 `id="J_LoginForm"`** ——
  /// 那个弹窗两种状态下都在（只是隐藏），按它判永远「未登录」，
  /// 于是登录成功也被告知失败，用户反复登也过不去。
  static bool? _siteLoggedIn(BookSource src, String html) {
    if (src.goSite != 'ciweimao') return null;
    final m = RegExp(
      r'<ul[^>]*class="[^"]*login-info[^"]*"[^>]*>([\s\S]{0,800}?)</ul>',
    ).firstMatch(html);
    if (m == null) return null;
    final box = m.group(1) ?? '';
    if (box.contains('signup/login')) return false;
    if (box.contains('signup/register')) return false;
    return true;
  }

  /// 各站「只有登录才能进」的探针页，null 表示该源不验。
  static String? _verifyUrlOf(BookSource src) {
    if (src.goSite == 'sfacg') return 'https://m.sfacg.com/my/';
    final login = src.loginUrl.trim();
    if (login.isEmpty) return null;
    final u = Uri.tryParse(login);
    if (u == null || u.host.isEmpty) return null;
    return '${u.scheme}://${u.host}/';
  }

  /// 兜底：某些站点的 Cookie 只在 XHR 里下发，原生接口读不全；
  /// 允许用户从「开发者工具 / 电脑浏览器」复制 Cookie 头粘进来。
  Future<void> _pasteManual() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => GlassAlertDialog(
        backgroundColor: AppColors.surface,
        title: Text('手动粘贴 Cookie', style: T.title),
        content: TextField(
          controller: _manual,
          maxLines: 5,
          style: T.body,
          decoration: const InputDecoration(
            hintText: 'a=1; b=2; ...',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('应用'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await _apply(_manual.text.trim(), from: '手动粘贴');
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
    const headH = 53.0;
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: PageChrome(
        headerHeight: headH,
        background: AppColors.bg,
        header: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 4, 12, 4),
              child: Row(
                children: [
                  NavClose(onTap: () => Navigator.of(context).pop(_synced)),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.src.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: T.section,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          _status,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: T.caption,
                        ),
                      ],
                    ),
                  ),
                  if (_loading)
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                ],
              ),
            ),
            Divider(height: 1, color: AppColors.line),
          ],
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
                  const Align(
                    alignment: Alignment.topCenter,
                    child: LinearProgressIndicator(minHeight: 2),
                  ),
              ],
            ),
          ),
        ),
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Container(
          decoration: BoxDecoration(
            color: AppColors.bg,
            border: Border(top: BorderSide(color: AppColors.line)),
          ),
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '在下面的网页里登录该站点，登录成功后回到这里点「完成」。'
                'Cookie 只存在本机，密码不经过应用。',
                style: T.caption,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: GhostButton(
                      label: '去首页',
                      onTap: () => _ctrl.loadRequest(Uri.parse(_home)),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: GhostButton(
                      label: '粘贴 Cookie',
                      onTap: _pasteManual,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 2,
                    child: PrimaryButton(
                      label: _synced ? '完成' : '我已登录，同步',
                      onTap: () async {
                        if (!_synced) {
                          await _sync();
                          if (!_synced || !context.mounted) return;
                        }
                        if (!context.mounted) return;
                        Navigator.of(context).pop(true);
                      },
                    ),
                  ),
                ],
              ),
              if (_synced)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text('已保存，可以直接返回', style: T.caption),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
