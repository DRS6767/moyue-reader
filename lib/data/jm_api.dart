/// 禁漫（JMComic）移动端 API 客户端。
///
/// 协议来源：APK 1.8.2 内 assets/index.android.bundle（模块 648/650）：
///   · 请求头 Token = md5('年/月/日时间戳秒' + '185Hcomic3PAPP7R')
///   · 请求头 Tokenparam = '<秒>,<版本>'（版本 1.8.2）
///   · 响应 JSON 的 data 字段是 AES-256-ECB + Base64；
///     密钥 = md5('<秒>' + '185Hcomic3PAPP7R') 的 32 个 ASCII 字节
///   · 图片地址 = img_host/media/photos/<章节id>/<文件名>
///   · 图片按 scramble_id 做横向条带重排，阅读器侧按 #jms=N 标记反混淆
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show md5;

import '../core/atomic_io.dart';
import 'jm_native.dart';
import 'net.dart';

final RegExp _kTrailingSlashRe = RegExp(r'/+$');
final RegExp _kScrambleIdRe = RegExp(r'var\s+scramble_id\s*=\s*(\d+)');
final RegExp _kFileExtRe = RegExp(r'\.[A-Za-z0-9]+$');
final RegExp _kHtmlTagRe = RegExp(r'<[^>]+>');
final RegExp _kBrTagRe = RegExp(r'<br\s*/?>', caseSensitive: false);
final RegExp _kPCloseTagRe = RegExp(r'</p>', caseSensitive: false);
final RegExp _kImgSrcRe = RegExp(
  r'''<img[^>]+(?:data-original|data-src|src)\s*=\s*["']([^"']+)["']''',
  caseSensitive: false,
);
final RegExp _kHtmlEntityRe = RegExp(
  r'&(nbsp|amp|quot|#39|apos|lt|gt|hellip);',
);
const Map<String, String> _kHtmlEntities = <String, String>{
  'nbsp': ' ',
  'amp': '&',
  'quot': '"',
  '#39': "'",
  'apos': "'",
  'lt': '<',
  'gt': '>',
  'hellip': '…',
};
const String _kJmGateOffMessage = '成人模式未开启，请先在设置中开启';

const String kJmAppVersion = '1.8.2';
const String kJmTokenSecret = '185Hcomic3PAPP7R';
// /chapter_view_template 使用的是另一把 token 密钥（18comicAPPContent）。
const String _kJmContentSecret = '18comicAPPContent';
const String kJmUserAgent =
    'Mozilla/5.0 (Linux; Android 14; Pixel 7) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36';
const int kJmScramble268850 = 268850;
const int kJmScramble421926 = 421926;
const int kJmScramble220980 = 220980;

class JmException implements Exception {
  final String message;
  final String detail;
  final int? code;
  const JmException(this.message, [this.detail = '', this.code]);
  @override
  String toString() => detail.isEmpty ? message : '$message ($detail)';
}

/// 搜索/列表里的一条本子。
class JmBrief {
  final String id;
  final String name;
  final String author;
  final String category;
  final String cover;
  final int updateAt;
  const JmBrief({
    required this.id,
    required this.name,
    required this.author,
    required this.category,
    required this.cover,
    required this.updateAt,
  });
}

class JmPromoteSection {
  final String id;
  final String title;
  final String slug;
  final String type;
  final List<JmBrief> items;
  const JmPromoteSection({
    required this.id,
    required this.title,
    required this.slug,
    required this.type,
    required this.items,
  });
}

class JmCategoryInfo {
  final String id;
  final String name;
  final String slug;
  const JmCategoryInfo({
    required this.id,
    required this.name,
    required this.slug,
  });
}

class JmPage {
  final int total;
  final List<JmBrief> items;
  const JmPage({required this.total, required this.items});
}

class JmSeriesItem {
  final String id;
  final String name;
  final int sort;
  const JmSeriesItem({required this.id, required this.name, required this.sort});
}

class JmAlbum {
  final String id;
  final String name;
  final String description;
  final List<String> authors;
  final List<String> tags;
  final List<String> works;
  final List<String> actors;
  final List<JmSeriesItem> series;
  final List<JmBrief> related;
  final int totalPhotos;
  final int views;
  final int likes;
  final int comments;
  final int addtime;
  final String seriesId;
  final bool liked;
  final bool isFavorite;
  const JmAlbum({
    required this.id,
    required this.name,
    required this.description,
    required this.authors,
    required this.tags,
    required this.works,
    required this.actors,
    required this.series,
    required this.related,
    required this.totalPhotos,
    required this.views,
    required this.likes,
    required this.comments,
    required this.addtime,
    required this.seriesId,
    this.liked = false,
    this.isFavorite = false,
  });
}

class JmChapterData {
  final String id;
  final String name;
  final List<String> images;
  final String tags;
  const JmChapterData({
    required this.id,
    required this.name,
    required this.images,
    required this.tags,
  });
}

/// 一条评论（含楼中楼回复）。
class JmComment {
  final String id;
  final String uid;
  final String author;
  final String content;
  final String time;
  final List<String> images;
  final List<JmComment> replies;
  final bool isMine;
  const JmComment({
    required this.id,
    required this.uid,
    required this.author,
    required this.content,
    required this.time,
    this.images = const <String>[],
    this.replies = const <JmComment>[],
    this.isMine = false,
  });
}

class JmCommentPage {
  final int total;
  final List<JmComment> items;
  const JmCommentPage({required this.total, required this.items});
}

class JmCommentPostResult {
  final String cid;
  final String msg;
  const JmCommentPostResult({required this.cid, required this.msg});
}

class JmFavoriteFolder {
  final String id;
  final String name;
  final int count;
  const JmFavoriteFolder({
    required this.id,
    required this.name,
    this.count = 0,
  });
}

class JmFavoritePage {
  final int total;
  final List<JmBrief> items;
  final List<JmFavoriteFolder> folders;
  const JmFavoritePage({
    required this.total,
    required this.items,
    required this.folders,
  });
}

class JmWeekData {
  final List<JmCategoryInfo> categories;
  final List<JmCategoryInfo> types;
  const JmWeekData({required this.categories, required this.types});
}

class JmCheckinResult {
  final bool already;
  final String msg;
  const JmCheckinResult({required this.already, required this.msg});
}

class JmApi {
  JmApi._();
  static final JmApi instance = JmApi._();

  // 2026-12 实测：只有 cdngwc.net 可达，其余 4 个域名 TCP 超时；放到后面兜底。
  static const List<String> bases = <String>[
    'https://www.cdngwc.net',
    'https://www.cdnutc.club',
    'https://www.cdngwc.club',
    'https://www.cdnutc.cc',
    'https://www.cdnutc.me',
  ];

  static const Duration _kReadTimeout = Duration(seconds: 7);
  static const Duration _kWriteTimeout = Duration(seconds: 18);
  static const int _kHostCooldownMs = 10 * 60 * 1000;

  static const String _kDefaultImgHost = 'https://cdn-msp3.jmapiproxy1.cc';

  String _base = bases.first;
  String _settingBase = '';
  final Map<String, int> _hostBadUntil = <String, int>{};
  String _imgHost = _kDefaultImgHost;
  bool _settingLoaded = false;
  Future<void>? _settingFetch;
  File? _accountFile;
  File? _settingFile;
  Directory? _rootDir;
  bool _gateEnabled = false;
  bool _inited = false;
  Future<void>? _initFuture;

  // 登录态：只保存在应用私有目录的混淆文件里，不写日志。
  String _uid = '';
  String _jwt = '';
  String _avs = '';
  String _username = '';
  String _nickname = '';
  String _email = '';
  String _photo = '';
  int _coin = 0;
  String _levelName = '';

  String get base => _base;
  String get imgHost => _imgHost;
  /// 成人总开关是否开启；未开启时禁漫模块不读凭据、不发任何请求。
  bool get gateEnabled => _gateEnabled;
  bool get loggedIn =>
      _gateEnabled && _uid.isNotEmpty && (_jwt.isNotEmpty || _avs.isNotEmpty);
  String get uid => _uid;
  String get username => _username;
  String get nickname => _nickname;
  String get email => _email;
  String get photo => _photo;
  int get coin => _coin;
  String get levelName => _levelName;

  static const List<int> _kAccountXorKey = <int>[
    0x6a, 0x6d, 0x5f, 0x6d, 0x64, 0x5f, 0x70, 0x72, 0x69, 0x76, 0x61, 0x74,
    0x65, 0x5f, 0x32, 0x30, 0x32, 0x36,
  ];

  List<int> _obfuscate(List<int> data) {
    if (data.isEmpty) return data;
    final out = Uint8List(data.length);
    for (var i = 0; i < data.length; i++) {
      out[i] = data[i] ^ _kAccountXorKey[i % _kAccountXorKey.length];
    }
    return out;
  }

  String _md5hex(String s) => md5.convert(utf8.encode(s)).toString();

  Map<String, String> _headers(
    int ts, {
    bool auth = true,
    String secret = kJmTokenSecret,
  }) {
    final h = <String, String>{
      'Token': _md5hex('$ts$secret'),
      'Tokenparam': '$ts,$kJmAppVersion',
      'User-Agent': kJmUserAgent,
      'Accept': 'application/json, text/plain, */*',
    };
    if (auth && loggedIn) {
      if (_jwt.isNotEmpty) h['Authorization'] = 'Bearer $_jwt';
      if (_avs.isNotEmpty) h['Cookie'] = 'AVS=$_avs';
    }
    return h;
  }

  /// 可用镜像优先、冷却中的镜像垫底，并去重；当前 [base] 不会被跳过。
  List<String> _hostOrder() {
    final now = DateTime.now().millisecondsSinceEpoch;
    final good = <String>[];
    final cooling = <String>[];
    void add(String h) {
      final host = h.trim();
      if (host.isEmpty || good.contains(host) || cooling.contains(host)) {
        return;
      }
      if ((_hostBadUntil[host] ?? 0) > now) {
        cooling.add(host);
      } else {
        good.add(host);
      }
    }

    add(_base);
    add(_settingBase);
    for (final b in bases) {
      add(b);
    }
    return <String>[...good, ...cooling];
  }

  void _markHostOk(String host) {
    _base = host;
    _hostBadUntil.remove(host);
  }

  void _markHostBad(String host, {int? cooldownMs}) {
    _hostBadUntil[host] = DateTime.now().millisecondsSinceEpoch +
        (cooldownMs ?? _kHostCooldownMs);
  }

  /// 解密接口响应里的 data（AES-256-ECB / PKCS7 / Base64）。
  static String decryptData(String data, int ts) {
    final native = nativeJmDecryptData(data, ts);
    if (native != null) return native;
    final key = Uint8List.fromList(utf8.encode(_md5Str('$ts$kJmTokenSecret')));
    final cipher = base64Decode(data);
    final plain = _aes256EcbDecrypt(cipher, key);
    if (plain.isEmpty) return '';
    final pad = plain.last;
    final end = (pad >= 1 && pad <= 16 && pad <= plain.length)
        ? plain.length - pad
        : plain.length;
    return utf8.decode(plain.sublist(0, end), allowMalformed: true);
  }

  static String _md5Str(String s) => md5.convert(utf8.encode(s)).toString();

  // --------------------------------------------------------------------------
  // 初始化 / 本地缓存 / 登录态持久化
  // --------------------------------------------------------------------------

  /// 成人总开关同步。关闭时清掉内存里的登录态并停止任何惰性初始化，
  /// 重新打开后由 [ensureInited] 从私有目录读回。
  void setGateEnabled(bool on) {
    if (_gateEnabled == on) return;
    _gateEnabled = on;
    if (!on) {
      _inited = false;
      _initFuture = null;
      _accountFile = null;
      _settingFile = null;
      _settingLoaded = false;
      _settingFetch = null;
      _imgHost = _kDefaultImgHost;
      _base = bases.first;
      _settingBase = '';
      _hostBadUntil.clear();
      _uid = '';
      _jwt = '';
      _avs = '';
      _username = '';
      _nickname = '';
      _email = '';
      _photo = '';
      _coin = 0;
      _levelName = '';
      _scrambleCache.clear();
    }
  }

  void _requireGate() {
    if (!_gateEnabled) throw const JmException(_kJmGateOffMessage);
  }

  /// 只记录私有根目录（同步、不碰磁盘/网络）；真正读凭据与刷新图床在开启成人源后
  /// 由 [ensureInited] 触发，保证未开启成人开关时禁漫模块完全不启动。
  void attachRoot(Directory dir) {
    _rootDir = dir;
  }

  /// 成人源开启后惰性初始化（幂等、并发去重）；未开启时直接返回，不碰磁盘/网络。
  Future<void> ensureInited() {
    if (!_gateEnabled) return Future<void>.value();
    if (_inited) return Future<void>.value();
    final dir = _rootDir;
    if (dir == null) return Future<void>.value();
    final busy = _initFuture;
    if (busy != null) return busy;
    final fut = init(dir);
    _initFuture = fut;
    return fut.whenComplete(() {
      if (identical(_initFuture, fut)) _initFuture = null;
    });
  }

  /// 读回图床缓存与登录凭据，并在后台刷新一次 /setting。
  Future<void> init(Directory dir) async {
    if (!_gateEnabled) return;
    _rootDir = dir;
    _inited = true;
    try {
      if (!await dir.exists()) await dir.create(recursive: true);
    } catch (_) {}
    if (!_gateEnabled) return;
    _accountFile = File('${dir.path}${Platform.pathSeparator}jm_account.dat');
    _settingFile = File('${dir.path}${Platform.pathSeparator}jm_setting.json');
    try {
      final sf = _settingFile!;
      if (await sf.exists()) {
        if (!_gateEnabled) return;
        final j = jsonDecode(await sf.readAsString());
        if (j is Map) {
          final h = (j['img_host'] ?? '').toString().trim();
          if (h.startsWith('http')) {
            _imgHost = h.replaceAll(_kTrailingSlashRe, '');
          }
        }
      }
    } catch (_) {}
    try {
      final af = _accountFile!;
      if (await af.exists()) {
        if (!_gateEnabled) return;
        final bytes = await af.readAsBytes();
        if (!_gateEnabled) return;
        final text = utf8.decode(_obfuscate(bytes), allowMalformed: true);
        final j = jsonDecode(text);
        if (j is Map) {
          _uid = (j['uid'] ?? '').toString();
          _jwt = (j['jwt'] ?? '').toString();
          _avs = (j['avs'] ?? '').toString();
          _username = (j['username'] ?? '').toString();
          _nickname = (j['nickname'] ?? '').toString();
          _email = (j['email'] ?? '').toString();
          _photo = (j['photo'] ?? '').toString();
          _coin = int.tryParse('${j['coin'] ?? 0}') ?? 0;
          _levelName = (j['level_name'] ?? '').toString();
        }
      }
    } catch (_) {
      // 凭据文件损坏就当未登录，不阻塞启动。
      _uid = _jwt = _avs = _username = _nickname = '';
    }
    if (!_gateEnabled) return;
    unawaited(ensureSetting(force: true));
  }

  Future<void> _saveAccount() async {
    final f = _accountFile;
    if (f == null) return;
    try {
      final text = jsonEncode(<String, dynamic>{
        'uid': _uid,
        'jwt': _jwt,
        'avs': _avs,
        'username': _username,
        'nickname': _nickname,
        'email': _email,
        'photo': _photo,
        'coin': _coin,
        'level_name': _levelName,
      });
      await atomicWriteBytes(f, _obfuscate(utf8.encode(text)));
    } catch (_) {}
  }

  Future<void> _saveSetting() async {
    final f = _settingFile;
    if (f == null) return;
    try {
      await atomicWriteString(
        f,
        jsonEncode(<String, dynamic>{'img_host': _imgHost}),
      );
    } catch (_) {}
  }

  // --------------------------------------------------------------------------
  // 通用请求（多镜像 GET / 表单 POST / AES 解密 / Bearer+AVS 鉴权）
  // --------------------------------------------------------------------------

  static Map<String, dynamic> _asStringMap(Object? v) =>
      v is Map ? v.map((k, e) => MapEntry(k.toString(), e)) : <String, dynamic>{};

  static int _asInt(Object? v) => int.tryParse('${v ?? 0}') ?? 0;

  static bool _truthy(Object? v) {
    if (v == true) return true;
    if (v is num) return v != 0;
    final s = '${v ?? ''}'.trim().toLowerCase();
    return s == '1' || s == 'true' || s == 'yes' || s == 'ok';
  }

  Object? _decodeResponse(String body, int ts) {
    final Object? raw;
    try {
      raw = jsonDecode(body);
    } catch (e) {
      throw FormatException('响应不是 JSON：$e');
    }
    if (raw is! Map) throw const FormatException('响应结构异常');
    final j = _asStringMap(raw);
    final code = j['code'];
    if (code != null && code.toString() != '200') {
      final n = int.tryParse(code.toString());
      if (code.toString() == '401') {
        throw JmException(
          '禁漫登录状态已失效，请重新登录',
          (j['errorMsg'] ?? j['msg'] ?? 'code=$code').toString(),
          401,
        );
      }
      throw JmException(
        (j['errorMsg'] ?? j['msg'] ?? '接口返回错误').toString(),
        'code=$code',
        n,
      );
    }
    final data = j['data'];
    if (data is Map) return _asStringMap(data);
    if (data is List) return data;
    if (data is String) {
      if (data.isEmpty) return <String, dynamic>{};
      String text;
      try {
        text = decryptData(data, ts);
      } catch (_) {
        // 有些接口 data 直接是明文文本（如提示语）。
        return data;
      }
      if (text.isEmpty) return data;
      try {
        final decoded = jsonDecode(text);
        if (decoded is Map) return _asStringMap(decoded);
        return decoded;
      } catch (_) {
        return text;
      }
    }
    if (data == null) return <String, dynamic>{};
    return data;
  }

  Future<Object?> _requestRaw(
    String path, {
    Map<String, String> query = const <String, String>{},
    Map<String, String>? form,
    bool post = false,
    bool auth = true,
    bool retryMirror = true,
  }) async {
    _requireGate();
    await ensureInited();
    Object? lastErr;
    final hosts = _hostOrder();
    final attempts = retryMirror ? hosts.length : 1;
    final timeout = retryMirror ? _kReadTimeout : _kWriteTimeout;
    for (var attempt = 0; attempt < attempts; attempt++) {
      final host = hosts[attempt % hosts.length];
      final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final qs = query.entries
          .map(
            (e) =>
                '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}',
          )
          .join('&');
      final url = '$host$path${qs.isEmpty ? '' : '?$qs'}';
      try {
        final FetchResult r;
        if (post) {
          r = await Net.postForm(
            url,
            form ?? const <String, String>{},
            headers: _headers(ts, auth: auth),
            cookies: false,
            timeout: timeout,
          );
        } else {
          r = await Net.get(
            url,
            headers: _headers(ts, auth: auth),
            cookies: false,
            timeout: timeout,
          );
        }
        if (r.status >= 400) {
          // 服务端会话失效时会返回 HTTP 401 + JSON code=401；
          // 必须先解包再判，不能当成镜像故障去轮询/拉黑可用镜像。
          try {
            _decodeResponse(r.body, ts);
          } on JmException catch (e) {
            if (e.code == 401) {
              _markHostOk(host);
              rethrow;
            }
            lastErr = e;
            if (retryMirror && attempt + 1 < attempts) {
              _markHostBad(host, cooldownMs: 60 * 1000);
              continue;
            }
            if (e.code != null && e.code != 404) rethrow;
          } catch (_) {}
          if (r.status == 401) {
            _markHostOk(host);
            throw const JmException(
              '禁漫登录状态已失效，请重新登录',
              'HTTP 401',
              401,
            );
          }
          lastErr = 'HTTP ${r.status}';
          if (retryMirror && r.status >= 500) _markHostBad(host);
          continue;
        }
        final result = _decodeResponse(r.body, ts);
        _markHostOk(host);
        return result;
      } on JmException catch (e) {
        // 401 说明当前镜像活着、只是登录态失效：立刻上抛。
        if (e.code == 401) {
          _markHostOk(host);
          rethrow;
        }
        // 只读请求遇到某个镜像的业务错误时换下一个镜像，
        // 写操作 / 已是最后一个镜像则保留原错误信息。
        if (!retryMirror || attempt + 1 >= attempts) {
          if (retryMirror) _markHostBad(host, cooldownMs: 60 * 1000);
          rethrow;
        }
        _markHostBad(host, cooldownMs: 60 * 1000);
        lastErr = e;
      } catch (e) {
        if (retryMirror) _markHostBad(host);
        lastErr = e;
      }
    }
    throw JmException('禁漫接口连不上', '$lastErr');
  }

  Future<Map<String, dynamic>> _getData(
    String path, {
    Map<String, String> query = const <String, String>{},
  }) async {
    final raw = await _requestRaw(path, query: query);
    if (raw is Map) return _asStringMap(raw);
    if (raw is List) return <String, dynamic>{'list': raw};
    return <String, dynamic>{};
  }

  Future<Map<String, dynamic>> _postData(
    String path,
    Map<String, String> form, {
    bool auth = true,
    bool retryMirror = false,
  }) async {
    final raw = await _requestRaw(
      path,
      form: form,
      post: true,
      auth: auth,
      retryMirror: retryMirror,
    );
    if (raw is Map) return _asStringMap(raw);
    if (raw is String && raw.trim().isNotEmpty) {
      return <String, dynamic>{'msg': raw.trim()};
    }
    if (raw is List) return <String, dynamic>{'list': raw};
    return <String, dynamic>{};
  }

  Future<String> _getHtml(
    String path, {
    Map<String, String> query = const <String, String>{},
  }) async {
    _requireGate();
    await ensureInited();
    final hosts = _hostOrder();
    final secret = path == '/chapter_view_template'
        ? _kJmContentSecret
        : kJmTokenSecret;
    Object? lastErr;
    for (final host in hosts) {
      final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final qs = query.entries
          .map(
            (e) =>
                '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}',
          )
          .join('&');
      final url = '$host$path${qs.isEmpty ? '' : '?$qs'}';
      try {
        final r = await Net.get(
          url,
          headers: <String, String>{
            ..._headers(ts, secret: secret),
            'Accept': 'text/html,application/xhtml+xml,*/*;q=0.8',
          },
          cookies: false,
          timeout: _kReadTimeout,
        );
        if (r.status >= 400) {
          lastErr = 'HTTP ${r.status}';
          if (r.status >= 500) _markHostBad(host);
          continue;
        }
        _markHostOk(host);
        return r.body;
      } catch (e) {
        _markHostBad(host);
        lastErr = e;
      }
    }
    throw JmException('禁漫页面请求失败', '$lastErr');
  }

  /// 拉一次 /setting 拿图床 img_host（失败保留本地缓存/默认图床，不影响主流程）。
  Future<void> ensureSetting({bool force = false}) {
    if (!_gateEnabled) return Future<void>.value();
    if (_settingLoaded && !force) return Future<void>.value();
    final busy = _settingFetch;
    if (busy != null) return busy;
    final fut = _doEnsureSetting();
    _settingFetch = fut;
    fut.whenComplete(() {
      if (identical(_settingFetch, fut)) _settingFetch = null;
    });
    return fut;
  }

  Future<void> _doEnsureSetting() async {
    try {
      final j = await _getData('/setting');
      if (!_gateEnabled) return;
      final h = (j['img_host'] ?? '').toString().trim();
      if (h.startsWith('http')) {
        final next = h.replaceAll(_kTrailingSlashRe, '');
        final changed = next != _imgHost;
        _imgHost = next;
        if (changed) await _saveSetting();
      }
      final b = (j['base_url'] ?? '').toString().trim();
      if (b.startsWith('http://') || b.startsWith('https://')) {
        _settingBase = b.replaceAll(_kTrailingSlashRe, '');
      }
      _settingLoaded = true;
    } catch (_) {
      // 默认/缓存的图床仍可用，不阻塞搜索。
    }
  }

  String albumCover(String id) => '$_imgHost/media/albums/${id}_3x4.jpg';

  String imageUrl(String chapterId, String filename) =>
      '$_imgHost/media/photos/$chapterId/$filename';

  // --------------------------------------------------------------------------
  // 解析辅助
  // --------------------------------------------------------------------------

  String _stripHtml(String raw) {
    if (raw.isEmpty) return '';
    var s = raw
        .replaceAll(_kBrTagRe, '\n')
        .replaceAll(_kPCloseTagRe, '\n')
        .replaceAll(_kHtmlTagRe, '');
    // 单次扫描解码实体：逐条 replaceAll 会把 `&amp;lt;` 二次解成 `<`。
    s = s.replaceAllMapped(
      _kHtmlEntityRe,
      (m) => _kHtmlEntities[m.group(1) ?? ''] ?? m.group(0) ?? '',
    );
    return s
        .split('\n')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .join('\n')
        .trim();
  }

  List<String> _extractImages(String html) {
    if (!html.contains('<img')) return const <String>[];
    final out = <String>[];
    final seen = <String>{};
    for (final m in _kImgSrcRe.allMatches(html)) {
      final u = (m.group(1) ?? '').trim();
      if (u.isNotEmpty && seen.add(u)) out.add(u);
    }
    return out;
  }

  String _formatCtime(Object? raw) {
    final s = '${raw ?? ''}'.trim();
    if (s.isEmpty) return '';
    final n = int.tryParse(s);
    if (n == null) return s;
    final ms = n > 100000000000 ? n : n * 1000;
    try {
      final d = DateTime.fromMillisecondsSinceEpoch(ms);
      String two(int v) => v.toString().padLeft(2, '0');
      return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
    } catch (_) {
      return s;
    }
  }

  List<String> _strList(Object? v) {
    if (v is List) {
      return <String>[
        for (final x in v)
          if (x != null && x.toString().trim().isNotEmpty) x.toString().trim(),
      ];
    }
    return const <String>[];
  }

  JmComment _parseComment(Object? e, {int depth = 0}) {
    final m = _asStringMap(e);
    final rawContent = (m['content'] ?? m['message'] ?? '').toString();
    final uid =
        (m['UID'] ?? m['uid'] ?? m['user_id'] ?? m['userId'] ?? '').toString();
    var author = (m['nickname'] ?? m['username'] ?? m['user_name'] ?? m['name'] ?? '')
        .toString()
        .trim();
    if (author.isEmpty) author = (m['fname'] ?? '').toString().trim();
    final images = <String>[..._extractImages(rawContent)];
    final extraImgs = m['images'] ?? m['image'];
    if (extraImgs is List) {
      for (final x in extraImgs) {
        final s = x is Map
            ? (x['url'] ?? x['src'] ?? x['image'] ?? '').toString()
            : x.toString();
        if (s.trim().isNotEmpty && !images.contains(s.trim())) images.add(s.trim());
      }
    } else if (extraImgs is String && extraImgs.trim().isNotEmpty) {
      if (!images.contains(extraImgs.trim())) images.add(extraImgs.trim());
    }
    final replies = <JmComment>[];
    if (depth < 3) {
      final rawReplies =
          m['replys'] ?? m['replies'] ?? m['children'] ?? m['sub'] ?? m['list'];
      if (rawReplies is List) {
        for (final r in rawReplies) {
          final parsed = _parseComment(r, depth: depth + 1);
          if (parsed.id.isNotEmpty || parsed.content.isNotEmpty) {
            replies.add(parsed);
          }
        }
      }
    }
    final id =
        (m['CID'] ?? m['comment_id'] ?? m['cid'] ?? m['NCID'] ?? m['id'] ?? '')
            .toString();
    final isMineFlag = _truthy(m['is_my'] ?? m['isMine'] ?? m['mine']) ||
        (_uid.isNotEmpty && uid == _uid);
    return JmComment(
      id: id,
      uid: uid,
      author: author.isEmpty ? '匿名读者' : author,
      content: _stripHtml(rawContent),
      time: _formatCtime(m['ctime'] ?? m['create_time'] ?? m['time'] ?? m['addtime']),
      images: images,
      replies: replies,
      isMine: isMineFlag,
    );
  }

  JmBrief? _briefFrom(Object? e) {
    if (e is! Map) return null;
    final m = e.map((k, v) => MapEntry(k.toString(), v));
    final id = (m['id'] ?? m['aid'] ?? '').toString();
    if (id.isEmpty) return null;
    final cat = m['category'];
    var catName = '';
    if (cat is Map) {
      catName = (cat['title'] ?? '').toString();
    } else if (cat != null) {
      catName = cat.toString();
    }
    final rawAuthor = m['author'];
    var author = '';
    if (rawAuthor is List) {
      author = rawAuthor.map((x) => x.toString()).where((x) => x.isNotEmpty).join(' / ');
    } else if (rawAuthor != null) {
      author = rawAuthor.toString();
    }
    return JmBrief(
      id: id,
      name: (m['name'] ?? m['title'] ?? '').toString(),
      author: author,
      category: catName,
      cover: albumCover(id),
      updateAt: int.tryParse('${m['update_at'] ?? 0}') ?? 0,
    );
  }

  List<JmBrief> _briefsOf(Object? raw) {
    Object? list = raw;
    if (list is Map) {
      list = list['content'] ??
          list['list'] ??
          list['items'] ??
          list['item'] ??
          list['data'];
    }
    final out = <JmBrief>[];
    if (list is List) {
      for (final e in list) {
        final b = _briefFrom(e);
        if (b != null) out.add(b);
      }
    }
    return out;
  }

  // --------------------------------------------------------------------------
  // 公开内容接口
  // --------------------------------------------------------------------------

  Future<List<JmBrief>> search(String keyword, {int page = 1}) async {
    final j = await _getData('/search', query: <String, String>{
      'search_query': keyword,
      'page': '$page',
    });
    // 直接搜索本子编号时服务端返回 redirect_aid、content 为空，需要转去取详情。
    final redirect = (j['redirect_aid'] ?? '').toString().trim();
    if (redirect.isNotEmpty && redirect != '0') {
      try {
        final al = await album(redirect);
        if (al.name.trim().isNotEmpty) {
          return <JmBrief>[
            JmBrief(
              id: redirect,
              name: al.name,
              author: al.authors.join(' / '),
              category: al.tags.isNotEmpty ? al.tags.first : '',
              cover: albumCover(redirect),
              updateAt: 0,
            ),
          ];
        }
      } catch (_) {}
      return const <JmBrief>[];
    }
    final out = <JmBrief>[];
    for (final e in (j['content'] is List ? j['content'] as List : const <Object?>[])) {
      final b = _briefFrom(e);
      if (b != null) out.add(b);
    }
    return out;
  }

  Future<JmAlbum> album(String id) async {
    final j = await _getData('/album', query: <String, String>{'id': id});
    final series = <JmSeriesItem>[];
    final ss = j['series'];
    if (ss is List) {
      for (final e in ss) {
        if (e is! Map) continue;
        final m = e.map((k, v) => MapEntry(k.toString(), v));
        final sid = (m['id'] ?? '').toString();
        if (sid.isEmpty) continue;
        series.add(
          JmSeriesItem(
            id: sid,
            name: (m['name'] ?? '').toString(),
            sort: int.tryParse('${m['sort'] ?? 0}') ?? 0,
          ),
        );
      }
      series.sort((a, b) => a.sort.compareTo(b.sort));
    }
    final related = <JmBrief>[];
    final rs = j['related_list'];
    if (rs is List) {
      for (final e in rs) {
        final b = _briefFrom(e);
        if (b != null) related.add(b);
      }
    }
    return JmAlbum(
      id: (j['id'] ?? id).toString(),
      name: (j['name'] ?? '').toString(),
      description: (j['description'] ?? '').toString(),
      authors: _strList(j['author']),
      tags: _strList(j['tags']),
      works: _strList(j['works']),
      actors: _strList(j['actors']),
      series: series,
      related: related,
      totalPhotos: _asInt(j['total_photos']),
      views: _asInt(j['total_views']),
      likes: _asInt(j['likes']),
      comments: _asInt(j['comment_total'] ?? j['comments']),
      addtime: _asInt(j['addtime']),
      seriesId: (j['series_id'] ?? '0').toString(),
      liked: _truthy(j['liked']),
      isFavorite: _truthy(j['is_favorite'] ?? j['isFavorite']),
    );
  }

  Future<JmChapterData> chapter(String id) async {
    final j = await _getData('/chapter', query: <String, String>{'id': id});
    final images = <String>[];
    final im = j['images'];
    if (im is List) {
      for (final e in im) {
        final s = e.toString();
        if (s.isNotEmpty) images.add(s);
      }
    }
    return JmChapterData(
      id: (j['id'] ?? id).toString(),
      name: (j['name'] ?? '').toString(),
      images: images,
      tags: (j['tags'] ?? '').toString(),
    );
  }

  /// 最新上架（page 从 0 开始，对应 App 的 /latest?page=）。
  Future<List<JmBrief>> latest({int page = 0}) async {
    final raw = await _requestRaw('/latest', query: <String, String>{'page': '$page'});
    return _briefsOf(raw);
  }

  /// 随机推荐（/random_recommend）。
  Future<List<JmBrief>> randomRecommend() async {
    final raw = await _requestRaw('/random_recommend');
    return _briefsOf(raw);
  }

  /// 首页专题/横滑栏（/promote）：连载更新、推荐本本、汉化组等。
  Future<List<JmPromoteSection>> promote() async {
    final raw = await _requestRaw('/promote');
    final out = <JmPromoteSection>[];
    if (raw is List) {
      for (final e in raw) {
        if (e is! Map) continue;
        final m = _asStringMap(e);
        final items = _briefsOf(m['content']);
        if (items.isEmpty) continue;
        out.add(
          JmPromoteSection(
            id: (m['id'] ?? '').toString(),
            title: (m['title'] ?? '').toString(),
            slug: (m['slug'] ?? '').toString(),
            type: (m['type'] ?? '').toString(),
            items: items,
          ),
        );
      }
    }
    return out;
  }

  /// 主分类（只取主分类名，不取主题标签块）。
  Future<List<JmCategoryInfo>> categories() async {
    final j = await _getData('/categories');
    final out = <JmCategoryInfo>[];
    final cs = j['categories'];
    if (cs is List) {
      for (final e in cs) {
        if (e is! Map) continue;
        final m = _asStringMap(e);
        final id = (m['id'] ?? '').toString();
        final name = (m['name'] ?? '').toString();
        if (id.isEmpty || name.isEmpty) continue;
        out.add(
          JmCategoryInfo(
            id: id,
            name: name,
            slug: (m['slug'] ?? '').toString(),
          ),
        );
      }
    }
    return out;
  }

  /// 分类/排行榜筛选：/categories/filter?page=&order=&c=&o=
  Future<JmPage> categoriesFilter({
    int page = 1,
    String category = '0',
    String order = 'mv_w',
  }) async {
    final raw = await _requestRaw(
      '/categories/filter',
      query: <String, String>{
        'page': '$page',
        'order': '',
        'c': category,
        'o': order,
      },
    );
    final items = _briefsOf(raw);
    var total = items.length;
    if (raw is Map) {
      total = int.tryParse('${raw['total'] ?? total}') ?? total;
    }
    return JmPage(total: total, items: items);
  }

  /// 热门搜索标签（/hot_tags）。
  Future<List<String>> hotTags() async {
    final raw = await _requestRaw('/hot_tags');
    final out = <String>[];
    Object? list = raw;
    if (list is Map) list = list['list'] ?? list['content'] ?? list['data'];
    if (list is List) {
      for (final e in list) {
        String s;
        if (e is Map) {
          final m = _asStringMap(e);
          s = (m['tag'] ?? m['name'] ?? m['title'] ?? '').toString().trim();
        } else {
          s = e.toString().trim();
        }
        if (s.isNotEmpty && !out.contains(s)) out.add(s);
      }
    }
    return out;
  }

  /// 每周必看期数/类型（/week）。
  Future<JmWeekData> week() async {
    final j = await _getData('/week');
    final cats = <JmCategoryInfo>[];
    final rawCats = j['categories'];
    if (rawCats is List) {
      for (final e in rawCats) {
        if (e is! Map) continue;
        final m = _asStringMap(e);
        final id = (m['id'] ?? '').toString();
        final title = (m['title'] ?? '').toString().trim();
        final time = (m['time'] ?? '').toString().trim();
        if (id.isEmpty && title.isEmpty && time.isEmpty) continue;
        cats.add(
          JmCategoryInfo(
            id: id,
            // /week 的 categories[].title 基本为空，期数名称在 time 字段。
            name: title.isNotEmpty ? title : (time.isNotEmpty ? time : '当期'),
            slug: time,
          ),
        );
      }
    }
    final types = <JmCategoryInfo>[];
    final rawTypes = j['type'];
    if (rawTypes is List) {
      for (final e in rawTypes) {
        if (e is! Map) continue;
        final m = _asStringMap(e);
        final id = (m['id'] ?? '').toString();
        final title = (m['title'] ?? '').toString().trim();
        if (id.isEmpty || id == 'hanman' || title.isEmpty) continue;
        types.add(JmCategoryInfo(id: id, name: title, slug: ''));
      }
    }
    return JmWeekData(categories: cats, types: types);
  }

  /// 每周必看列表（/week/filter）。
  Future<JmPage> weekFilter({
    String id = '',
    String type = 'manga',
    int page = 1,
  }) async {
    final raw = await _requestRaw(
      '/week/filter',
      query: <String, String>{
        'id': id,
        'type': type,
        'page': '$page',
      },
    );
    final items = _briefsOf(raw);
    var total = items.length;
    if (raw is Map) {
      total = int.tryParse('${raw['total'] ?? total}') ?? total;
    }
    return JmPage(total: total, items: items);
  }

  // --------------------------------------------------------------------------
  // 账号 / 登录态
  // --------------------------------------------------------------------------

  Future<void> login(String username, String password) async {
    final j = await _postData(
      '/login',
      <String, String>{'username': username, 'password': password},
      auth: false,
      retryMirror: false,
    );
    if (!_gateEnabled) throw const JmException(_kJmGateOffMessage);
    final s = (j['s'] ?? '').toString().trim();
    if (s.isEmpty) {
      final msg = (j['msg'] ?? j['message'] ?? '').toString().trim();
      throw JmException(msg.isEmpty ? '登录失败：响应未返回有效 AVS' : '登录失败：$msg');
    }
    _uid = (j['uid'] ?? '').toString().trim();
    _jwt = (j['jwttoken'] ?? j['jwt'] ?? '').toString().trim();
    _avs = s;
    _username = (j['username'] ?? username).toString().trim();
    _nickname = (j['nickname'] ?? j['fname'] ?? _username).toString().trim();
    _email = (j['email'] ?? '').toString().trim();
    _photo = (j['photo'] ?? '').toString().trim();
    _coin = _asInt(j['coin']);
    _levelName = (j['level_name'] ?? '').toString().trim();
    if (_uid.isEmpty) {
      _uid = _username;
    }
    await _saveAccount();
  }

  Future<void> logout() async {
    _uid = '';
    _jwt = '';
    _avs = '';
    _username = '';
    _nickname = '';
    _email = '';
    _photo = '';
    _coin = 0;
    _levelName = '';
    try {
      final f = _accountFile;
      if (f != null && await f.exists()) await f.delete();
    } catch (_) {}
  }

  void _requireLogin() {
    if (!loggedIn) {
      throw const JmException('请先登录禁漫账号');
    }
  }

  /// 接口有时用 `error: false` / `error: 0` / `error: ""` 表示成功，
  /// 不能按「非空字符串」一律当失败。
  static bool _hasError(Object? v) {
    if (v == null || v == false) return false;
    if (v is num) return v != 0;
    final s = v.toString().trim().toLowerCase();
    return s.isNotEmpty && s != 'false' && s != '0' && s != 'ok' && s != 'null';
  }

  /// 用户写操作响应校验：对齐 _check_user_action。
  void _checkUserActionData(Object? raw) {
    if (raw == null) return;
    if (raw is Map) {
      final m = _asStringMap(raw);
      if (m.isEmpty) return;
      final status = m['status'];
      final code = m['code'];
      final err = m['error'];
      final statusOk = status == null ||
          status == true ||
          status == 1 ||
          const <String>{'ok', 'success', '1'}.contains(status.toString().toLowerCase());
      final codeOk = code == null || code.toString() == '200';
      if (!statusOk || !codeOk || _hasError(err)) {
        throw JmException(
          (m['msg'] ?? m['error'] ?? '账号操作失败').toString(),
          'status=$status code=$code',
        );
      }
    }
  }

  /// 要求响应 data 的 status 为 ok（/comment、/favorite、/favorite_folder 写操作）。
  void _requireStatusOk(Map<String, dynamic> data, {String fallback = '操作失败'}) {
    final status = data['status'];
    final err = data['error'];
    if (status != null &&
        !const <String>{'ok', 'success', '1'}.contains(status.toString().toLowerCase())) {
      throw JmException(
        (data['msg'] ?? data['error'] ?? fallback).toString(),
        'status=$status',
      );
    }
    if (_hasError(err)) {
      throw JmException((data['msg'] ?? err).toString());
    }
  }

  /// 点赞（POST /like，幂等语义的写操作，按官方不重试）。
  Future<void> likeAlbum(String albumId) async {
    _requireLogin();
    final data = await _postData('/like', <String, String>{'id': albumId});
    _checkUserActionData(data);
  }

  /// 收藏 Toggle（POST /favorite）。非幂等：禁止自动重试，期望不符时只回滚一次。
  Future<String> toggleFavoriteAlbum(
    String albumId, {
    required String expectedType,
  }) async {
    _requireLogin();
    final data = await _postData('/favorite', <String, String>{'aid': albumId});
    _requireStatusOk(data, fallback: '收藏失败');
    final actual = (data['type'] ?? '').toString();
    final msg = (data['msg'] ?? '').toString();
    if (actual == expectedType) return msg;
    if (actual != 'add' && actual != 'remove') {
      throw JmException('收藏操作不符合预期，期望 [$expectedType]，实际为 [$actual]${msg.isEmpty ? '' : '：$msg'}');
    }
    // 服务端已翻转，只再请求一次回滚，校验后报错，绝不自动重试。
    final expectedRollback = actual == 'add' ? 'remove' : 'add';
    Map<String, dynamic> rollbackData;
    try {
      rollbackData = await _postData('/favorite', <String, String>{'aid': albumId});
    } catch (e) {
      throw JmException(
        '收藏操作不符合预期（期望 [$expectedType]，实际为 [$actual]），且自动回滚请求失败：$e',
      );
    }
    final rbStatus = (rollbackData['status'] ?? '').toString();
    final rbType = (rollbackData['type'] ?? '').toString();
    if (rbStatus != 'ok' || rbType != expectedRollback) {
      throw JmException(
        '收藏操作不符合预期（期望 [$expectedType]，实际为 [$actual]），且自动回滚失败'
        '（期望回滚为 [$expectedRollback]，实际 status=[$rbStatus], type=[$rbType]）',
      );
    }
    throw JmException(
      '收藏操作不符合预期，期望 [$expectedType]，实际为 [$actual]（已自动回滚还原收藏状态）'
      '${msg.isEmpty ? '' : '：$msg'}',
    );
  }

  Future<JmFavoritePage> favoriteFolder({
    int page = 1,
    String folderId = '0',
    String order = 'mr',
  }) async {
    _requireLogin();
    // 移动端读取收藏列表/收藏夹是 GET /favorite（POST /favorite_folder 只用于增删改/移动）。
    final j = await _getData(
      '/favorite',
      query: <String, String>{
        'page': '$page',
        'folder_id': folderId,
        'o': order,
      },
    );
    final items = _briefsOf(j['list'] ?? j['content'] ?? const <Object?>[]);
    final folders = <JmFavoriteFolder>[];
    final fl = j['folder_list'];
    if (fl is List) {
      for (final e in fl) {
        if (e is! Map) continue;
        final m = _asStringMap(e);
        final fid = (m['FID'] ?? m['fid'] ?? m['id'] ?? m['0'] ?? '').toString();
        final name = (m['name'] ?? m['2'] ?? m['title'] ?? '').toString();
        if (fid.isEmpty) continue;
        folders.add(
          JmFavoriteFolder(
            id: fid,
            name: name.isEmpty ? '收藏夹 $fid' : name,
            count: _asInt(m['count'] ?? m['total'] ?? m['album_count']),
          ),
        );
      }
    }
    final total = _asInt(j['total'] ?? items.length);
    return JmFavoritePage(total: total, items: items, folders: folders);
  }

  Future<void> _editFavoriteFolder(Map<String, String> form, {String fallback = '收藏夹操作失败'}) async {
    _requireLogin();
    final data = await _postData('/favorite_folder', form);
    _requireStatusOk(data, fallback: fallback);
  }

  Future<void> createFavoriteFolder(String name) async {
    final n = name.trim();
    if (n.isEmpty) throw const JmException('收藏夹名称不能为空');
    await _editFavoriteFolder(<String, String>{'type': 'add', 'folder_name': n});
  }

  Future<void> renameFavoriteFolder(String folderId, String name) async {
    final n = name.trim();
    if (n.isEmpty) throw const JmException('收藏夹名称不能为空');
    await _editFavoriteFolder(<String, String>{
      'type': 'edit',
      'folder_id': folderId,
      'folder_name': n,
    });
  }

  Future<void> deleteFavoriteFolder(String folderId) async {
    await _editFavoriteFolder(<String, String>{
      'type': 'del',
      'folder_id': folderId,
    });
  }

  Future<void> moveFavoriteAlbum(String albumId, String folderId) async {
    if (folderId.isEmpty || folderId == '0') {
      throw const JmException('目标收藏夹无效');
    }
    await _editFavoriteFolder(<String, String>{
      'type': 'move',
      'folder_id': folderId,
      'aid': albumId,
    });
  }

  /// 追更列表（POST /album_tracking，只读可换镜像）。
  Future<JmPage> albumTracking({int page = 1}) async {
    _requireLogin();
    final raw = await _requestRaw(
      '/album_tracking',
      form: <String, String>{'page': '$page'},
      post: true,
      retryMirror: true,
    );
    final items = _briefsOf(raw);
    var total = items.length;
    if (raw is Map) {
      total = _asInt(raw['totalCnt'] ?? raw['total'] ?? total);
    }
    return JmPage(total: total, items: items);
  }

  Future<bool> isAlbumTracked(String albumId) async {
    _requireLogin();
    final raw = await _requestRaw(
      '/album_sertracking',
      query: <String, String>{'id': albumId},
    );
    if (raw is bool) return raw;
    if (raw is num) return raw != 0;
    if (raw is String) return _truthy(raw);
    if (raw is List) return raw.isNotEmpty;
    if (raw is Map) return raw.isNotEmpty;
    return false;
  }

  Future<void> toggleAlbumTracking(String albumId) async {
    _requireLogin();
    final data = await _postData('/album_sertracking', <String, String>{'id': albumId});
    _checkUserActionData(data);
  }

  Future<JmPage> watchList({int page = 1}) async {
    _requireLogin();
    final raw = await _requestRaw(
      '/watch_list',
      query: <String, String>{'page': '$page'},
    );
    final items = _briefsOf(raw);
    var total = items.length;
    if (raw is Map) total = _asInt(raw['total'] ?? total);
    return JmPage(total: total, items: items);
  }

  Future<void> deleteWatchItem(String albumId) async {
    _requireLogin();
    final data = await _postData('/watch_list', <String, String>{'id': albumId});
    _checkUserActionData(data);
  }

  /// 用户资料（/useredit/<uid>），剔除敏感字段并回写基础资料缓存。
  Future<Map<String, dynamic>> userProfile() async {
    _requireLogin();
    final raw = await _requestRaw('/useredit/$_uid');
    final j = raw is Map ? _asStringMap(raw) : <String, dynamic>{};
    j.remove('password');
    j.remove('password_confirm');
    j.remove('passwordConfirm');
    final nick = (j['nickname'] ?? j['fname'] ?? j['username'] ?? '').toString().trim();
    if (nick.isNotEmpty) _nickname = nick;
    final uname = (j['username'] ?? '').toString().trim();
    if (uname.isNotEmpty) _username = uname;
    final mail = (j['email'] ?? '').toString().trim();
    if (mail.isNotEmpty) _email = mail;
    final ph = (j['photo'] ?? '').toString().trim();
    if (ph.isNotEmpty) _photo = ph;
    if (j.containsKey('coin')) _coin = _asInt(j['coin']);
    final lv = (j['level_name'] ?? '').toString().trim();
    if (lv.isNotEmpty) _levelName = lv;
    await _saveAccount();
    return j;
  }

  Future<List<String>> favoriteTags() async {
    _requireLogin();
    final raw = await _requestRaw('/tags_favorite');
    Object? list = raw;
    if (list is Map) list = list['list'] ?? list['content'] ?? list['data'];
    final out = <String>[];
    if (list is List) {
      for (final e in list) {
        String t;
        if (e is Map) {
          final m = _asStringMap(e);
          t = (m['tag'] ?? m['name'] ?? '').toString().trim();
        } else {
          t = e.toString().trim();
        }
        if (t.isNotEmpty && !out.contains(t)) out.add(t);
      }
    }
    return out;
  }

  Future<void> updateFavoriteTags(List<String> tags, String action) async {
    _requireLogin();
    if (action != 'add' && action != 'remove') {
      throw JmException('不支持的标签收藏操作: $action，仅支持 add 或 remove');
    }
    final clean = tags.map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    if (clean.isEmpty) throw const JmException('标签不能为空');
    final data = await _postData('/tags_favorite_update', <String, String>{
      'type': action,
      'tags': clean.join(','),
    });
    _checkUserActionData(data);
  }

  Future<JmCheckinResult> dailyCheckin() async {
    _requireLogin();
    final dailyRaw = await _requestRaw(
      '/daily',
      query: <String, String>{'user_id': _uid},
    );
    final daily = dailyRaw is Map ? _asStringMap(dailyRaw) : <String, dynamic>{};
    final dailyId = (daily['daily_id'] ?? '').toString();
    if (dailyId.isEmpty) {
      throw const JmException('签到失败：签到信息缺少 daily_id');
    }
    final data = await _postData('/daily_chk', <String, String>{
      'user_id': _uid,
      'daily_id': dailyId,
    });
    final msg = (data['msg'] ?? '').toString();
    if (msg.contains('今天已經簽到過了') || msg.contains('今天已经签到过了')) {
      return JmCheckinResult(already: true, msg: msg.isEmpty ? '今天已经签到过了' : msg);
    }
    final status = (data['status'] ?? '').toString().toLowerCase();
    final ok = status == 'ok' ||
        msg.contains('EXP') ||
        msg.contains('Jcoin') ||
        msg.contains('成功') ||
        msg.contains('签到');
    if (!ok) {
      throw JmException('签到失败：${msg.isEmpty ? data : msg}');
    }
    return JmCheckinResult(already: false, msg: msg.isEmpty ? '签到成功' : msg);
  }

  // --------------------------------------------------------------------------
  // 评论
  // --------------------------------------------------------------------------

  Future<JmCommentPage> comments(String albumId, {int page = 1}) async {
    final raw = await _requestRaw(
      '/forum',
      query: <String, String>{
        'mode': 'all',
        'page': '$page',
        'aid': albumId,
      },
    );
    Object? list;
    int total = 0;
    if (raw is Map) {
      list = raw['list'] ?? raw['content'] ?? raw['items'];
      total = _asInt(raw['total'] ?? raw['count'] ?? 0);
    } else if (raw is List) {
      list = raw;
    }
    final items = <JmComment>[];
    if (list is List) {
      for (final e in list) {
        final c = _parseComment(e);
        if (c.id.isNotEmpty || c.content.isNotEmpty) items.add(c);
      }
    }
    if (total <= 0) total = items.length;
    return JmCommentPage(total: total, items: items);
  }

  Future<JmCommentPostResult> addComment(
    String albumId,
    String comment, {
    String? commentId,
  }) async {
    _requireLogin();
    final text = comment.trim();
    if (text.isEmpty) throw const JmException('评论内容不能为空');
    final form = <String, String>{'comment': text, 'aid': albumId};
    if (commentId != null && commentId.trim().isNotEmpty) {
      form['comment_id'] = commentId.trim();
    }
    final data = await _postData('/comment', form);
    _requireStatusOk(data, fallback: '发表评论失败');
    final cid = (data['cid'] ?? data['comment_id'] ?? data['id'] ?? '').toString();
    final msg = (data['msg'] ?? '').toString();
    if (cid.isEmpty && msg.isEmpty && data.isEmpty) {
      throw const JmException('发表评论失败：服务器未返回结果');
    }
    return JmCommentPostResult(cid: cid, msg: msg);
  }

  Future<void> deleteComment(String commentId, {String? albumId}) async {
    _requireLogin();
    if (commentId.trim().isEmpty) throw const JmException('评论 ID 为空');
    final form = <String, String>{'comment_id': commentId.trim()};
    if (albumId != null && albumId.trim().isNotEmpty) {
      form['aid'] = albumId.trim();
    }
    final data = await _postData('/comment_delete', form);
    _checkUserActionData(data);
  }

  // --------------------------------------------------------------------------
  // 图片反混淆
  // --------------------------------------------------------------------------

  /// 取图片反混淆参数（同一个本子/章节缓存一次）。
  final Map<String, int> _scrambleCache = <String, int>{};
  Future<int> scrambleId(String chapterId) async {
    final hit = _scrambleCache[chapterId];
    if (hit != null) return hit;
    try {
      final html = await _getHtml(
        '/chapter_view_template',
        query: <String, String>{
          'id': chapterId,
          'mode': 'vertical',
          'page': '0',
          'app_img_shunt': '1',
          'express': 'off',
          'v': '${DateTime.now().millisecondsSinceEpoch ~/ 1000}',
        },
      );
      final m = _kScrambleIdRe.firstMatch(html);
      final v = int.tryParse(m?.group(1) ?? '') ?? kJmScramble220980;
      _scrambleCache[chapterId] = v;
      return v;
    } catch (_) {
      return kJmScramble220980;
    }
  }
}

/// 计算 JM 图片被切成的横向条带数（0 = 未混淆）。
int jmScrambleNum(int scrambleId, int aid, String filename) {
  if (aid < scrambleId) return 0;
  if (aid < kJmScramble268850) return 10;
  final x = aid < kJmScramble421926 ? 10 : 8;
  final name = filename.replaceAll(_kFileExtRe, '');
  final h = md5.convert(utf8.encode('$aid$name')).toString();
  final code = h.codeUnitAt(h.length - 1);
  return (code % x) * 2 + 2;
}

// ---------------- 纯 Dart AES-256-ECB 解密（不引第三方包） ----------------

const List<int> _sbox = <int>[
  0x63,0x7c,0x77,0x7b,0xf2,0x6b,0x6f,0xc5,0x30,0x01,0x67,0x2b,0xfe,0xd7,0xab,0x76,
  0xca,0x82,0xc9,0x7d,0xfa,0x59,0x47,0xf0,0xad,0xd4,0xa2,0xaf,0x9c,0xa4,0x72,0xc0,
  0xb7,0xfd,0x93,0x26,0x36,0x3f,0xf7,0xcc,0x34,0xa5,0xe5,0xf1,0x71,0xd8,0x31,0x15,
  0x04,0xc7,0x23,0xc3,0x18,0x96,0x05,0x9a,0x07,0x12,0x80,0xe2,0xeb,0x27,0xb2,0x75,
  0x09,0x83,0x2c,0x1a,0x1b,0x6e,0x5a,0xa0,0x52,0x3b,0xd6,0xb3,0x29,0xe3,0x2f,0x84,
  0x53,0xd1,0x00,0xed,0x20,0xfc,0xb1,0x5b,0x6a,0xcb,0xbe,0x39,0x4a,0x4c,0x58,0xcf,
  0xd0,0xef,0xaa,0xfb,0x43,0x4d,0x33,0x85,0x45,0xf9,0x02,0x7f,0x50,0x3c,0x9f,0xa8,
  0x51,0xa3,0x40,0x8f,0x92,0x9d,0x38,0xf5,0xbc,0xb6,0xda,0x21,0x10,0xff,0xf3,0xd2,
  0xcd,0x0c,0x13,0xec,0x5f,0x97,0x44,0x17,0xc4,0xa7,0x7e,0x3d,0x64,0x5d,0x19,0x73,
  0x60,0x81,0x4f,0xdc,0x22,0x2a,0x90,0x88,0x46,0xee,0xb8,0x14,0xde,0x5e,0x0b,0xdb,
  0xe0,0x32,0x3a,0x0a,0x49,0x06,0x24,0x5c,0xc2,0xd3,0xac,0x62,0x91,0x95,0xe4,0x79,
  0xe7,0xc8,0x37,0x6d,0x8d,0xd5,0x4e,0xa9,0x6c,0x56,0xf4,0xea,0x65,0x7a,0xae,0x08,
  0xba,0x78,0x25,0x2e,0x1c,0xa6,0xb4,0xc6,0xe8,0xdd,0x74,0x1f,0x4b,0xbd,0x8b,0x8a,
  0x70,0x3e,0xb5,0x66,0x48,0x03,0xf6,0x0e,0x61,0x35,0x57,0xb9,0x86,0xc1,0x1d,0x9e,
  0xe1,0xf8,0x98,0x11,0x69,0xd9,0x8e,0x94,0x9b,0x1e,0x87,0xe9,0xce,0x55,0x28,0xdf,
  0x8c,0xa1,0x89,0x0d,0xbf,0xe6,0x42,0x68,0x41,0x99,0x2d,0x0f,0xb0,0x54,0xbb,0x16,
];

final List<int> _invSbox = () {
  final inv = List<int>.filled(256, 0);
  for (var i = 0; i < 256; i++) {
    inv[_sbox[i]] = i;
  }
  return inv;
}();

Uint8List _aes256EcbDecrypt(Uint8List input, Uint8List key) {
  if (input.length % 16 != 0) {
    throw const JmException('密文长度不是 16 的倍数');
  }
  final w = _expandKey256(key);
  final out = Uint8List(input.length);
  for (var off = 0; off < input.length; off += 16) {
    final block = Uint8List.sublistView(input, off, off + 16);
    final dec = _decryptBlock(block, w);
    out.setRange(off, off + 16, dec);
  }
  return out;
}

List<int> _expandKey256(Uint8List key) {
  const nk = 8;
  const nr = 14;
  final w = List<int>.filled(4 * (nr + 1), 0);
  for (var i = 0; i < nk; i++) {
    w[i] = (key[4 * i] << 24) |
        (key[4 * i + 1] << 16) |
        (key[4 * i + 2] << 8) |
        key[4 * i + 3];
  }
  const rcon = <int>[0x01,0x02,0x04,0x08,0x10,0x20,0x40,0x80,0x1b,0x36];
  for (var i = nk; i < w.length; i++) {
    var temp = w[i - 1];
    if (i % nk == 0) {
      temp = ((temp << 8) | (temp >>> 24)) & 0xffffffff;
      temp = _subWord(temp) ^ (rcon[i ~/ nk - 1] << 24);
    } else if (i % nk == 4) {
      temp = _subWord(temp);
    }
    w[i] = (w[i - nk] ^ temp) & 0xffffffff;
  }
  return w;
}

int _subWord(int v) {
  return (_sbox[(v >>> 24) & 0xff] << 24) |
      (_sbox[(v >>> 16) & 0xff] << 16) |
      (_sbox[(v >>> 8) & 0xff] << 8) |
      _sbox[v & 0xff];
}

int _gmul(int a, int b) {
  var p = 0;
  for (var i = 0; i < 8; i++) {
    if ((b & 1) != 0) p ^= a;
    final hi = a & 0x80;
    a = (a << 1) & 0xff;
    if (hi != 0) a ^= 0x1b;
    b >>= 1;
  }
  return p;
}

void _addRoundKey(Uint8List s, List<int> w, int round) {
  for (var c = 0; c < 4; c++) {
    final word = w[round * 4 + c];
    for (var r = 0; r < 4; r++) {
      s[c * 4 + r] ^= (word >>> (24 - 8 * r)) & 0xff;
    }
  }
}

void _invShiftRows(Uint8List s) {
  final t = Uint8List.fromList(s);
  for (var c = 0; c < 4; c++) {
    for (var r = 0; r < 4; r++) {
      s[c * 4 + r] = t[((c - r) & 3) * 4 + r];
    }
  }
}

void _invSubBytes(Uint8List s) {
  for (var i = 0; i < 16; i++) {
    s[i] = _invSbox[s[i]];
  }
}

void _invMixColumns(Uint8List s) {
  for (var c = 0; c < 4; c++) {
    final i = c * 4;
    final a0 = s[i], a1 = s[i + 1], a2 = s[i + 2], a3 = s[i + 3];
    s[i] = _gmul(a0, 14) ^ _gmul(a1, 11) ^ _gmul(a2, 13) ^ _gmul(a3, 9);
    s[i + 1] = _gmul(a0, 9) ^ _gmul(a1, 14) ^ _gmul(a2, 11) ^ _gmul(a3, 13);
    s[i + 2] = _gmul(a0, 13) ^ _gmul(a1, 9) ^ _gmul(a2, 14) ^ _gmul(a3, 11);
    s[i + 3] = _gmul(a0, 11) ^ _gmul(a1, 13) ^ _gmul(a2, 9) ^ _gmul(a3, 14);
  }
}

Uint8List _decryptBlock(Uint8List block, List<int> w) {
  final s = Uint8List.fromList(block);
  _addRoundKey(s, w, 14);
  for (var round = 13; round >= 1; round--) {
    _invShiftRows(s);
    _invSubBytes(s);
    _addRoundKey(s, w, round);
    _invMixColumns(s);
  }
  _invShiftRows(s);
  _invSubBytes(s);
  _addRoundKey(s, w, 0);
  return s;
}
