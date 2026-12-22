/// 人人书库（com.renren.shuku v1.0.29）私有 REST 接口。
///
/// 【为什么不是普通书源】
/// 它不是网页站：所有请求走 `https://v1.renrenapi.com`，每个请求必须带
/// `X-Did / X-Dev-Token / X-Ts / X-Nonce / X-Sign` 五个头，其中
/// `X-Sign = HMAC-SHA256(payload, 42 字节硬编码密钥)`，
/// `payload = req|METHOD|encodedPath|ts|nonce|did|devToken`。
/// 少一个头就是 403「设备未授权」，所以塞不进 Legado 的 CSS/JSON 规则模板，
/// 只能像番茄 / 七猫 / 刺猬猫那样用原生客户端接管四条链路。
///
/// 【设备身份必须持久化】
/// 实测同一个 did 再注册一次，服务端会立刻让**旧** devToken 失效 ——
/// 所以 did 与 devToken 一起落在 `files/renren_device.json`，启动时读回来。
/// 真遇到 403（换机恢复备份、服务端清号）自动重注册并重试一次。
///
/// 【协议要点】
///   · 响应统一 `{code,msg,data}`，业务错误也是 HTTP 200 + body.code，
///     所以只判 HTTP 码会把「书籍不存在」当成成功。
///   · 搜索关键词至少 2 个字，单字回 0 条。
///   · 目录一页固定 500 章，`chapter_id` 会断档（删过章），不能 id+1 推下一章。
///   · 正文换行是 `\r\r\n`，行尾常带盗版站水印。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../core/atomic_io.dart';
import 'chapter_error.dart';
import 'models.dart';
import 'split_content_native.dart';

/// 服务端根地址（BuildConfig.API_BASE）
final RegExp _kBookIdRe = RegExp(r'/v1/book/(\d+)');
final RegExp _kChapterIdRe = RegExp(r'/chapter/(\d+)');

const String kRenrenBase = 'https://v1.renrenapi.com';

/// 主域名 DNS 解析失败时的直连兜底 IP（原版 OkHttp 自定义 Dns）：
/// 降级成 http，host 换成该 IP，并补 `Host: v1.renrenapi.com` 头。
const String kRenrenFallbackIp = '142.0.143.134';

/// 书源表里显示的地址：与 [kRenrenBase] 一致，`goSite` 再用 'renren' 分派。
const String kRenrenBookSourceUrl = kRenrenBase;

/// X-Ver 头（原版 BuildConfig.VERSION_NAME）
const String kRenrenVersion = '1.0.29';

/// 原版 OkHttp 拦截器强设的 UA
const String kRenrenUserAgent = 'RrskApp/1.0 (Android)';

/// 服务端校验的 APK 证书 SHA-256（小写 hex）。
/// **必须沿用原版值**：换一个就 403「设备未授权」。
const String kRenrenApkFp =
    '32a349d45886ce0f660acbcc637b8a6a1cc72b669e5eb0848b932f9b3fb99f82';

/// 42 字节 HMAC 密钥（libsec.so .rodata 三段拼接）
final List<int> _kRenrenKey = utf8.encode(
  'Rrsk@2026#vK9mQ2'
  'xL7wT4nZ8pJ5cH3b'
  'F6dG1sY0aE',
);

const Duration _kTimeout = Duration(seconds: 25);

/// 两次请求之间的最小间隔。服务端没有限速头，但并发轰会被判风控，
/// 串行 + 300ms 实测足够稳（一本 1000 章的书 = 目录 2 次 + 正文 1000 次）。
const Duration _kMinGap = Duration(milliseconds: 300);

// ---------------------------------------------------------------------------
// 异常
// ---------------------------------------------------------------------------

class RenrenException implements Exception {
  const RenrenException(this.code, this.message);

  final int code;
  final String message;

  @override
  String toString() => 'RenrenException($code): $message';
}

/// 403「设备未授权」/「请求过期」：清掉 devToken 重新注册后重试一次即可。
class RenrenDeviceException extends RenrenException {
  const RenrenDeviceException(super.code, super.message);
}

/// 403「限制访问」：设备或 IP 被封，重注册也没用。
class RenrenBlockedException extends RenrenException {
  const RenrenBlockedException(super.code, super.message);
}

/// 401：需要登录态（阅读链路本身不需要，只有书架/评论等账号功能会碰到）。
class RenrenAuthException extends RenrenException {
  const RenrenAuthException(super.code, super.message);
}

// ---------------------------------------------------------------------------
// 客户端
// ---------------------------------------------------------------------------

class RenrenApi {
  RenrenApi._();

  static final RenrenApi instance = RenrenApi._();

  http.Client _client = http.Client();
  File? _file;

  String _did = '';
  String _token = '';
  // 账号登录态（X-Token）：发书评 / 求书 / 点赞这类写操作才需要。
  // 阅读链路（搜索/目录/正文）不依赖它，没登录也能正常看书。
  String _session = '';
  String _uid = '';
  String _nickname = '';

  /// 请求串行队列的队尾。人人书库不是并发安全的：同一 did 同时发两个
  /// 首次请求会各注册一次，后注册的那个把前一个的 token 顶掉。
  Future<void> _queue = Future<void>.value();
  DateTime _lastCall = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

  static final Random _rng = Random.secure();

  String get did => _did;

  bool get hasDevice => _did.isNotEmpty && _token.isNotEmpty;

  /// 账号登录态。空串 = 未登录。
  String get sessionToken => _session;
  bool get loggedIn => _session.isNotEmpty;
  String get uid => _uid;
  String get nickname => _nickname;

  /// 启动时调用一次：读回 did / devToken。读不到就走「首次使用自动注册」。
  Future<void> init(Directory dir) async {
    _file = File('${dir.path}/renren_device.json');
    try {
      if (!await _file!.exists()) return;
      final j = jsonDecode(await _file!.readAsString());
      if (j is! Map) return;
      _did = '${j['did'] ?? ''}'.trim();
      _token = '${j['token'] ?? ''}'.trim();
      _session = '${j['session'] ?? ''}'.trim();
      _uid = '${j['uid'] ?? ''}'.trim();
      _nickname = '${j['nickname'] ?? ''}'.trim();
    } catch (_) {
      // 文件坏了就当没注册过，不要因为一个 JSON 打不开就起不来
    }
  }

  /// 仅供测试注入假 client（不联网跑签名/解析用例）。
  void debugUseClient(http.Client client) => _client = client;

  Future<void> _save() async {
    final f = _file;
    if (f == null) return;
    try {
      await atomicWriteString(
        f,
        jsonEncode(<String, dynamic>{
          'did': _did,
          'token': _token,
          'session': _session,
          'uid': _uid,
          'nickname': _nickname,
        }),
      );
    } catch (_) {}
  }

  /// 书源表里的那一条。规则字段只是给「书源」页展示用，真正的抓取
  /// 由 [GoSiteAdapters] 按 `goSite == 'renren'` 分派到这里。
  BookSource bookSource() => BookSource(
    name: '人人书库',
    url: kRenrenBookSourceUrl,
    group: '内置',
    comment: '私有 REST 接口（设备签名网关）；搜索/目录/正文均可用，不需要登录',
    enabled: true,
    goSite: 'renren',
    searchUrl: '$kRenrenBase/v1/search?q={{key}}&page=1&type=all',
    ruleSearch: const <String, String>{
      'bookList': r'$.data.list',
      'name': 'title',
      'bookUrl': 'book_id',
      'author': 'author',
      'coverUrl': 'cover',
      'intro': 'intro',
      'lastChapter': 'last_chapter',
    },
    ruleBookInfo: const <String, String>{
      'name': 'title',
      'author': 'author',
      'coverUrl': 'cover',
      'intro': 'intro',
      'wordCount': 'word_count_text',
    },
    ruleToc: const <String, String>{
      'chapterList': r'$.data.list',
      'chapterName': 'title',
      'chapterUrl': 'chapter_id',
    },
    ruleContent: const <String, String>{'content': r'$.data.content'},
  );

  // -------------------------------------------------------------------------
  // 签名 / 请求
  // -------------------------------------------------------------------------

  static String randomHex(int byteCount) => List<int>.generate(
    byteCount,
    (_) => _rng.nextInt(256),
  ).map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  static String hmacHex(String payload) =>
      Hmac(sha256, _kRenrenKey).convert(utf8.encode(payload)).toString();

  static int _nowSec() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

  /// 与 `java.net.URLEncoder.encode(s, "UTF-8")` 逐字节一致：
  /// 保留 `a-zA-Z0-9 - _ . *`，空格 → `+`，其余按 UTF-8 字节输出 `%XX`（大写）。
  /// 原版 Api.java 就用它拼 query，换成 `Uri.encodeQueryComponent` 会把空格
  /// 编成 `%20`，签名里的 encodedPath 虽不含 query，但服务端对参数编码敏感。
  static String javaUrlEncode(String value) {
    final out = StringBuffer();
    for (final c in utf8.encode(value)) {
      final isAlphaNum =
          (c >= 0x30 && c <= 0x39) ||
          (c >= 0x41 && c <= 0x5A) ||
          (c >= 0x61 && c <= 0x7A);
      final isSafe = c == 0x2D || c == 0x5F || c == 0x2E || c == 0x2A;
      if (isAlphaNum || isSafe) {
        out.writeCharCode(c);
      } else if (c == 0x20) {
        out.write('+');
      } else {
        out.write('%');
        out.write(c.toRadixString(16).toUpperCase().padLeft(2, '0'));
      }
    }
    return out.toString();
  }

  /// 与原版 `HttpUrl.encodedPath()` 等价：按 `/` 分段做 percent-encoding。
  /// 签名用的是编码后的路径，所以请求与签名必须都走这个函数。
  static String encodedPath(String path) =>
      path.split('/').map(Uri.encodeComponent).join('/');

  /// 拼 query（value 编码、key 不编码）。
  static String buildUrl(
    String base,
    String path, [
    Map<String, Object?>? query,
  ]) {
    final sb = StringBuffer(base)..write(encodedPath(path));
    if (query != null && query.isNotEmpty) {
      final parts = <String>[];
      query.forEach((key, value) {
        parts.add('$key=${javaUrlEncode(value == null ? '' : '$value')}');
      });
      sb
        ..write('?')
        ..write(parts.join('&'));
    }
    return sb.toString();
  }

  Map<String, String> _signedHeaders(String method, String path) {
    final ts = _nowSec().toString();
    final nonce = randomHex(16);
    final payload =
        'req|$method|${encodedPath(path)}|$ts|$nonce|$_did|$_token';
    return {
      'User-Agent': kRenrenUserAgent,
      'X-Ver': kRenrenVersion,
      'X-Did': _did,
      'X-Dev-Token': _token,
      'X-Ts': ts,
      'X-Nonce': nonce,
      'X-Sign': hmacHex(payload),
      if (_session.isNotEmpty) 'X-Token': _session,
    };
  }

  /// 解析响应。非 2xx 也读 body 里的 code/msg —— 业务错误全是 200 + code。
  Map<String, dynamic> _decode(http.Response resp) {
    Map<String, dynamic>? json;
    try {
      final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
      if (decoded is Map<String, dynamic>) json = decoded;
    } catch (_) {}
    if (json == null) {
      throw RenrenException(-1, '服务响应异常（HTTP ${resp.statusCode}）');
    }
    final code = (json['code'] as num?)?.toInt() ?? -1;
    final msg = (json['msg'] as String?) ?? '';
    if (code == 0) return json;
    final text = msg.isEmpty ? '错误 $code' : msg;
    if (code == 401) throw RenrenAuthException(code, text);
    if (code == 403) {
      if (msg.contains('限制访问')) throw RenrenBlockedException(code, text);
      if (msg.contains('设备未授权') || msg.contains('请求过期')) {
        throw RenrenDeviceException(code, text);
      }
    }
    throw RenrenException(code, text);
  }

  /// 串行 + 最小间隔。所有出网请求都必须从这里过。
  Future<T> _serial<T>(Future<T> Function() body) {
    final prev = _queue;
    final done = Completer<void>();
    _queue = done.future;
    return prev.then((_) async {
      try {
        final gap = DateTime.now().difference(_lastCall);
        if (gap < _kMinGap) await Future<void>.delayed(_kMinGap - gap);
        return await body();
      } finally {
        _lastCall = DateTime.now();
        done.complete();
      }
    });
  }

  /// 发一个原始请求。DNS 解析失败时按原版策略换 IP 直连。
  Future<http.Response> _send(
    String method,
    String path, {
    Map<String, Object?>? query,
    Object? body,
    Map<String, String>? headers,
  }) async {
    Future<http.Response> once(String base, {bool direct = false}) async {
      final req = http.Request(method, Uri.parse(buildUrl(base, path, query)));
      if (headers != null) req.headers.addAll(headers);
      if (direct) req.headers['Host'] = Uri.parse(kRenrenBase).host;
      if (body != null) {
        req.headers['Content-Type'] = 'application/json; charset=utf-8';
        req.body = jsonEncode(body);
      }
      final streamed = await _client.send(req).timeout(_kTimeout);
      // 只给 send 加超时不够：服务端发完响应头后若卡住响应体，
      // fromStream 会无限挂起，而 _serial 队列也会被这一条死死占住。
      return await http.Response.fromStream(streamed).timeout(_kTimeout);
    }

    try {
      return await once(kRenrenBase);
    } on SocketException {
      return once('http://$kRenrenFallbackIp', direct: true);
    } on http.ClientException catch (e) {
      // package:http 把 DNS 失败也包成 ClientException（Failed host lookup）
      if (!e.message.toLowerCase().contains('host lookup')) rethrow;
      return once('http://$kRenrenFallbackIp', direct: true);
    }
  }

  Future<void> _ensureDeviceLocked() async {
    if (_did.isEmpty) {
      _did = randomHex(16);
      await _save();
    }
    if (_token.isEmpty) await _registerLocked();
  }

  /// `POST /v1/device/register`，body = `{did,apkfp,ts,nonce,sig}`，
  /// `sig = hmac("reg|did|apkfp|ts|nonce")`；返回 `data.token`。
  /// 这一条**不带** X-* 签名头，签名放在 body 里。
  Future<void> _registerLocked() async {
    final ts = _nowSec().toString();
    final nonce = randomHex(16);
    final sig = hmacHex('reg|$_did|$kRenrenApkFp|$ts|$nonce');
    final resp = await _send(
      'POST',
      '/v1/device/register',
      body: {
        'did': _did,
        'apkfp': kRenrenApkFp,
        'ts': ts,
        'nonce': nonce,
        'sig': sig,
      },
      headers: {'User-Agent': kRenrenUserAgent},
    );
    final json = _decode(resp);
    final data = json['data'];
    final token = data is Map ? '${data['token'] ?? ''}'.trim() : '';
    if (token.isEmpty) {
      throw const RenrenDeviceException(-1, '设备注册没有返回令牌');
    }
    _token = token;
    await _save();
  }

  /// 签名请求 + 设备自愈。返回整个 `{code,msg,data}`。
  Future<Map<String, dynamic>> _call(
    String method,
    String path, {
    Map<String, Object?>? query,
    Object? body,
  }) => _serial(() async {
    await _ensureDeviceLocked();
    Future<Map<String, dynamic>> fire() => _send(
      method,
      path,
      query: query,
      body: body,
      headers: _signedHeaders(method, path),
    ).then(_decode);

    try {
      return await fire();
    } on RenrenDeviceException {
      // 同 did 重新注册会让旧 token 失效，注册后必须换新手签重发
      await _registerLocked();
      return fire();
    }
  });

  Future<Map<String, dynamic>> _get(
    String path, [
    Map<String, Object?>? query,
  ]) => _call('GET', path, query: query);

  /// 调试用：按签名规则直接请求任意路径，返回整个 `{code,msg,data}`。
  /// 只给 `tool/probe_*.dart` 用，业务代码走上面的具名方法。
  Future<Map<String, dynamic>> raw(
    String path, {
    Map<String, Object?>? query,
  }) => _get(path, query);

  // -------------------------------------------------------------------------
  // 账号登录态与写操作（书评 / 评分 / 求书）
  // -------------------------------------------------------------------------

  void _applyAuth(Object? data) {
    if (data is! Map) return;
    final tk = '${data['token'] ?? ''}'.trim();
    if (tk.isEmpty) return;
    _session = tk;
    _uid = '${data['uid'] ?? ''}'.trim();
    _nickname = '${data['nickname'] ?? data['uname'] ?? ''}'.trim();
  }

  /// POST /v1/auth/login {uname, pass} → data={uid,uname,nickname,token}。
  Future<Map<String, dynamic>> authLogin(String uname, String pass) async {
    final j = await _call(
      'POST',
      '/v1/auth/login',
      body: <String, Object?>{'uname': uname.trim(), 'pass': pass},
    );
    _applyAuth(j['data']);
    await _save();
    return j;
  }

  /// POST /v1/auth/register {uname, pass} → AuthData；uname 按手机号校验。
  Future<Map<String, dynamic>> authRegister(String uname, String pass) async {
    final j = await _call(
      'POST',
      '/v1/auth/register',
      body: <String, Object?>{'uname': uname.trim(), 'pass': pass},
    );
    _applyAuth(j['data']);
    await _save();
    return j;
  }

  Future<void> authLogout() async {
    if (_session.isEmpty) return;
    try {
      await _call('POST', '/v1/auth/logout', body: const <String, Object?>{});
    } catch (_) {
      // 服务端失败也清本地，避免卡在登不出去。
    }
    _session = '';
    _uid = '';
    _nickname = '';
    await _save();
  }

  Future<Map<String, dynamic>> postComment(
    int bookId,
    String content, {
    int replyId = 0,
  }) => _call(
    'POST',
    '/v1/comments',
    body: <String, Object?>{
      'bookid': bookId,
      'content': content,
      'replyid': replyId,
    },
  );

  Future<Map<String, dynamic>> rateBook(int bookId, int score) => _call(
    'POST',
    '/v1/rating',
    body: <String, Object?>{'bookid': bookId, 'score': score},
  );

  Future<Map<String, dynamic>> likeComment(int reviewId, bool like) => _call(
    'POST',
    '/v1/commentlike',
    body: <String, Object?>{
      'review_id': reviewId,
      'action': like ? 'like' : 'unlike',
    },
  );

  Future<Map<String, dynamic>> requestAdd({
    required String bookName,
    String author = '',
    String content = '',
    List<String> images = const <String>[],
  }) => _call(
    'POST',
    '/v1/request/add',
    body: <String, Object?>{
      'book_name': bookName,
      'author': author,
      'content': content,
      'images': images.join(','),
    },
  );

  Future<Map<String, dynamic>> requestLike(int id) =>
      _call('POST', '/v1/request/like', body: <String, Object?>{'id': id});

  Future<Map<String, dynamic>> requestReply(int id, String content) => _call(
    'POST',
    '/v1/request/reply',
    body: <String, Object?>{'id': id, 'content': content},
  );

  Future<Map<String, dynamic>> requestMine({int page = 1}) =>
      _get('/v1/request/mine', <String, Object?>{'page': page});


  // -------------------------------------------------------------------------
  // 发现 / 书城（公开接口，不需要登录）
  // -------------------------------------------------------------------------
  //
  // 这四个频道原来是网页爬来的，人人书库直接给结构化 JSON：
  //   /v1/home        首页四区块（每日更新 / 好评 / 完结 / 猜你喜欢）
  //   /v1/categories  34 个分类（channel 1 男频 / 2 女频）
  //   /v1/books       按分类+排序翻页（书库 total 34.8 万）
  //   /v1/rank        日 / 周 / 月 / 总 / 推荐 五张榜
  //   /v1/tagbooks    按标签翻页（hot / new / words / full）
  //   /v1/homemore    首页区块的「更多」分页
  // 注意：所有接口都是 HTTP 200 + body.code，业务错误照样走 _decode 抛。

  /// `GET /v1/home?channel` → data 里四个书列表，键名固定。
  Future<Map<String, List<Map<String, dynamic>>>> home({
    int channel = 0,
  }) async {
    final j = await _get('/v1/home', {'channel': channel});
    final data = j['data'];
    final out = <String, List<Map<String, dynamic>>>{};
    if (data is Map) {
      for (final key in const ['daily', 'moregood', 'finish', 'guess']) {
        out[key] = _listOf(data[key], '');
      }
    }
    return out;
  }

  /// `GET /v1/categories` → `data.list`，34 条，含 count / channel。
  Future<List<Map<String, dynamic>>> categories() async {
    final j = await _get('/v1/categories');
    return _listOf(j['data'], 'list');
  }

  /// `GET /v1/books?sortid&channel&order&status&page`
  /// order: day 人气 / rating 评分 / collect 收藏 / new 最新 / finished 完结；
  /// status: 0 全部 / 1 只看完结。
  Future<RenrenPage> books({
    int sortid = 1,
    int channel = 0,
    String order = 'day',
    int status = 0,
    int page = 1,
  }) => _page('/v1/books', {
    'sortid': sortid,
    'channel': channel,
    'order': order,
    'status': status,
    'page': page,
  });

  /// `GET /v1/rank?type&sortid&page`
  /// type: day 日榜 / week 周榜 / month 月榜 / all 总榜 / vote 推荐榜。
  Future<RenrenPage> rank({
    String type = 'week',
    int sortid = 1,
    int page = 1,
  }) => _page('/v1/rank', {'type': type, 'sortid': sortid, 'page': page});

  /// `GET /v1/tagbooks?tag&sort&page`
  /// sort: hot 热门 / new 最新 / words 字数 / full 完本。
  Future<RenrenPage> tagBooks(
    String tag, {
    String sort = 'hot',
    int page = 1,
  }) => _page('/v1/tagbooks', {'tag': tag, 'sort': sort, 'page': page});

  /// `GET /v1/homemore?block&channel&page`
  /// block 与 home 的四个键同名：daily / moregood / finish / guess。
  Future<RenrenPage> homeMore({
    String block = 'finish',
    int channel = 0,
    int page = 1,
  }) => _page('/v1/homemore', {
    'block': block,
    'channel': channel,
    'page': page,
  });

  /// `GET /v1/guess?channel&page` → 猜你喜欢分页。
  Future<RenrenPage> guess({int channel = 0, int page = 1}) =>
      _page('/v1/guess', {'channel': channel, 'page': page});

  /// `GET /v1/rating?bookid` → `{avg_score, count, user_score}`（满分 10）。
  Future<Map<String, dynamic>> rating(int bookId) async {
    final j = await _get('/v1/rating', {'bookid': bookId});
    final data = j['data'];
    return data is Map<String, dynamic> ? data : <String, dynamic>{};
  }

  /// `GET /v1/comments?bookid&page` → `{list,total,page,size}`。
  Future<RenrenPage> comments(int bookId, {int page = 1}) =>
      _page('/v1/comments', {'bookid': bookId, 'page': page});

  Future<RenrenPage> _page(String path, Map<String, Object?> query) async {
    final j = await _get(path, query);
    return RenrenPage.from(j['data']);
  }

  // -------------------------------------------------------------------------
  // 阅读链路用到的四个接口
  // -------------------------------------------------------------------------

  /// `GET /v1/search?q&page&type`；返回 `data.list`。
  /// q 至少 2 个字：单字等于空结果，别当成源坏了。
  Future<List<Map<String, dynamic>>> search(
    String keyword, {
    int page = 1,
    String type = 'all',
  }) async {
    final j = await _get('/v1/search', {
      'q': keyword,
      'page': page,
      'type': type,
    });
    return _listOf(j['data'], 'list');
  }

  /// `GET /v1/book/{id}` → 单个书对象。
  Future<Map<String, dynamic>> bookDetail(int bookId) async {
    final j = await _get('/v1/book/$bookId');
    final data = j['data'];
    return data is Map<String, dynamic> ? data : <String, dynamic>{};
  }

  /// `GET /v1/book/{id}/chapters?page`，服务端一页固定 500 章，自动翻页取全量。
  Future<List<Map<String, dynamic>>> chaptersAll(
    int bookId, {
    int maxPages = 60,
  }) async {
    final out = <Map<String, dynamic>>[];
    for (var page = 1; page <= maxPages; page++) {
      final j = await _get('/v1/book/$bookId/chapters', {'page': page});
      final list = _listOf(j['data'], 'list');
      out.addAll(list);
      if (list.length < 500) break;
    }
    return out;
  }

  /// `GET /v1/book/{id}/chapter/{cid}`（单数 chapter）→ `data.content` 原文。
  Future<String> chapterText(int bookId, int chapterId) async {
    final j = await _get('/v1/book/$bookId/chapter/$chapterId');
    final data = j['data'];
    if (data is! Map) throw const RenrenException(-1, '正文接口返回了空数据');
    return '${data['content'] ?? ''}';
  }

  /// `GET /v1/book/{id}/offline?ids=a,b,c` → 一次多章正文，返回 chapter_id → 段落。
  ///
  /// 逐章下 1000 章要 1000 次往返 + 每次 300ms 串行间隔（五分钟起步）；走这个
  /// 批量端点只要 20 次请求。**服务端硬上限 50 章/次**（请求 100/200 都只回
  /// 50 条），所以超出的自己切块。
  Future<Map<int, List<String>>> offlineChunks(
    int bookId,
    List<int> chapterIds, {
    int batchSize = 50,
  }) async {
    final out = <int, List<String>>{};
    final step = batchSize < 1 ? 50 : batchSize;
    for (var i = 0; i < chapterIds.length; i += step) {
      final end = i + step > chapterIds.length ? chapterIds.length : i + step;
      final j = await _get('/v1/book/$bookId/offline', {
        'ids': chapterIds.sublist(i, end).join(','),
      });
      final list = _listOf(j['data'], 'list');
      for (final e in list) {
        final cid = (e['chapter_id'] as num?)?.toInt() ?? 0;
        final content = e['content'];
        if (cid == 0 || content is! String) continue;
        final lines = splitContent(content);
        if (lines.isEmpty) continue;
        out[cid] = lines;
      }
    }
    return out;
  }

  static List<Map<String, dynamic>> _listOf(Object? data, String key) {
    final list = data is Map ? data[key] : data;
    if (list is! List) return const [];
    return [
      for (final e in list)
        if (e is Map<String, dynamic>) e,
    ];
  }

  // -------------------------------------------------------------------------
  // 地址编解码：bookUrl / chapterUrl 里带着两个 id，重启/换设备都不依赖内存
  // -------------------------------------------------------------------------

  static String bookUrl(int bookId) => '$kRenrenBase/v1/book/$bookId';

  static String chapterUrl(int bookId, int chapterId) =>
      '$kRenrenBase/v1/book/$bookId/chapter/$chapterId';

  static int bookIdOf(String url) =>
      int.tryParse(_kBookIdRe.firstMatch(url)?.group(1) ?? '') ??
      0;

  static int chapterIdOf(String url) =>
      int.tryParse(_kChapterIdRe.firstMatch(url)?.group(1) ?? '') ??
      0;

  /// 正文切段。换行是 `\r\r\n`（CR CR LF），先统一成 `\n` 再按行切，
  /// 每行 trim 掉源站的行首缩进 —— 渲染层自己会补首行缩进。
  /// 顺带清掉行尾的盗版站水印（`16kbook小说网更新` / `www.xxx.com`）。
  ///
  /// Android 上走 Rust `han_split_content`（正文切段 + 水印/网址清洗一次完成），
  /// 非 Android / 原生不可用自动回落 `splitContentDart`（与本函数旧实现逐字一致）。
  static List<String> splitContent(String raw) =>
      SplitContentNative.splitContent(raw);

  /// 把接口异常翻译成阅读器认识的「这一章为什么取不到」。
  static ChapterAccessException toChapterError(Object e) {
    if (e is RenrenAuthException) {
      return ChapterAccessException(e.message, blocker: ChapterBlocker.login);
    }
    if (e is RenrenBlockedException) {
      return ChapterAccessException(e.message, blocker: ChapterBlocker.blocked);
    }
    if (e is RenrenException) {
      return ChapterAccessException('人人书库：${e.message}');
    }
    return ChapterAccessException('人人书库：$e');
  }
}

/// 列表接口的通用分页外壳：响应 `data = {list,total,page,size}`。
///
/// 各接口 total 语义不完全一致（书库是总条数、榜单可能为 0），所以
/// [hasMore] 用「有 total 就比 total，没有就比本页条数 == size」判断，
/// 不把 total==0 当成「没有下一页」。
class RenrenPage {
  const RenrenPage({
    required this.list,
    this.total = 0,
    this.page = 1,
    this.size = 0,
  });

  final List<Map<String, dynamic>> list;
  final int total;
  final int page;
  final int size;

  bool get hasMore {
    if (list.isEmpty) return false;
    if (total > 0) return page * (size > 0 ? size : list.length) < total;
    return size > 0 && list.length >= size;
  }

  static RenrenPage from(Object? data) {
    if (data is! Map) return const RenrenPage(list: []);
    final raw = data['list'];
    return RenrenPage(
      list: [
        for (final e in (raw is List ? raw : const <Object?>[]))
          if (e is Map<String, dynamic>) e,
      ],
      total: (data['total'] as num?)?.toInt() ?? 0,
      page: (data['page'] as num?)?.toInt() ?? 1,
      size: (data['size'] as num?)?.toInt() ?? 0,
    );
  }
}