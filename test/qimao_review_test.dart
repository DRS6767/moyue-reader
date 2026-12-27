/// 七猫书评接口离线契约测试（MockClient，不连真网）。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:moyue_reader/data/qimao_review.dart';
import 'package:moyue_reader/data/review_mappers.dart';
import 'package:moyue_reader/data/review_models.dart';

http.Response _json(Object body, {int status = 200}) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: const <String, String>{'content-type': 'application/json'},
);

Map<String, dynamic> _comment(String id, String text, {int rating = 1}) =>
    <String, dynamic>{
      'comment_id': id,
      'nickname': '读者$id',
      'content': text,
      'eval_rating': rating,
      'like_count': 5,
      'reply_count': 1,
      'comment_time': '12-11 河南',
      'reply_list': <Map<String, dynamic>>[
        <String, dynamic>{'nickname': '回复者', 'content': '同意', 'is_author': 0},
      ],
    };

void main() {
  test('v2 first/list 解析评分、热门、分页游标并与 mapper 对齐', () async {
    final urls = <Uri>[];
    final api = QimaoReviewApi(
      MockClient((req) async {
        urls.add(req.url);
        if (req.url.path == '/api/v2/book-comment/first') {
          expect(req.url.queryParameters['book_id'], '219542');
          expect(req.url.queryParameters['tag_id'], '1');
          expect(req.url.queryParameters['sign'], isNotNull);
          return _json(<String, dynamic>{
            'code': 0,
            'data': <String, dynamic>{
              'book': <String, dynamic>{
                'title': '全球灾变之末日游戏',
                'author': '我爱吃猫片',
                'score': 9.0,
              },
              'positive_percent': 0.71,
              'normal_percent': 0.25,
              'negative_percent': 0.04,
              'time_zone': <String, dynamic>{
                'comment_count': 160354,
                'next_id': '10_next',
                'comment_list': <Map<String, dynamic>>[
                  _comment('1', '好看', rating: 3),
                ],
              },
              'hot_zone': <String, dynamic>{
                'comment_list': <Map<String, dynamic>>[_comment('h1', '热门')],
              },
              'tag_list': <Map<String, dynamic>>[
                <String, dynamic>{'id': 1, 'name': '全部', 'count': 160354},
              ],
            },
          });
        }
        if (req.url.path == '/api/v2/book-comment/more') {
          expect(req.url.queryParameters['next_id'], '10_next');
          expect(req.url.queryParameters['sort'], '1');
          return _json(<String, dynamic>{
            'code': 0,
            'data': <String, dynamic>{
              'comment_count': 160354,
              'next_id': '10_next2',
              'comment_list': <Map<String, dynamic>>[_comment('2', '一般', rating: 2)],
            },
          });
        }
        return http.Response('', 404);
      }),
    );

    final p1 = await api.first('219542');
    expect(p1.bookTitle, '全球灾变之末日游戏');
    expect(p1.score, 9.0);
    expect(p1.total, 160354);
    expect(p1.list.single.id, '1');
    expect(p1.list.single.likes, 5);
    expect(p1.list.single.replies.single.content, '同意');
    expect(p1.hot.single.id, 'h1');
    expect(p1.positivePercent, 0.71);
    expect(p1.tags.single['name'], '全部');
    expect(p1.hasMore, isTrue);

    final feed = unifiedFromQimao(p1, bookTitle: '备用名');
    expect(feed.score, 9.0);
    expect(feed.scoreCount, 160354);
    expect(feed.total, 160354);
    expect(feed.reviews.single.rating, 3);
    expect(feed.reviews.single.platform, ReviewPlatform.qimao);
    expect(feed.platforms, <ReviewPlatform>[ReviewPlatform.qimao]);

    final p2 = await api.list('219542', 2);
    expect(p2.list.single.id, '2');
    expect(p2.nextId, '10_next2');
    expect(p2.hasMore, isTrue);
    expect(urls.last.path, '/api/v2/book-comment/more');
  });

  test('v2 翻页保留首屏评分/人数/作者，sort=2 也能从首页游标继续翻页', () async {
    final calls = <String>[];
    final api = QimaoReviewApi(
      MockClient((req) async {
        calls.add(
          '${req.url.path}|sort=${req.url.queryParameters['sort']}|next=${req.url.queryParameters['next_id']}',
        );
        if (req.url.path == '/api/v2/book-comment/first') {
          return _json(<String, dynamic>{
            'code': 0,
            'data': <String, dynamic>{
              'book': <String, dynamic>{
                'title': '九星霸体诀',
                'author': '平凡魔术师',
                'score': 9.2,
              },
              'time_zone': <String, dynamic>{
                'comment_count': 246467,
                'next_id': 'cur1',
                'comment_list': <Map<String, dynamic>>[
                  _comment('p1', '第一页', rating: 3),
                ],
              },
            },
          });
        }
        if (req.url.path == '/api/v2/book-comment/more') {
          expect(req.url.queryParameters['sort'], '2');
          expect(req.url.queryParameters['next_id'], 'cur1');
          return _json(<String, dynamic>{
            'code': 0,
            'data': <String, dynamic>{
              'next_id': 'cur2',
              'comment_list': <Map<String, dynamic>>[
                _comment('p2', '第二页', rating: 2),
              ],
            },
          });
        }
        return http.Response('', 404);
      }),
    );

    final p1 = await api.first('119155');
    final feed1 = unifiedFromQimao(p1, bookTitle: '九星霸体诀');
    final p2 = await api.list('119155', 2, sort: '2');
    expect(p2.list.single.id, 'p2');
    expect(calls.last, '/api/v2/book-comment/more|sort=2|next=cur1');

    final feed2 = unifiedFromQimao(
      p2,
      bookTitle: '九星霸体诀',
      old: feed1.reviews,
      previous: feed1,
    );
    // 翻页响应没有 book/total，头部信息沿用上一页而不是被清零。
    expect(feed2.score, 9.2);
    expect(feed2.scoreCount, 246467);
    expect(feed2.total, 246467);
    expect(feed2.author, '平凡魔术师');
    expect(feed2.bookTitle, '九星霸体诀');
    expect(feed2.reviews.map((e) => e.id).toList(), ['p1', 'p2']);
  });

  test('v1 讨论池与评分分布解析，errors 字段抛 QimaoReviewException', () async {
    final api = QimaoReviewApi(
      MockClient((req) async {
        if (req.url.path == '/api/v1/comment/book-discussion') {
          return _json(<String, dynamic>{
            'code': 0,
            'data': <String, dynamic>{
              'book': <String, dynamic>{
                'title': '九星霸体诀',
                'author': '平凡魔术师',
                'score': 9.2,
              },
              'discussion_comment_count': 4686,
              'next_id': 'd_next',
              'comment_list': <Map<String, dynamic>>[_comment('d1', '长评')],
            },
          });
        }
        if (req.url.path == '/api/v1/comment/book-evaluates') {
          return _json(<String, dynamic>{
            'code': 0,
            'data': <String, dynamic>{
              'eval_people_count': '11.8万人评价',
              'positive_percent': 0.71,
              'normal_percent': 0.25,
              'negative_percent': 0.04,
            },
          });
        }
        return _json(<String, dynamic>{
          'errors': <String, dynamic>{
            'code': '44010102',
            'title': '请求参数错误',
          },
        });
      }),
    );

    final disc = await api.fetch('219542');
    expect(disc.total, 4686);
    expect(disc.list.single.id, 'd1');
    expect(disc.hasMore, isTrue);

    final ev = await api.evaluates('219542');
    expect(ev.peopleText, '11.8万人评价');
    expect(ev.positiveScore, 71);

    await expectLater(
      api.first(''),
      throwsA(isA<QimaoReviewException>()),
    );
  });
}