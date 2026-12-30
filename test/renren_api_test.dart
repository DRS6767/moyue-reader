/// 人人书库（renren）书源：签名、地址编解码、正文切段与四个入口的映射。
///
/// 全部用假 client 跑，不联网 —— 这套接口的失败方式（403 设备未授权 /
/// 业务错误藏在 HTTP 200 的 body.code 里）恰好是最容易写错的地方，
/// 用真机验一次的成本远高于在这里断言。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:moyue_reader/data/chapter_error.dart';
import 'package:moyue_reader/data/go_site_adapters.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/renren_api.dart';
import 'package:moyue_reader/data/renren_store.dart';

http.Response _json(Object body, {int status = 200}) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

BookSource _src() => RenrenApi.instance.bookSource();

Map<String, Object?> _bookJson(int id, String title) => {
  'book_id': id,
  'title': title,
  'author': '作者$id',
  'cover': 'https://img.myrrcdn.com/image/$id/${id}s.jpg',
  'intro': '   第一段\r\n    第二段',
  'last_chapter': '第9章 终点',
  'word_count': 123456,
  'word_count_text': '12.3万字',
  'is_finished': true,
  'updated_at': 1724461928,
};

void main() {
  test('搜索：签名头齐全且 X-Sign 与载荷一致，结果映射成 Book', () async {
    final requests = <http.Request>[];
    RenrenApi.instance.debugUseClient(
      MockClient((req) async {
        requests.add(req);
        if (req.url.path == '/v1/device/register') {
          return _json({
            'code': 0,
            'msg': 'ok',
            'data': {'token': 'tok-123', 'server_time': 1765000000},
          });
        }
        return _json({
          'code': 0,
          'msg': 'ok',
          'data': {
            'list': [_bookJson(74233, '斗罗之无极')],
            'total': 1,
            'page': 1,
          },
        });
      }),
    );

    final books = await GoSiteAdapters.search(_src(), '斗罗');

    expect(books, hasLength(1));
    final b = books.first;
    expect(b.name, '斗罗之无极');
    // 搜索统一收口 prepareSearchBooks → cleanSearchAuthor 会剥掉作者名前的
    // 「作者」标签（冒号/空白可有可无，见 search_compat.dart 的
    // _kAuthorPrefixRe）；这里的夹具是合成的 '作者$id'，清洗后为裸 id。
    expect(b.author, '74233');
    expect(b.bookUrl, 'https://v1.renrenapi.com/v1/book/74233');
    expect(b.wordCount, '12.3万字');
    expect(b.status, '完结');
    expect(b.intro, '第一段\n第二段');

    final search = requests.firstWhere((r) => r.url.path == '/v1/search');
    expect(search.url.queryParameters['q'], '斗罗');
    expect(search.url.queryParameters['type'], 'all');
    expect(search.headers['X-Did'], RenrenApi.instance.did);
    expect(search.headers['X-Dev-Token'], 'tok-123');
    expect(search.headers['X-Ver'], kRenrenVersion);
    expect(search.headers['User-Agent'], kRenrenUserAgent);
    // 用同一个 ts / nonce / did / token 重算签名：服务端就是这么校验的
    final payload =
        'req|GET|/v1/search|${search.headers['X-Ts']}|'
        '${search.headers['X-Nonce']}|${RenrenApi.instance.did}|tok-123';
    expect(search.headers['X-Sign'], RenrenApi.hmacHex(payload));
  });

  test('403 设备未授权：自动重注册并重试一次', () async {
    var registerCount = 0;
    var searchCount = 0;
    RenrenApi.instance.debugUseClient(
      MockClient((req) async {
        if (req.url.path == '/v1/device/register') {
          registerCount++;
          return _json({
            'code': 0,
            'msg': 'ok',
            'data': {'token': 'tok-$registerCount'},
          });
        }
        searchCount++;
        if (searchCount == 1) {
          return _json({'code': 403, 'msg': '设备未授权', 'data': null});
        }
        return _json({
          'code': 0,
          'msg': 'ok',
          'data': {
            'list': [_bookJson(1, '重试成功')],
          },
        });
      }),
    );

    final list = await RenrenApi.instance.search('剑来');
    expect(list, hasLength(1));
    expect(searchCount, 2);
    expect(registerCount, greaterThanOrEqualTo(1));
  });

  test('401 映射成「需要登录」的不可重试章节错误', () async {
    RenrenApi.instance.debugUseClient(
      MockClient(
        (req) async => _json({'code': 401, 'msg': '请先登录', 'data': null}),
      ),
    );
    await expectLater(
      RenrenApi.instance.chapterText(4101, 1449),
      throwsA(
        isA<RenrenAuthException>().having((e) => e.code, 'code', 401),
      ),
    );
    final mapped = RenrenApi.toChapterError(
      const RenrenAuthException(401, '请先登录'),
    );
    expect(mapped.blocker, ChapterBlocker.login);
    expect(mapped.fatal, isTrue);
  });

  test('目录一页 500 自动翻页；正文按 \\r\\r\\n 切段并清水印', () async {
    final pages = <int>[];
    RenrenApi.instance.debugUseClient(
      MockClient((req) async {
        final p = req.url.path;
        final page = int.tryParse(req.url.queryParameters['page'] ?? '1') ?? 1;
        if (p.endsWith('/chapters')) {
          pages.add(page);
          final start = page == 1 ? 1 : 501;
          final count = page == 1 ? 500 : 3;
          return _json({
            'code': 0,
            'msg': 'ok',
            'data': {
              'book_id': 4101,
              'page': page,
              'size': 500,
              'list': [
                for (var i = 0; i < count; i++)
                  {
                    'chapter_id': 1449 + start + i,
                    'title': '第${start + i}章',
                    'order': start + i,
                  },
              ],
            },
          });
        }
        if (p.contains('/chapter/')) {
          return _json({
            'code': 0,
            'msg': 'ok',
            'data': {
              'book_id': 4101,
              'chapter_id': 1449,
              'title': '第1章 大玄幻',
              'content': '第一章 大玄幻\r\r\n    晃悠着朝下落去。16kbook小说网更新\r\r\n'
                  '    第二段正文。\r\r\n',
            },
          });
        }
        return _json({'code': 404, 'msg': '书籍不存在', 'data': null});
      }),
    );

    final book = Book(
      name: '网游之大玄幻',
      bookUrl: RenrenApi.bookUrl(4101),
      sourceUrl: kRenrenBookSourceUrl,
      sourceName: '人人书库',
    );
    final toc = await GoSiteAdapters.toc(_src(), book);
    expect(pages, [1, 2]);
    expect(toc, hasLength(503));
    expect(toc.last.url, 'https://v1.renrenapi.com/v1/book/4101/chapter/1952');

    final lines = await GoSiteAdapters.content(_src(), toc[1]);
    expect(lines, [
      '第一章 大玄幻',
      '晃悠着朝下落去。',
      '第二段正文。',
    ]);
    expect(lines.any((l) => l.contains('16kbook')), isFalse);
  });

  test('地址编解码：bookUrl / chapterUrl 里的 id 能原样取回', () {
    final bu = RenrenApi.bookUrl(74233);
    final cu = RenrenApi.chapterUrl(74233, 1449);
    expect(RenrenApi.bookIdOf(bu), 74233);
    expect(RenrenApi.bookIdOf(cu), 74233);
    expect(RenrenApi.chapterIdOf(cu), 1449);
    expect(RenrenApi.chapterIdOf(bu), 0);
  });

  test('javaUrlEncode 与原版 URLEncoder 一致（空格 +、中文 %XX 大写）', () {
    expect(RenrenApi.javaUrlEncode('斗罗 大陆'), '%E6%96%97%E7%BD%97+%E5%A4%A7%E9%99%86');
    expect(RenrenApi.javaUrlEncode('a-b_c.d*e'), 'a-b_c.d*e');
  });

  test('发现接口：home / categories / rank 的路径、签名与书单映射', () async {
    final requests = <http.Request>[];
    RenrenApi.instance.debugUseClient(
      MockClient((req) async {
        requests.add(req);
        if (req.url.path == '/v1/device/register') {
          return _json({
            'code': 0,
            'msg': 'ok',
            'data': {'token': 'tok-123', 'server_time': 1765000000},
          });
        }
        if (req.url.path == '/v1/home') {
          return _json({
            'code': 0,
            'msg': 'ok',
            'data': {
              'daily': [_bookJson(1, '每日书')],
              'moregood': [_bookJson(2, '好评书')],
              'finish': [_bookJson(3, '完结书')],
              'guess': const <Object?>[],
            },
          });
        }
        if (req.url.path == '/v1/categories') {
          return _json({
            'code': 0,
            'msg': 'ok',
            'data': {
              'list': [
                {
                  'category_id': 11,
                  'name': '玄幻',
                  'short_name': '玄幻',
                  'channel': 1,
                  'count': 34567,
                },
              ],
            },
          });
        }
        if (req.url.path == '/v1/rank') {
          return _json({
            'code': 0,
            'msg': 'ok',
            'data': {
              'list': [_bookJson(4, '周榜书')],
              'type': 'week',
              'page': 1,
              'total': 20,
              'size': 20,
            },
          });
        }
        return _json({'code': 404, 'msg': '没有', 'data': null});
      }),
    );

    final dir = await Directory.systemTemp.createTemp('renren-store-test');
    addTearDown(() => dir.delete(recursive: true));

    final store = RenrenStore.instance;
    await store.init(dir);
    await store.refresh();

    // 首页四块里 guess 空 → 不出区块；再加一张周榜 = 4 块。
    expect(store.blocks, hasLength(4));
    expect(store.blocks.first.title, '每日更新');
    expect(store.blocks.last.title, '周榜');
    expect(store.blocks.first.books.single.name, '每日书');
    expect(store.blocks.first.books.single.bookUrl, RenrenApi.bookUrl(1));
    expect(store.blocks.first.books.single.status, '完结');
    expect(store.blocks.first.books.single.intro, '第一段\n第二段');
    expect(store.categories.single.name, '玄幻');
    expect(store.categories.single.isMale, isTrue);

    final home = requests.firstWhere((r) => r.url.path == '/v1/home');
    expect(home.url.queryParameters['channel'], '0');
    final payload = 'req|GET|/v1/home|' +
        home.headers['X-Ts']! +
        '|' +
        home.headers['X-Nonce']! +
        '|' +
        RenrenApi.instance.did +
        '|' +
        home.headers['X-Dev-Token']!;
    expect(home.headers['X-Sign'], RenrenApi.hmacHex(payload));

    final rank = requests.firstWhere((r) => r.url.path == '/v1/rank');
    expect(rank.url.queryParameters['type'], 'week');
  });
}