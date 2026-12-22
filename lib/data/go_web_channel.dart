/// go 源的「浏览器通道」：需要登录态的请求改用真实 WebView 发。
///
/// 【为什么 Dart 的 HTTP 带不上登录态】
/// 用户在应用内网页里登录成功后，站点的会话票据几乎一定是 **HttpOnly** Cookie
/// （SF 就是）。`WebViewCookieManager.getCookies()` 走的是浏览器给 JS 的那个
/// 视图，HttpOnly 的一律读不出来 —— 于是：
///   · 搜索、详情、目录、免费章全正常（这些不需要账号）
///   · 付费章一直读不到（服务端看到的是匿名会话）
/// 这不是 Cookie 没存好，是**通道本身拿不到那张票**。
///
/// 唯一可靠的做法是让请求也从浏览器里发：在已登录的 WebView 页面里跑
/// `fetch(url, {credentials:'include'})`，浏览器会自己把 HttpOnly Cookie
/// 附加到请求头，Dart 一行都不用碰。文库书城（[WenkuBridge]）用的就是这一套，
/// 这里把它抽成与站点无关的通用通道。
///
/// 【共享会话】
/// Android 的 WebView Cookie 存储是**进程级**的：登录页那个 WebView 写下的
/// Cookie，本通道的 WebView 同源请求就能带上，不需要再搬一次。
///
/// 【编码】
/// 仍然走 `arrayBuffer` → base64 回传原始字节，由调用方解码。
/// 不走 `r.text()` 是因为站点编码不一定可信（SF 是 UTF-8，文库是 GBK）。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

/// 一次浏览器抓取的原始结果。
class WebChannelReply {
  const WebChannelReply(this.bytes, this.status, this.finalUrl);

  final List<int> bytes;
  final int status;
  final String finalUrl;

  /// 按 UTF-8 解码。SF 这类站点是 UTF-8；真遇到 GBK 由调用方自己用 gbk 解。
  String get text => utf8.decode(bytes, allowMalformed: true);
}

class GoWebChannel {
  GoWebChannel._();

  static final GoWebChannel instance = GoWebChannel._();

  WebViewController? _ctrl;
  bool _attached = false;

  /// 当前已经落在哪个 host 上（同源才能发 fetch 并带上 Cookie）。
  String _origin = '';

  final Map<int, Completer<WebChannelReply>> _pending = {};
  int _seq = 0;

  bool get attached => _attached;

  /// 由 [GoWebChannelWidget] 在首次构建时调用。
  WebViewController createController() {
    final c = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..addJavaScriptChannel(
        'gobridge',
        onMessageReceived: (msg) => _onMessage(msg.message),
      )
      ..setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (_) => NavigationDecision.navigate,
        ),
      );
    // 第三方 Cookie：登录表单常在 passport 子域，会话以 `Domain=.xxx.com` 写下。
    // 不开这个开关，同源页面之间的域 Cookie 也会被丢掉。
    if (defaultTargetPlatform == TargetPlatform.android) {
      final platform = c.platform;
      if (platform is AndroidWebViewController) {
        AndroidWebViewCookieManager(
          const PlatformWebViewCookieManagerCreationParams(),
        ).setAcceptThirdPartyCookies(platform, true);
      }
    }
    _ctrl = c;
    _attached = true;
    return c;
  }

  void disposeController() {
    _ctrl = null;
    _attached = false;
    _origin = '';
    for (final c in _pending.values) {
      if (!c.isCompleted) c.completeError('channel disposed');
    }
    _pending.clear();
  }

  /// 忘掉「已经在这个 host 上」的缓存。
  ///
  /// 登录完成、退出登录、或用户在网页里换了账号之后必须调一次：
  /// 通道可能还停在登录前加载的那个页面上，虽然 Cookie 在请求时才读取
  /// （fetch 会带上最新会话），但页面里的 JS 状态是旧的，
  /// 而且某些站点的 DOM 会缓存用户信息，重载一次最稳。
  void invalidate() => _origin = '';

  void _onMessage(String message) {
    try {
      final j = jsonDecode(message) as Map<String, dynamic>;
      final id = j['id'] as int?;
      final completer = id == null ? null : _pending.remove(id);
      if (completer == null) return;
      if (j['ok'] == true) {
        completer.complete(
          WebChannelReply(
            base64.decode(j['data'] as String? ?? ''),
            (j['status'] as num?)?.toInt() ?? 200,
            j['url'] as String? ?? '',
          ),
        );
      } else {
        completer.completeError(j['data'] as String? ?? '网页抓取失败');
      }
    } catch (_) {
      // JSON / base64 坏掉：对应请求会超时，上层按失败处理。
    }
  }

  /// 在浏览器里抓一个页面。失败返回 null（调用方自行决定报什么错）。
  ///
  /// [homeUrl] 是用来「把浏览器放到同源页面」的入口，只在 host 变了时加载。
  /// 抓取本身就是从那个页面发 `fetch`，所以必须同源 —— 跨域会被 CORS 拦，
  /// 但真跨域了也拿不到 Cookie，没有意义。
  Future<WebChannelReply?> fetch(
    String url,
    String homeUrl, {
    String? referer,
    Duration timeout = const Duration(seconds: 25),
  }) => _request(url, homeUrl, referer: referer, timeout: timeout);

  /// 在浏览器里发一次 **POST 表单** 请求（带登录 Cookie）。
  ///
  /// 有些站点的关键接口只认 POST + `X-Requested-With`（刺猬猫的
  /// `ajax_get_image_session_code` 就是），GET 会直接 404。
  /// 语义与 [fetch] 一致：结果按原始字节回传。
  Future<WebChannelReply?> postForm(
    String url,
    String homeUrl,
    Map<String, String> form, {
    String? referer,
    Duration timeout = const Duration(seconds: 25),
  }) => _request(url, homeUrl, referer: referer, timeout: timeout, form: form);

  Future<WebChannelReply?> _request(
    String url,
    String homeUrl, {
    String? referer,
    Duration timeout = const Duration(seconds: 25),
    Map<String, String>? form,
  }) async {
    final ctrl = _ctrl;
    if (ctrl == null) return null;
    try {
      if (!await _ensureOrigin(ctrl, homeUrl)) return null;
      final id = ++_seq;
      final completer = Completer<WebChannelReply>();
      _pending[id] = completer;
      final args = jsonEncode({
        'id': id,
        'url': url,
        'referer': referer ?? '',
        'body': form == null
            ? ''
            : form.entries
                  .map(
                    (e) =>
                        '${Uri.encodeQueryComponent(e.key)}='
                        '${Uri.encodeQueryComponent(e.value)}',
                  )
                  .join('&'),
      });
      final js =
          '''
(function(){
  var a = $args;
  var init = { method: a.body ? 'POST' : 'GET', credentials: 'include' };
  if (a.body) {
    init.body = a.body;
    init.headers = {
      'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8',
      'X-Requested-With': 'XMLHttpRequest'
    };
  }
  if (a.referer) init.referrer = a.referer;
  var reply = function(ok, data, status, url) {
    window.gobridge.postMessage(JSON.stringify({
      id: a.id, ok: ok, data: data, status: status || 0, url: url || ''
    }));
  };
  fetch(a.url, init)
    .then(function(r){
      return r.arrayBuffer().then(function(buf){
        var bytes = new Uint8Array(buf), bin = '', step = 0x8000;
        for (var i = 0; i < bytes.length; i += step) {
          bin += String.fromCharCode.apply(null,
            bytes.subarray(i, Math.min(i + step, bytes.length)));
        }
        return { data: btoa(bin), status: r.status, url: r.url };
      });
    })
    .then(function(x){ reply(true, x.data, x.status, x.url); })
    .catch(function(e){ reply(false, String(e), 0, ''); });
})();
''';
      await ctrl.runJavaScript(js);
      return await completer.future.timeout(
        timeout,
        onTimeout: () {
          _pending.remove(id);
          throw TimeoutException('网页抓取超时');
        },
      );
    } catch (_) {
      return null;
    }
  }

  /// 把浏览器放到 [homeUrl] 这个 host 上（已是同源就不再重复加载）。
  Future<bool> _ensureOrigin(WebViewController ctrl, String homeUrl) async {
    final want = Uri.tryParse(homeUrl);
    if (want == null || want.host.isEmpty) return false;
    final key = '${want.scheme}://${want.host}';
    if (_origin == key) {
      // 二次确认：WebView 可能因为别的导航已经离开了这个 host。
      try {
        final cur = await ctrl.currentUrl();
        if (cur != null && cur.contains(want.host)) return true;
      } catch (_) {}
    }
    final done = Completer<void>();
    // 用轮询等加载完成，而不是依赖 onPageFinished：
    // 该回调在一次会话里可能不触发（重定向被拦截等），轮询更稳。
    try {
      await ctrl.loadRequest(Uri.parse(homeUrl));
    } catch (_) {
      return false;
    }
    for (var i = 0; i < 40; i++) {
      if (i > 0) await Future<void>.delayed(const Duration(milliseconds: 300));
      if (!done.isCompleted) {
        try {
          final cur = await ctrl.currentUrl();
          if (cur != null && cur.contains(want.host)) {
            // 再等一拍让页面脚本就绪
            await Future<void>.delayed(const Duration(milliseconds: 200));
            _origin = key;
            return true;
          }
        } catch (_) {}
      }
    }
    return false;
  }
}

/// 常驻的 1×1 透明 WebView，承载 [GoWebChannel] 的浏览器通道。
///
/// 必须始终挂在 widget 树上，否则 WebView 被销毁、JS 通道与 Cookie 一起失效。
class GoWebChannelWidget extends StatefulWidget {
  const GoWebChannelWidget({super.key});

  @override
  State<GoWebChannelWidget> createState() => _GoWebChannelWidgetState();
}

class _GoWebChannelWidgetState extends State<GoWebChannelWidget> {
  late final WebViewController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = GoWebChannel.instance.createController();
  }

  @override
  void dispose() {
    GoWebChannel.instance.disposeController();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: 0.01,
      child: SizedBox(
        width: 1,
        height: 1,
        child: WebViewWidget(controller: _ctrl),
      ),
    );
  }
}
