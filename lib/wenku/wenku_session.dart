/// 轻小说文库的登录会话：Dio + CookieJar，负责「带 Cookie 发请求」这一件事。
///
/// 本文件**不含任何页面解析**（那是 [WenkuParser] 的事），也不含业务编排
/// （那是 [WenkuRepository] 的事）。职责边界：
///   - 建连接池、配超时、配重试
///   - 表单登录（站点要求 GBK 编码的 form-urlencoded）
///   - Cookie 持久化到文件，App 重启后仍保持登录
///   - 会话有效性判定与过期清理
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:dio_cookie_manager/dio_cookie_manager.dart';

import '../core/atomic_io.dart';
import 'wenku_bridge.dart';
import 'wenku_exception.dart';
import 'wenku_gbk.dart';
import 'wenku_parser.dart';
import 'wenku_rules.dart';

/// 历史兼容：GBK 编码工具原先定义在本文件，现抽到 [wenku_gbk]，这里再导出，
/// 避免改到所有 import 它的测试与业务代码。
export 'wenku_gbk.dart' show gbkFormEncode;

class WenkuSession {
  WenkuSession({String? base}) : baseUrl = base ?? WenkuRules.defaultBase;

  /// 当前使用的镜像
  String baseUrl;

  late Dio _dio;
  late PersistCookieJar _jar;

  /// 站点地址持久化文件（与 Cookie 同目录）。
  /// 站点常换域名/镜像，用户手动切过的地址要跨重启保留，否则每次都退回错误线路。
  File? _baseFile;

  bool _inited = false;

  /// 最近一次请求耗时（毫秒），用于「体检」显示
  int lastLatencyMs = 0;

  bool get isInited => _inited;

  /// 登录 / 站点代次：登录、换号、登出、切换镜像后递增。
  ///
  /// 正文共享请求把它带进身份键，旧会话的在途请求不会和新会话混用。
  int _sessionEpoch = 0;
  int get sessionEpoch => _sessionEpoch;

  Future<void> init(String cookieDir) async {
    if (_inited) return;
    final dir = Directory(cookieDir);
    if (!await dir.exists()) await dir.create(recursive: true);

    _baseFile = File('${dir.path}/base.txt');
    try {
      if (await _baseFile!.exists()) {
        final saved = (await _baseFile!.readAsString()).trim();
        if (Uri.tryParse(saved)?.hasScheme == true &&
            saved.startsWith('http')) {
          baseUrl = saved;
        }
      }
    } catch (_) {}

    _jar = PersistCookieJar(
      ignoreExpires: false,
      storage: FileStorage(dir.path),
    );

    // 把站点地址提供给 WebView 桥接通道（绕过 Cloudflare 用），避免循环依赖
    WenkuBridge.instance.setBaseProvider(() => baseUrl);

    _dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 12),
        receiveTimeout: const Duration(seconds: 20),
        sendTimeout: const Duration(seconds: 20),
        followRedirects: true,
        maxRedirects: 5,
        responseType: ResponseType.bytes,
        headers: {
          'User-Agent': WenkuRules.userAgent,
          'Accept':
              'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
          'Accept-Language': 'zh-CN,zh;q=0.9',
        },
        // 站点把 http 302 到 http://www.wenku8.net/...，Android 默认禁止明文流量，
        // 会报 CLEARTEXT_NOT_PERMITTED。这里统一升级回 https。
        validateStatus: (s) => s != null && s < 500,
      ),
    );

    _dio.interceptors.add(CookieManager(_jar));

    // 协议升级：只对本站镜像的明文地址生效，保留原始 path/query
    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          final u = options.uri;
          if (u.scheme == 'http' && _isMirrorHost(u.host)) {
            options.path = u.replace(scheme: 'https').toString();
          }
          handler.next(options);
        },
      ),
    );

    _inited = true;
  }

  bool _isMirrorHost(String host) =>
      WenkuRules.mirrors.any((m) => Uri.parse(m).host == host);

  /// 切换镜像。已有 Cookie 仍保留（Cookie 按域存，切到镜像后需要重新登录一次）。
  /// 地址会写到 `base.txt`，App 重启后仍然生效。
  void setBase(String base) {
    final u = Uri.tryParse(base.trim());
    if (u == null || !u.hasScheme || !u.host.contains('.')) return;
    final next = base.trim().replaceAll(RegExp(r'/+$'), '');
    if (next == baseUrl) return;
    baseUrl = next;
    _sessionEpoch++;
    final f = _baseFile;
    if (f != null) {
      unawaited(() async {
        try {
          await atomicWriteString(f, baseUrl);
        } catch (_) {}
      }());
    }
  }

  /// 用户可填的候选线路（站点会换域名，默认之外也要能试）。
  static const knownBases = <String>[
    'https://www.wenku8.cc',
    'https://www.wenku8.net',
    'https://www.wenku8.com',
    'https://www.wenku8.cn',
  ];

  // ------------------------------------------------------------------ //
  // 请求
  // ------------------------------------------------------------------ //

  /// 抓一个页面，返回解码后的 HTML。
  ///
  /// 失败会抛 [WenkuException]，调用方不需要再判断状态码。
  ///
  /// 优先走 [WenkuBridge] 这个真实浏览器通道（文库现在在 Cloudflare 后面，
  /// Dio 这类非浏览器客户端过不了质询）；桥接不可用时退回 Dio。
  Future<String> fetchHtml(
    String pathOrUrl, {
    String? referer,
    int retries = 2,
  }) async {
    final bridge = WenkuBridge.instance;
    if (bridge.attached) {
      try {
        return await bridge.fetchHtml(
          pathOrUrl,
          headers: referer == null ? null : {'Referer': referer},
          retries: retries,
        );
      } on WenkuException {
        // 桥接报的错已带中文说明，直接抛出；其余交给下方 Dio 兜底
        rethrow;
      } catch (_) {
        // 桥接未就绪等非业务异常，退回 Dio
      }
    }

    final url = pathOrUrl.startsWith('http')
        ? pathOrUrl
        : '$baseUrl${pathOrUrl.startsWith('/') ? '' : '/'}$pathOrUrl';

    Object? lastError;
    for (var attempt = 0; attempt <= retries; attempt++) {
      final sw = Stopwatch()..start();
      try {
        final resp = await _dio.get<List<int>>(
          url,
          options: Options(
            headers: referer == null ? null : {'Referer': referer},
          ),
        );
        sw.stop();
        lastLatencyMs = sw.elapsedMilliseconds;

        final code = resp.statusCode ?? 0;
        if (code == 403) {
          throw WenkuException(
            WenkuErrorKind.http,
            '站点拒绝了访问（403）。通常是站点开启了防护或你的网络出口被限制。',
            detail: url,
          );
        }
        if (code >= 400) {
          throw WenkuException(
            WenkuErrorKind.http,
            '站点返回错误（HTTP $code）',
            detail: url,
          );
        }
        final bytes = resp.data ?? const <int>[];
        return WenkuParser.decode(bytes);
      } on DioException catch (e) {
        sw.stop();
        lastError = e;
        final mapped = _mapDioError(e, url);
        // 只对可重试的错误重试，4xx 立刻返回
        if (!mapped.isRetryable || attempt == retries) throw mapped;
        await Future<void>.delayed(Duration(milliseconds: 400 * (attempt + 1)));
      }
    }
    throw _mapDioError(lastError, url);
  }

  /// 以 GBK 表单 POST 一个页面
  Future<String> postForm(
    String pathOrUrl,
    Map<String, String> fields, {
    String? referer,
    int retries = 1,
  }) async {
    final bridge = WenkuBridge.instance;
    if (bridge.attached) {
      try {
        return await bridge.postForm(
          pathOrUrl,
          fields,
          headers: referer == null ? null : {'Referer': referer},
          retries: retries,
        );
      } on WenkuException {
        rethrow;
      } catch (_) {
        // 退回 Dio
      }
    }

    final url = pathOrUrl.startsWith('http')
        ? pathOrUrl
        : '$baseUrl${pathOrUrl.startsWith('/') ? '' : '/'}$pathOrUrl';

    Object? lastError;
    for (var attempt = 0; attempt <= retries; attempt++) {
      final sw = Stopwatch()..start();
      try {
        final resp = await _dio.post<List<int>>(
          url,
          data: gbkFormEncode(fields),
          options: Options(
            contentType: 'application/x-www-form-urlencoded; charset=GBK',
            headers: {
              if (referer != null) 'Referer': referer,
              'Origin': baseUrl,
            },
          ),
        );
        sw.stop();
        lastLatencyMs = sw.elapsedMilliseconds;
        final bytes = resp.data ?? const <int>[];
        return WenkuParser.decode(bytes);
      } on DioException catch (e) {
        sw.stop();
        lastError = e;
        final mapped = _mapDioError(e, url);
        if (!mapped.isRetryable || attempt == retries) throw mapped;
        await Future<void>.delayed(Duration(milliseconds: 400 * (attempt + 1)));
      }
    }
    throw _mapDioError(lastError, url);
  }

  /// 同 [fetchHtml]，但把「最终地址」一并带出来。
  ///
  /// 需要它的唯一场景是**搜索精确命中**：站点会把 `so.php` 302 到
  /// `/book/{id}.htm`。只解码 HTML 无法区分「这是详情页还是结果列表」，
  /// 而从 HTML 里正则捞 id 又可能捞到侧边栏推荐位的别的书——那正是
  /// 「搜到 A 点进去变成 B」的根源。最终地址是浏览器给的，不会撒谎。
  Future<({String html, String finalUrl})> fetchPage(
    String pathOrUrl, {
    String? referer,
    int retries = 2,
  }) async {
    final bridge = WenkuBridge.instance;
    if (bridge.attached) {
      try {
        return await bridge.fetchPage(
          pathOrUrl,
          headers: referer == null ? null : {'Referer': referer},
          retries: retries,
        );
      } on WenkuException {
        rethrow;
      } catch (_) {
        // 退回 Dio
      }
    }
    final url = pathOrUrl.startsWith('http')
        ? pathOrUrl
        : '$baseUrl${pathOrUrl.startsWith('/') ? '' : '/'}$pathOrUrl';
    final html = await fetchHtml(pathOrUrl, referer: referer, retries: retries);
    return (html: html, finalUrl: url);
  }

  /// 同 [postForm]，但把「最终地址」一并带出来（搜索 302 判定用）。
  Future<({String html, String finalUrl})> postPage(
    String pathOrUrl,
    Map<String, String> fields, {
    String? referer,
    int retries = 1,
  }) async {
    final bridge = WenkuBridge.instance;
    if (bridge.attached) {
      try {
        return await bridge.postPage(
          pathOrUrl,
          fields,
          headers: referer == null ? null : {'Referer': referer},
          retries: retries,
        );
      } on WenkuException {
        rethrow;
      } catch (_) {
        // 退回 Dio
      }
    }
    final url = pathOrUrl.startsWith('http')
        ? pathOrUrl
        : '$baseUrl${pathOrUrl.startsWith('/') ? '' : '/'}$pathOrUrl';
    final html = await postForm(
      pathOrUrl,
      fields,
      referer: referer,
      retries: retries,
    );
    return (html: html, finalUrl: url);
  }

  WenkuException _mapDioError(Object? e, String url) {
    if (e is WenkuException) return e;
    if (e is! DioException) {
      return WenkuException(WenkuErrorKind.unknown, '请求失败：$e', detail: url);
    }
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.transformTimeout:
        return WenkuException(
          WenkuErrorKind.timeout,
          '连接超时。轻小说文库的服务器在国外，部分网络环境下直连会被阻断；'
          '可以换个网络（比如手机流量）或挂代理再试。',
          detail: url,
        );
      case DioExceptionType.connectionError:
        return WenkuException(
          WenkuErrorKind.network,
          '连不上文库服务器。常见原因：当前网络无法访问该站点（DNS 污染、'
          '运营商拦截），或站点临时维护。',
          detail: '$url\n${e.message}',
        );
      case DioExceptionType.badCertificate:
        return WenkuException(
          WenkuErrorKind.network,
          '证书校验失败。如果是公共 Wi-Fi 的强制门户，请先完成网页认证。',
          detail: url,
        );
      case DioExceptionType.cancel:
        return WenkuException(WenkuErrorKind.unknown, '请求已取消', detail: url);
      case DioExceptionType.badResponse:
        final code = e.response?.statusCode ?? 0;
        if (code == 403) {
          return WenkuException(
            WenkuErrorKind.http,
            '站点拒绝了访问（403）。可能是站点防护拦截，或需要在浏览器里先过一次验证。',
            detail: url,
          );
        }
        return WenkuException(
          WenkuErrorKind.http,
          '站点返回错误（HTTP $code）',
          detail: url,
        );
      case DioExceptionType.unknown:
        final msg = e.message ?? '';
        if (msg.contains('CLEARTEXT')) {
          return WenkuException(
            WenkuErrorKind.network,
            '站点要求明文 http 跳转，已被系统拦截。请把站点地址改成 https 开头。',
            detail: url,
          );
        }
        return WenkuException(WenkuErrorKind.network, '网络异常：$msg', detail: url);
    }
  }

  // ------------------------------------------------------------------ //
  // 登录 / 登出
  // ------------------------------------------------------------------ //

  /// 站点下发的会话 Cookie 名（`jieqiUserInfo` / `jieqiUserInfo2` 等）
  bool get hasSession => _hasSessionCookieSync || _sessionFlag;

  bool _sessionFlag = false;

  /// CookieJar 是异步的，缓存一个标记避免每次判断都 await
  bool _hasSessionCookieSync = false;

  /// 主动探测当前 Cookie 里是否还有会话
  Future<bool> checkLoggedIn() async {
    try {
      final cookies = await _jar.loadForRequest(Uri.parse(baseUrl));
      _hasSessionCookieSync = cookies.any(
        (c) =>
            c.name.startsWith(WenkuRules.sessionCookieKey) &&
            c.value.trim().isNotEmpty,
      );
      _sessionFlag = _hasSessionCookieSync;
      return _hasSessionCookieSync;
    } catch (_) {
      return false;
    }
  }

  /// 向站点问一次真心话：登录态到底还在不在。
  ///
  /// 站点对**游客也会下发** `jieqiUserInfo` 系列的 Cookie，只看 Cookie 名字就会
  /// 把游客判成「已登录」。那样界面显示已登录、搜索却被站点 302 到登录页，
  /// 用户看到的不是「请重新登录」，而是「搜出来的书不对」。
  /// 所以这里直接请求必须登录的书架页，被导向 `login.php` 就是没登录。
  Future<bool> verifyLoggedIn() async {
    if (!await checkLoggedIn()) return false;
    try {
      final page = await fetchPage(WenkuRules.shelfPage(baseUrl), retries: 0);
      if (page.finalUrl.contains('login.php')) {
        _sessionFlag = false;
        _hasSessionCookieSync = false;
        _sessionEpoch++;
        return false;
      }
      return true;
    } catch (_) {
      // 网络问题无法判定时退回 Cookie 判据：宁可显示已登录，也不误报掉线
      return _sessionFlag;
    }
  }

  /// 把「应用内网页登录/注册」拿到的 Cookie 同步进 Dio 的 CookieJar。
  ///
  /// 网页表单由站点自己的 JS / 验证码 / 编码规则处理，App 不需要猜字段，
  /// 只要把浏览器里生成的会话 Cookie 搬过来，之后书架、搜索、缓存下载
  /// 就都走同一份会话。这也正是第三方客户端能注册登录的原因。
  ///
  /// [raw] 形如 `jieqiUserInfo=xxx; jieqiVisitId=yyy`，也可只给一段。
  /// 返回成功写入的 Cookie 条数；写完后会立即刷新登录状态。
  Future<int> importCookieHeader(String raw, {String? forBase}) async {
    final base = forBase ?? baseUrl;
    final host = Uri.parse(base).host;
    final list = <Cookie>[];
    final seen = <String>{};
    for (final part in raw.split(';')) {
      final i = part.indexOf('=');
      if (i <= 0) continue;
      final name = part.substring(0, i).trim();
      final value = part.substring(i + 1).trim();
      if (name.isEmpty || value.isEmpty || !seen.add(name)) continue;
      list.add(
        Cookie(name, value)
          ..domain = host
          ..path = '/'
          ..httpOnly = true
          ..secure = base.startsWith('https'),
      );
    }
    if (list.isEmpty) return 0;
    await _jar.saveFromResponse(Uri.parse(base), list);
    await checkLoggedIn();
    _sessionEpoch++;
    return list.length;
  }

  /// 判断一段 Cookie 文本里是否已经包含站点会话 Cookie。
  bool hasSessionCookieIn(String raw) => raw.split(';').any((p) {
    final name = p.split('=').first.trim();
    return name.startsWith(WenkuRules.sessionCookieKey) &&
        p.contains('=') &&
        p.split('=').skip(1).join('=').trim().isNotEmpty;
  });

  /// 表单登录
  ///
  /// 站点的成功标志不是 HTTP 状态码（登录失败也返回 200），
  /// 而是响应里是否下发了 `jieqiUserInfo` Cookie。
  Future<void> login(String username, String password) async {
    final fields = <String, String>{
      'username': username,
      'password': password,
      ...WenkuRules.loginFields,
    };
    final jump = Uri.encodeQueryComponent(WenkuRules.home(baseUrl));
    final url = '${WenkuRules.loginPage(baseUrl)}&jumpurl=$jump';

    await postForm(url, fields, referer: WenkuRules.home(baseUrl));

    if (!await checkLoggedIn()) {
      // 站点登录失败会跳回登录页并带错误提示；这里再抓一次确认，给出更准确的文案
      String? hint;
      try {
        final page = await fetchHtml('/login.php', retries: 0);
        if (page.contains('密码错误') || page.contains('用户名或密码')) {
          hint = '用户名或密码不正确';
        } else if (page.contains('验证码')) {
          hint = '站点要求输入验证码，请在浏览器里登录一次后重试';
        }
      } catch (_) {}
      throw WenkuException(
        WenkuErrorKind.loginFailed,
        hint ?? '登录失败。请确认账号密码正确；如果站点开启了验证码，需要先在浏览器登录一次。',
      );
    }
    await checkLoggedIn();
    _sessionEpoch++;
  }

  /// 清除全部 Cookie（登出）
  Future<void> logout() async {
    try {
      await _jar.deleteAll();
    } catch (_) {}
    _sessionFlag = false;
    _hasSessionCookieSync = false;
    _sessionEpoch++;
  }

  /// 导出 Cookie 文本（排错用，不含密码）
  Future<String> dumpCookies() async {
    try {
      final list = await _jar.loadForRequest(Uri.parse(baseUrl));
      return list.map((c) => '${c.name}=${c.value}').join('; ');
    } catch (_) {
      return '';
    }
  }

  /// 站点根地址（用于 Referer）
  String get referer => '$baseUrl/';

  /// 图片请求要带的 Referer。实测站点对图片 Referer 不敏感，但带上更稳。
  String get imageReferer => '$baseUrl/';

  /// 把相对路径补成绝对地址（配合阅读页加载插图）
  String absolute(String pathOrUrl) {
    if (pathOrUrl.startsWith('http')) return pathOrUrl;
    if (pathOrUrl.startsWith('//')) return 'https:$pathOrUrl';
    if (pathOrUrl.startsWith('/')) return '$baseUrl$pathOrUrl';
    return '$baseUrl/$pathOrUrl';
  }

  /// 给调试用的 base64（避免日志里出现中文乱码）
  static String preview(String html, [int max = 120]) {
    final one = html.replaceAll(RegExp(r'\s+'), ' ');
    return one.length <= max ? one : '${one.substring(0, max)}…';
  }

  /// 取**原始字节**（图片等二进制）。不做编码解码，不做 HTML 校验。
  ///
  /// 先走 WebView 通道：文库在 Cloudflare 后面，Dio 直连图片大概率拿到
  /// 403 挑战页或一坨 HTML。桥接不可用 / 跨域取不回字节时退回 Dio。
  /// 两边都失败返回空列表 —— 单张插图失败不该让整章打不开。
  Future<List<int>> rawGet(String url) async {
    final target = url.startsWith('http') ? url : absolute(url);
    final bridge = WenkuBridge.instance;
    if (bridge.attached) {
      try {
        final bytes = await bridge.fetchBytes(
          target,
          headers: {'Referer': imageReferer},
        );
        if (bytes.isNotEmpty) return bytes;
      } catch (_) {
        // 跨域 / 通道异常：交给下面的 Dio
      }
    }
    try {
      final resp = await _dio.get<List<int>>(
        target,
        options: Options(headers: {'Referer': imageReferer}),
      );
      final bytes = resp.data ?? const <int>[];
      return bytes;
    } catch (_) {
      return const <int>[];
    }
  }

  static Map<String, String> jsonHeaders() => {
    'Accept': 'application/json',
    'Content-Type': 'application/json; charset=utf-8',
  };

  static String encodeJson(Object o) => jsonEncode(o);
}
