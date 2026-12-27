/// 番茄 SSDK 评分概览 + 分页书评的离线契约测试。
///
/// 全部用 [MockClient] 注入，不打真网。覆盖：
///   1. 评分概览解析（8.5 / 4233 / score_rank）与脏数据容错；
///   2. SSDK 书评分页（page_number/page_count、has_more、total_mark_num、
///      扁平用户字段、秒级时间戳、点赞/回复）；
///   3. SSDK 失败（HTTP 5xx / 业务 code!=0 / data=null / 空响应体）
///      自动回退旧 fqnovel 域名并返回旧格式；
///   4. [unifiedFromFanqie] 写入均分/评分人数/总数，以及翻页累积与
///      SSDK 小数值 score 不当作星级的行为。
///
/// 实测样例（2026-12-27，book_id=7186323174714248248）：
///   score: {"score_count":439,"average_score":"8.5","score_rank":[0]}
///   list : {"has_more":1,"total_mark_num":4362,"comment_list":[{
///             "comment_id":"...","mark_id":"...","score":0.5,
///             "content":"...","user_id":...,"user_screen_name":"...",
///             "user_description":"...","user_avatar":"...",
///             "thumbsup_count":32,"reply_count":0,"create_time":1709403226,
///             "is_vip_user":0}]}
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:moyue_reader/data/fanqie_review_list.dart';
import 'package:moyue_reader/data/review_mappers.dart';
import 'package:moyue_reader/data/review_models.dart';

const int _bookId = 7186323174714248248;

http.Response _json(Object? body, {int status = 200}) {
  return http.Response.bytes(
    utf8.encode(jsonEncode(body)),
    status,
    headers: const <String, String>{
      'content-type': 'application/json; charset=utf-8',
    },
  );
}

http.Response _text(String body, {int status = 200}) =>
    http.Response(body, status);

FanqieReviewListApi _api(http.Client client) =>
    FanqieReviewListApi(client: client);

Map<String, Object?> _ssdComment({
  String commentId = '7467582440170013464',
  String markId = '7341830013747986456',
  Object? score = 0.5,
  String content = '正文',
  String name = '昵称',
  String description = '',
  int thumbs = 0,
  int replies = 0,
  int createTime = 1700000000,
  int vip = 0,
}) {
  return <String, Object?>{
    'comment_id': commentId,
    'mark_id': markId,
    'score': score,
    'content': content,
    'user_id': 1654110794815950,
    'user_screen_name': name,
    'user_description': description,
    'user_avatar': 'https://example.com/a.png',
    'thumbsup_count': thumbs,
    'like_status': false,
    'is_vip_user': vip,
    'reply_count': replies,
    'create_time': createTime,
  };
}

Map<String, Object?> _fqComment({
  String id = '7209136132725310245',
  String text = '旧接口正文',
  String score = '10',
  int digg = 5,
  int createTs = 1700000000,
  String nick = '旧昵称',
  int reply = 0,
}) {
  return <String, Object?>{
    'comment_id': id,
    'text': text,
    'score': score,
    'digg_count': digg,
    'create_timestamp': createTs,
    'reply_count': reply,
    'user_info': <String, Object?>{
      'user_id': 1,
      'user_name': nick,
      'user_avatar': 'https://example.com/b.png',
      'is_vip': true,
    },
  };
}

void main() {
  group('SSDK 评分概览 getScoreSummary', () {
    test('解析 average_score/score_count/score_rank 与公共参数、Referer',
        () async {
      final requests = <http.Request>[];
      final api = _api(MockClient((req) async {
        requests.add(req);
        expect(req.url.host, 'novel.snssdk.com');
        expect(req.url.path,
            '/api/novel/book/page/comments/score/summary/v1/');
        final q = req.url.queryParameters;
        expect(q['aid'], '1967');
        expect(q['app_name'], 'novelapp');
        expect(q['device_platform'], 'android');
        expect(q['version_code'], '57700');
        expect(q['version_name'], '5.7.7');
        expect(q['book_id'], '$_bookId');
        expect(req.headers['referer'], 'https://api.fanqiesdk.com/');
        return _json(<String, Object?>{
          'code': 0,
          'message': 'success',
          'data': <String, Object?>{
            'score_count': 4233,
            'average_score': '8.5',
            'score_rank': <int>[0],
            'my_score': -1,
          },
        });
      }));

      final s = await api.getScoreSummary(_bookId);
      expect(s.averageScore, 8.5);
      expect(s.scoreCount, 4233);
      expect(s.scoreRank, <int>[0]);
      expect(s.hasScore, isTrue);
      expect(requests, hasLength(1));
    });

    test('score_rank 是字符串数字时也能收', () async {
      final api = _api(MockClient((_) async => _json(<String, Object?>{
            'code': 0,
            'data': <String, Object?>{
              'average_score': '9.2',
              'score_count': 10,
              'score_rank': <String>['1', '2', '3', '4', '5'],
            },
          })));
      final s = await api.getScoreSummary(_bookId);
      expect(s.averageScore, 9.2);
      expect(s.scoreRank, <int>[1, 2, 3, 4, 5]);
    });

    test('data 是空对象/均分非数字：不抛，hasScore=false', () async {
      final api = _api(MockClient((req) async {
        if (req.url.path.contains('summary')) {
          return _json(<String, Object?>{
            'code': 0,
            'data': <String, Object?>{'average_score': 'N/A'},
          });
        }
        return _json(<String, Object?>{'code': 0, 'data': <String, Object?>{}});
      }));

      final s = await api.getScoreSummary(_bookId);
      expect(s.averageScore, 0);
      expect(s.scoreCount, 0);
      expect(s.scoreRank, isEmpty);
      expect(s.hasScore, isFalse);
    });

    test('code!=0 或 data=null 抛 FqReviewListException', () async {
      final codeErr = _api(MockClient((_) async => _json(<String, Object?>{
            'code': 10001,
            'message': 'invalid client',
            'data': null,
          })));
      await expectLater(
        codeErr.getScoreSummary(_bookId),
        throwsA(isA<FqReviewListException>()),
      );

      final nullData = _api(MockClient((_) async => _json(<String, Object?>{
            'code': 0,
            'message': 'ok',
            'data': null,
          })));
      await expectLater(
        nullData.getScoreSummary(_bookId),
        throwsA(isA<FqReviewListException>()),
      );
    });

    test('HTTP 500 抛 FqReviewListException', () async {
      final api = _api(MockClient(
          (_) async => _text('server error', status: 500)));
      await expectLater(
        api.getScoreSummary(_bookId),
        throwsA(isA<FqReviewListException>()),
      );
    });
  });

  group('SSDK 书评分页 list', () {
    test('page_number/page_count 与字段映射（含扁平用户、时间、点赞）',
        () async {
      final requests = <http.Request>[];
      final api = _api(MockClient((req) async {
        requests.add(req);
        expect(req.url.host, 'novel.snssdk.com');
        expect(req.url.path,
            '/api/novel/book/page/comments/all/info/v1/');
        final q = req.url.queryParameters;
        expect(q['book_id'], '$_bookId');
        expect(q['page_number'], '1');
        expect(q['page_count'], '20');
        expect(q['aid'], '1967');
        // SSDK 不支持 sort，不应带旧接口的 sort 参数。
        expect(q['sort'], isNull);
        return _json(<String, Object?>{
          'code': 0,
          'message': 'success',
          'data': <String, Object?>{
            'has_more': 1,
            'total_mark_num': 55884,
            'comment_list': <Map<String, Object?>>[
              _ssdComment(
                content: '第一条正文',
                name: '番茄昵称A',
                description: '个性签名很长，不该显示成等级徽章',
                thumbs: 32,
                replies: 1,
                createTime: 1709403226,
                vip: 1,
              ),
              _ssdComment(
                commentId: 'c2',
                markId: 'm2',
                score: 10,
                content: '第二条',
                thumbs: 2,
              ),
            ],
          },
        });
      }));

      final page = await api.list(_bookId, 1);
      expect(page.items, hasLength(2));
      expect(page.hasMore, isTrue);
      expect(page.commentCount, 55884);
      // SSDK 列表没有评分人数，保持 0（由评分概览单独提供）。
      expect(page.scoreCount, 0);

      final first = page.items.first;
      expect(first.commentId, '7467582440170013464'); // comment_id 优先于 mark_id
      expect(first.bookId, '$_bookId'); // 顶层无 book_id 时用请求 id 补
      expect(first.text, '第一条正文');
      expect(first.createTimestamp, 1709403226);
      expect(first.diggCount, 32);
      expect(first.replyCount, 1);
      expect(first.user.nickName, '番茄昵称A');
      expect(first.user.avatar, 'https://example.com/a.png');
      expect(first.user.isVip, isTrue);
      expect(first.user.description, contains('个性签名'));
      expect(first.user.descriptionIsBio, isTrue);
      // 0.5 这类连续小数不是 10 分制星级，不映射成评分。
      expect(first.score, 0);

      final second = page.items[1];
      expect(second.commentId, 'c2');
      expect(second.score, 10); // 合法的 10 分制整数保留。
      expect(second.user.descriptionIsBio, isTrue);

      // SSDK 成功时不应请求旧 fqnovel 域名。
      expect(requests, hasLength(1));
      expect(requests.single.url.host, 'novel.snssdk.com');
    });

    test('第 2 页与自定义 pageSize 透传', () async {
      String? pageNumber;
      String? pageCount;
      final api = _api(MockClient((req) async {
        pageNumber = req.url.queryParameters['page_number'];
        pageCount = req.url.queryParameters['page_count'];
        return _json(<String, Object?>{
          'code': 0,
          'data': <String, Object?>{
            'has_more': 0,
            'total_mark_num': 1,
            'comment_list': <Object?>[],
          },
        });
      }));

      final page = await api.list(_bookId, 2, pageSize: 10);
      expect(pageNumber, '2');
      expect(pageCount, '10');
      expect(page.items, isEmpty);
      expect(page.hasMore, isFalse);
      expect(page.commentCount, 1);
    });

    test('结构正常的空 comment_list 是有效空页，不触发回退', () async {
      var fqCalls = 0;
      final api = _api(MockClient((req) async {
        if (req.url.host.contains('fqnovel')) fqCalls++;
        return _json(<String, Object?>{
          'code': 0,
          'data': <String, Object?>{
            'has_more': 0,
            'total_mark_num': 0,
            'comment_list': <Object?>[],
          },
        });
      }));

      final page = await api.list(_bookId, 1);
      expect(page.isEmpty, isTrue);
      expect(fqCalls, 0);
    });

    test('comment_list 类型错误时抛错并回退旧接口', () async {
      var fqCalls = 0;
      final api = _api(MockClient((req) async {
        if (req.url.host.contains('fqnovel')) {
          fqCalls++;
          return _json(<String, Object?>{
            'code': 0,
            'data': <String, Object?>{
              'comment': <Map<String, Object?>>[_fqComment()],
              'has_more': false,
              'next_offset': 20,
              'comment_cnt': 1,
              'score_cnt': 9,
            },
          });
        }
        return _json(<String, Object?>{
          'code': 0,
          'data': <String, Object?>{'comment_list': 'not-a-list'},
        });
      }));

      final page = await api.list(_bookId, 1);
      expect(page.items.single.text, '旧接口正文');
      expect(fqCalls, greaterThanOrEqualTo(1));
    });
  });

  group('SSDK 失败自动回退 fqnovel', () {
    Future<FqReviewListPage> runWithSsdK(
      Object ssdBody, {
      int ssdStatus = 200,
    }) async {
      final hosts = <String>[];
      final fqQueries = <Map<String, String>>[];
      final api = _api(MockClient((req) async {
        hosts.add(req.url.host);
        if (req.url.host == 'novel.snssdk.com') {
          return _json(ssdBody, status: ssdStatus);
        }
        fqQueries.add(req.url.queryParameters);
        return _json(<String, Object?>{
          'code': 0,
          'message': 'SUCCESS',
          'data': <String, Object?>{
            'comment': <Map<String, Object?>>[_fqComment()],
            'comment_cnt': 73393,
            'score_cnt': 241872,
            'has_more': true,
            'next_offset': 20,
          },
        });
      }));

      final page = await api.list(_bookId, 1, sort: FqReviewSort.hot);
      expect(hosts.first, 'novel.snssdk.com');
      expect(hosts.any((h) => h.contains('fqnovel')), isTrue);
      expect(fqQueries.single['aid'], '1967');
      expect(fqQueries.single['offset'], '0');
      expect(fqQueries.single['count'], '20');
      expect(fqQueries.single['sort'], 'hot');
      return page;
    }

    test('SSDK HTTP 500 → 旧 fqnovel 返回旧格式', () async {
      final page = await runWithSsdK('server error', ssdStatus: 500);
      expect(page.items.single.text, '旧接口正文');
      expect(page.items.single.score, 10);
      expect(page.commentCount, 73393);
      expect(page.scoreCount, 241872);
    });

    test('SSDK code!=0 → 回退并解析旧字段', () async {
      final page = await runWithSsdK(<String, Object?>{
        'code': 5001,
        'message': 'bad',
      });
      expect(page.items.single.commentId, '7209136132725310245');
      expect(page.items.single.text, '旧接口正文');
      expect(page.items.single.score, 10);
      expect(page.items.single.createTimestamp, 1700000000);
      expect(page.items.single.diggCount, 5);
      expect(page.items.single.user.nickName, '旧昵称');
      expect(page.items.single.user.isVip, isTrue);
      expect(page.commentCount, 73393);
      expect(page.scoreCount, 241872);
      expect(page.hasMore, isTrue);
    });

    test('SSDK data=null → 回退', () async {
      final page = await runWithSsdK(<String, Object?>{
        'code': 0,
        'data': null,
      });
      expect(page.items, hasLength(1));
      expect(page.items.single.text, '旧接口正文');
    });

    test('SSDK 空响应体（JSON 解析失败）→ 回退', () async {
      final api = _api(MockClient((req) async {
        if (req.url.host == 'novel.snssdk.com') {
          return _text('', status: 200);
        }
        return _json(<String, Object?>{
          'code': 0,
          'data': <String, Object?>{
            'comment': <Map<String, Object?>>[_fqComment()],
            'has_more': false,
            'comment_cnt': 1,
            'score_cnt': 0,
          },
        });
      }));
      final page = await api.list(_bookId, 1);
      expect(page.items.single.text, '旧接口正文');
    });

    test('新旧接口都失败时抛统一异常', () async {
      final api = _api(MockClient((req) async {
        if (req.url.host == 'novel.snssdk.com') {
          return _text('boom', status: 502);
        }
        return _text('bad gateway', status: 502);
      }));
      await expectLater(
        api.list(_bookId, 1),
        throwsA(isA<FqReviewListException>()),
      );
    });
  });

  group('unifiedFromFanqie 评分与分页', () {
    FqReviewListPage oldPage({
      int commentCount = 55884,
      int scoreCount = 4233,
      bool hasMore = true,
    }) {
      return FqReviewListPage.fromJson(<String, Object?>{
        'code': 0,
        'data': <String, Object?>{
          'comment': <Map<String, Object?>>[
            _fqComment(),
            _fqComment(id: 'c2', text: '第二条', score: '8'),
          ],
          'comment_cnt': commentCount,
          'score_cnt': scoreCount,
          'has_more': hasMore,
          'next_offset': 20,
        },
      });
    }

    test('显式 score/scoreCount/total 写入 feed', () {
      final feed = unifiedFromFanqie(
        oldPage(),
        bookTitle: '测试书',
        score: 8.5,
        scoreCount: 439,
        total: 4362,
      );
      expect(feed.score, 8.5);
      expect(feed.scoreCount, 439);
      expect(feed.total, 4362);
      expect(feed.bookTitle, '测试书');
      expect(feed.hasMore, isTrue);
      expect(feed.reviews, hasLength(2));
      // 10 分制整数评分映射到单条书评。
      expect(feed.reviews.first.rating, 10);
      expect(feed.reviews[1].rating, 8);
    });

    test('未传评分时均分保持 0；人数回退本页 score_cnt', () {
      final feed = unifiedFromFanqie(oldPage());
      expect(feed.score, 0);
      expect(feed.hasScore, isFalse);
      expect(feed.scoreCount, 4233);
    });

    test('scoreCount 传 0/负数不覆盖本页 score_cnt', () {
      final feed = unifiedFromFanqie(
        oldPage(scoreCount: 9),
        score: 0,
        scoreCount: 0,
      );
      expect(feed.score, 0);
      expect(feed.scoreCount, 9);
    });

    test('old 累积评论，翻页不丢已加载内容', () {
      const previous = UnifiedReview(
        id: 'old-id',
        platform: ReviewPlatform.fanqie,
        user: '上一页用户',
        content: '上一页正文',
      );
      final feed = unifiedFromFanqie(
        oldPage(),
        old: <UnifiedReview>[previous],
        score: 8.5,
        scoreCount: 439,
      );
      expect(feed.reviews, hasLength(3));
      expect(feed.reviews.first.id, 'old-id');
      expect(feed.reviews[1].id, '7209136132725310245');
      expect(feed.reviews.last.id, 'c2');
    });

    test('SSDK 小数 score 不产生星级；空正文评论被过滤', () {
      final ssdPage = FqReviewListPage.fromSsdKJson(<String, Object?>{
        'code': 0,
        'data': <String, Object?>{
          'has_more': 0,
          'total_mark_num': 2,
          'comment_list': <Map<String, Object?>>[
            _ssdComment(content: '有正文', score: 0.5),
            _ssdComment(content: '   ', score: 10),
          ],
        },
      });
      final feed = unifiedFromFanqie(ssdPage);
      // 空白正文被过滤；0.5 不作为 10 分制评分，故唯一一条没有 rating。
      expect(feed.reviews, hasLength(1));
      expect(feed.reviews.single.content, '有正文');
      expect(feed.reviews.single.rating, isNull);
      // SSDK 无 score_cnt，且没传概览人数时为 0。
      expect(feed.scoreCount, 0);
    });

    test('SSDK 个性签名不进入等级徽章，作者仍显示“作者”', () {
      final ssdPage = FqReviewListPage.fromSsdKJson(<String, Object?>{
        'code': 0,
        'data': <String, Object?>{
          'comment_list': <Map<String, Object?>>[
            _ssdComment(
              content: '正文',
              description: '这是一整句个性签名，不应当作徽章',
              vip: 1,
            ),
          ],
        },
      });
      final feed = unifiedFromFanqie(ssdPage);
      expect(feed.reviews.single.level, isEmpty);
      expect(feed.reviews.single.vip, isTrue);
    });
  });
}
