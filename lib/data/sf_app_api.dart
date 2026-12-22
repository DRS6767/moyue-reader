/// 菠萝包（SF / sfacg）App API 通道。
///
/// 【为什么需要这一层：它把 HttpOnly 那道墙整个绕开了】
/// 之前走的是网页登录 + WebView 里发 fetch 的路子。那条路能用，但有三个硬伤：
///   1. 用户在网页里登录要过腾讯滑块（`TencentCaptcha('199112563', …)`），
///      手机上在内嵌 WebView 里拖动滑块，体验极差；
///   2. 只有 `m.sfacg.com` 那个 WebView 有票，其它任何抓取都得排队等它醒过来；
///   3. VIP 章节根本不是文本，网页只返一张「请订阅」的提示图（MD5 固定）。
///
/// App API 是官方客户端的接口，`POST /sessions` 用账号密码直接换
/// `.SFCommunity` + `session_APP` 两个 Cookie，**返回体里能读到，不走 HttpOnly**。
/// 拿到之后 Dart 的 HttpClient 自己就能带着它请求，不需要任何 WebView。
///
/// 【签名的三层】
///   ① `Authorization: Basic` + `Accept: application/vnd.sfacg.api+json;version=1`
///      —— 固定协议常量，见 [_apiUser] / [_apiPassword]。
///   ② `SFSecurity` 头 —— 101 字符变换签名，盐按客户端版本不同（见 [_salt]）。
///   ③ `User-Agent` —— `boluobao/<版本>(android;<sdk>)/<厂商>/<设备id>/<渠道>`，
///      其中设备 id 必须与登记时上报的一致，渠道要先用登记接口问出来。
///
/// 【只带 ② 不登记设备会怎样】
/// 实测：`/sessions` 与 `/novels/<id>` 能过，`/Chaps/<id>` 一律
/// `401 errorCode=507 没有访问接口的权限`。必须先 `POST /user/androiddeviceinfos`
/// 登记这台设备，之后再补一次登录态登记 + 激活，正文接口才放行。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

import '../core/atomic_io.dart';
import 'api_content_native.dart';
import 'chapter_error.dart';
import 'models.dart';
import 'source_cookies.dart';

/// 官方 App 版本号。UA 与签名都跟着它走，改一个就要改全部。
const String kSfAppVersion = '5.2.84';

/// 当前版本的 `SFSecurity` 盐值。
const String _salt = r'lPQDb9AKO7$LjkPG';

/// App API 的 Basic 认证凭据（官方客户端的固定常量，非个人账号）。
const String _apiUser = 'androiduser';
const String _apiPassword = r'1a#$51-yt69;*Acv@qxq';

const String _accept = 'application/vnd.sfacg.api+json;version=1';
const String _apiHost = 'https://api.sfacg.com';

/// 设备登记用的包名。
const String _package = 'com.sfacg';

/// 模拟设备的画像，与官方 App 的请求指纹对齐。
///
/// 这些值不参与业务，只用于「像一台真机」：厂商决定 UA 最后一段的候选渠道，
/// sdk/build 进 originUa 与 webViewUA，登记时一并上报。
const String _mfr = 'vivo';
const String _model = 'V2238A';
const String _buildId = 'BP2A.250605.031.A3';
const String _androidRelease = '16';
const int _androidSdk = 36;
const String _abi = 'arm64-v8a';
const String _webViewVersion = '138.0.7204.179';

String get _originUa =>
    'Dalvik/2.1.0 (Linux; U; Android $_androidRelease; $_model Build/$_buildId)';

String get _webViewUa =>
    'Mozilla/5.0 (Linux; Android $_androidRelease; $_model Build/$_buildId; wv) '
    'AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 '
    'Chrome/$_webViewVersion Mobile Safari/537.36';

/// 101 字符变换签名（v2）。
///
/// 步骤照官方客户端反推，四段掩码长度 13/16/36/36 是硬编码的：
///   1. nonce 重复 4 次，用第 1~4 字节对 36 取模当作四段的起点；
///   2. `timestamp + salt + deviceId + nonce` 共 101 字节，与掩码逐字节取均值；
///   3. 按 `[65:]+[0:13]+[29:65]+[13:29]` 重排；
///   4. 落在数字/字母空隙里的字节 +19（跨到下一个可打印区），其余原样；
///   5. MD5 转大写。
///
/// nonce 与 deviceId 都必须是 36 字符的 UUID，长度不对直接抛——静默算出一个
/// 错签名只会得到一句「没有访问接口的权限」，排查成本比直接报错高得多。
String sfSign(String nonce, int timestampMillis, String deviceId) {
  final n = nonce.toUpperCase();
  final d = deviceId.toUpperCase();
  if (n.length != 36 || d.length != 36) {
    throw ArgumentError('SFSecurity 签名需要 36 字符的 nonce 与设备编号');
  }
  final ts = '$timestampMillis';
  if (ts.length != 13) {
    throw ArgumentError('SFSecurity 签名需要 13 位毫秒时间戳');
  }

  final repeated = List<int>.generate(144, (i) => n.codeUnitAt(i % 36));
  const sizes = [13, 16, 36, 36];
  final mask = <int>[];
  for (var i = 0; i < 4; i++) {
    final start = repeated[i + 1] % 36;
    mask.addAll(repeated.sublist(start, start + sizes[i]));
  }

  final source = utf8.encode('$ts$_salt$d$n');
  if (source.length != 101) {
    throw StateError('签名源串长度应为 101，实际 ${source.length}');
  }

  var mixed = List<int>.generate(101, (i) => (source[i] + mask[i]) ~/ 2);
  mixed = [
    ...mixed.sublist(65),
    ...mixed.sublist(0, 13),
    ...mixed.sublist(29, 65),
    ...mixed.sublist(13, 29),
  ];
  for (var i = 0; i < mixed.length; i++) {
    var v = mixed[i];
    if (v < 0x30) {
      v += 12;
      if (v > 0x39) v += 7;
    } else if ((v > 0x39 && v < 0x41) || (v > 0x5A && v < 0x61)) {
      v += 19;
    }
    mixed[i] = v & 0xFF;
  }
  return crypto.md5.convert(mixed).toString().toUpperCase();
}

/// 一台设备的身份。一次安装内保持稳定，登记结果跨启动复用。
class SfDevice {
  SfDevice({required this.id, this.channel = ''});

  /// 小写 UUID，参与 UA 与签名。
  final String id;

  /// 登记接口返回的渠道（`VIVO` 之类）。空的时候 UA 最后一段用厂商大写名。
  String channel;

  String get userAgent {
    final m = _mfr.toUpperCase();
    final ch = channel.isEmpty ? m : channel;
    return 'boluobao/$kSfAppVersion(android;$_androidSdk)/$m/$id/$ch';
  }

  Map<String, Object?> get toJson => {'id': id, 'channel': channel};

  static SfDevice? fromJson(Object? j) {
    if (j is! Map) return null;
    final id = '${j['id'] ?? ''}'.trim();
    if (id.length != 36) return null;
    return SfDevice(id: id, channel: '${j['channel'] ?? ''}'.trim());
  }
}

/// 登录后的 App 会话：两个 Cookie + 设备。
class SfSession {
  const SfSession({
    required this.device,
    required this.community,
    required this.appSession,
    required this.accountName,
  });

  final SfDevice device;

  /// `.SFCommunity` 的 Cookie 值（带前导点，是这个 Cookie 的名字）。
  final String community;

  /// `session_APP` 的 Cookie 值。
  final String appSession;

  /// 登录接口回来的昵称，用于在界面上确认「登录的是哪个号」。
  final String accountName;

  String get cookieHeader => '.SFCommunity=$community; session_APP=$appSession';

  Map<String, Object?> toJson() => {
    'device': device.toJson,
    'community': community,
    'app': appSession,
    'name': accountName,
  };

  static SfSession? fromJson(Object? j) {
    if (j is! Map) return null;
    final dev = SfDevice.fromJson(j['device']);
    final c = '${j['community'] ?? ''}'.trim();
    final a = '${j['app'] ?? ''}'.trim();
    if (dev == null || c.isEmpty || a.isEmpty) return null;
    return SfSession(
      device: dev,
      community: c,
      appSession: a,
      accountName: '${j['name'] ?? ''}'.trim(),
    );
  }
}

/// 正文恢复字典：App 正文对每个汉字做了一次固定单字替换（形近/同音字），
/// 按字典换回来即可。字典是全局固定的，不随账号或章节变。
class SfContentDictionary {
  SfContentDictionary._(this._map) {
    for (final e in _map.entries) {
      _unitMap[e.key.codeUnitAt(0)] = e.value.codeUnitAt(0);
    }
  }

  final Map<String, String> _map;
  final Map<int, int> _unitMap = <int, int>{};

  static SfContentDictionary? _instance;
  static Future<SfContentDictionary?>? _loading;

  /// 字典原文的读取方式，由宿主注入。
  ///
  /// 【为什么不让本文件直接读 assets】
  /// 这一层要保持**纯 Dart**（只用 dart:io / dart:convert），否则
  /// `tool/` 下那些 `dart run` 的探针脚本一 import 它就编译不过
  /// （`rootBundle` 在非 Flutter 环境里连常量求值都过不去）。
  /// 所以由 Flutter 侧（`main.dart`）注入一个读 asset 的实现，
  /// 探针脚本注入一个读文件的实现。
  static Future<String> Function()? loader;

  static SfContentDictionary? get instance => _instance;

  /// 载入一次。失败返回 null（正文会以密文原样给出，界面上能看出来）。
  static Future<SfContentDictionary?> load() {
    if (_instance != null) return Future.value(_instance);
    return _loading ??= _load().whenComplete(() => _loading = null);
  }

  /// 直接从 JSON 构造（探针脚本用，省一次文件读取）。
  static SfContentDictionary? fromJson(String raw) {
    try {
      final j = jsonDecode(raw);
      if (j is! Map) return null;
      final m = <String, String>{};
      j.forEach((k, v) {
        final key = '$k';
        final val = '$v';
        // 只收「单字 → 单字」的条目：多字条目会让替换长度错位
        if (key.length == 1 && val.length == 1) m[key] = val;
      });
      if (m.isEmpty) return null;
      // Android 上顺手把映射装进 Rust（失败/旧 so 静默忽略，decodeToParagraphs
      // 会自动回落 Dart 路径）。
      nativeSfSetDict(m);
      return _instance = SfContentDictionary._(m);
    } catch (_) {
      return null;
    }
  }

  static Future<SfContentDictionary?> _load() async {
    final read = loader;
    if (read == null) return null;
    try {
      return fromJson(await read());
    } catch (_) {
      return null;
    }
  }

  int get length => _map.length;

  String decode(String text) {
    final n = text.length;
    if (n == 0) return text;
    final units = Uint16List(n);
    var changed = false;
    for (var i = 0; i < n; i++) {
      final u = text.codeUnitAt(i);
      final m = _unitMap[u];
      if (m != null) {
        units[i] = m;
        changed = true;
      } else {
        units[i] = u;
      }
    }
    return changed ? String.fromCharCodes(units) : text;
  }

  /// 解密后直接按段切分：Android 上走 Rust（字典替换 + 分段一次完成），
  /// 失败回落 [decode] + [_splitParagraphs]。
  List<String> decodeToParagraphs(String text) {
    final fast = nativeSfDecodeLines(text);
    if (fast != null) return fast;
    return SfApi._splitParagraphs(decode(text));
  }
}

/// 一次 App API 请求的结果。
class SfReply {
  const SfReply(
    this.http,
    this.httpCode,
    this.errorCode,
    this.message,
    this.data,
  );

  final int http;
  final int httpCode;
  final int errorCode;
  final String message;

  /// 已拆掉 `status` 信封的 `data`。
  final Object? data;

  bool get ok => http >= 200 && http < 300 && httpCode >= 200 && httpCode < 300;

  @override
  String toString() =>
      'HTTP $http / httpCode=$httpCode / errorCode=$errorCode $message';
}

/// 菠萝包 App API 客户端。
class SfApi {
  SfApi._();

  static final SfApi instance = SfApi._();

  final Random _rand = Random.secure();

  /// 当前登录态。null = 没登录过。
  SfSession? _session;
  SfSession? get session => _session;

  /// 登记过的设备（未登录时也要用它签名）。
  SfDevice? _device;
  SfDevice get device => _device ??= _newDevice();

  File? _file;

  /// App 启动时调用一次。之前的登录态与设备都会在这里读回来。
  Future<void> init(Directory dir) async {
    _file = File('${dir.path}/sf_app_session.json');
    try {
      if (!await _file!.exists()) return;
      final j = jsonDecode(await _file!.readAsString());
      if (j is! Map) return;
      _device = SfDevice.fromJson(j['device']) ?? _device;
      _session = SfSession.fromJson(j);
    } catch (_) {
      // 文件坏了就当没登录，不要让一个 JSON 挡住启动
    }
  }

  /// 从已保存的 Cookie 里捞会话（迁移用：网页登录时期存的 Cookie 虽然少了
  /// HttpOnly 那部分，但 `.SFCommunity` / `session_APP` 有时也在里面）。
  ///
  /// 这里**不**主动去猜：网页登录拿到的 `session_PC` 与 App 的 `session_APP`
  /// 不是同一套票据，混用会被判成未登录。只有两者都在且真能用才算数。
  Future<void> adoptFromSourceCookies() async {
    if (_session != null) return;
    final h = SourceCookies.cookiesOf('sfacg.com');
    final c = h['.SFCommunity'];
    final a = h['session_APP'];
    if (c == null || a == null || c.isEmpty || a.isEmpty) return;
    _session = SfSession(
      device: device,
      community: c,
      appSession: a,
      accountName: '',
    );
    await _save();
  }

  SfDevice _newDevice() {
    final r = _rand;
    String hex(int n) =>
        List.generate(n, (_) => r.nextInt(16).toRadixString(16)).join();
    // v4 UUID 的固定位：第 13 位 4，第 17 位取 8/9/a/b
    final id =
        '${hex(8)}-${hex(4)}-4${hex(3)}-'
        '${(8 + r.nextInt(4)).toRadixString(16)}${hex(3)}-${hex(12)}';
    return SfDevice(id: id);
  }

  Future<void> _save() async {
    final f = _file;
    if (f == null) return;
    try {
      final payload = <String, Object?>{'device': device.toJson};
      final s = _session;
      if (s != null) payload.addAll(s.toJson());
      await atomicWriteString(f, jsonEncode(payload));
    } catch (_) {}
  }

  /// 登录：换账号密码为 App 会话，并完成设备登记。
  ///
  /// 顺序不能改，也不能省：先匿名登记一次设备（拿到渠道）→ 登录 →
  /// 用账号补一次登记 → 激活。少了最后三步，`/Chaps/` 一律 507。
  Future<SfSession> login(String username, String password) async {
    final dev = device;
    await _registerAnonymous(dev);

    final ts = DateTime.now().millisecondsSinceEpoch;
    final nonce = _uuid();
    final r = await _send(
      'POST',
      '/sessions',
      device: dev,
      nonce: nonce,
      ts: ts,
      jsonBody: {'username': username, 'password': password, 'shuMeiId': ''},
      withSession: false,
      captureCookies: true,
    );
    if (!r.ok) {
      throw ChapterAccessException(
        _loginNote(r),
        blocker: ChapterBlocker.login,
      );
    }
    final ck = _lastCookies;
    final community = ck['.SFCommunity'];
    final app = ck['session_APP'];
    if (community == null || app == null) {
      throw const ChapterAccessException(
        '登录接口没有返回会话票据（.SFCommunity / session_APP）',
        blocker: ChapterBlocker.login,
      );
    }

    final data = r.data;
    final name = data is Map
        ? '${data['nickName'] ?? data['userName'] ?? ''}'
        : '';
    _session = SfSession(
      device: dev,
      community: community,
      appSession: app,
      accountName: name.trim(),
    );

    // 登录后的完整登记 + 激活。失败不抛：会话已经拿到，
    // 万一站点不要求，正文照样能读；真读不到会在正文那一步报得更准。
    await _registerWithAccount(dev);
    await _save();
    return _session!;
  }

  Future<void> logout() async {
    _session = null;
    await _save();
  }

  /// 匿名设备登记：`POST /user/androiddeviceinfos`，再问一次渠道。
  Future<void> _registerAnonymous(SfDevice dev) async {
    final ok = await _send(
      'POST',
      '/user/androiddeviceinfos',
      device: dev,
      nonce: _uuid(),
      ts: DateTime.now().millisecondsSinceEpoch,
      jsonBody: _deviceBody(dev, 0, withPush: true),
      withSession: false,
    );
    if (!ok.ok) return;
    final info = await _send(
      'GET',
      '/user/androiddeviceinfos',
      device: dev,
      nonce: _uuid(),
      ts: DateTime.now().millisecondsSinceEpoch,
      query: {'deviceId': dev.id, 'package': _package},
      withSession: false,
    );
    if (info.ok && info.data is Map) {
      final ch = '${(info.data as Map)['initChannel'] ?? ''}'.trim();
      if (ch.isNotEmpty) dev.channel = ch;
    }
  }

  /// 登录态补登记 + 激活。`accountId` 从 `/user` 取。
  Future<void> _registerWithAccount(SfDevice dev) async {
    final me = await _send(
      'GET',
      '/user',
      device: dev,
      nonce: _uuid(),
      ts: DateTime.now().millisecondsSinceEpoch,
    );
    var accountId = 0;
    if (me.ok && me.data is Map) {
      final v = (me.data as Map)['accountId'];
      if (v is int) accountId = v;
    }
    if (dev.channel.isEmpty) {
      final info = await _send(
        'GET',
        '/user/androiddeviceinfos',
        device: dev,
        nonce: _uuid(),
        ts: DateTime.now().millisecondsSinceEpoch,
        query: {'deviceId': dev.id, 'package': _package},
      );
      if (info.ok && info.data is Map) {
        dev.channel = '${(info.data as Map)['initChannel'] ?? ''}'.trim();
      }
    }
    await _send(
      'POST',
      '/user/androiddeviceinfos',
      device: dev,
      nonce: _uuid(),
      ts: DateTime.now().millisecondsSinceEpoch,
      jsonBody: _deviceBody(dev, accountId, withPush: true, manufacturer: true),
    );
    await _send(
      'POST',
      '/user/androiddeviceinfos/conversions',
      device: dev,
      nonce: _uuid(),
      ts: DateTime.now().millisecondsSinceEpoch,
      jsonBody: {
        'originUA': _originUa,
        'webViewUA': _webViewUa,
        'action': 'active',
      },
    );
  }

  Map<String, Object?> _deviceBody(
    SfDevice dev,
    int accountId, {
    bool withPush = false,
    bool manufacturer = false,
  }) {
    final body = <String, Object?>{
      'originUa': _originUa,
      'accountId': accountId,
      'package': _package,
      'webViewUA': _webViewUa,
      'abi': _abi,
      'deviceId': dev.id,
      'version': kSfAppVersion,
    };
    if (withPush)
      body['pushInfo'] = [
        {'channelName': 'umeng'},
      ];
    if (manufacturer) body['manufacturer'] = _mfr;
    return body;
  }

  /// 相邻两次 `/Chaps/` 之间的最小间隔。
  ///
  /// 整本下载是 748 次连续请求，中间没有一次「用户思考时间」。
  /// 官方客户端翻章是人手速度，我们的循环打过去快得多，很容易被限流
  /// （表现为 `errorCode=416` 或直接 429/风控页），而限流又在时间上连成片：
  /// 一旦开始被拒，后面几百章会一片片跳过，用户看到的是「下载了 5 章就停」。
  ///
  /// 参考实现里同样有节流（`request_interval_ms`），这里取 260ms：
  /// 748 章约 3 分钟，慢得可接受，但比被限流后重跑整本划算得多。
  static const int kChapterIntervalMs = 260;

  int _lastChapterAt = 0;

  /// 让相邻两次正文请求至少隔 [kChapterIntervalMs]。
  /// 只节流正文：目录和登录是一次性的，给它们加延迟只会拖慢打开页面。
  Future<void> _pace() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final wait = kChapterIntervalMs - (now - _lastChapterAt);
    if (_lastChapterAt != 0 && wait > 0) {
      await Future<void>.delayed(Duration(milliseconds: wait));
    }
    _lastChapterAt = DateTime.now().millisecondsSinceEpoch;
  }

  /// 章节正文。返回已解码的行列表；付费章未购买时抛 [ChapterAccessException]。
  Future<List<String>> chapter(int chapId, {String title = ''}) async {
    await _pace();
    final r = await _send(
      'GET',
      '/Chaps/$chapId',
      device: device,
      nonce: _uuid(),
      ts: DateTime.now().millisecondsSinceEpoch,
      query: {
        'expand': 'content,expand.content,isContentEncrypted,needFireMoney',
      },
    );
    if (!r.ok) {
      throw _chapterError(r, title: title);
    }
    final data = r.data;
    if (data is! Map) {
      throw const ChapterAccessException('正文接口返回了空数据');
    }
    final expand = data['expand'];
    var raw = '';
    final c1 = data['content'];
    if (c1 is String) raw += c1;
    if (expand is Map) {
      final c2 = expand['content'];
      if (c2 is String) raw += c2;
    }
    if (raw.trim().isEmpty) {
      throw const ChapterAccessException('正文接口返回的正文为空');
    }
    var text = raw;
    final encrypted =
        expand is Map &&
        (expand['isContentEncrypted'] == true ||
            expand['isContentEncrypted'] == 1);
    if (encrypted) {
      final dic = await SfContentDictionary.load();
      if (dic == null) {
        throw const ChapterAccessException('这一章是加密正文，但恢复字典没载入：请重启应用后重试');
      }
      return dic.decodeToParagraphs(text);
    }
    return _splitParagraphs(text);
  }

  /// 章节列表（目录）。带上 needFireMoney，界面可以直接标出付费章。
  Future<List<SfChapterRef>> catalog(String novelId) async {
    final r = await _send(
      'GET',
      '/novels/$novelId/dirs',
      device: device,
      nonce: _uuid(),
      ts: DateTime.now().millisecondsSinceEpoch,
      query: {'expand': 'originNeedFireMoney,needFireMoney'},
    );
    if (!r.ok) {
      throw ChapterAccessException('读取目录失败：${r.message}');
    }
    final data = r.data;
    if (data is! Map) return const [];
    final vols = data['volumeList'];
    if (vols is! List) return const [];
    final out = <SfChapterRef>[];
    for (final v in vols) {
      if (v is! Map) continue;
      final vname = '${v['title'] ?? ''}'.trim();
      final list = v['chapterList'];
      if (list is! List) continue;
      for (final c in list) {
        if (c is! Map) continue;
        final id = c['chapId'];
        if (id is! int) continue;
        final need = c['needFireMoney'];
        // `isVip` 才是权威判据：`needFireMoney` 在没带
        // `expand=originNeedFireMoney` 时会是 0，连付费章也报 0。
        // 两者取「任一为真」——宁可把一章认成付费（读不到会明确报错），
        // 也别把付费章当免费（会静默给出加密乱码）。
        out.add(
          SfChapterRef(
            chapId: id,
            title: '${c['title'] ?? ''}'.trim(),
            volume: vname,
            needFireMoney: need is int ? need : 0,
            isVip: c['isVip'] == true,
          ),
        );
      }
    }
    return out;
  }

  // ---------------------------------------------------------------------------

  Map<String, String> _lastCookies = const {};

  Future<SfReply> _send(
    String method,
    String path, {
    required SfDevice device,
    required String nonce,
    required int ts,
    Map<String, String>? query,
    Map<String, Object?>? jsonBody,
    bool withSession = true,
    bool captureCookies = false,
  }) async {
    final headers = <String, String>{
      'Accept': _accept,
      'Accept-Charset': 'UTF-8',
      'Authorization':
          'Basic ${base64Encode(utf8.encode('$_apiUser:$_apiPassword'))}',
      'User-Agent': device.userAgent,
      'SFSecurity':
          'nonce=${nonce.toUpperCase()}&timestamp=$ts'
          '&devicetoken=${device.id.toUpperCase()}'
          '&sign=${sfSign(nonce, ts, device.id)}',
    };
    if (jsonBody != null) {
      headers['Content-Type'] = 'application/json; charset=UTF-8';
    }
    final s = _session;
    if (withSession && s != null) headers['Cookie'] = s.cookieHeader;

    var url = '$_apiHost$path';
    if (query != null && query.isNotEmpty) {
      final q = query.entries
          .map(
            (e) =>
                '${Uri.encodeQueryComponent(e.key)}='
                '${Uri.encodeQueryComponent(e.value)}',
          )
          .join('&');
      url = '$url?$q';
    }

    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 12)
      ..userAgent = null;
    try {
      final req = await client.openUrl(method, Uri.parse(url));
      headers.forEach(req.headers.set);
      if (jsonBody != null) {
        final body = utf8.encode(jsonEncode(jsonBody));
        req.headers.contentLength = body.length;
        req.add(body);
      }
      final resp = await req.close().timeout(const Duration(seconds: 25));
      if (captureCookies || withSession) {
        final ck = <String, String>{};
        for (final c in resp.cookies) {
          // Set-Cookie 的 name 不带前导点，存的时候要还原
          final name = c.name.startsWith('.') ? c.name : c.name;
          ck[name] = c.value;
          ck['.${c.name.replaceAll('.', '')}'] = c.value;
        }
        if (cktNotEmptyThenCapture(captureCookies, ck)) _lastCookies = ck;
      }
      final bytes = await resp
          .fold<List<int>>(<int>[], (a, b) => a..addAll(b))
          .timeout(const Duration(seconds: 25));
      final text = utf8.decode(bytes, allowMalformed: true);
      Object? j;
      try {
        j = jsonDecode(text);
      } catch (_) {
        j = null;
      }
      var httpCode = resp.statusCode;
      var errorCode = 0;
      var msg = '';
      Object? data;
      if (j is Map) {
        final st = j['status'];
        if (st is Map) {
          final hc = st['httpCode'];
          final ec = st['errorCode'];
          if (hc is int) httpCode = hc;
          if (ec is int) errorCode = ec;
          msg = '${st['msg'] ?? ''}'.trim();
        }
        data = j['data'];
        if (msg.isEmpty) msg = '${j['msg'] ?? ''}'.trim();
      }
      return SfReply(resp.statusCode, httpCode, errorCode, msg, data);
    } on SocketException catch (e) {
      return SfReply(0, 0, 0, '网络不可达：${e.message}', null);
    } catch (e) {
      return SfReply(0, 0, 0, '请求失败：$e', null);
    } finally {
      client.close(force: true);
    }
  }

  static bool cktNotEmptyThenCapture(bool capture, Map<String, String> ck) =>
      capture && ck.isNotEmpty;

  String _uuid() {
    final r = _rand;
    String hex(int n) =>
        List.generate(n, (_) => r.nextInt(16).toRadixString(16)).join();
    return '${hex(8)}-${hex(4)}-4${hex(3)}-'
            '${(8 + r.nextInt(4)).toRadixString(16)}${hex(3)}-${hex(12)}'
        .toUpperCase();
  }

  String _loginNote(SfReply r) {
    if (r.httpCode == 401 && r.errorCode == 507) {
      return '登录接口拒绝：签名或设备登记没通过（HTTP ${r.httpCode}/${r.errorCode}）';
    }
    if (r.message.isNotEmpty) return '登录失败：${r.message}';
    return '登录失败（HTTP ${r.httpCode}）';
  }

  ChapterAccessException _chapterError(SfReply r, {String title = ''}) {
    final who = title.isEmpty ? '这一章' : '「$title」';
    if (r.httpCode == 401 && r.errorCode == 502) {
      return ChapterAccessException(
        '$who需要登录：账号还没登录菠萝包',
        blocker: ChapterBlocker.login,
      );
    }
    if (r.httpCode == 403) {
      return ChapterAccessException(
        '$who需要购买或订阅：当前账号没有这一章的权限',
        blocker: ChapterBlocker.purchase,
      );
    }
    if (r.httpCode == 401 && r.errorCode == 507) {
      return ChapterAccessException(
        'App 接口拒绝访问（401/507）：设备登记失效，退出登录后重新登录一次',
        blocker: ChapterBlocker.login,
      );
    }
    return ChapterAccessException(
      '$who读取失败：${r.message.isEmpty ? r.toString() : r.message}',
      blocker: ChapterBlocker.blocked,
    );
  }

  /// 正文按行切开：站点的段落用 `\r\n` 或 `\n` 分隔，还有单独的 `\r`。
  static List<String> _splitParagraphs(String text) {
    final lines = <String>[];
    final n = text.length;
    var start = 0;
    var i = 0;
    void push(int end) {
      if (end <= start) return;
      var s = text.substring(start, end);
      if (s.contains('\u00a0')) s = s.replaceAll('\u00a0', ' ');
      s = s.trim();
      if (s.isNotEmpty) lines.add(s);
    }

    while (i < n) {
      final c = text.codeUnitAt(i);
      if (c == 0x0A) {
        push(i);
        i += 1;
        start = i;
      } else if (c == 0x0D) {
        push(i);
        i += (i + 1 < n && text.codeUnitAt(i + 1) == 0x0A) ? 2 : 1;
        start = i;
      } else {
        i += 1;
      }
    }
    push(n);
    return lines;
  }
}

/// 目录里的一章（App API 视角）。
class SfChapterRef {
  const SfChapterRef({
    required this.chapId,
    required this.title,
    required this.volume,
    required this.needFireMoney,
    this.isVip = false,
  });

  final int chapId;
  final String title;
  final String volume;

  /// >1 表示付费章（1 是「1 分钱」的象征性定价，实际也当免费）。
  /// 注意：没带 expand 时这个字段恒为 0，不要单独依赖它。
  final int needFireMoney;

  /// 站点自己标的「这是 VIP 章」。目录接口总会给，比 needFireMoney 可靠。
  final bool isVip;

  bool get paid => isVip || needFireMoney > 1;

  /// 转成书架的 [Chapter]。
  ///
  /// **地址用网页形态 `https://m.sfacg.com/c/<id>/`，不用自定义协议**：
  /// 书架的 toc 会落盘，之后下载、分享、阅读都在别的入口读这份地址。
  /// 之前写的是 `sfapp://chap/<id>`，而取正文那一侧只认 `/c/(\d+)`，
  /// 于是 App 目录建立的书整本取不到正文 —— 详情页能看、下载全失败。
  /// 统一成站点自己的地址，任何一个入口解析都一致。
  Chapter toChapter() => Chapter(
    name: title,
    url: 'https://m.sfacg.com/c/$chapId/',
    volume: volume,
  );
}
