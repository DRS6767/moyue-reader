/// 轻小说文库的「浏览器通道」：用真实 WebView 代替 Dio 去抓站点数据。
///
/// 【为什么需要它】
/// 2026-11 起 wenku8 站到了 Cloudflare 后面。Dart 的 `HttpClient`（Dio 底层）
/// 不会执行 JS，过不了 CF 的质询，于是「所有线路都不通」。而 WebView 是真实
/// 浏览器，能自动过 CF 并拿到 `cf_clearance` Cookie。登录页（[WenkuWebLoginPage]）
/// 走的就是 WebView，登录成功后 Cookie 落在**全局 WebView Cookie 存储**里，和本
/// 通道的 WebView 共享——所以这里只要保持一个同源的 WebView，用 `fetch()` 把页面
/// 抓回来，CF 就会放行。
///
/// 【编码：为什么必须传字节而不是字符串】
/// 站点是 **GBK/GB2312**，`Response.text()` 只会按 UTF-8 解码，中文会变成一堆
/// 乱码（「文库那里传过来的数据是乱码」就是这么来的），而且解出来不报错、很难查。
/// 所以 JS 侧拿 `arrayBuffer()`，把原始字节 base64 回传，Dart 侧统一交给
/// [WenkuParser.decode] 判编码（UTF-8 严格试解 → 失败回退 GBK），和 Dio 路径
/// 完全一致。参考 Wenku8_Flutter 的做法也是「拿字节再判编码」，而不是让浏览器
/// 替你猜。
///
/// 【实现要点】
/// - 单例，常驻一个 1×1 透明 WebView（见 [WenkuBridgeWidget]），始终挂在 widget 树上。
/// - 抓取走 JS：`fetch(url, {credentials:'include'})` + JavaScriptChannel 回传，
///   因为 `runJavaScript` 不会等待 Promise。
/// - 只在第一次抓取时确保 WebView 落在 wenku 源上（同源才能带 Cookie），之后复用。
/// - Dio 作为兜底：桥接不可用时退回原实现，给出可懂的错误。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'wenku_exception.dart';
import 'wenku_gbk.dart';
import 'wenku_parser.dart';

/// 一次浏览器抓取的原始结果。
class BridgeReply {
  const BridgeReply(this.bytes, this.status, this.finalUrl);
  final List<int> bytes;
  final int status;
  final String finalUrl;
}

class WenkuBridge {
  WenkuBridge._();
  static final WenkuBridge instance = WenkuBridge._();

  WebViewController? _ctrl;
  bool _attached = false;

  /// 当前 wenku 站点地址的提供器，由 [WenkuSession] 注入，避免与本文件循环依赖。
  String Function()? _baseProvider;

  /// 设置站点地址提供器（[WenkuSession.init] 时调用一次）。
  void setBaseProvider(String Function() provider) => _baseProvider = provider;

  String get _base => _baseProvider?.call() ?? 'https://www.wenku8.cc';

  /// 主帧加载完成的回调（每次 loadRequest 前重置）
  Completer<void>? _loadDone;

  /// 主帧**开始**加载的回调。
  ///
  /// 导航兜底的正确性靠它：只有「真的跳过去了」才去读 DOM。否则读到的可能是
  /// 上一页（上一次抓的别的书的详情页），那就是凭空多出来一本「错书」。
  Completer<void>? _navStarted;
  bool _loading = false;

  final Map<int, Completer<BridgeReply>> _pending = {};
  int _seq = 0;

  bool get attached => _attached;

  /// 由 [WenkuBridgeWidget] 在首次构建时调用，创建并绑定控制器。
  WebViewController createController() {
    final c = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..addJavaScriptChannel(
        'wbridge',
        onMessageReceived: (msg) => _onMessage(msg.message),
      )
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (_) {
            _loading = true;
            if (!(_navStarted?.isCompleted ?? true)) _navStarted?.complete();
          },
          onPageFinished: (_) {
            _loading = false;
            if (!(_loadDone?.isCompleted ?? true)) _loadDone?.complete();
          },
          onWebResourceError: (e) {
            if (e.isForMainFrame ?? true) {
              if (!(_loadDone?.isCompleted ?? true)) {
                _loadDone?.completeError(e.description);
              }
            }
          },
        ),
      );
    _ctrl = c;
    _attached = true;
    return c;
  }

  void disposeController() {
    _ctrl = null;
    _attached = false;
    for (final c in _pending.values) {
      if (!c.isCompleted) c.completeError('bridge disposed');
    }
    _pending.clear();
  }

  void _onMessage(String message) {
    try {
      final j = jsonDecode(message) as Map<String, dynamic>;
      final id = j['id'] as int?;
      final completer = id == null ? null : _pending.remove(id);
      if (completer == null) return;
      if (j['ok'] == true) {
        completer.complete(
          BridgeReply(
            decodePayload(j['data'] as String? ?? ''),
            (j['status'] as num?)?.toInt() ?? 200,
            j['url'] as String? ?? '',
          ),
        );
      } else {
        completer.completeError(j['data'] as String? ?? '网页抓取失败');
      }
    } catch (e) {
      // JSON / base64 异常：忽略（对应请求会超时后重试）
    }
  }

  /// base64 原始字节 → 站点真实编码的字符串。抽成纯函数便于单测锁死行为。
  static List<int> decodePayload(String b64) => base64.decode(b64);

  /// 确保 WebView 落在当前 wenku 源上（同源才能带 Cookie 抓数据）。
  ///
  /// Cloudflare 会把可疑客户端先导到「Just a moment...」质询页。那一页的
  /// CSP 是 `default-src 'none'`，在它上面执行 `fetch()` 会直接
  /// `TypeError: Failed to fetch`——之前诊断里看到的就是这个。
  /// 所以这里要等质询自己过完（真实浏览器会自动解），而不是一看到页面就往下走。
  Future<void> _ensureOrigin() async {
    final ctrl = _ctrl;
    if (ctrl == null) throw WenkuException(WenkuErrorKind.network, '网页通道未就绪');
    final cur = await ctrl.currentUrl();
    final host = Uri.parse(_base).host;
    if (cur != null && cur.contains(host) && !_loading) {
      if (!await _waitChallenge()) return;
      return;
    }

    final done = Completer<void>();
    _loadDone = done;
    try {
      await ctrl.loadRequest(Uri.parse('${_base}/'));
      await done.future.timeout(
        const Duration(seconds: 20),
        onTimeout: () =>
            throw WenkuException(WenkuErrorKind.timeout, '文库网页加载超时，请检查网络或重新登录'),
      );
    } on WenkuException {
      rethrow;
    } catch (e) {
      throw WenkuException(WenkuErrorKind.network, '文库网页跳转失败：$e');
    }
    if (!await _waitChallenge()) {
      throw WenkuException(
        WenkuErrorKind.http,
        '文库站点正在验证这台设备（Cloudflare）。请先在「应用内网页登录」里'
        '打开一次网页，等验证通过后再回来搜索。',
      );
    }
  }

  /// 质询页会自己跳走；最多等 12 秒。返回 true 表示已经不在质询页上。
  Future<bool> _waitChallenge() async {
    for (var i = 0; i < 24; i++) {
      final title = await _evalString('document.title');
      if (title.isEmpty) return true;
      if (!_isChallengeTitle(title)) return true;
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    return false;
  }

  static bool _isChallengeTitle(String title) =>
      title.contains('Just a moment') ||
      title.contains('Attention Required') ||
      title.contains('请稍候') ||
      title.contains('Checking your browser');

  /// 在页面里取一个字符串（`document.title` 之类）。
  ///
  /// `runJavaScriptReturningResult` 在部分平台会返回 JSON 编码的字符串，
  /// 所以这里兼带剥一层引号。
  Future<String> _evalString(String js) async {
    final ctrl = _ctrl;
    if (ctrl == null) return '';
    try {
      final r = await ctrl.runJavaScriptReturningResult(js);
      final s = r.toString();
      if (s.length >= 2 && s.startsWith('"') && s.endsWith('"')) {
        try {
          return jsonDecode(s) as String;
        } catch (_) {}
      }
      return s;
    } catch (_) {
      return '';
    }
  }

  /// 诊断用：当前页面地址 / 标题 / 正文长度。排「到底卡在哪一步」时很有用。
  Future<({String url, String title, int length})> describe() async {
    final url = await _evalString('location.href');
    final title = await _evalString('document.title');
    final len = await _evalString(
      '(document.body && document.body.innerText) ? document.body.innerText.length : 0',
    );
    return (url: url, title: title, length: int.tryParse(len) ?? 0);
  }

  /// 导航兜底必须串行。
  ///
  /// 搜索「全部」会并发 4 个请求；`fetch()` 并发是安全的（互不干扰），但
  /// 「浏览器自己导航 + 读 DOM」共用一个 WebView：A 刚跳过去、B 又跳走，
  /// A 读到的就是 B 的页面——这正是「搜到 A 点进去变成 B」的完美制造机。
  /// 所以这一路只有一把钥匙，后来者排队。
  Future<void> _navGate = Future<void>.value();

  /// 让浏览器自己导航过去，再把 DOM 读回来。
  ///
  /// 和 `fetch()` 的区别：不受 CORS / 页面 CSP 限制，走的是真实的页面加载，
  /// 而且 DOM 里的中文已经是浏览器解码好的，不会再有 GBK 乱码。
  /// 代价是慢（整页加载），所以只在 fetch 被拦时兜底。
  Future<BridgeReply> _navigate({
    required String url,
    required String method,
    Map<String, String>? fields,
  }) {
    final prev = _navGate;
    final gate = Completer<void>();
    _navGate = gate.future;
    return prev
        .then(
          (_) => _navigateExclusive(url: url, method: method, fields: fields),
        )
        .whenComplete(() {
          if (!gate.isCompleted) gate.complete();
        });
  }

  Future<BridgeReply> _navigateExclusive({
    required String url,
    required String method,
    Map<String, String>? fields,
  }) async {
    final ctrl = _ctrl;
    if (ctrl == null) throw WenkuException(WenkuErrorKind.network, '网页通道未就绪');
    await _ensureOrigin();
    final done = Completer<void>();
    final started = Completer<void>();
    _loadDone = done;
    _navStarted = started;
    if (method == 'GET') {
      await ctrl.loadRequest(Uri.parse(url));
    } else {
      await ctrl.runJavaScript(_formSubmitJs(url, fields ?? const {}));
    }
    try {
      await started.future.timeout(const Duration(seconds: 8));
    } catch (_) {
      throw WenkuException(
        WenkuErrorKind.network,
        '浏览器没能打开这个页面，请检查网络后重试',
        detail: url,
      );
    }
    try {
      await done.future.timeout(const Duration(seconds: 25));
    } catch (_) {
      // 超时也继续读一次 DOM：有些页面 onPageFinished 不触发但内容已经在了
    }
    if (!await _waitChallenge()) {
      throw WenkuException(
        WenkuErrorKind.http,
        '文库站点正在验证这台设备（Cloudflare）。请先在「应用内网页登录」里'
        '打开一次网页，等验证通过后再回来搜索。',
      );
    }
    final href = await _evalString('location.href');
    final html = await _evalString('document.documentElement.outerHTML');
    if (html.length < 200) {
      throw WenkuException(WenkuErrorKind.parse, '网页内容为空，可能被站点拦截了');
    }
    return BridgeReply(utf8.encode(html), 200, href);
  }

  /// 在页面里建一个表单并提交（真实浏览器的 POST 导航，编码按页面 charset 走 GBK）
  static String _formSubmitJs(String action, Map<String, String> fields) {
    final cfg = jsonEncode({'action': action, 'fields': fields});
    return '''
(function(){
  var cfg = $cfg;
  var f = document.createElement('form');
  f.method = 'POST';
  f.action = cfg.action;
  f.style.display = 'none';
  for (var k in cfg.fields) {
    var i = document.createElement('input');
    i.type = 'hidden';
    i.name = k;
    i.value = cfg.fields[k];
    f.appendChild(i);
  }
  document.body.appendChild(f);
  f.submit();
})();
''';
  }

  /// 抓一个页面，返回**按站点真实编码解码后**的 HTML 字符串。
  ///
  /// [pathOrUrl] 可以是相对路径或完整 URL（以 http 开头）。
  Future<String> fetchHtml(
    String pathOrUrl, {
    Map<String, String>? headers,
    int retries = 2,
  }) async {
    final url = _abs(pathOrUrl);
    final reply = await _request(
      url: url,
      method: 'GET',
      headers: headers ?? const {},
      body: '',
      retries: retries,
    );
    return WenkuParser.decode(reply.bytes);
  }

  /// 以 GBK 表单 POST 一个页面（搜索 / 表单登录兜底用）。
  Future<String> postForm(
    String pathOrUrl,
    Map<String, String> fields, {
    Map<String, String>? headers,
    int retries = 1,
  }) async {
    final url = _abs(pathOrUrl);
    final reply = await _request(
      url: url,
      method: 'POST',
      headers: {
        'Content-Type': 'application/x-www-form-urlencoded; charset=GBK',
        ...?headers,
      },
      body: gbkFormEncode(fields),
      retries: retries,
      fields: fields,
    );
    return WenkuParser.decode(reply.bytes);
  }

  /// 同 [fetchHtml]，但把「最终地址」也带出来。
  ///
  /// 搜索精确命中时站点会 302 到 `/book/{id}.htm`，只看 HTML 会把详情页当成
  /// 搜索结果列表来解析；拿最终地址才能判断「这是一次跳转」。
  Future<({String html, String finalUrl})> fetchPage(
    String pathOrUrl, {
    Map<String, String>? headers,
    int retries = 2,
  }) async {
    final url = _abs(pathOrUrl);
    final reply = await _request(
      url: url,
      method: 'GET',
      headers: headers ?? const {},
      body: '',
      retries: retries,
    );
    return (
      html: WenkuParser.decode(reply.bytes),
      finalUrl: reply.finalUrl.isEmpty ? url : reply.finalUrl,
    );
  }

  /// 同 [postForm]，但把「最终地址」也带出来。
  Future<({String html, String finalUrl})> postPage(
    String pathOrUrl,
    Map<String, String> fields, {
    Map<String, String>? headers,
    int retries = 1,
  }) async {
    final url = _abs(pathOrUrl);
    final reply = await _request(
      url: url,
      method: 'POST',
      headers: {
        'Content-Type': 'application/x-www-form-urlencoded; charset=GBK',
        ...?headers,
      },
      body: gbkFormEncode(fields),
      retries: retries,
      fields: fields,
    );
    return (
      html: WenkuParser.decode(reply.bytes),
      finalUrl: reply.finalUrl.isEmpty ? url : reply.finalUrl,
    );
  }

  /// 抓**原始字节**（图片 / zip / 其它二进制）。
  ///
  /// 和 [fetchHtml] 走同一条通道（同一个 Cookie、同一套 Cloudflare 兜底），
  /// 只是不做 GBK 解码 —— 图片按文本解码会直接毁掉数据。
  ///
  /// 图床域名不一定和站点同源，`fetch` 跨域时会被 CORS 拦下；这时
  /// [_navigate] 兜底不适用（导航到一张图只有 DOM 可读，拿不回字节），
  /// 所以抛给上层，由调用方退回 Dio。
  Future<List<int>> fetchBytes(
    String pathOrUrl, {
    Map<String, String>? headers,
    int retries = 1,
  }) async {
    final url = _abs(pathOrUrl);
    final reply = await _request(
      url: url,
      method: 'GET',
      headers: headers ?? const {},
      body: '',
      retries: retries,
    );
    return reply.bytes;
  }

  String _abs(String pathOrUrl) => pathOrUrl.startsWith('http')
      ? pathOrUrl
      : '${_base}${pathOrUrl.startsWith('/') ? '' : '/'}$pathOrUrl';

  /// 所有抓取的唯一入口：注入 JS → 等通道回传 → 校验 HTTP 状态。
  Future<BridgeReply> _request({
    required String url,
    required String method,
    required Map<String, String> headers,
    required String body,
    required int retries,
    Map<String, String>? fields,
  }) async {
    Object? lastError;
    for (var attempt = 0; attempt <= retries; attempt++) {
      try {
        await _ensureOrigin();
        final ctrl = _ctrl!;
        final id = ++_seq;
        final completer = Completer<BridgeReply>();
        _pending[id] = completer;
        final args = jsonEncode({
          'id': id,
          'url': url,
          'method': method,
          'headers': headers,
          'body': body,
        });
        // arrayBuffer → base64：绝不调用 r.text()，否则 GBK 页面直接乱码。
        // Referer 属于浏览器禁止自定义的请求头，改用 fetch 的 referrer 选项。
        final js =
            '''
(function(){
  var a = $args;
  var h = Object.assign({}, a.headers);
  var init = { method: a.method, credentials: 'include', headers: h };
  if (h.Referer || h.referer) {
    init.referrer = h.Referer || h.referer;
    delete h.Referer; delete h.referer;
  }
  if (a.body) init.body = a.body;
  var reply = function(ok, data, status, url) {
    window.wbridge.postMessage(JSON.stringify({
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
        try {
          await ctrl.runJavaScript(js);
        } catch (e) {
          _pending.remove(id);
          throw WenkuException(WenkuErrorKind.network, '网页脚本注入失败：$e');
        }
        final reply = await completer.future.timeout(
          const Duration(seconds: 25),
          onTimeout: () {
            _pending.remove(id);
            throw WenkuException(WenkuErrorKind.timeout, '文库网页加载超时');
          },
        );
        if (reply.status == 403) {
          throw WenkuException(
            WenkuErrorKind.http,
            '站点拒绝了访问（403）。请先在「应用内网页登录」里过一次验证，再回来搜索。',
            detail: url,
          );
        }
        if (reply.status >= 400) {
          throw WenkuException(
            WenkuErrorKind.http,
            '站点返回错误（HTTP ${reply.status}）',
            detail: url,
          );
        }
        return reply;
      } on WenkuException catch (e) {
        lastError = e;
        if (attempt == retries) rethrow;
        await Future<void>.delayed(Duration(milliseconds: 400 * (attempt + 1)));
      } catch (e) {
        // Cloudflare 质询页的 CSP 是 default-src 'none'，在上面 fetch 必然
        // 报 `TypeError: Failed to fetch`。这时改用「浏览器自己导航 + 读 DOM」。
        if (_looksBlocked(e)) {
          return _navigate(url: url, method: method, fields: fields);
        }
        lastError = e;
        if (attempt == retries) {
          throw WenkuException(WenkuErrorKind.unknown, '网页抓取失败：$e');
        }
        await Future<void>.delayed(Duration(milliseconds: 400 * (attempt + 1)));
      }
    }
    throw _mapErr(lastError);
  }

  /// 是不是「浏览器层面被拦掉了」（CSP / CORS / 代理），值得换条路再试。
  static bool _looksBlocked(Object e) {
    final s = e.toString();
    return s.contains('Failed to fetch') ||
        s.contains('Load failed') ||
        s.contains('NetworkError') ||
        s.contains('网页抓取失败');
  }

  WenkuException _mapErr(Object? e) => e is WenkuException
      ? e
      : WenkuException(WenkuErrorKind.unknown, '网页抓取失败：$e');
}

/// 常驻的、对用户不可见的 1×1 透明 WebView，承载 [WenkuBridge] 的真实浏览器通道。
///
/// 必须始终挂在 widget 树上（即使不可见），否则 WebView 会被销毁、JS 通道失效。
class WenkuBridgeWidget extends StatefulWidget {
  const WenkuBridgeWidget({super.key});

  @override
  State<WenkuBridgeWidget> createState() => _WenkuBridgeWidgetState();
}

class _WenkuBridgeWidgetState extends State<WenkuBridgeWidget> {
  late final WebViewController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = WenkuBridge.instance.createController();
  }

  @override
  void dispose() {
    WenkuBridge.instance.disposeController();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 透明但不完全离屏：Opacity(0.01) 让平台 View 仍以 1×1 尺寸初始化并持续运行，
    // 同时彻底不可见、不挡交互。这样 JS 通道（fetch）始终可用。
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
