/// 刺猬猫（HBooker / ciweimao）App API 通道。
///
/// 【为什么不用网页抓取那套】
/// 网页端的正文取法是「请求章节页接 Set-Cookie → ajax_get_session_code →
/// get_book_chapter_detail_info」，VIP 章还会变成图片，要在浏览器里拼图 + 解密。
/// 应用内既没有完整的浏览器上下文，也不该为了一章正文去跑 Canvas。
///
/// App API 直接把正文作为加密文本返回：
///   - 外层响应：base64 → AES-256-CBC(key=SHA256(固定 appKey), IV 全零) → JSON；
///   - 正文内容：base64 → AES-256-CBC(key=SHA256(章节 command), IV 全零) → UTF-8。
/// 只要账号登录且已购买，VIP 章同样是文本，不需要 OCR。
///
/// 【版本号的坑】
/// `/setting/get_version` 有时下发 2.9.319、有时下发 2.9.293，后者会被
/// `/book/*` 判成「版本已过期」(200013)。所以启动时取一次版本并选**最高**的
/// 那个，取不到就回退到已知的 [kCwmFallbackVersion]。
///
/// 【登录】
/// `POST /signup/login`，参数是 login_name/passwd（邮箱，不是手机号），
/// 返回 data.login_token 与 data.reader_info.account。后续所有请求都要带上
/// account/login_token/device_token/app_version 这四个公共参数。
/// token 过期码 200100 / 200001 会清掉会话并要求重新登录。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;
import 'package:http/http.dart' as http;

import '../core/atomic_io.dart';
import 'api_content_native.dart';
import 'chapter_error.dart';
import 'cwm_image.dart';
import 'fanqie_crypto.dart';
import 'models.dart';

final RegExp _kHex32Re = RegExp(r'^[0-9a-fA-F]{32}$');

const String kCwmHost = 'https://app.hbooker.com';
const String kCwmWebHost = 'https://www.ciweimao.com';
const String kCwmAppKey = 'zG2nSeEfSHfvTCHy5LCcqtBbQehKNLXn';
const String kCwmFallbackVersion = '2.9.319';
const int kCwmChapterIntervalMs = 260;

/// 网页文本接口针对部分章节返回的错误码：这类章不给文本，只给图片。
const String kCwmNeedImageCode = '400002';

final List<int> _zeroIv = List<int>.filled(16, 0);
final List<int> _cwmEnvelopeKey =
    crypto.sha256.convert(utf8.encode(kCwmAppKey)).bytes;

String _ua(String version) =>
    'Android com.kuangxiangciweimao.novel $version,Pixel,6A,32';

/// 版本号比较：2.9.319 > 2.9.293 > 2.9.29。
int _compareVersion(String a, String b) {
  final pa = a.split('.').map(int.tryParse).toList();
  final pb = b.split('.').map(int.tryParse).toList();
  for (var i = 0; i < pa.length || i < pb.length; i++) {
    final x = i < pa.length ? (pa[i] ?? 0) : 0;
    final y = i < pb.length ? (pb[i] ?? 0) : 0;
    if (x != y) return x.compareTo(y);
  }
  return 0;
}

/// 外层响应解密：base64 → AES-CBC(SHA256(appKey), IV=0) → JSON 文本。
String cwmDecryptEnvelope(String body) {
  final fast = nativeCwmDecryptEnvelope(body);
  if (fast != null) return fast;
  final raw = FqBytes.fromBase64(body.trim());
  return utf8.decode(
    FqBytes.aesCbcDecrypt(raw, _cwmEnvelopeKey, _zeroIv),
    allowMalformed: true,
  );
}

/// 正文解密：base64 → AES-CBC(SHA256(command), IV=0) → UTF-8。
String cwmDecryptContent(String body, String command) {
  final fast = nativeCwmDecryptContent(body, command);
  if (fast != null) return fast;
  final raw = FqBytes.fromBase64(body.trim());
  final key = crypto.sha256.convert(utf8.encode(command)).bytes;
  return utf8.decode(
    FqBytes.aesCbcDecrypt(raw, key, _zeroIv),
    allowMalformed: true,
  );
}

/// 正文按行切分：`\r\n|\n|\r` 分行，行内 NBSP 转普通空格并 trim，丢掉空行。
List<String> _cwmLines(String plain) {
  final out = <String>[];
  final n = plain.length;
  var start = 0;
  var i = 0;
  void push(int end) {
    if (end <= start) return;
    var s = plain.substring(start, end);
    if (s.contains('\u00a0')) s = s.replaceAll('\u00a0', ' ');
    s = s.trim();
    if (s.isNotEmpty) out.add(s);
  }

  while (i < n) {
    final c = plain.codeUnitAt(i);
    if (c == 0x0A) {
      push(i);
      i += 1;
      start = i;
    } else if (c == 0x0D) {
      push(i);
      i += (i + 1 < n && plain.codeUnitAt(i + 1) == 0x0A) ? 2 : 1;
      start = i;
    } else {
      i += 1;
    }
  }
  push(n);
  return List<String>.of(out, growable: false);
}

class CwmSession {
  const CwmSession({
    required this.deviceToken,
    required this.loginToken,
    required this.account,
    required this.name,
  });

  final String deviceToken;
  final String loginToken;
  final String account;
  final String name;

  Map<String, Object?> toJson() => {
    'deviceToken': deviceToken,
    'loginToken': loginToken,
    'account': account,
    'name': name,
  };

  static CwmSession? fromJson(Object? j) {
    if (j is! Map) return null;
    final d = '${j['deviceToken'] ?? ''}'.trim();
    final t = '${j['loginToken'] ?? ''}'.trim();
    final a = '${j['account'] ?? ''}'.trim();
    if (d.isEmpty || t.isEmpty || a.isEmpty) return null;
    return CwmSession(
      deviceToken: d,
      loginToken: t,
      account: a,
      name: '${j['name'] ?? ''}'.trim(),
    );
  }
}

class CwmChapterRef {
  const CwmChapterRef({
    required this.chapterId,
    required this.title,
    this.volume = '正文',
    this.paid = false,
    this.valid = true,
  });

  final String chapterId;
  final String title;
  final String volume;
  final bool paid;
  final bool valid;

  /// 与网页目录产出的地址保持一致：两处解析出的章号必须相同。
  Chapter toChapter() => Chapter(
    name: title,
    url: 'https://www.ciweimao.com/chapter/$chapterId',
    volume: volume,
  );
}

class CwmApi {
  CwmApi._();
  static final CwmApi instance = CwmApi._();

  final http.Client _client = http.Client();
  File? _file;
  CwmSession? _session;
  String _version = kCwmFallbackVersion;
  DateTime? _lastChapterCall;

  CwmSession? get session => _session;
  String get version => _version;

  Future<void> init(Directory dir) async {
    _file = File('${dir.path}/ciweimao_session.json');
    try {
      if (await _file!.exists()) {
        _session = CwmSession.fromJson(jsonDecode(await _file!.readAsString()));
      }
    } catch (_) {}
    // 版本刷新不挡启动：fallback 已是当前版本，真过期时 _call 会自愈。
    _refreshVersion();
  }

  Future<void> _save() async {
    final f = _file;
    if (f == null || _session == null) return;
    try {
      await atomicWriteString(f, jsonEncode(_session!.toJson()));
    } catch (_) {}
  }

  Future<void> logout() async {
    _session = null;
    try {
      await _file?.delete();
    } catch (_) {}
  }

  /// 用抓包得到的 login_token + account 注入会话（不走密码登录）。
  ///
  /// 三个票据齐全才落盘：loginToken + account 来自导入，deviceToken 固定用一个
  /// 合法值（App 端服务端只校验它与 token 的配套，导入场景下用占位后缀即可）。
  Future<CwmSession> importSession({
    String manualToken = '',
    String manualAccount = '',
    String? manualName,
  }) async {
    final token = manualToken.trim();
    final account = manualAccount.trim();
    var name = manualName?.trim() ?? '';

    if (!_kHex32Re.hasMatch(token)) {
      throw const ChapterAccessException('login_token 应为 32 位十六进制字符串');
    }
    if (account.isEmpty) {
      throw const ChapterAccessException('account 不能为空（形如「书客123456789」）');
    }
    if (name.isEmpty) name = account;

    final s = CwmSession(
      deviceToken: 'ciweimao_261352620000001',
      loginToken: token,
      account: account,
      name: name,
    );
    _session = s;
    await _save();
    return s;
  }

  /// 取服务端当前版本号，多次取样取最大值。
  ///
  /// 实测同一个接口会交替返回 2.9.319 / 2.9.293；用旧值请求业务接口会被
  /// 判「版本已过期」(200013)，因此不能只取一次。
  Future<void> _refreshVersion() async {
    // 从已知版本起步，只升不降 —— get_version 会alternate新旧两个值，
    // 只取最后一次样本的话可能把 2.9.319 降级成 2.9.293。
    var best = _version;
    for (var i = 0; i < 3; i++) {
      try {
        final r = await _client
            .post(
              Uri.parse('$kCwmHost/setting/get_version'),
              body: <String, String>{},
              headers: {'User-Agent': _ua(kCwmFallbackVersion)},
            )
            .timeout(const Duration(seconds: 12));
        if (r.statusCode != 200) continue;
        final j = jsonDecode(cwmDecryptEnvelope(r.body)) as Map;
        final v = '${(j['data'] as Map?)?['android_version'] ?? ''}'.trim();
        if (v.isNotEmpty && _compareVersion(v, best) > 0) best = v;
      } catch (_) {}
    }
    if (best.isNotEmpty) _version = best;
  }

  Map<String, String> get _auth {
    final s = _session;
    return <String, String>{
      'app_version': _version,
      'device_token': s?.deviceToken ?? _guestDevice,
      if (s != null) ...{'account': s.account, 'login_token': s.loginToken},
    };
  }

  /// 统一调用：发 POST → 解外层 AES → 按 code 分类。
  ///
  /// 200013（版本过期）会刷新版本号并重试一次 —— get_version 会alternate
  /// 新旧两个值，命中旧值时必须自愈，否则用户会随机遇到「版本已过期」。
  Future<Map<String, dynamic>> _call(
    String path,
    Map<String, String> params, {
    bool auth = true,
    bool retried = false,
  }) async {
    final form = <String, String>{if (auth) ..._auth, ...params};
    final r = await _client
        .post(
          Uri.parse('$kCwmHost$path'),
          body: form,
          headers: <String, String>{
            'User-Agent': _ua(_version),
            'Content-Type': 'application/x-www-form-urlencoded',
          },
        )
        .timeout(const Duration(seconds: 20));
    if (r.statusCode != 200) {
      throw ChapterAccessException('接口 $path 返回 HTTP ${r.statusCode}');
    }
    late Map<String, dynamic> j;
    try {
      j = jsonDecode(cwmDecryptEnvelope(r.body)) as Map<String, dynamic>;
    } catch (e) {
      throw ChapterAccessException('接口 $path 响应无法解密：$e');
    }
    final code = '${j['code'] ?? ''}';
    if (code == '100000') return j;

    final tip = '${j['tip'] ?? ''}'.trim();
    if (code == '200013' && !retried) {
      await _refreshVersion();
      return _call(path, params, auth: auth, retried: true);
    }
    if (code == '200100' || code == '200001') {
      await logout();
      throw ChapterAccessException(
        tip.isEmpty ? '刺猬猫需要登录' : tip,
        blocker: ChapterBlocker.login,
      );
    }
    if (code == '210000') {
      throw const ChapterAccessException(
        '刺猬猫拒绝登录（210000）：账号或密码不匹配。',
        blocker: ChapterBlocker.login,
      );
    }
    if (code == '210001' || code == '280001') {
      throw ChapterAccessException(
        tip.isNotEmpty ? tip : '邮箱或密码不正确',
        blocker: ChapterBlocker.login,
      );
    }
    if (code == '220008') {
      throw const ChapterAccessException('操作太快，请稍后再试。');
    }
    throw ChapterAccessException(tip.isEmpty ? '接口 $path 返回 $code' : tip);
  }

  /// 账号密码登录。现在是唯一可用的程序化通道（手机号/邮箱都能登）。
  Future<CwmSession> login(String name, String password) async {
    final j = await _call('/signup/login', <String, String>{
      'login_name': name.trim(),
      'passwd': password,
      'device_token': _guestDevice,
      'app_version': _version,
    }, auth: false);
    final data = (j['data'] as Map?) ?? const {};
    final token = '${data['login_token'] ?? ''}'.trim();
    final account = '${(data['reader_info'] as Map?)?['account'] ?? ''}'.trim();
    if (token.isEmpty || account.isEmpty) {
      throw const ChapterAccessException('登录响应缺少票据');
    }
    final s = CwmSession(
      deviceToken: _guestDevice,
      loginToken: token,
      account: account,
      name: name.trim(),
    );
    _session = s;
    await _save();
    return s;
  }

  /// 目录：先取分卷，再逐卷取章节。未登录时免费章也能取到。
  Future<List<CwmChapterRef>> catalog(String bookId) async {
    final d = await _call('/book/get_division_list', {'book_id': bookId});
    final divisions =
        ((d['data'] as Map?)?['division_list'] as List?) ?? const [];
    final out = <CwmChapterRef>[];
    for (final div in divisions) {
      final did = '${(div as Map)['division_id'] ?? ''}';
      if (did.isEmpty) continue;
      final title = '${div['division_title'] ?? ''}'.trim();
      final r = await _call('/chapter/get_updated_chapter_by_division_id', {
        'division_id': did,
      });
      final chapters =
          ((r['data'] as Map?)?['chapter_list'] as List?) ?? const [];
      for (final c in chapters) {
        final m = c as Map;
        final cid = '${m['chapter_id'] ?? ''}';
        if (cid.isEmpty || '${m['is_valid'] ?? '1'}' == '0') continue;
        out.add(
          CwmChapterRef(
            chapterId: cid,
            title: '${m['chapter_title'] ?? ''}'.trim(),
            volume: title.isEmpty ? '正文' : title,
            paid: '${m['is_paid'] ?? '0'}' == '1',
          ),
        );
      }
    }
    return out;
  }

  /// 图片化章节：正文只能以整页 PNG 取回（网页文本接口回 400002）。
  ///
  /// 三步链路与加解密规则的唯一实现在 [cwm_image.dart] —— 这里只是
  /// 「用 App 会话里可能存着的网页 Cookie 去调它」的便捷入口。
  /// 真正的链路细节、`myDecrypt` 规则、提示图判据都在那边，别在这里再抄一份。
  ///
  /// 只返回图字节；要区分「没登录 / 没购买 / 网络失败」请直接用
  /// `cwmImageViaDart()`，它返回带原因的 [CwmImageResult]。
  Future<List<int>?> imageChapter(String chapterId, {String? cookie}) async {
    final r = await cwmImageViaDart(chapterId, cookie: cookie ?? webCookie);
    return r.ok ? r.bytes : null;
  }

  /// 网页登录态的 Cookie 文本（`a=1; b=2`）。图片化章节需要它。
  ///
  /// 实际上绝大多数场景下这里是空的：网页登录态统一由 `SourceCookies`
  /// 按站点存，适配器会直接把那一份传给 [imageChapter]。
  String webCookie = '';

  Future<void> _pace() async {
    final last = _lastChapterCall;
    if (last != null) {
      final elapsed = DateTime.now().difference(last).inMilliseconds;
      if (elapsed < kCwmChapterIntervalMs) {
        await Future<void>.delayed(
          Duration(milliseconds: kCwmChapterIntervalMs - elapsed),
        );
      }
    }
    _lastChapterCall = DateTime.now();
  }

  /// 正文：两次请求（command → 内容）+ 内层 AES 解密。
  Future<List<String>> chapter(String chapterId, {String title = ''}) async {
    await _pace();
    final cmd = await _call('/chapter/get_chapter_cmd', {
      'chapter_id': chapterId,
    });
    final command = '${(cmd['data'] as Map?)?['command'] ?? ''}'.trim();
    if (command.isEmpty) {
      throw ChapterAccessException('章节 $chapterId 未返回解密口令');
    }
    final r = await _call('/chapter/get_cpt_ifm', <String, String>{
      'chapter_id': chapterId,
      'chapter_command': command,
    });
    final info = (r['data'] as Map?)?['chapter_info'] as Map? ?? const {};
    final raw = '${info['txt_content'] ?? ''}'.trim();
    if (raw.isEmpty) {
      throw ChapterAccessException(
        '「${title.isEmpty ? chapterId : title}」正文未返回（未购买或需要登录）',
        blocker: _session == null
            ? ChapterBlocker.login
            : ChapterBlocker.purchase,
      );
    }
    late String plain;
    try {
      plain = cwmDecryptContent(raw, command);
    } catch (e) {
      throw ChapterAccessException('章节 $chapterId 正文解密失败：$e');
    }
    return _cwmLines(plain);
  }
}

final String _guestDevice = 'ciweimao_${_randomDeviceSuffix()}';

String _randomDeviceSuffix() {
  // Random.nextInt 上限是 2^32，15 位编号要分两段拼。
  final r = Random();
  final hi = r.nextInt(300000).toString().padLeft(6, '0');
  final lo = r.nextInt(1000000000).toString().padLeft(9, '0');
  return '$hi$lo';
}
