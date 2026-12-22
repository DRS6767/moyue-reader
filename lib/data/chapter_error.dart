/// 单章正文取不到时的错误类型。
///
/// 【为什么需要单独一个类型】
/// 下载循环对「取不到正文」一律当成可重试：一次网络抖动不该让整本书缺一章。
/// 但站点对付费章 / 未登录的拒绝是**不可恢复**的 —— 同一本书后面每一章都会被
/// 同一条规则拦下来。把这种错误和「网络超时」混在一起，结果就是：
///   748 章 × 3 次重试 = 2244 次往返，最后界面只写「已缓存 63 章」，
///   用户完全不知道是没登录还是没买。
/// 所以这类错误单独有一种类型，下载循环见到就停，把原因原样顶到界面。
library;

/// 站点拒绝给这一章正文的原因。
enum ChapterBlocker {
  /// 普通错误（网络、解析、写入失败）—— 值得重试。
  none,

  /// 站点要求先登录。
  login,

  /// 章节需要购买 / 订阅（账号没买过，或网页端不认这笔已购）。
  purchase,

  /// 站点风控页（「出错啦」「内容当前不可用」）—— 可能是临时的，仍按可重试处理。
  blocked,
}

class ChapterAccessException implements Exception {
  const ChapterAccessException(
    this.message, {
    this.blocker = ChapterBlocker.none,
  });

  /// 给用户看的一句话（会原样出现在「跳过原因」里）。
  final String message;
  final ChapterBlocker blocker;

  /// 后续章节是否**必然**同样被拒。
  ///
  /// 只有「这一章没买 / 没登录」满足：权限是按账号算的，不是按时间算的，
  /// 重试一万次结果一样。风控页不算 —— 那是会话状态，可能过一会儿就好。
  bool get fatal =>
      blocker == ChapterBlocker.login || blocker == ChapterBlocker.purchase;

  @override
  String toString() => message;
}
