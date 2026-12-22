/// 番茄书评详情接口（联网）。解析逻辑全在 [FqReviewBundle.tryParse] 里，
/// 这里只负责「拼 URL → Net.get → 交给纯函数」。
///
/// 实测（2026-12）：**匿名可调**，只要带 `Referer: https://fanqienovel.com/`：
/// ```
/// GET https://fanqienovel.com/api/comment/get_book_comment
///     ?bookId=7186323174714248248&commentId=7467582440170013464&userId=0
/// ```
/// 返回 `{"code":0,"data":{"comments":[…],"replies":[…],"novel":{…}}}`。
///
/// 【为什么不抛异常】书评是「锦上添花」的东西：拿不到就该显示一条人话 +
/// 重试按钮，不该把整个详情页炸掉。所以这里所有失败路径都返回 `null`：
/// 非 200、超时、断网、body 不是 JSON、`code != 0`。
library;

import 'fanqie_review.dart';
import 'net.dart';

/// 接口地址（拼查询串前的裸地址）。
const String kFqCommentApiUrl =
    'https://fanqienovel.com/api/comment/get_book_comment';

/// 番茄按 Referer 判来源，不带它会被风控。
const String kFqReferer = 'https://fanqienovel.com/';

/// 超时：书评接口本身很快（样本 < 1s），15 秒只用来等慢网。
const Duration kFqReviewTimeout = Duration(seconds: 15);

/// 拉一条书评。
///
/// [bookId] / [commentId] 都是番茄的雪花 id（能放进 Dart 的 int）。
/// 返回 `null` 表示「这条书评没打开」，UI 显示失败态。
Future<FqReviewBundle?> fetchBookReview(int bookId, int commentId) async {
  if (bookId <= 0 || commentId <= 0) return null;
  final url = '$kFqCommentApiUrl?bookId=$bookId&commentId=$commentId&userId=0';
  FetchResult res;
  try {
    // `cookies: false`：这是公开接口，带上站内登录 Cookie 反而容易撞风控；
    // 而且和 `fetchBookReview` 的匿名前提一致（实测就是这么通的）。
    res = await Net.get(
      url,
      referer: kFqReferer,
      cookies: false,
      timeout: kFqReviewTimeout,
    );
  } catch (_) {
    // 超时 / 握手失败 / DNS 失败 / 连接被掐 —— 全部当「没打开」。
    return null;
  }
  if (res.status != 200) return null;
  return FqReviewBundle.tryParse(res.body);
}

/// 解析一段 body（给自己写脚本 / 测试用）。真身是纯函数，
/// 这里只是保持与 [fetchBookReview] 同一个 `Future` 形状。
Future<FqReviewBundle?> tryParse(String body) async =>
    FqReviewBundle.tryParse(body);
