/// URL 补全的共享小缓存。
///
/// 目录页一次解析几百上千条章节链接，`RuleEngine.resolveUrl` / `RuleEval._abs`
/// 会拿同一个 baseUrl 反复 `Uri.parse(base).resolve(href)`。`Uri.parse` 每次
/// 都重新解析 base（实测 300 条链接约 0.73ms，缓存 base 后约 0.29ms，2.5×）。
library;

final Map<String, Uri?> _baseUriCache = <String, Uri?>{};
const int _kBaseUriCacheMax = 64;

/// 解析并缓存 base；非法 URL 缓存为 null（调用方按原行为回落）。
Uri? parseBaseUriCached(String base) {
  if (_baseUriCache.containsKey(base)) return _baseUriCache[base];
  Uri? uri;
  try {
    uri = Uri.parse(base);
  } catch (_) {
    uri = null;
  }
  if (_baseUriCache.length >= _kBaseUriCacheMax) _baseUriCache.clear();
  _baseUriCache[base] = uri;
  return uri;
}