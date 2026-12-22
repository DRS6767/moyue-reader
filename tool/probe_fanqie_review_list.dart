/// 番茄评论/书评列表接口实测探针。
///
/// 跑法：
///   cd /d/NovelApp
///   PATH 前置 D:\KazumiDev\flutter\bin，PUB_CACHE=E:/work/_pubcache
///   dart run tool/probe_fanqie_review_list.dart [bookId]
///
/// 实测接口（2026-12-15，匿名可调）：
///   GET https://api5-normal-sinfonlinea.fqnovel.com/reading/ugc/novel_comment/book/v1/
///       `?book_id=<bookId>&aid=1967&offset=<offset>&count=<count>[&sort=...]`
///   - aid=1967 必填（缺了返回 code=101003）；
///   - offset 从 0 开始，count 每页条数（20 稳定，服务端单页约 50 上限）；
///   - 不传 sort = 综合排序（默认）；sort=time = 最新（时间倒序）；
///     sort=hot = 热评（点赞倒序）；
///     返回 {"code":0,"message":"SUCCESS","data":{"comment":[...],
///     "comment_cnt":73348,"score_cnt":241604,"has_more":true,"next_offset":20}}。
///
/// 字段映射（comment[i]）：
///   comment_id -> commentId；book_id/group_id -> bookId；text -> text；
///   create_timestamp -> createTimestamp（秒）；digg_count -> diggCount；
///   reply_count -> replyCount；reply_list -> replies；score -> score（10 分制）；
///   read_duration -> readDuration（秒）；comment_type -> commentType；
///   has_author_digg -> hasAuthorDigg；user_digg -> userDigg；
///   content_type -> contentType；user_info -> user：
///     user_id -> userId；user_name -> nickName；user_avatar -> avatar；
///     is_author -> isAuthor；is_vip -> isVip；gender -> gender；description -> description。
///   reply_list[j]：reply_id -> replyId；text；create_timestamp；digg_count；
///     reply_cnt -> replyCount；user_info -> user。
library;

import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:moyue_reader/data/fanqie_review_list.dart';

const int _defaultBookId = 7186323174714248248;

String _oneLine(String s, [int max = 60]) {
  final t = s.replaceAll('\r', ' ').replaceAll('\n', ' ').trim();
  return t.length <= max ? t : '${t.substring(0, max)}…';
}

Future<void> main(List<String> args) async {
  try {
    stdout.encoding = utf8;
  } catch (_) {}
  final bookId = args.isNotEmpty
      ? (int.tryParse(args.first) ?? _defaultBookId)
      : _defaultBookId;
  var failures = 0;
  void check(bool ok, String label) {
    stdout.writeln('[${ok ? 'PASS' : 'FAIL'}] $label');
    if (!ok) failures++;
  }

  final api = FanqieReviewListApi();
  try {
    // ---- 1. 原始 HTTP 响应，打印真实 JSON 结构 ----
    final uri = Uri.parse('https://api5-normal-sinfonlinea.fqnovel.com')
        .replace(path: FanqieReviewListApi.kPath, queryParameters: <String, String>{
      'book_id': '$bookId',
      'aid': FanqieReviewListApi.kAid,
      'offset': '0',
      'count': '20',
    });
    final resp = await http.get(uri, headers: const <String, String>{
      'User-Agent':
          'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36',
      'x-ss-dp': '1967',
    }).timeout(const Duration(seconds: 15));
    final raw = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
    final data = (raw['data'] as Map?)?.cast<String, dynamic>();
    stdout.writeln('== 原始响应（综合排序）==');
    stdout.writeln('HTTP ${resp.statusCode}  code=${raw['code']}  message=${raw['message']}');
    if (data == null) {
      check(false, 'data 为空');
      return;
    }
    stdout.writeln('data keys: ${data.keys.join(', ')}');
    stdout.writeln(
      'comment_cnt=${data['comment_cnt']} score_cnt=${data['score_cnt']} '
      'has_more=${data['has_more']} next_offset=${data['next_offset']}',
    );
    final rawList = (data['comment'] as List?) ?? const <dynamic>[];
    stdout.writeln('comment 条数: ${rawList.length}');
    if (rawList.isNotEmpty) {
      final first = (rawList.first as Map).cast<String, dynamic>();
      final ui = (first['user_info'] as Map?)?.cast<String, dynamic>() ??
          const <String, dynamic>{};
      final rl = (first['reply_list'] as List?) ?? const <dynamic>[];
      final r0 = rl.isEmpty ? null : (rl.first as Map).cast<String, dynamic>();
      final sample = <String, dynamic>{
        'comment_id': first['comment_id'],
        'book_id': first['book_id'],
        'text': _oneLine('${first['text'] ?? ''}', 80),
        'create_timestamp': first['create_timestamp'],
        'digg_count': first['digg_count'],
        'reply_count': first['reply_count'],
        'score': first['score'],
        'read_duration': first['read_duration'],
        'comment_type': first['comment_type'],
        'user_info': <String, dynamic>{
          'user_id': ui['user_id'],
          'user_name': ui['user_name'],
          'user_avatar': ui['user_avatar'],
          'is_author': ui['is_author'],
          'is_vip': ui['is_vip'],
          'gender': ui['gender'],
        },
        'reply_list[0]': r0 == null
            ? null
            : <String, dynamic>{
                'reply_id': r0['reply_id'],
                'text': _oneLine('${r0['text'] ?? ''}', 40),
                'create_timestamp': r0['create_timestamp'],
                'digg_count': r0['digg_count'],
                'reply_cnt': r0['reply_cnt'],
              },
      };
      stdout.writeln('comment[0] keys: ${first.keys.join(', ')}');
      stdout.writeln('comment[0] 样本: ${jsonEncode(sample)}');
    }

    // ---- 2. 解析后第 1 页（默认综合排序） ----
    final p1 = await api.list(bookId, 1);
    stdout.writeln('\n== 解析：list(bookId, page=1) 默认综合 ==');
    stdout.writeln(
      'items=${p1.items.length} hasMore=${p1.hasMore} nextOffset=${p1.nextOffset} '
      'commentCount=${p1.commentCount} scoreCount=${p1.scoreCount}',
    );
    for (final it in p1.items.take(3)) {
      stdout.writeln(
        '  id=${it.commentId} 昵称=${it.user.nickName} '
        '头像=${it.user.avatar.isEmpty ? '(空)' : '${it.user.avatar.substring(0, 48)}…'} '
        '时间=${it.date} 点赞=${it.diggCount} 回复=${it.replyCount}(预览${it.replies.length}) '
        '评分=${it.score} 阅读${it.readHours}h 内容="${_oneLine(it.text)}"',
      );
      if (it.replies.isNotEmpty) {
        final r = it.replies.first;
        stdout.writeln(
          '    回复[0]: id=${r.replyId} 昵称=${r.user.nickName} 点赞=${r.diggCount} 内容="${_oneLine(r.text, 30)}"',
        );
      }
    }
    check(p1.items.isNotEmpty, '第 1 页解析出评论');
    check(p1.commentCount > 0 && p1.scoreCount > 0, '总数/评分数解析正常');
    check(p1.items.any((e) => e.user.nickName.isNotEmpty && e.user.avatar.isNotEmpty),
        '昵称/头像解析正常');
    check(p1.items.any((e) => e.score > 0), '评分解析正常');

    // ---- 3. 第 2 页不与第 1 页重复 ----
    final p2 = await api.list(bookId, 2);
    final ids1 = p1.items.map((e) => e.commentId).toSet();
    final overlap = p2.items.where((e) => ids1.contains(e.commentId)).length;
    stdout.writeln(
      '\n== 分页：list(bookId, page=2) ==\nitems=${p2.items.length} overlapWithP1=$overlap '
      'firstId=${p2.items.isEmpty ? '-' : p2.items.first.commentId}',
    );
    check(p2.items.isNotEmpty && overlap == 0, '第 2 页与第 1 页不重复');

    // ---- 4. sort=time 最新排序 ----
    final latest = await api.list(bookId, 1, sort: FqReviewSort.latest);
    final latest2 = await api.list(bookId, 2, sort: FqReviewSort.latest);
    final latestOverlap =
        latest2.items.where((e) => latest.items.any((x) => x.commentId == e.commentId)).length;
    stdout.writeln('\n== 最新：list(bookId, 1, sort: latest) ==\nitems=${latest.items.length} '
        'page2=${latest2.items.length} overlapP1P2=$latestOverlap');
    for (final it in latest.items.take(3)) {
      stdout.writeln(
        '  id=${it.commentId} 时间=${it.date} 点赞=${it.diggCount} 评分=${it.score} 内容="${_oneLine(it.text, 40)}"',
      );
    }
    var latestOrdered = true;
    for (var i = 1; i < latest.items.length; i++) {
      if (latest.items[i].createTimestamp > latest.items[i - 1].createTimestamp) {
        latestOrdered = false;
      }
    }
    check(latest.items.isNotEmpty && latestOrdered, 'sort=time 按时间倒序（最新）');
    check(latestOverlap == 0 && latest2.items.isNotEmpty, 'sort=time 分页不重复');

    // ---- 5. sort=hot 热评排序 ----
    final hot = await api.list(bookId, 1, sort: FqReviewSort.hot);
    stdout.writeln('\n== 热评：list(bookId, 1, sort: hot) ==\nitems=${hot.items.length}');
    for (final it in hot.items.take(3)) {
      stdout.writeln('  id=${it.commentId} 点赞=${it.diggCount} 评分=${it.score} 内容="${_oneLine(it.text, 40)}"');
    }
    var hotOrdered = true;
    for (var i = 1; i < hot.items.length; i++) {
      if (hot.items[i].diggCount > hot.items[i - 1].diggCount) {
        hotOrdered = false;
      }
    }
    check(hot.items.isNotEmpty && hotOrdered, 'sort=hot 按点赞倒序（热评）');
    if (hot.items.isNotEmpty && latest.items.isNotEmpty) {
      stdout.writeln(
        '  热评首条点赞=${hot.items.first.diggCount} vs 最新首条点赞=${latest.items.first.diggCount}',
      );
    }

    // ---- 6. 容错：缺字段/脏数据不崩 ----
    final dirty = FqReviewListPage.fromBody(
      '{"code":0,"data":{"comment":[{"comment_id":123,"text":null,"score":"abc","digg_count":"7"},null,{"user_info":{"user_name":null}}],"has_more":"1"}}',
    );
    check(dirty.items.length == 2 && dirty.hasMore && dirty.items.first.diggCount == 7,
        '脏数据容错解析');
    check(dirty.items.first.score == 0 && dirty.items.first.user.nickName.isEmpty,
        'score/昵称容错');

    stdout.writeln(failures == 0 ? '\n全部探测通过' : '\n有 $failures 项失败');
    if (failures > 0) exitCode = 1;
  } catch (e, st) {
    stdout.writeln('探针异常: $e\n$st');
    exitCode = 1;
  } finally {
    api.close();
  }
}
