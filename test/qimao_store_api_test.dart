/// 七猫书城只读接口解析测试（全离线：MockClient 注入，不连真网）。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:moyue_reader/data/qimao_client.dart';
import 'package:moyue_reader/data/qimao_store_api.dart';

http.Response _json(Object body, {int status = 200}) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: const <String, String>{'content-type': 'application/json'},
);

void main() {
  test('热搜词：请求带签名并解析标题', () async {
    Uri? seen;
    final client = QimaoClient(
      httpClient: MockClient((req) async {
        seen = req.url;
        return _json({
          'data': {
            'list': [
              {'id': '141577', 'title': '雪中悍刀行'},
              {'id': '', 'mark': '216849', 'title': '王妃日日想和离'},
              {'id': '1', 'title': ''},
            ],
          },
        });
      }),
    );
    final api = QimaoStoreApi(client: client);
    final words = await api.hotWords();
    expect(words.map((e) => e.title).toList(), ['雪中悍刀行', '王妃日日想和离']);
    expect(words[1].id, '216849');
    expect(seen!.host, 'api-bc.wtzw.com');
    expect(seen!.path, '/api/v1/search/hot-word');
    expect(seen!.queryParameters['sign'], isNotEmpty);
  });

  test('榜单：解析类型并过滤匿名不可用榜，书籍字段归一化', () async {
    final client = QimaoClient(
      httpClient: MockClient((req) async {
        expect(req.url.path, '/api/v1/leader-board');
        expect(req.url.queryParameters['rank_type'], 'must_read_list');
        expect(req.url.queryParameters['tab_type'], '1');
        return _json({
          'data': {
            'rank_list': [
              {'type': 'must_read_list', 'title': '必读榜'},
              {'type': 'hot_search_list', 'title': '热搜榜'},
              {'type': 'rec_list', 'title': '推荐榜'},
              {'type': 'secondary-story-store', 'title': '次要'},
            ],
            'books': [
              {
                'id': '195631',
                'title': '太荒吞天诀',
                'image_link': 'https://cdn.example/cover.jpg',
                'sub_title': '扮猪吃虎・连载・1704万字',
                'heat_number': '必读指数97.5',
                'book_tag_list': ['蝉联', '榜首'],
                'read_tags': ['当月902.4万次阅读'],
              },
              {'id': '143170', 'title': '剑来'},
              {'id': '', 'title': '无 id 丢弃'},
            ],
          },
        });
      }),
    );
    final api = QimaoStoreApi(client: client);
    final board = await api.rankBoard(genderTab: 1);
    expect(board.types.map((e) => e.type).toList(), ['must_read_list', 'rec_list']);
    expect(board.books.length, 2);
    final first = board.books.first;
    expect(first.name, '太荒吞天诀');
    expect(first.heat, '必读指数97.5');
    expect(first.subTitle, '扮猪吃虎・连载・1704万字');
    expect(first.wordCount, '1704万字');
    expect(first.status, '连载中');
    expect(first.tags, contains('蝉联'));
    final book = first.toBook();
    expect(book.bookUrl, 'https://www.qimao.com/book/195631/');
    expect(book.sourceUrl, kQimaoSourceUrl);
    expect(book.sourceName, kQimaoSourceName);
  });

  test('分类树与分类书籍：成对 category_id/type、10 本/页判定还有更多', () async {
    final calls = <Uri>[];
    final client = QimaoClient(
      httpClient: MockClient((req) async {
        calls.add(req.url);
        if (req.url.path == '/api/v5/category/index') {
          return _json({
            'data': {
              'category_list': [
                {
                  'title': '热门',
                  'list': [
                    {'category_id': '570', 'category_type': '2', 'title': '爽文'},
                    {'category_id': '758', 'category_type': '2', 'title': '都市'},
                  ],
                },
                {'title': '空组', 'list': []},
              ],
            },
          });
        }
        if (req.url.path == '/api/v5/category/get-list') {
          final page = int.parse(req.url.queryParameters['page']!);
          final n = page == 1 ? 10 : 3;
          return _json({
            'data': {
              'title': '爽文',
              'annotation': '故事情节爽快',
              'meta': {'total_pages': '1000', 'page': '$page'},
              'books': [
                for (var i = 0; i < n; i++)
                  {
                    'id': '${page * 100 + i}',
                    'title': '书$page-$i',
                    'intro': '简介',
                    'sub_title': '杀伐果断・完结・1036万字',
                    'score': '9.1',
                    'image_link': 'https://cdn.example/$i.jpg',
                  },
              ],
            },
          });
        }
        return _json({'errors': {'code': '404'}});
      }),
    );
    final api = QimaoStoreApi(client: client);
    final groups = await api.categoryGroups(genderTab: 1);
    expect(groups.length, 1);
    expect(groups.first.title, '热门');
    expect(groups.first.items.map((e) => e.id).toList(), ['570', '758']);
    expect(groups.first.items.first.type, '2');

    final p1 = await api.categoryBooks(
      genderTab: 1,
      categoryId: '570',
      categoryType: '2',
      page: 1,
    );
    expect(p1.books.length, 10);
    expect(p1.hasMore, isTrue);
    expect(p1.annotation, '故事情节爽快');
    expect(p1.books.first.status, '完结');
    expect(p1.books.first.score, '9.1');

    final p2 = await api.categoryBooks(
      genderTab: 1,
      categoryId: '570',
      categoryType: '2',
      page: 2,
    );
    expect(p2.books.length, 3);
    expect(p2.hasMore, isFalse);
    final catCall = calls.lastWhere(
      (u) => u.path == '/api/v5/category/get-list',
    );
    expect(catCall.queryParameters['category_id'], '570');
    expect(catCall.queryParameters['category_type'], '2');
    expect(catCall.queryParameters['page'], '2');
    expect(catCall.queryParameters['gender'], '1');
    expect(catCall.queryParameters['sort'], '0');
    expect(catCall.queryParameters['sign'], isNotEmpty);
  });

  test('HTTP 200 + errors 业务错误识别为 QimaoApiException', () async {
    final client = QimaoClient(
      httpClient: MockClient((req) async {
        return _json({
          'errors': {
            'code': '44010102',
            'title': '参数错误',
            'details': '参数错误',
          },
        });
      }),
    );
    await expectLater(
      client.search('测试', page: 11),
      throwsA(
        isA<QimaoApiException>().having(
          (e) => e.isParamError,
          'isParamError',
          isTrue,
        ),
      ),
    );
  });

  test('搜索标题兜底清洗高亮 HTML，并保留原书名字段', () {
    expect(cleanQimaoTitle("<b><font color='#ff4242'>九</font>星霸体诀</b>"), '九星霸体诀');
    final item = QimaoBookItem.fromJson({
      'id': '119155',
      'title': "<b><font color='#ff4242'>九</font>星霸体诀</b>",
      'original_author': '平凡魔术师',
      'image_link': 'https://cdn.example/9.jpg',
      'score': '9.2',
    });
    expect(item.name, '九星霸体诀');
    expect(item.author, '平凡魔术师');
    expect(item.score, '9.2');
  });
}