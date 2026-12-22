/// 单次动作内的页面响应复用范围（性能卡 D4）。
///
/// 详情页一次加载里，详情页与目录常常请求同一个页面：规则没有独立目录
/// 地址时，目录直接回用书页地址。两次请求的 GET/URL/请求头/Referer/
/// 身份/Cookie 状态完全一致时，第二次直接复用第一次已经拿到的响应，
/// 不再打一次网络。
///
/// 刻意只在「本次动作」内存活：范围对象随这一轮加载结束即丢弃，**不跨
/// 动作、不跨会话、不跨规则缓存**。身份键里带登录代次、登录 Cookie 与
/// 规则指纹，换账号 / 换规则 / 换参数都不会命中旧响应。
library;

import 'net.dart' show FetchResult;
import 'source_cookies.dart';

class ActionResponseScope {
  final Map<String, FetchResult> _cache = <String, FetchResult>{};

  /// 拼请求身份键。只有下列项全部一致才算同一份响应：
  ///  · 请求方法 / 实际 URL / Referer / 请求头；
  ///  · 来源标识；
  ///  · 登录会话代次（[SourceCookies.revision]）与该站登录 Cookie；
  ///  · 规则指纹（规则版本变了不共享旧页面）。
  String keyFor({
    required String method,
    required String url,
    Map<String, String>? headers,
    String? referer,
    required String sourceUrl,
    required String ruleStamp,
  }) {
    final h = (headers ?? const <String, String>{})
        .entries
        .map((e) => '${e.key}=${e.value}')
        .toList()
      ..sort();
    return [
      method,
      url,
      referer ?? '',
      sourceUrl,
      SourceCookies.revision,
      SourceCookies.headerFor(url),
      ruleStamp,
      ...h,
    ].join('\u0001');
  }

  FetchResult? lookup(String key) => _cache[key];

  void store(String key, FetchResult result) {
    _cache[key] = result;
  }

  /// 已缓存的响应条数（测试观测用）。
  int get size => _cache.length;
}
