/// 七猫书评接口探针：跑真实网络，打印接口 / 参数 / 响应结构 / 字段映射。
///
/// 跑法（工作目录 D:\NovelApp）：
///   PATH 前置 D:\KazumiDev\flutter\bin，PUB_CACHE=E:/work/_pubcache，
///   dart run tool/probe_qimao_review.dart
///
/// 结果同时写 .dart_tool/qimao_review_probe.txt（UTF-8，中文控制台不乱码）；
/// 控制台只打 ASCII 摘要。失败时退出码 1。
library;

import 'dart:io';

import 'package:moyue_reader/data/qimao_review.dart';

const String _bookId = '219542'; // 全球灾变之末日游戏（2026-12-15 实测）

Future<void> main() async {
  final api = QimaoReviewApi.instance;
  final buf = StringBuffer();
  final problems = <String>[];

  void head(String title) {
    buf.writeln();
    buf.writeln('==== ' + title);
  }

  void kv(String key, Object? value) => buf.writeln('  ' + key + ': ' + '$value');

  try {
    // ----------------------------------------------------------------
    // 1) 全量书评池首屏：/api/v2/book-comment/first
    // ----------------------------------------------------------------
    final p1 = await api.list(_bookId, 1);
    head('1. 全量池首屏 list(bookId, 1)');
    kv('url', api.lastUrl);
    kv('status', api.lastStatus);
    kv('bookTitle', p1.bookTitle);
    kv('author', p1.author);
    kv('score', p1.score);
    kv('total', p1.total);
    kv('list.length', p1.list.length);
    kv('hot.length', p1.hot.length);
    kv('tags', p1.tags.map((t) => t['id']! + ':' + t['name']! + ':' + t['count']!).join(', '));
    kv('eval.peopleText', p1.eval.peopleText);
    kv('eval.positivePercent', p1.eval.positivePercent);
    kv('eval.normalPercent', p1.eval.normalPercent);
    kv('eval.negativePercent', p1.eval.negativePercent);
    kv('nextId', p1.nextId);
    for (var i = 0; i < p1.list.length && i < 3; i++) {
      final r = p1.list[i];
      buf.writeln('  [' + '$i' + '] id=' + r.id + ' user=' + r.nickname +
          ' level=' + r.level + ' author=' + r.isAuthor.toString() +
          ' top=' + r.isTop.toString() + ' rating=' + r.rating.toStringAsFixed(0) +
          '(' + r.ratingLabel + ') likes=' + r.likes.toString() +
          ' replies=' + r.replyCount.toString() + ' time=' + r.time);
      buf.writeln('      content: ' + r.content);
      for (final x in r.replies.take(2)) {
        buf.writeln('      reply @' + x.displayName + ': ' + x.content);
      }
    }

    if (p1.list.isEmpty) problems.add('全量池首屏没有评论');
    if (p1.hot.isEmpty) problems.add('全量池首屏没有热门评论（hot_zone 可能变了）');
    if (p1.tags.isEmpty) problems.add('全量池首屏没有 tag_list');

    // ----------------------------------------------------------------
    // 2) 翻页：/api/v2/book-comment/more（page 2 由第 1 页游标带出）
    // ----------------------------------------------------------------
    QmReviewPage? p2;
    if (p1.nextId.isNotEmpty) {
      p2 = await api.list(_bookId, 2);
      head('2. 翻页 list(bookId, 2)');
      kv('url', api.lastUrl);
      kv('list.length', p2.list.length);
      kv('nextId', p2.nextId);
      final ids1 = p1.list.map((e) => e.id).toSet();
      final ids2 = p2.list.map((e) => e.id).toSet();
      kv('overlap_with_page1', ids1.intersection(ids2).length);
      if (p2.list.isEmpty) problems.add('第 2 页为空');
      if (ids1.intersection(ids2).isNotEmpty) {
        problems.add('第 2 页与第 1 页有重复条目（游标链没生效）');
      }
      if (p2.list.isNotEmpty) {
        buf.writeln('  [0] id=' + p2.list.first.id + ' time=' + p2.list.first.time +
            ' content=' + p2.list.first.content);
      }
    } else {
      problems.add('首屏没有 next_id，无法翻页');
    }

    // ----------------------------------------------------------------
    // 3) 讨论池 / 长评：/api/v1/comment/book-discussion（fetch）
    // ----------------------------------------------------------------
    final dis = await api.fetch(_bookId);
    head('3. 讨论池 fetch(bookId)');
    kv('url', api.lastUrl);
    kv('status', api.lastStatus);
    kv('total', dis.total);
    kv('list.length', dis.list.length);
    kv('tags', dis.tags.map((t) => t['id']! + ':' + t['name']! + ':' + t['count']!).join(', '));
    kv('nextId', dis.nextId);
    if (dis.list.isEmpty) problems.add('讨论池没有评论');
    if (dis.list.isNotEmpty) {
      final r = dis.list.first;
      buf.writeln('  [0] id=' + r.id + ' user=' + r.nickname + ' top=' +
          r.isTop.toString() + ' author=' + r.isAuthor.toString() +
          ' likes=' + r.likes.toString() + ' replies=' + r.replyCount.toString());
      buf.writeln('      content: ' + r.content);
      buf.writeln('      time: ' + r.time);
    }

    // 讨论池第 2 页（服务端 page 无效，这里验证客户端游标链真的翻过去了）
    if (dis.nextId.isNotEmpty) {
      final dis2 = await api.fetch(_bookId, page: 2);
      head('3b. 讨论池第 2 页 fetch(bookId, page: 2)');
      kv('list.length', dis2.list.length);
      final ids1 = dis.list.map((e) => e.id).toSet();
      final ids2 = dis2.list.map((e) => e.id).toSet();
      kv('overlap_with_page1', ids1.intersection(ids2).length);
      if (dis2.list.isEmpty) problems.add('讨论池第 2 页为空');
      if (ids1.intersection(ids2).isNotEmpty) {
        problems.add('讨论池第 2 页重复了第 1 页');
      }
    }

    // ----------------------------------------------------------------
    // 4) 评分分布：/api/v1/comment/book-evaluates
    // ----------------------------------------------------------------
    final ev = await api.evaluates(_bookId);
    head('4. 评分分布 evaluates(bookId)');
    kv('url', api.lastUrl);
    kv('status', api.lastStatus);
    kv('peopleText', ev.peopleText);
    kv('positive', ev.positivePercent);
    kv('normal', ev.normalPercent);
    kv('negative', ev.negativePercent);
    kv('positiveScore', ev.positiveScore);
    if (ev.peopleText.isEmpty) problems.add('评分分布没有 eval_people_count');
    if (ev.positivePercent <= 0) problems.add('评分分布没有好评率');

    // ----------------------------------------------------------------
    // 5) 字段映射总表
    // ----------------------------------------------------------------
    head('5. 字段映射');
    buf.writeln('  接口字段              → QmReview 属性');
    buf.writeln('  comment_id            → id');
    buf.writeln('  nickname / avatar     → nickname / avatar');
    buf.writeln('  level / level_icon    → level / levelIcon');
    buf.writeln('  is_author/is_top/is_vip → isAuthor/isTop/isVip');
    buf.writeln('  content               → content');
    buf.writeln('  comment_time          → time（展示文案）');
    buf.writeln('  comment_edit_time     → commentEditTime（秒）');
    buf.writeln('  last_reply_time       → lastReplyTime（秒）');
    buf.writeln('  like_count            → likes');
    buf.writeln('  reply_count           → replyCount');
    buf.writeln('  eval_rating 1/2/3     → rating（好看/一般/不好看）');
    buf.writeln('  tag_ids               → tagIds');
    buf.writeln('  reply_list[]          → replies（replied.nickname → repliedTo）');
    buf.writeln('  ip / words_num        → ip / wordsNum');
  } on QimaoReviewException catch (e) {
    problems.add('接口异常：' + e.toString());
  } catch (e) {
    problems.add('未预期异常：' + e.toString());
  }

  head('结论');
  if (problems.isEmpty) {
    buf.writeln('  PASS —— 两条列表（全量池 / 讨论池）与评分分布都拿到了真实数据。');
  } else {
    for (final p in problems) {
      buf.writeln('  FAIL: ' + p);
    }
  }

  final text = buf.toString();
  try {
    final f = File('.dart_tool/qimao_review_probe.txt');
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(text);
    print('report: ' + f.absolute.path);
  } catch (e) {
    print('report write failed: ' + e.toString());
  }
  print('result: ' + (problems.isEmpty ? 'PASS' : 'FAIL(' + problems.length.toString() + ')'));
  if (problems.isNotEmpty) {
    for (final p in problems) {
      print('  - ' + p);
    }
    exitCode = 1;
  }
}
