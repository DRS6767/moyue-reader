// 把异常翻译成「人能看懂的一句」+「该干什么」。
//
// 为什么要有这一层：以前不管什么异常都原样 `'$e'` 糊到界面上，用户看到的是
// `ClientException with SocketException: Connection failed (OS Error:
// Network is unreachable, errno = 101)`、`TimeoutException after 0:02:00`、
// `HTTP 400: {"error":{"message":"..."}}` —— 一坨英文，说了等于没说。
// 他要的是两件事：**到底哪出了问题**、**我现在该做什么**。
//
// 这一层只做分类和文案，不碰界面：界面拿到什么就显示什么。

import 'dart:async';
import 'dart:io';

/// 一次请求失败的「性质」。
///
/// 分成这几类，是因为它们对应的动作完全不同：断网要等、密钥错要改设置、
/// 上下文满了要开新对话。归成一类「出错了」，用户除了反复点重试没别的路。
enum ChatErrorKind {
  /// 连不上：DNS/断网/代理/TLS，请求根本没到对方。
  network,

  /// 到是到了，等到超时也没等到回话。
  timeout,

  /// 401 / 403 / invalid api key：身份不对。
  auth,

  /// 429 / quota / 限流：身份对，但这一会儿不让用。
  rateLimit,

  /// 上下文超长 / max_tokens 超了：这次会话太长了。
  contextTooLong,

  /// 其它 4xx：地址、模型名、参数写错了。
  badRequest,

  /// 5xx：对方自己坏了，跟我们无关。
  serverError,

  /// 200 回来了，但正文空空（choices 为空 / content 为空）：模型没响应。
  emptyReply,

  /// 认不出来。
  unknown,
}

/// 一句标题：先说「哪坏了」。
String chatErrorTitle(ChatErrorKind k) {
  switch (k) {
    case ChatErrorKind.network:
      return '连不上接口地址';
    case ChatErrorKind.timeout:
      return '等太久，模型那边没回话';
    case ChatErrorKind.auth:
      return '密钥不对或没有权限';
    case ChatErrorKind.rateLimit:
      return '额度/频率受限制了';
    case ChatErrorKind.contextTooLong:
      return '上下文太长了';
    case ChatErrorKind.badRequest:
      return '请求参数或接口地址不对';
    case ChatErrorKind.serverError:
      return '服务器那边出错了';
    case ChatErrorKind.emptyReply:
      return '模型没响应';
    case ChatErrorKind.unknown:
      return '出了点没预料到的问题';
  }
}

/// 一句建议：再说「你该干什么」。要能立刻照着做，不劝退、不说教。
String chatErrorAdvice(ChatErrorKind k) {
  switch (k) {
    case ChatErrorKind.network:
      return '检查设置里的接口地址和网络，代理开着的话先关掉，再试一次。';
    case ChatErrorKind.timeout:
      return '网络慢或对方在排队，等半分钟再试；一直这样就换个接口或换个时间。';
    case ChatErrorKind.auth:
      return '去设置里核一下 API Key：有没有粘全、是不是这家接口的 key。';
    case ChatErrorKind.rateLimit:
      return '等一会儿再试，或换一个档案/换成自己的 API；免费源常有限额。';
    case ChatErrorKind.contextTooLong:
      return '开个新对话，或让我先把前文整理成摘要，再接着往下做。';
    case ChatErrorKind.badRequest:
      return '去设置里核一下接口地址和模型名，地址填到 /v1 为止，不用带 /chat/completions。';
    case ChatErrorKind.serverError:
      return '对方服务暂时抽风，跟我们这边没关系，过一会儿再试。';
    case ChatErrorKind.emptyReply:
      return '重试一次；连着两次都空，就换个模型名或换个接口试试。';
    case ChatErrorKind.unknown:
      return '先重试一次；还不行把下面这行原文发我，我照着查。';
  }
}

/// 这一类值不值得「原样再发一遍」。
///
/// 断网、超时、5xx、限流都是**外部一时**的问题，重试有意义；
/// 密钥错、参数错、上下文满，重试一百次也是同样的结果 —— 那种情况给
/// 「重试」按钮等于骗用户点，得先让他动手改东西。
bool chatErrorRetryable(ChatErrorKind k) {
  switch (k) {
    case ChatErrorKind.network:
    case ChatErrorKind.timeout:
    case ChatErrorKind.rateLimit:
    case ChatErrorKind.serverError:
      return true;
    case ChatErrorKind.auth:
    case ChatErrorKind.contextTooLong:
    case ChatErrorKind.badRequest:
    case ChatErrorKind.emptyReply:
    case ChatErrorKind.unknown:
      return false;
  }
}

/// 分类。纯函数：给同样的异常和 body，永远同样的答案，不摸网络不摸磁盘。
///
/// 判断顺序是「先看类型，再看状态码，最后看文字」，从确定到模糊：
/// 类型最可靠（`SocketException` 不可能是密钥错），状态码次之，
/// 文字兜底（各家网关的报错措辞五花八门，只能认关键词）。
ChatErrorKind classifyChatError(Object error, {String? body}) {
  final msg = _textOf(error);
  final blob = '${body ?? ''}\n$msg'.toLowerCase();
  final status = _statusOf(msg, body);

  // 被我们主动掐断的不算错，别当异常报给用户。
  if (msg.contains('请求已取消')) return ChatErrorKind.unknown;

  // —— 网络层 ——
  // 超时先判：TimeoutException 里也可能带 socket 字样。
  if (error is TimeoutException ||
      blob.contains('timeout') ||
      blob.contains('timed out') ||
      blob.contains('time out') ||
      blob.contains('超时')) {
    return ChatErrorKind.timeout;
  }
  if (error is SocketException ||
      error is HandshakeException ||
      error is HttpException ||
      error.runtimeType.toString().contains('ClientException') ||
      blob.contains('socketexception') ||
      blob.contains('connection failed') ||
      blob.contains('connection closed') ||
      blob.contains('connection refused') ||
      blob.contains('connection reset') ||
      blob.contains('network is unreachable') ||
      blob.contains('failed host lookup') ||
      blob.contains('nodename nor servname') ||
      blob.contains('certificate') ||
      blob.contains('handshake')) {
    return ChatErrorKind.network;
  }

  // —— 200 但空空如也 ——
  // 网关返回了 `{"choices":[]}` 或 `"content":""`：这不是报错，是模型没吐字。
  if (blob.contains('响应内容为空') ||
      (blob.contains('choices') && _hasEmptyChoices(msg)) ||
      blob.contains('empty reply') ||
      blob.contains('empty response') ||
      blob.contains('no content') ||
      RegExp(r'"content"\s*:\s*""').hasMatch(blob) ||
      RegExp(r'"choices"\s*:\s*\[\s*\]').hasMatch(blob)) {
    return ChatErrorKind.emptyReply;
  }

  // —— 状态码 ——
  if (status != null) {
    if (status == 401 || status == 403) return ChatErrorKind.auth;
    if (status == 429) return ChatErrorKind.rateLimit;
    if (status >= 500) return ChatErrorKind.serverError;
    if (status == 400 || status == 413 || status == 422) {
      if (_looksTooLong(blob)) return ChatErrorKind.contextTooLong;
      return ChatErrorKind.badRequest;
    }
    if (status >= 400) return ChatErrorKind.badRequest;
  }

  // —— 只有文字，没有状态码 ——
  if (blob.contains('invalid api key') ||
      blob.contains('invalid_api_key') ||
      blob.contains('incorrect api key') ||
      blob.contains('unauthorized') ||
      blob.contains('authentication') ||
      blob.contains('unauthenticated') ||
      blob.contains('permission denied') ||
      blob.contains('no permission')) {
    return ChatErrorKind.auth;
  }
  if (blob.contains('rate limit') ||
      blob.contains('rate_limit') ||
      blob.contains('ratelimit') ||
      blob.contains('too many requests') ||
      blob.contains('insufficient_quota') ||
      blob.contains('quota') ||
      blob.contains('额度') ||
      blob.contains('限流') ||
      blob.contains('频率')) {
    return ChatErrorKind.rateLimit;
  }
  if (_looksTooLong(blob)) return ChatErrorKind.contextTooLong;
  if (blob.contains('internal server error') ||
      blob.contains('bad gateway') ||
      blob.contains('service unavailable') ||
      blob.contains('overloaded')) {
    return ChatErrorKind.serverError;
  }
  // 地址本身不合法（`接口地址不合法：xxx`）：是我们没用对，不是对方坏了。
  if (msg.contains('接口地址不合法') || msg.contains('先填接口地址')) {
    return ChatErrorKind.badRequest;
  }
  return ChatErrorKind.unknown;
}

/// 组合成界面上直接能显示的一行：
/// `连不上接口地址 —— 检查设置里的接口地址和网络… 。原始信息：ClientException …`
///
/// 原始信息一定要留着：用户看不懂，但出了问题他要能把这句话贴给我们；
/// 没有它，我们只能让他「再复现一次」。
String chatErrorText(Object error, {String? body}) {
  final kind = classifyChatError(error, body: body);
  final raw = _rawOf(error);
  final head = '${chatErrorTitle(kind)} —— ${chatErrorAdvice(kind)}';
  return raw.isEmpty ? head : '$head 原始信息：$raw';
}

/// 只有标题和建议，不带原文（界面自己能拿到原文时才用）。
String chatErrorSummary(Object error, {String? body}) {
  final kind = classifyChatError(error, body: body);
  return '${chatErrorTitle(kind)} —— ${chatErrorAdvice(kind)}';
}

bool chatErrorRetryableFor(Object error, {String? body}) =>
    chatErrorRetryable(classifyChatError(error, body: body));

// ---------------------------------------------------------------- 内部小工具

/// 异常自己的文本：`toString()` 比 `message` 靠得住（SocketException 的
/// message 只有 OS 错误码，`toString()` 才带域名）。
String _textOf(Object error) {
  final s = error.toString();
  return s;
}

/// 压短、去掉换行，留能看懂又不会把界面撑爆的那一段。
String _rawOf(Object error) {
  var s = error
      .toString()
      .replaceAll('LlmFcException: ', '')
      .replaceAll('Exception: ', '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (s.isEmpty) s = '（没有更多信息）';
  return s.length > 200 ? '${s.substring(0, 200)}…' : s;
}

/// 从 `HTTP 400: …` 或 body 里的 `"code": 401` 里挖状态码；挖不到就是 null。
int? _statusOf(String msg, String? body) {
  for (final text in [msg, body ?? '']) {
    final m = RegExp(
      r'\bhttp\s*(?:error\s*)?(\d{3})\b',
      caseSensitive: false,
    ).firstMatch(text);
    if (m != null) return int.tryParse(m.group(1)!);
  }
  // 只在「短消息」里认裸数字：长 body 里的 400/503 可能是 token 数或书名。
  if (msg.length <= 120) {
    final m = RegExp(r'\b(4\d\d|5\d\d)\b').firstMatch(msg);
    if (m != null) return int.tryParse(m.group(1)!);
  }
  return null;
}

bool _hasEmptyChoices(String msg) {
  final m = RegExp(r'"choices"\s*:\s*\[').firstMatch(msg);
  if (m == null) return false;
  // `"choices":[` 之后紧跟着 `]` 就是空的。
  final rest = msg.substring(m.end).trimLeft();
  return rest.startsWith(']');
}

bool _looksTooLong(String blob) {
  return blob.contains('context length') ||
      blob.contains('context_length') ||
      blob.contains('maximum context') ||
      blob.contains('context window') ||
      blob.contains('too many tokens') ||
      blob.contains('token limit') ||
      blob.contains('max_tokens') ||
      blob.contains('maximum length') ||
      blob.contains('prompt is too long') ||
      blob.contains('input is too long') ||
      blob.contains('string too long') ||
      blob.contains('reduce the length') ||
      blob.contains('上下文太长') ||
      blob.contains('超出上下文');
}
