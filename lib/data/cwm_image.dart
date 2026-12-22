/// 刺猬猫「图片化章节」的取图链路。
///
/// 【这一章为什么没有文本】
/// 站点对 VIP 章的服务端实现是：把正文渲染成一张整页 PNG，文本接口
/// 直接回 `400002 此章节需图片化`。所以想拿到内容，只能把这张图抓回来。
///
/// 【三步，一步都不能省】
/// 1. `POST /chapter/ajax_get_image_session_code` → `encryt_keys` +
///    **加密的** `image_code` + `access_key`；
/// 2. `$.myDecrypt` 两轮 AES-CBC 解出真正的 `image_code`
///    （首轮 key 取 accessKey **末字符**、次轮取**首字符**，对 keys.length 取模；
///    IV 都是密文前 16 字节，OpenSSL 格式，密文前 16 字节本身即 IV）；
/// 3. `GET /chapter/book_chapter_image?...&image_code=<解密值>` 取 PNG。
///
/// 【最容易踩的坑】
/// 跳过第 2 步、直接拿响应里的 `image_code` 拼 URL，服务端**不会报错**，
/// 而是返回一条 283 字节的灰色占位条。看起来「HTTP 200、有图片字节」，
/// 实际什么都没有。这也是为什么离线探测脚本会误判「图取到了」。
///
/// 【登录态】
/// 这条链路只在 `www.ciweimao.com` 生效，App 票据（`app.hbooker.com` 那套）
/// 用不上。站点的会话票据几乎一定是 HttpOnly Cookie，Dart 的 HttpClient
/// 带不上，所以两条通道都试：先 `SourceCookies`（网页登录时同步下来的），
/// 再让浏览器自己发（`GoWebChannel`）。
library;

import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;

import '../core/codec_native.dart' as codec_native;
import 'fanqie_crypto.dart';
import 'go_web_channel.dart';

const String _kHost = 'https://www.ciweimao.com';

/// 取图结果。**三种失败必须分开**，因为用户要做的事不一样：
/// 没登录要去登录、没买要去买、网络抖动过一会儿重试就行。
/// 全都塌缩成 null 的话，界面只能给一句「取不到正文」，等于什么都没说。
enum CwmImageFailure {
  /// 这条链路不通（不是图片章、接口改版）。
  unsupported,

  /// 登录态缺失或已过期：站点返回了「请登录」提示图，或会话码接口拒答。
  notLoggedIn,

  /// 登录了但账号没买这一章：站点返回了「请购买」提示图。
  notPurchased,

  /// 网络 / 解析 / 服务端 5xx，可重试。
  network,
}

class CwmImageResult {
  const CwmImageResult.ok(this.bytes) : failure = null, hint = '';

  const CwmImageResult.fail(this.failure, this.hint) : bytes = null;

  /// 成功时的 PNG 字节。
  final List<int>? bytes;

  /// 失败原因（[bytes] 为 null 时非空）。
  final CwmImageFailure? failure;

  /// 给人看的一句话。
  final String hint;

  bool get ok => bytes != null && bytes!.isNotEmpty;
}

/// 纯 Dart 取图（Cookie 由调用方给）。
///
/// [cookie] 是网页登录态的 Cookie 头。为空直接判定「未登录」——
/// 没有登录态时站点给的是 871×105 的提示图，不是正文。
Future<CwmImageResult> cwmImageViaDart(
  String chapterId, {
  String cookie = '',
}) async {
  final ck = cookie.trim();
  if (chapterId.isEmpty) {
    return const CwmImageResult.fail(
      CwmImageFailure.unsupported,
      '缺少章节号，取不到正文图',
    );
  }
  if (ck.isEmpty) {
    // 这里**不能**报 notLoggedIn。没有 `SourceCookies` 里的网页票不等于用户
    // 没登录：站点会话票据是 HttpOnly，网页登录后它只活在 WebView 里，
    // 从来进不了 `SourceCookies`。报 notLoggedIn 会让调用方判定「账号问题、
    // 换通道也没用」而直接短路，浏览器通道永远轮不到 —— 于是用户明明在
    // 网页里登录并买了章，付费章依然报「需要登录」。
    return const CwmImageResult.fail(
      CwmImageFailure.unsupported,
      '没有可用的网页 Cookie，改由浏览器通道取图',
    );
  }
  final client = http.Client();
  try {
    final sess = await client
        .post(
          Uri.parse('$_kHost/chapter/ajax_get_image_session_code'),
          headers: {
            'User-Agent': _kUa,
            'Cookie': ck,
            'Referer': '$_kHost/chapter/$chapterId',
            'X-Requested-With': 'XMLHttpRequest',
            'Content-Type': 'application/x-www-form-urlencoded',
          },
          body: {'chapter_id': chapterId},
        )
        .timeout(const Duration(seconds: 25));
    if (sess.statusCode != 200) {
      return CwmImageResult.fail(
        CwmImageFailure.network,
        '图片会话接口返回 HTTP ${sess.statusCode}',
      );
    }
    late Map j;
    try {
      j = jsonDecode(sess.body) as Map;
    } catch (_) {
      return const CwmImageResult.fail(
        CwmImageFailure.network,
        '图片会话接口响应无法解析（可能需要重新登录）',
      );
    }
    final code = '${j['code'] ?? ''}';
    if (code != '100000') {
      // 会话码接口对未登录/过期会话的拒答码
      final tip = '${j['tip'] ?? ''}'.trim();
      return CwmImageResult.fail(
        CwmImageFailure.notLoggedIn,
        tip.isEmpty ? '站点拒绝签发图片会话码（$code），请重新登录刺猬猫' : tip,
      );
    }

    final keys = (j['encryt_keys'] as List?) ?? const [];
    final accessKey = '${j['access_key'] ?? ''}';
    final encCode = '${j['image_code'] ?? ''}';
    if (keys.isEmpty || accessKey.isEmpty || encCode.isEmpty) {
      return const CwmImageResult.fail(
        CwmImageFailure.network,
        '图片会话数据不完整，稍后重试',
      );
    }

    final plainCode = myDecrypt(encCode, keys, accessKey);
    if (plainCode.isEmpty) {
      return const CwmImageResult.fail(
        CwmImageFailure.unsupported,
        '图片会话码解密失败（站点可能改过加密脚本）',
      );
    }

    final img = await client
        .get(
          Uri.parse(
            '$_kHost/chapter/book_chapter_image'
            '?chapter_id=$chapterId&area_width=871&font=undefined&font_size=14'
            '&image_code=${Uri.encodeQueryComponent(plainCode)}'
            '&bg_color_name=default&text_color_name=default',
          ),
          headers: {
            'User-Agent': _kUa,
            'Cookie': ck,
            // 同一批图片接口都校验 Referer，缺了会掉到匿名分支
            'Referer': '$_kHost/chapter/$chapterId',
            'X-Requested-With': 'XMLHttpRequest',
          },
        )
        .timeout(const Duration(seconds: 30));
    if (img.statusCode != 200) {
      return CwmImageResult.fail(
        CwmImageFailure.network,
        '正文图接口返回 HTTP ${img.statusCode}',
      );
    }
    return _classify(img.bodyBytes);
  } catch (e) {
    return CwmImageResult.fail(CwmImageFailure.network, '取正文图失败：$e');
  } finally {
    client.close();
  }
}

/// 走浏览器通道取一页正文图。
///
/// [channel] 传 [GoWebChannel.instance]；参数化的目的是让单测能塞假通道。
/// 之所以需要这条通道：站点的会话票据常是 HttpOnly Cookie，Dart 的
/// HttpClient 永远带不上，只有「从已登录的 WebView 里发请求」才拿得到。
Future<CwmImageResult> cwmImageViaBrowser(
  GoWebChannel channel,
  String chapterId,
) async {
  if (chapterId.isEmpty) {
    return const CwmImageResult.fail(
      CwmImageFailure.unsupported,
      '缺少章节号，取不到正文图',
    );
  }

  // ---- 1) 图片会话码（必须 POST，GET 会 404） ----
  final sess = await channel.postForm(
    '$_kHost/chapter/ajax_get_image_session_code',
    '$_kHost/chapter/$chapterId',
    {'chapter_id': chapterId},
    referer: '$_kHost/chapter/$chapterId',
  );
  if (sess == null) {
    return const CwmImageResult.fail(
      CwmImageFailure.network,
      '浏览器通道不可用（网页控件没就绪或请求超时）',
    );
  }
  late Map j;
  try {
    j = jsonDecode(sess.text) as Map;
  } catch (_) {
    return const CwmImageResult.fail(CwmImageFailure.network, '图片会话接口响应无法解析');
  }
  final code = '${j['code'] ?? ''}';
  if (code != '100000') {
    final tip = '${j['tip'] ?? ''}'.trim();
    return CwmImageResult.fail(
      CwmImageFailure.notLoggedIn,
      tip.isEmpty ? '站点拒绝签发图片会话码（$code），请重新登录刺猬猫' : tip,
    );
  }

  final keys = (j['encryt_keys'] as List?) ?? const [];
  final accessKey = '${j['access_key'] ?? ''}';
  final encCode = '${j['image_code'] ?? ''}';
  if (keys.isEmpty || accessKey.isEmpty || encCode.isEmpty) {
    return const CwmImageResult.fail(CwmImageFailure.network, '图片会话数据不完整，稍后重试');
  }

  // ---- 2) 解密 image_code ----
  final plainCode = myDecrypt(encCode, keys, accessKey);
  if (plainCode.isEmpty) {
    return const CwmImageResult.fail(
      CwmImageFailure.unsupported,
      '图片会话码解密失败（站点可能改过加密脚本）',
    );
  }

  // ---- 3) 取图 ----
  // 面积参数只影响服务端排版宽度；871 是网页在 1080p 下的实测值，
  // 换成别的宽度也能出图，只是折行位置不同。
  final url =
      '$_kHost/chapter/book_chapter_image'
      '?chapter_id=$chapterId&area_width=871&font=undefined&font_size=14'
      '&image_code=${Uri.encodeQueryComponent(plainCode)}'
      '&bg_color_name=default&text_color_name=default';
  final img = await channel.fetch(
    url,
    '$_kHost/chapter/$chapterId',
    referer: '$_kHost/chapter/$chapterId',
    timeout: const Duration(seconds: 40),
  );
  if (img == null) {
    return const CwmImageResult.fail(CwmImageFailure.network, '浏览器通道取图超时');
  }
  final cls = _classify(img.bytes);
  if (cls.ok) return cls;
  // 提示条本身分不出「没登录」和「没买过」：两种情况服务端都只给一张
  // 871×105 的条，条上的小字还常常是同一句「请登录后阅读」。
  // 这里补一次登录态探测，把结论拆开——用户要做的事不一样，
  // 摊成一句「未登录或未购买」等于让他自己猜。
  if (cls.failure == CwmImageFailure.notPurchased ||
      cls.failure == CwmImageFailure.notLoggedIn) {
    final logged = await cwmWebLoggedIn(channel);
    if (logged == false) {
      return const CwmImageResult.fail(
        CwmImageFailure.notLoggedIn,
        '这一章是图片章，需要先在书源里登录刺猬猫（要点「网页登录」，'
        'App 账号密码登录不带网页票据）',
      );
    }
    if (logged == true) {
      return const CwmImageResult.fail(
        CwmImageFailure.notPurchased,
        '网页登录态有效，但这一章没买过：在刺猬猫网页里订阅本章后可重新下载',
      );
    }
  }
  return cls;
}

/// 探测当前网页会话到底登录了没有；拿不到结论返回 null。
///
/// 【判据】匿名首页会渲染登录弹窗（`id="J_LoginForm"`），登录后服务端不再
/// 下发这个节点，右上角换成昵称与「退出」。用「有没有登录弹窗」比查
/// 「有没有『登录』两个字」稳：页头、页脚、帮助文案里到处都有那两个字。
///
/// 【为什么不查 `/user/`】那些路径全是 404，站点没有给网页端一个
/// 「我是谁」的 JSON 接口，只能靠首页 DOM 反推。
Future<bool?> cwmWebLoggedIn(GoWebChannel channel) async {
  final r = await channel.fetch('$_kHost/', '$_kHost/');
  if (r == null) return null;
  return cwmWebLoggedInFromHtml(r.text);
}

/// 从首页 HTML 反推登录态；拿不到结论返回 null。
///
/// 【判据只在页头那一块 `login-info` 里找】
/// 匿名首页的页头是：
/// ```html
/// <ul class="login-info ly-fr">
///   <li><a href="https://www.ciweimao.com/signup/login?redirect=…">登录</a></li>
///   <li class="line">|</li>
///   <li><a href="…/signup/register?redirect=…">注册</a></li>
/// </ul>
/// ```
/// 登录后这一整块换成昵称、书架、退出。所以**只看 `login-info` 区块的内容**
/// 就能确定，不会误伤正文/页脚里出现的「登录」二字。
///
/// 【`id="J_LoginForm"` 不能用作判据】
/// 那个登录弹窗在**匿名和已登录两种状态下都渲染**（只是隐藏起来，点页头
/// 「登录」才弹）。按它的有无判断，永远得到「未登录」—— 这正是「网页登录
/// 成功却被告知未登录」的原因。此处记一笔，别再改回去。
///
/// 【为什么不查 `/user/` 之类】那些路径全是 404，站点没给网页端一个
/// 「我是谁」的 JSON 接口，只能靠页头 DOM 反推。
final RegExp _kLoginInfoRe = RegExp(
  r'<ul[^>]*class="[^"]*login-info[^"]*"[^>]*>([\s\S]{0,800}?)</ul>',
);

@visibleForTesting
bool? cwmWebLoggedInFromHtml(String html) {
  final t = html.trim();
  if (t.isEmpty) return null;
  final m = _kLoginInfoRe.firstMatch(t);
  if (m == null) {
    // 页面里连页头都没有（风控页/半截页）：给不出结论，别瞎判。
    return null;
  }
  final box = m.group(1) ?? '';
  // 匿名：区块里是「登录 / | / 注册」两个跳转链接
  if (box.contains('signup/login')) return false;
  // 登录后：昵称、我的书架、退出这类入口，且不再有登录跳转链接
  if (box.contains('signup/register')) return false;
  return true;
}

/// 判定取回的图到底是正文、未登录提示条还是未购买提示条。
///
/// 【为什么按尺寸判，不按字节数】
/// 站点在这三种情况下**都不报错**，一律 HTTP 200 + `image/png`：
///   · 未登录：871×105、约 4.8 KB 的「请登录」条；
///   · 未购买：同量级提示条；
///   · 正常正文：871×1874 起、100 KB 以上。
/// 旧的「大于 4 KB 就算正文」判据会让提示条通过，然后被当成正文缓存下来，
/// 用户打开只看到一行小字，还以为是书源坏了。高度差 18 倍，用它判最稳。
CwmImageResult _classify(List<int> png) {
  final h = _pngHeight(png);
  if (h == null) {
    return const CwmImageResult.fail(
      CwmImageFailure.network,
      '返回的不是有效 PNG（可能被风控页替换）',
    );
  }
  // 283 字节的占位条、105px 的提示条都远低于这个阈值
  if (h < 400) {
    return const CwmImageResult.fail(
      CwmImageFailure.notPurchased,
      '站点返回的是提示条而不是正文：账号未登录，或这本书的这一章没买过',
    );
  }
  return CwmImageResult.ok(png);
}

/// [_classify] 的测试入口：让单测能在不联网的前提下验证判据。
///
/// 生产代码不该调它 —— 它只是把私有函数暴露一层，方便用真实的
/// 提示图/正文图尺寸做回归（这两种尺寸是实测值，改了判据必须能发现）。
@visibleForTesting
CwmImageResult classifyCwmImageForTest(List<int> png) => _classify(png);

/// PNG 头里的高度；不是 PNG 返回 null。
int? _pngHeight(List<int> png) {
  if (png.length < 24) return null;
  // 签名 89 50 4E 47 0D 0A 1A 0A，紧跟 IHDR，宽高在 16..23（大端）
  const sig = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
  for (var i = 0; i < sig.length; i++) {
    if (png[i] != sig[i]) return null;
  }
  return (png[20] << 24) | (png[21] << 16) | (png[22] << 8) | png[23];
}

/// `$.myDecrypt`（网页 `myEncrytExtend-min.js`）的 Dart 实现。
///
/// 两轮 AES-CBC：第一轮 key 取 `keys[accessKey 末字符 % len]`，
/// 第二轮取 `keys[accessKey 首字符 % len]`；每轮的 IV 都是该轮密文的前 16 字节。
/// 明文是 UTF-8 的 base64 片段，第二轮的结果才是最终可用的 `image_code`。
///
/// 解密失败返回空串 —— 调用方按「这张图取不到」处理，不要退回密文，
/// 密文拼进 URL 只会拿到占位条。
String myDecrypt(Object? content, List keys, String accessKey) {
  final seed = '${content ?? ''}';
  if (seed.isEmpty || accessKey.isEmpty || keys.isEmpty) return '';
  var current = seed;
  final picks = <int>[
    accessKey.codeUnitAt(accessKey.length - 1) % keys.length,
    accessKey.codeUnitAt(0) % keys.length,
  ];
  for (final idx in picks) {
    try {
      final raw =
          (current.length >= 256
              ? codec_native.nativeBase64Decode(current)
              : null) ??
          base64Decode(current);
      final key = base64Decode('${keys[idx]}');
      // 密文 = 16 字节 IV + 若干块密文；短于一个块说明这轮已被上一轮弄坏
      if (raw.length <= 16 || key.isEmpty) return '';
      final plain = FqBytes.aesCbcDecrypt(
        raw.sublist(16),
        key,
        raw.sublist(0, 16),
      );
      current = utf8.decode(plain, allowMalformed: true);
    } catch (_) {
      return '';
    }
  }
  return current;
}

const String _kUa =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/124.0 Safari/537.36';
