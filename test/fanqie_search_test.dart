/// 番茄搜索漏书修复的契约测试（全离线：注入 MockClient，不连真网）。
///
/// 覆盖：
///   1. 签名 App 搜索沿 passback 翻页 + 轻量 SSDK 搜索多页并发，两路按
///      book_id 合并去重；
///   2. 精确标题 > 前缀 > 包含 > 其它 的稳定排序；
///   3. 两路都失败时回退网页搜索域名，失败原因保留在 lastErrors；
///   4. 纯数字书号直达（详情接口返回的书排第一）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:moyue_reader/data/fanqie_client.dart';

http.Response _json(Object body, {int status = 200}) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: const <String, String>{'content-type': 'application/json'},
);

Map<String, dynamic> _signedTab(
  List<Map<String, dynamic>> books, {
  required bool hasMore,
  String passback = '',
}) => <String, dynamic>{
  'code': 0,
  'data': <String, dynamic>{
    'search_tabs': <Map<String, dynamic>>[
      <String, dynamic>{
        'tab_type': 3,
        'has_more': hasMore,
        'passback': passback,
        'data': <Map<String, dynamic>>[
          for (final b in books) <String, dynamic>{'book_data': <dynamic>[b]},
        ],
      },
    ],
  },
};

Map<String, dynamic> _book(String id, String title, {String author = '作者'}) =>
    <String, dynamic>{'book_id': id, 'book_name': title, 'author': author};

Future<FanqieClient> _client(
  Future<http.Response> Function(http.Request req) handler,
) async {
  final dir = Directory.systemTemp.createTempSync('fq_search_test');
  addTearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });
  File('${dir.path}/fanqie_profile.json').writeAsStringSync(
    jsonEncode(<String, dynamic>{
      'deviceId': '1234567890',
      'installId': '1234567890',
      'cdid': 'test-cdid',
      'openudid': 'test-openudid',
      'device': <String, dynamic>{},
    }),
  );
  final c = FanqieClient(httpClient: MockClient(handler));
  await c.init(dir);
  return c;
}

void main() {
  test('签名搜索沿 passback 翻页并与 SSDK 多页结果合并去重、精确标题优先', () async {
    final calls = <Uri>[];
    final c = await _client((req) async {
      final u = req.url;
      calls.add(u);
      if (u.path.contains('/reading/bookapi/search/tab/v')) {
        final passback = u.queryParameters['passback'] ?? '';
        if (passback.isEmpty) {
          return _json(
            _signedTab(<Map<String, dynamic>>[
              _book('2001', '剑来后传'),
              _book('2002', '别的书'),
            ], hasMore: true, passback: '20'),
          );
        }
        if (passback == '20') {
          return _json(
            _signedTab(<Map<String, dynamic>>[
              _book('2003', '剑来', author: '烽火戏诸侯'),
              _book('2002', '别的书'), // 相邻页重叠，应被去重
            ], hasMore: false, passback: '40'),
          );
        }
        return _json(_signedTab(const [], hasMore: false));
      }
      if (u.host == 'novel.snssdk.com') {
        final offset = int.tryParse(u.queryParameters['offset'] ?? '0') ?? 0;
        if (offset == 0) {
          return _json(<String, dynamic>{
            'code': 0,
            'data': <String, dynamic>{
              'ret_data': <Map<String, dynamic>>[
                <String, dynamic>{
                  'book_id': '3001',
                  'title': '剑来：同人',
                  'author': '某作者',
                },
              ],
              'has_more': true,
            },
          });
        }
        if (offset == 10) {
          return _json(<String, dynamic>{
            'code': 0,
            'data': <String, dynamic>{
              'ret_data': <Map<String, dynamic>>[
                <String, dynamic>{
                  'book_id': '3002',
                  'title': '剑来',
                  'author': '官方轻量',
                },
              ],
              'has_more': true,
            },
          });
        }
        return _json(<String, dynamic>{
          'code': 0,
          'data': <String, dynamic>{'ret_data': <dynamic>[], 'has_more': false},
        });
      }
      return http.Response('', 404);
    });

    final raw = await c.search('剑来');
    final ids = [for (final b in raw) '${b['book_id']}'];
    expect(ids.toSet().length, ids.length, reason: '不得有重复 book_id');
    // 精确（2003 签名先于 3002 轻量）> 前缀（2001 先于 3001）> 其它（2002）。
    expect(ids, <String>['2003', '3002', '2001', '3001', '2002']);
    expect(c.lastErrors, isEmpty);

    // 签名搜索确实翻到了第 2 页，且带上了上一页返回的 passback。
    final signed = calls
        .where((u) => u.path.contains('/reading/bookapi/search/tab/v'))
        .toList();
    expect(signed.length, 2);
    expect(signed[0].queryParameters['passback'], isNull);
    expect(signed[1].queryParameters['passback'], '20');
    expect(signed[1].queryParameters['offset'], '20');

    // 轻量搜索并发拉了 5 页（offset 0/10/20/30/40）。
    final ssdk = calls.where((u) => u.host == 'novel.snssdk.com').toList();
    expect(ssdk.map((u) => u.queryParameters['offset']).toSet(), <String>{
      '0',
      '10',
      '20',
      '30',
      '40',
    });

    // Repository 映射字段也一并核对（封面/作者/评分/状态）。
    final repo = FanqieRepository(c);
    final books = await repo.search('剑来');
    expect(books.first.name, '剑来');
    expect(books.first.author, '烽火戏诸侯');
    expect(books.first.bookUrl, 'https://fanqienovel.com/page/2003');
    expect(books.first.sourceName, '番茄小说');
  });

  test('两路搜索都失败时回退网页搜索域名，并保留失败原因', () async {
    final calls = <Uri>[];
    final c = await _client((req) async {
      final u = req.url;
      calls.add(u);
      if (u.host.endsWith('fqnovel.com')) {
        return http.Response('boom', 500);
      }
      if (u.host == 'novel.snssdk.com') {
        return _json(<String, dynamic>{
          'code': 0,
          'data': <String, dynamic>{'ret_data': <dynamic>[]},
        });
      }
      if (u.host == 'api-lf.fanqiesdk.com') {
        return _json(<String, dynamic>{
          'code': 0,
          'data': <String, dynamic>{
            'ret_data': <Map<String, dynamic>>[
              <String, dynamic>{
                'book_id': '4001',
                'title': '网页兜底书',
                'author': '兜底作者',
                'thumb_url': 'https://img/cover.jpg',
              },
            ],
          },
        });
      }
      return http.Response('', 404);
    });

    final raw = await c.search('兜底');
    expect(raw.map((b) => b['book_id']), <String>['4001']);
    expect(calls.any((u) => u.host == 'api-lf.fanqiesdk.com'), isTrue);
    expect(c.lastErrors.any((e) => e.contains('签名搜索失败')), isTrue);
  });

  test('纯数字书号直查详情，并把命中的书排在第一位', () async {
    final calls = <Uri>[];
    final c = await _client((req) async {
      final u = req.url;
      calls.add(u);
      if (u.host == 'fanqienovel.com' && u.path == '/api/book/info') {
        expect(u.queryParameters['bookId'], '7143038691944959011');
        return _json(<String, dynamic>{
          'code': 0,
          'data': <String, dynamic>{
            'bookId': '7143038691944959011',
            'bookName': '十日终焉',
            'author': '杀虫队队员',
            'thumbUrl': 'https://img/10.jpg',
            'wordNumber': '3201288',
            'creationStatus': '0',
          },
        });
      }
      if (u.host == 'novel.snssdk.com') {
        return _json(<String, dynamic>{
          'code': 0,
          'data': <String, dynamic>{
            'ret_data': <Map<String, dynamic>>[
              <String, dynamic>{
                'book_id': '5001',
                'title': '十日终焉同人',
                'author': '同人作者',
              },
            ],
          },
        });
      }
      if (u.host == 'fanqienovel.com' && u.path.startsWith('/reading/')) {
        return _json(_signedTab(const [], hasMore: false));
      }
      if (u.host.endsWith('fqnovel.com')) {
        return _json(_signedTab(const [], hasMore: false));
      }
      return http.Response('', 404);
    });

    final raw = await c.search('7143038691944959011');
    expect(raw.first['bookId'], '7143038691944959011');
    expect(raw.first['bookName'], '十日终焉');
    expect(raw.any((b) => b['book_id'] == '5001'), isTrue);

    final repo = FanqieRepository(c);
    final books = await repo.search('7143038691944959011');
    expect(books.first.name, '十日终焉');
    expect(books.first.coverUrl, 'https://img/10.jpg');
    expect(books.first.status, '完结');
  });
}