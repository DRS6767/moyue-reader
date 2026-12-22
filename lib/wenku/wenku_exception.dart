/// 统一的文库异常：把网络/解析/登录的原始错误收敛成可直接展示给用户的中文提示。
///
/// 设计原则：**底层抛具体类型，UI 只读 [message]**。这样以后换网络库或改文案，
/// 不需要在 UI 里改 catch 分支。
library;

enum WenkuErrorKind {
  /// 连不上站点（DNS/连接超时/TLS 握手失败）
  network,

  /// 请求超时
  timeout,

  /// 站点返回 4xx/5xx
  http,

  /// 需要登录 / 会话已过期
  notLoggedIn,

  /// 账号或密码不对
  loginFailed,

  /// 页面结构和预期不符（站点改版）
  parse,

  /// 请求过快被限流
  throttled,

  /// 其它
  unknown,
}

class WenkuException implements Exception {
  WenkuException(this.kind, this.message, {this.detail});

  final WenkuErrorKind kind;

  /// 给用户看的提示
  final String message;

  /// 给「排错」用的原始信息，界面上默认折叠
  final String? detail;

  bool get isRetryable =>
      kind == WenkuErrorKind.network ||
      kind == WenkuErrorKind.timeout ||
      kind == WenkuErrorKind.http;

  @override
  String toString() => 'WenkuException($kind): $message';
}
