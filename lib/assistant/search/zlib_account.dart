/// AI 助手 · Z-Library 账号（EAPI 凭证）
///
/// 为什么要单独存：AI 助手要「去 zlibry 拿数据」，而 Z-Library 的搜索/下载
/// 走 EAPI 时需要 `remix_userid` / `remix_userkey` 两个凭证（参照开源项目
/// `heartleo/zlib` 的协议实现）。这两个值只能由用户自己的账号登录换来，
/// 本 App 不托管任何公共账号。
///
/// 落盘 `<files>/assistant/zlib.json`，与 profiles.json 同根：删掉整个
/// assistant 目录 = 彻底清除，不影响其它模块。
///
/// ⚠️ 密码**不落盘**：登录成功后只保存换来的两个 remix 凭证（等价于
/// 浏览器里登录后的 Cookie），密码用完即丢。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../core/atomic_io.dart';

class ZlibAccount extends ChangeNotifier {
  ZlibAccount._();
  static final ZlibAccount instance = ZlibAccount._();

  File? _file;
  bool _loaded = false;

  /// 上次登录用的邮箱（只用于回显，便于用户确认是哪个账号）
  String email = '';

  /// EAPI 会话凭证（登录成功后由服务端下发）
  String userId = '';
  String userKey = '';

  /// 用户手动指定 / 探测到的可用域名（如 https://z-lib.gd）。
  /// 空 = 让 [ZlibEapi] 按内置域名表逐个试。
  String domain = '';

  bool get loaded => _loaded;

  /// 有 remix 凭证才算「已登录」——只有这样下载才走 EAPI 直链。
  bool get loggedIn => userId.trim().isNotEmpty && userKey.trim().isNotEmpty;

  Map<String, String> get cookies => {
    if (userId.trim().isNotEmpty) 'remix_userid': userId.trim(),
    if (userKey.trim().isNotEmpty) 'remix_userkey': userKey.trim(),
  };

  Future<void> load(Directory baseDir) async {
    if (_loaded) return;
    final dir = Directory('${baseDir.path}/assistant');
    if (!await dir.exists()) await dir.create(recursive: true);
    _file = File('${dir.path}/zlib.json');
    try {
      if (await _file!.exists()) {
        final j = jsonDecode(await _file!.readAsString());
        if (j is Map) {
          email = j['email']?.toString() ?? '';
          userId = j['remix_userid']?.toString() ?? '';
          userKey = j['remix_userkey']?.toString() ?? '';
          domain = j['domain']?.toString() ?? '';
        }
      }
    } catch (_) {
      // 损坏就从空开始，不影响启动
    }
    _loaded = true;
    notifyListeners();
  }

  /// 登录成功后写入凭证。
  Future<void> saveSession({
    required String email,
    required String userId,
    required String userKey,
    String? domain,
  }) async {
    this.email = email.trim();
    this.userId = userId.trim();
    this.userKey = userKey.trim();
    if (domain != null && domain.trim().isNotEmpty) {
      this.domain = domain.trim();
    }
    notifyListeners();
    await _persist();
  }

  Future<void> setDomain(String d) async {
    if (domain == d.trim()) return;
    domain = d.trim();
    notifyListeners();
    await _persist();
  }

  Future<void> logout() async {
    userId = '';
    userKey = '';
    notifyListeners();
    await _persist();
  }

  Future<void> _persist() async {
    try {
      final f = _file;
      if (f == null) return;
      await atomicWriteString(
        f,
        jsonEncode({
          'email': email,
          'remix_userid': userId,
          'remix_userkey': userKey,
          'domain': domain,
        }),
      );
    } catch (_) {}
  }
}
