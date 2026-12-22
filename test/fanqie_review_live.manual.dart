/// 番茄书评接口的**实网**验收（需要联网，不进默认测试集合）。
///
/// 运行：
///   flutter test test/fanqie_review_live.manual.dart --reporter expanded
///
/// 要证明的东西只有一个：**在真机上、匿名、只带 Referer，这个接口返回的
/// JSON 能被我们的解析器吃干净**。所以这里故意不 mock，直接打真网络，把
/// 评论条数 / 昵称 / 点赞数 / 评分 / 正文长度 / 书名逐条打出来。
library;

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';

import 'package:moyue_reader/data/fanqie_review.dart';
import 'package:moyue_reader/data/fanqie_review_api.dart';

/// 实测样本同一条：`tool/_fq_comment_sample.json` 就是这么取回来的。
const int _book = 7186323174714248248;
const int _comment = 7467582440170013464;

void main() {
  test('实网：get_book_comment 能拿到并解析一条书评', () async {
    debugPrint('[live] GET $kFqCommentApiUrl?bookId=$_book&commentId=$_comment');
    final b = await fetchBookReview(_book, _comment);

    expect(b, isNotNull, reason: '接口没返回可解析的 code=0 数据（网络？风控？）');
    final bundle = b!;

    debugPrint('[live] comments.length = ${bundle.comments.length}');
    debugPrint('[live] replies.length  = ${bundle.replies.length}');
    expect(bundle.comments, isNotEmpty);

    final c = bundle.comments.first;
    debugPrint('[live] commentId       = ${c.commentId}');
    debugPrint('[live] nickName        = ${c.user.nickName}');
    debugPrint('[live] label           = ${c.user.label}');
    debugPrint('[live] digg_count      = ${c.diggCount}');
    debugPrint('[live] reply_count     = ${c.replyCount}');
    debugPrint('[live] score(10)       = ${c.score}');
    debugPrint('[live] read_duration   = ${c.readDuration}s (${c.readHours}h)');
    debugPrint('[live] create_time     = ${c.createTime} → ${c.date}');
    debugPrint('[live] text.length     = ${c.text.length}');
    debugPrint('[live] text.head       = ${c.text.split('\n').first}');

    final n = bundle.novel;
    if (n != null) {
      debugPrint('[live] novel.title     = ${n.title}');
      debugPrint('[live] novel.author    = ${n.authorName}');
      debugPrint('[live] novel.score(10) = ${n.score}');
      debugPrint('[live] novel.status    = ${n.finishStatus}');
      debugPrint('[live] novel.readCount = ${n.readCount}');
      debugPrint('[live] novel.dim_list  = ${n.dimList}');
    } else {
      debugPrint('[live] novel           = null');
    }

    // 注意：请求用的是精确的 `7467582440170013464`，但服务端把雪花 id 当
    // float64 编码进 JSON（实测回 `7467582440170014000`，同一份 body 的 URL
    // 字符串里才是精确值）。这不是解析问题，所以我们只断言「收到的就是它发
    // 的那串数字」，不假装能还原。
    debugPrint(
      '[live] 请求 commentId=$_comment → 响应 comment_id=${c.commentId}'
      '${c.commentId == _comment ? "（一致）" : "（服务端 float64 截断）"}',
    );
    expect(c.commentId, greaterThan(0));
    expect(c.user.nickName, isNotEmpty);
    expect(c.text, isNotEmpty);
    expect(n, isNotNull, reason: '书评接口应当同时返回书信息');
  }, timeout: const Timeout(Duration(minutes: 2)));
}
