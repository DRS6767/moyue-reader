/// AI 助手 · URL 规范化（用于「同一网页只抓一次」）
///
/// 【为什么需要】同一个页面在站里有无数种长得不一样的地址：`?page=1`、
/// `#chapter2`、带 `utm_source=` 的分享链接、大写的 host、末尾多一个 `/`……
/// 模型不懂这些等价关系，看到链接就抓，于是同一章被反复请求几十次 ——
/// 既慢又容易被站方限流。
///
/// 这里把「对人来说指向同一份内容」的 URL 归到同一个 key，供调用方做
/// 「这个页面已经抓过 / 已经排过队」的判断。规范化必须是**纯函数、可测试、
/// 幂等**：`canon(U) == canon(U)`，`canon(U)` 再做一次不变。
library;

/// 「看起来像同一页」的 key。解析失败时退回 trim 后的原文（不抛异常）。
///
/// 规则（宁保守勿激进：宁可偶尔漏判成两页，也不能把两章正文当成一页、把
/// 后面的章误跳过 —— 那是「内容缺失」，比起「多抓一次」严重得多）：
///   1. scheme 与 host 一律小写；默认端口去掉；
///   2. **去掉 fragment**（`#...`）—— 页面内锚点不改变服务器返回的内容；
///   3. 去掉营销追踪参数（utm_* / from / spm / share_token / _t 等）；
///   4. `page=1` 这类「回到第一页」的参数：值等于 1 时整条参数删掉
///      （第一页和不写页码是同一页）；
///   5. 其余 query **排序**：`?a=1&b=2` 与 `?b=2&a=1` 视为同一页；
///   6. 路径末尾多余的 `/` 去掉（但根路径 `/` 保留）。
///
/// 【刻意不做】不改大小写以外的路径、不折叠 `//`、不改写 `.html` 后缀 ——
/// 中文站常见「大小写敏感」的路径，乱动会把两个真不同的页面合并。
String canonUrl(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return '';
  Uri u;
  try {
    u = Uri.parse(s);
  } catch (_) {
    return s;
  }
  if (!u.hasScheme || u.host.isEmpty) {
    // 不是绝对地址：只做最基本的去空白，保持原样。
    return s;
  }
  final scheme = u.scheme.toLowerCase();
  final host = u.host.toLowerCase();
  var path = u.path;
  // 末尾斜杠只去掉「多出来的」（`/a/` → `/a`；根 `/` 留着）。
  if (path.length > 1 && path.endsWith('/'))
    path = path.substring(0, path.length - 1);
  if (path.isEmpty) path = '/';

  // 归并 query：删追踪参数、删「=1 的页码」、按 key 排序。
  var query = '';
  if (u.queryParameters.isNotEmpty) {
    final entries =
        u.queryParameters.entries
            .where((e) => !_isTrackingParam(e.key))
            .where((e) => !_isFirstPageParam(e.key, e.value))
            .toList()
          ..sort((a, b) => a.key.compareTo(b.key));
    if (entries.isNotEmpty) {
      query = entries.map((e) => '${e.key}=${e.value}').join('&');
    }
  }

  final port = (u.hasPort && !_isDefaultPort(scheme, u.port))
      ? ':${u.port}'
      : '';
  final buf = StringBuffer('$scheme://$host$port$path');
  if (query.isNotEmpty) buf.write('?$query');
  // fragment 一律丢掉。
  return buf.toString();
}

/// 两个地址是否指向同一页。
bool sameUrl(String a, String b) {
  final ca = canonUrl(a);
  final cb = canonUrl(b);
  return ca.isNotEmpty && ca == cb;
}

/// 营销 / 统计类参数，删掉不改变页面内容。
const Set<String> _trackingKeys = {
  'utm_source',
  'utm_medium',
  'utm_campaign',
  'utm_term',
  'utm_content',
  'utm_id',
  'spm',
  'scm',
  'from',
  'share_token',
  'share',
  'ref',
  'referer',
  'src',
  '_t',
  '_ts',
  'timestamp',
  'fbclid',
  'gclid',
  'yclid',
  'msclkid',
  'igshid',
  'mc_cid',
  'mc_eid',
};

bool _isTrackingParam(String key) => _trackingKeys.contains(key.toLowerCase());

/// `page=1` / `p=1` / `pn=1` 这类「第一页」参数：与不写等价，删掉。
bool _isFirstPageParam(String key, String value) {
  final k = key.toLowerCase();
  if (k != 'page' &&
      k != 'p' &&
      k != 'pn' &&
      k != 'pageno' &&
      k != 'pageindex') {
    return false;
  }
  return value.trim() == '1';
}

bool _isDefaultPort(String scheme, int port) {
  if (scheme == 'http') return port == 80;
  if (scheme == 'https') return port == 443;
  return false;
}
