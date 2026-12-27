/// 网页抓取失败的状态码人话提示（web_fetch / web_article / scrape_book 共用）。
///
/// 参考外部工具包的失败分类：502=回源/出口问题、429=限流、403=风控、
/// 404=页面/书号不存在。只解释原因与下一步，不尝试绕过 WAF。
library;

String webHttpErrorHint(int status, {String url = '', String body = ''}) {
  final where = url.trim().isEmpty ? '' : '（$url）';
  switch (status) {
    case 401:
      return 'HTTP 401$where：需要登录或授权，公开抓取拿不到正文；换源或换站。';
    case 403:
      return 'HTTP 403$where：站点风控/需要 Cookie 或人机验证。换源最省事，'
          '不要用脚本连续硬刷。';
    case 404:
    case 410:
      return 'HTTP $status$where：页面不存在或已删除；镜像站书号不通用，'
          '别套旧路径，按书名重新搜索换站。';
    case 429:
      return 'HTTP 429$where：站点限流。先停止连续重试，等一会儿再抓；'
          '仍不行就换镜像/换源。';
    case 502:
    case 504:
      return 'HTTP $status$where：CDN 回源失败或当前出口被站点拒绝。'
          '换镜像/换线路，别连续重试；必要时改在用户浏览器里打开。';
    case 503:
      return 'HTTP 503$where：站点临时不可用或被风控拦截；稍后重试或换源。';
  }
  if (status >= 500 && status < 600) {
    return 'HTTP $status$where：站点服务端出错，稍后重试或换源。';
  }
  if (status >= 400 && status < 500) {
    return 'HTTP $status$where：请求被站点拒绝（可能地址失效或规则不匹配）；'
        '先用 web_fetch 看页面结构，或换源。';
  }
  final low = body.toLowerCase();
  if (low.contains('waf') || low.contains('forbidden')) {
    return 'HTTP $status$where：页面像是风控/WAF 拦截页；换源，别硬刷。';
  }
  return 'HTTP $status$where：这个地址可能已经失效或被拦了。';
}