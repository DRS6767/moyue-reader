/// 书源 / 图源的站内登录 Cookie 仓库。
///
/// 【为什么单独一层】
/// 批量导入的书源里有相当一部分站点要求登录后才给搜索、目录、图片
/// （体检判成 `login`）。这些站点没有统一的登录协议，唯一可靠的做法是
/// 让用户在应用内 WebView 里用站点自己的网页登录，然后把浏览器的
/// Cookie 搬出来复用——文库书城（wenku）已经这么做过一轮。
///
/// 本文件只做「按 host 存一段 Cookie 文本，并按 URL 取出来拼请求头」，
/// 不涉及页面和 Widget。**刻意保持纯 Dart（只用 dart:io）**：`tool/` 下的
/// 体检脚本也 import `Net`，拉到 Flutter 就编译不过了。
library;

import 'dart:convert';
import 'dart:io';

import '../core/atomic_io.dart';

class SourceCookies {
  /// host -> (cookie name -> value)
  static final Map<String, Map<String, String>> _byHost = {};

  static File? _file;

  /// 登录态代次：任何一次 Cookie 写入 / 清理都会递增。
  ///
  /// 正文共享请求的身份键要带上它：换号、退出登录、清 Cookie 之后，旧会话
  /// 发出去的那一笔在途请求既不能被新请求复用，也不能在回来时覆盖缓存。
  static int _revision = 0;
  static int get revision => _revision;

  /// App 启动时调用一次；不调用就退化成纯内存（体检脚本就是这种状态）。
  static Future<void> init(Directory dir) async {
    _revision++;
    _file = File('${dir.path}/source_cookies.json');
    _byHost.clear();
    try {
      if (!await _file!.exists()) return;
      final j = jsonDecode(await _file!.readAsString());
      if (j is! Map) return;
      j.forEach((host, cookies) {
        if (cookies is! Map) return;
        final m = <String, String>{};
        cookies.forEach((k, v) {
          final key = '$k'.trim();
          final val = '$v'.trim();
          if (key.isNotEmpty && val.isNotEmpty) m[key] = val;
        });
        if (m.isNotEmpty) _byHost['$host'] = m;
      });
    } catch (_) {
      // 文件坏掉就当没登录过，不要因为一个 JSON 打不开就起不来
    }
  }

  static bool get isLoaded => _file != null;

  /// 「用户确认已登录」的站点集合寄存在同一份 JSON 里的伪 host 下。
  ///
  /// 为什么不另开一个文件：这份数据要跟着 Cookie 一起原子更新，
  /// 分两个文件就会出现「Cookie 写进去了、确认标记丢了」。
  /// 伪 host 里没有 `.`，[_siteOf] 永远不会返回它，所以不会串到真实站点。
  static const String _kConfirmed = '__confirmed__';

  /// 有哪些站点存了登录态（设置页用于显示「已登录的源」）。
  static List<String> get hosts =>
      _byHost.keys.where((h) => h != _kConfirmed).toList(growable: false);

  /// 用户是否**明确确认**过这个站点已经登录。
  ///
  /// 只看 `headerFor` 是不够的：站点在打开首页时就会下发匿名会话 Cookie
  /// （`PHPSESSID` 之类），把它当成「已登录」的话，开关永远不再引导登录，
  /// 用户拿到的还是一个没有权限的会话。
  static bool isConfirmed(String url) {
    final site = _siteOf(url);
    if (site.isEmpty) return false;
    return _byHost[_kConfirmed]?[site] == '1';
  }

  /// 可以放心使用登录态：既确认过登录，也真的还有 Cookie。
  static bool canUseSource(String url) => isConfirmed(url) && hasLogin(url);

  static Future<void> markConfirmed(String url) async {
    final site = _siteOf(url);
    if (site.isEmpty) return;
    (_byHost[_kConfirmed] ??= <String, String>{})[site] = '1';
    _revision++;
    await _save();
  }

  static Map<String, String> cookiesOf(String host) =>
      Map.unmodifiable(_byHost[host] ?? const {});

  /// 取一段可直接塞进 `Cookie:` 头的文本；没有就返回空串。
  ///
  /// 按「可注册域名」存取的（`www.a.com`、`img.a.com`、`cdn.img.a.com`
  /// 统一记在 `a.com` 下），和浏览器的 domain cookie 语义一致：
  /// 图床常常是独立子域，主站登录完图片请求也得带上同一份会话。
  static String headerFor(String url) {
    final site = _siteOf(url);
    if (site.isEmpty) return '';
    final m = _byHost[site];
    if (m == null || m.isEmpty) return '';
    return m.entries.map((e) => '${e.key}=${e.value}').join('; ');
  }

  static bool hasLogin(String url) => headerFor(url).isNotEmpty;

  /// 导入一段 Cookie 头文本（`a=1; b=2`）。返回写入的条数。
  ///
  /// [confirm] 表示这是用户主动确认的登录（点了「同步」/ 粘贴了 Cookie）。
  /// 页面自动同步（网页还没登录完也会拿到匿名会话）不要传 true，
  /// 否则匿名 Cookie 会被当成「已登录」。
  static Future<int> importHeader(
    String url,
    String raw, {
    bool confirm = false,
  }) async {
    final site = _siteOf(url);
    if (site.isEmpty) return 0;
    final m = <String, String>{};
    for (final part in raw.split(';')) {
      final s = part.trim();
      if (s.isEmpty) continue;
      final eq = s.indexOf('=');
      if (eq <= 0) continue;
      final k = s.substring(0, eq).trim();
      final v = s.substring(eq + 1).trim();
      if (k.isEmpty || v.isEmpty) continue;
      m[k] = v;
    }
    if (m.isEmpty) return 0;
    _byHost[site] = m;
    if (confirm) (_byHost[_kConfirmed] ??= <String, String>{})[site] = '1';
    _revision++;
    await _save();
    return m.length;
  }

  static Future<void> clear(String url) async {
    final site = _siteOf(url);
    if (site.isEmpty) return;
    _byHost.remove(site);
    _byHost[_kConfirmed]?.remove(site);
    _revision++;
    await _save();
  }

  static Future<void> clearAll() async {
    _byHost.clear();
    _revision++;
    await _save();
  }

  static Future<void> _save() async {
    final f = _file;
    if (f == null) return;
    try {
      await atomicWriteString(f, jsonEncode(_byHost));
    } catch (_) {}
  }

  static String _hostOf(String url) {
    final u = Uri.tryParse(url);
    if (u == null || u.host.isEmpty) return '';
    return u.host.toLowerCase();
  }

  /// 双段后缀（`com.cn` / `co.jp`…）。不列全，够覆盖常见中文站点即可；
  /// 漏掉的会退化成一个子域范围更小的匹配，只会「少带 Cookie」，不会串号。
  static const Set<String> _twoPartTlds = {
    'com.cn',
    'net.cn',
    'org.cn',
    'gov.cn',
    'edu.cn',
    'ac.cn',
    'com.tw',
    'com.hk',
    'com.mo',
    'co.jp',
    'co.uk',
    'co.kr',
    'com.au',
  };

  static final RegExp _ipv4 = RegExp(r'^\d{1,3}(?:\.\d{1,3}){3}$');

  /// 从 URL 算出「可注册域名」：`cdn.img.a.com` → `a.com`。
  static String _siteOf(String url) {
    final host = _hostOf(url);
    if (host.isEmpty) return '';
    // IP / localhost / IPv6 没有层级，原样当键
    if (_ipv4.hasMatch(host) || !host.contains('.') || host.contains(':')) {
      return host;
    }
    final parts = host.split('.');
    if (parts.length <= 2) return host;
    final last2 = parts.sublist(parts.length - 2).join('.');
    final take = _twoPartTlds.contains(last2) ? 3 : 2;
    if (parts.length <= take) return host;
    return parts.sublist(parts.length - take).join('.');
  }
}
