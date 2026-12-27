/// 七猫搜索漏书修复的离线契约测试（MockClient，不连真网）。
///
/// 覆盖：多页合并去重、广告/听书槽位过滤、精确书名优先、局部页失败容错、
/// 全部失败抛错、纯数字书号直查置顶。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:moyue_reader/data/qimao_client.dart';

http.Response _json(Object body, {int status = 200}) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: const <String, String>{'content-type': 'application/json'},
);

http.Response _searchResp(List<Map<String, dynamic>> books, {int page = 1}) =>
    _json(<String, dynamic>{
      'code': 0,
      'data': <String, dynamic>{
        'meta': <String, dynamic>{
          'page': page,
          'next_page': books.isEmpty ? 0 : page + 1,
        },
        'books': books,
      },
    });

Map<String, dynamic> _bk(String id, String title, {String author = '作者'}) =>
    <String, dynamic>{
      'id': id,
      'original_title': title,
      'original_author': author,
      'score': '9.0',
      'is_audio': '0',
    };

void main() {
  test('多页合并去重：过滤广告/听书槽位，精确书名排最前，请求 4 页', () async {
    final pagesRequested = <String>[];
    final client = QimaoClient(
      httpClient: MockClient((req) async {
        final page = req.url.queryParameters['page'] ?? '';
        final wd = req.url.queryParameters['wd'] ?? '';
        if (req.url.path == '/search/v1/words') {
          expect(wd, '九星霸体诀');
          pagesRequested.add(page);
          if (page == '1') {
            return _searchResp(<Map<String, dynamic>>[
              _bk('100', '九星霸体诀后传'),
              _bk('101', '别的书'),
              <String, dynamic>{'id': null, 'original_title': null}, // 广告槽
              <String, dynamic>{
                ..._bk('a1', '九星霸体诀'),
                'is_audio': '1',
                'data_type': 'album',
              },
            ], page: 1);
          }
          if (page == '2') {
            return _searchResp(<Map<String, dynamic>>[
              _bk('101', '别的书'), // 相邻页重叠，去重
              _bk('200', '九星霸体诀', author: '平凡魔术师'), // 精确
            ], page: 2);
          }
          return _searchResp(const <Map<String, dynamic>>[], page: int.parse(page));
        }
        return http.Response('', 404);
      }),
    );
    final repo = QimaoRepository(client);
    final books = await repo.search('九星霸体诀');
    expect(pagesRequested.toSet(), <String>{'1', '2', '3', '4'});
    final ids = [for (final b in books) QimaoRepository.bookIdOf(b)];
    expect(ids, <String>['200', '100', '101']);
    expect(books.first.name, '九星霸体诀');
    expect(books.first.author, '平凡魔术师');
    expect(books.first.bookUrl, 'https://www.qimao.com/book/200/');
    expect(books.first.sourceName, '七猫免费小说');
  });

  test('单页失败容错：第 1 页 500，其余页结果照常返回', () async {
    final client = QimaoClient(
      httpClient: MockClient((req) async {
        final page = req.url.queryParameters['page'];
        if (page == '1') return http.Response('boom', 500);
        if (page == '2') {
          return _searchResp(<Map<String, dynamic>>[_bk('300', '帝霸')], page: 2);
        }
        return _searchResp(const <Map<String, dynamic>>[]);
      }),
    );
    final books = await QimaoRepository(client).search('帝霸');
    expect(books.map((b) => b.name), <String>['帝霸']);
  });

  test('4 页全部失败时抛出异常，不伪装成空结果', () async {
    final client = QimaoClient(
      httpClient: MockClient((req) async => http.Response('boom', 500)),
    );
    await expectLater(
      QimaoRepository(client).search('帝霸'),
      throwsA(isA<Exception>()),
    );
  });

  test('纯数字书号直查详情并置顶，搜索里的同 id 结果不重复', () async {
    final client = QimaoClient(
      httpClient: MockClient((req) async {
        if (req.url.path == '/api/v4/book/detail') {
          expect(req.url.queryParameters['id'], '219542');
          return _json(<String, dynamic>{
            'code': 0,
            'data': <String, dynamic>{
              'book': <String, dynamic>{
                'id': 219542,
                'title': '全球灾变之末日游戏',
                'author': '我爱吃猫片',
                'image_link': 'https://img/cover.jpg',
                'is_over': 1,
                'words_num': 5023003,
                'category2_name': '末世危机',
                'latest_chapter_title': '第2210章 星耀终结',
                'update_time': 1724853865,
              },
            },
          });
        }
        if (req.url.path == '/search/v1/words') {
          final page = req.url.queryParameters['page'];
          if (page == '1') {
            return _searchResp(<Map<String, dynamic>>[
              _bk('1777603', '绝响 1942'),
              _bk('219542', '全球灾变之末日游戏'),
            ]);
          }
          return _searchResp(const <Map<String, dynamic>>[]);
        }
        return http.Response('', 404);
      }),
    );
    final books = await QimaoRepository(client).search('219542');
    final ids = [for (final b in books) QimaoRepository.bookIdOf(b)];
    expect(ids.first, '219542');
    expect(ids.where((e) => e == '219542').length, 1);
    expect(books.first.name, '全球灾变之末日游戏');
    expect(books.first.author, '我爱吃猫片');
    expect(books.first.status, '完结');
    expect(books.first.wordCount, '5023003');
    expect(books.first.kind, '末世危机');
  });

  test('搜索入参透传 page/tab，默认 tab=0 第 1 页', () async {
    final urls = <Uri>[];
    final client = QimaoClient(
      httpClient: MockClient((req) async {
        urls.add(req.url);
        return _searchResp(const <Map<String, dynamic>>[]);
      }),
    );
    await client.search('帝霸');
    await client.search('帝霸', page: 3, tab: '1');
    expect(urls[0].queryParameters['page'], '1');
    expect(urls[0].queryParameters['tab'], '0');
    expect(urls[1].queryParameters['page'], '3');
    expect(urls[1].queryParameters['tab'], '1');
    expect(urls[0].queryParameters['sign'], isNotNull);
  });
}