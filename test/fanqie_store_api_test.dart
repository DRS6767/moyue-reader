import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:moyue_reader/data/fanqie_store_api.dart';

http.Response _json(
  Object? body, {
  int status = 200,
  Map<String, String> headers = const <String, String>{},
}) {
  return http.Response.bytes(
    utf8.encode(jsonEncode(body)),
    status,
    headers: <String, String>{
      'content-type': 'application/json; charset=utf-8',
      ...headers,
    },
  );
}

http.Response _ok(
  Object? data, {
  String message = 'success',
  Map<String, String> headers = const <String, String>{},
}) {
  return _json(
    <String, dynamic>{'code': 0, 'message': message, 'data': data},
    headers: headers,
  );
}

class _FakeTabGateway {
  Map<String, dynamic>? lastCall;
  Map<String, dynamic> response = <String, dynamic>{
    'items': <Map<String, dynamic>>[
      <String, dynamic>{'book_id': '1', 'book_name': '小说一'},
    ],
    'cursor': 'next-cursor',
    'hasMore': true,
    'offset': 20,
  };

  Future<Map<String, dynamic>> searchTabRaw(
    String keyword, {
    int tabType = 3,
    int offset = 0,
    String? cursor,
    int count = 20,
  }) async {
    lastCall = <String, dynamic>{
      'keyword': keyword,
      'tabType': tabType,
      'offset': offset,
      'cursor': cursor,
      'count': count,
    };
    return response;
  }
}

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('fanqie_store_test');
  });

  tearDown(() {
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('解析热搜、联想、分类、分类书单、榜单、更新和书籍详情', () async {
    final requests = <Uri>[];
    final api = FanqieStoreApi(
      httpClient: MockClient((request) async {
        requests.add(request.url);
        final u = request.url;
        if (u.path == '/api/novel/channel/homepage/search/hot/v1/') {
          return _ok(<Map<String, dynamic>>[
            <String, dynamic>{
              'book_id': '1001',
              'title': '热搜书',
              'author': '作者甲',
              'thumb_url': 'https://img/1.jpg',
            },
          ]);
        }
        if (u.path == '/api/novel/channel/homepage/search/suggest/v1/') {
          expect(u.queryParameters['q'], '剑来');
          return _ok(<Map<String, dynamic>>[
            <String, dynamic>{'book_id': '1002', 'title': '联想书'},
          ]);
        }
        if (u.path ==
            '/api/novel/channel/homepage/new_category/page/data/v1/') {
          return _ok(<String, dynamic>{
            'boy_category': <Map<String, dynamic>>[
              <String, dynamic>{
                'category_id': '1',
                'category_name': '都市',
                'thumb_url_list': <String>['https://img/cat.jpg'],
              },
            ],
            'girl_category': <Map<String, dynamic>>[],
            'publish_category': null,
            'audio_category': <Map<String, dynamic>>[
              <String, dynamic>{'id': '9', 'name': '听书分类'},
            ],
          });
        }
        if (u.path ==
            '/api/novel/channel/homepage/new_category/book_list/v1/') {
          expect(u.queryParameters['category_id'], '1');
          return _ok(<String, dynamic>{
            'category_desc': '都市精选',
            'data': <Map<String, dynamic>>[
              <String, dynamic>{
                'book_id': '2001',
                'book_name': '分类书',
                'author': '乙',
                'abstract': '简介',
                'word_number': 123456,
                'creation_status': 0,
                'tags': <Map<String, dynamic>>[
                  <String, dynamic>{'name': '都市'},
                  <String, dynamic>{'tag_name': '热血'},
                ],
              },
            ],
            'has_more': 0,
          });
        }
        if (u.path == '/api/rank/recommend/list') {
          final gender = u.queryParameters['type'];
          return _ok(<String, dynamic>{
            'list': <Map<String, dynamic>>[
              <String, dynamic>{
                'bookId': gender == '0' ? '3001' : '3002',
                'bookName': gender == '0' ? '男频榜书' : '女频榜书',
                'author': '丙',
                'thumbUri': 'cover/3.jpg',
                'abstract': '榜单简介',
                'category': '玄幻',
              },
            ],
          });
        }
        if (u.path == '/api/rank/recent/update/list') {
          return _ok(<String, dynamic>{
            'data': <Map<String, dynamic>>[
              <String, dynamic>{
                'bookId': '4001',
                'bookName': '更新书',
                'itemId': '4101',
                'title': '第 10 章',
                'updateTime': 1766700000,
              },
            ],
          });
        }
        if (u.path == '/api/book/info') {
          expect(u.queryParameters['bookId'], '5001');
          return _ok(<String, dynamic>{
            'bookId': '5001',
            'bookName': '详情书',
            'author': '丁',
            'abstract': '详情简介',
            'thumbUrl': 'https://img/5.jpg',
            'wordNumber': '88888',
            'creationStatus': '1',
            'categoryV2': <String, dynamic>{'category_name': '仙侠'},
          });
        }
        return http.Response('not found', 404);
      }),
    );

    final hot = await api.hotWords();
    expect(hot.single.name, '热搜书');
    expect(hot.single.id, '1001');
    expect(hot.single.cover, 'https://img/1.jpg');

    final suggest = await api.suggestions('剑来');
    expect(suggest.single.name, '联想书');

    final categories = await api.categories();
    expect(categories['male']!.single.name, '都市');
    expect(categories['male']!.single.cover, 'https://img/cat.jpg');
    expect(categories['audio']!.single.id, '9');
    expect(categories['publish'], isEmpty);

    final categoryBooks = await api.categoryBooks('1');
    expect(categoryBooks.description, '都市精选');
    expect(categoryBooks.books.single.name, '分类书');
    expect(categoryBooks.books.single.wordCountText, '12.3万字');
    expect(categoryBooks.books.single.statusText, '完结');
    expect(categoryBooks.books.single.tags, <String>['都市', '热血']);

    final male = await api.rankRecommend(0);
    final female = await api.rankRecommend(1);
    expect(male.single.id, '3001');
    expect(female.single.id, '3002');
    expect(male.single.cover,
        'https://p6-novel.byteimg.com/origin/cover/3.jpg');

    final recent = await api.recentUpdates();
    expect(recent.single.lastChapter, '第 10 章');
    expect(recent.single.updateTime, contains('2025'));

    final info = await api.bookInfo('5001');
    expect(info.category, '仙侠');
    expect(info.statusText, '连载中');
    final book = info.toBook();
    expect(book.bookUrl, 'https://fanqienovel.com/page/5001');
    expect(book.sourceName, '番茄小说');
    expect(book.kind, '仙侠');

    // SSDK 公共参数必须随请求带上。
    final sdk = requests.firstWhere((u) => u.host == 'novel.snssdk.com');
    expect(sdk.queryParameters['aid'], '1967');
    expect(sdk.queryParameters['version_code'], '57700');
    expect(sdk.queryParameters['device_platform'], 'android');
  });

  test('多类型搜索使用外部网关并保留 cursor/hasMore/offset', () async {
    final gateway = _FakeTabGateway();
    final api = FanqieStoreApi(tabSearcher: gateway.searchTabRaw);
    final page = await api.searchByType(
      '剑来',
      tabType: 2,
      offset: 20,
      cursor: 'old-cursor',
    );

    expect(gateway.lastCall, <String, dynamic>{
      'keyword': '剑来',
      'tabType': 2,
      'offset': 20,
      'cursor': 'old-cursor',
      'count': 20,
    });
    expect(page.items.single.id, '1');
    expect(page.cursor, 'next-cursor');
    expect(page.hasMore, isTrue);
    expect(page.offset, 20);
  });

  test('登录二维码、扫码跳转、session Cookie 持久化和进度校验', () async {
    final cookieFile = File('${tempDir.path}/fanqie_account.json');
    var checkCount = 0;
    final csrfRequests = <String>[];
    final api = FanqieStoreApi(
      accountFile: cookieFile,
      httpClient: MockClient((request) async {
        final u = request.url;
        csrfRequests.add(request.headers['x-tt-passport-csrf-token'] ?? '');

        if (u.path == '/main/writer/login') {
          return http.Response(
            '<html></html>',
            200,
            headers: <String, String>{
              'set-cookie':
                  'prelogin=abc; Domain=fanqienovel.com; Path=/',
            },
          );
        }
        if (u.path == '/passport/web/get_qrcode/') {
          expect(u.queryParameters['aid'], '2503');
          return _ok(
            <String, dynamic>{
              'token': 'qr-token',
              'qrcode': 'data:image/png;base64,QUJD',
              'expire_time': 1798364934,
              'copywriting': jsonEncode(<String, dynamic>{'desc': '手机确认'}),
            },
            message: 'success',
          ).copyWith(headers: <String, String>{
            'set-cookie':
                'passport_csrf_token=csrf-token; Domain=fanqienovel.com; Path=/',
          });
        }
        if (u.path == '/passport/web/check_qrconnect/') {
          checkCount++;
          if (checkCount == 1) {
            return _ok(<String, dynamic>{'status': 'scanned'});
          }
          return http.Response(
            '',
            302,
            headers: <String, String>{
              'location': '/complete-login',
              'set-cookie':
                  'sessionid=session-secret; Domain=fanqienovel.com; Path=/',
            },
          );
        }
        if (u.path == '/complete-login') {
          return http.Response('', 302,
              headers: <String, String>{'location': '/'});
        }
        if (u.path == '/api/reader/book/progress') {
          return _ok(<dynamic>[]);
        }
        return http.Response('not found', 404);
      }),
    );

    final qr = await api.startLogin();
    expect(qr.token, 'qr-token');
    expect(qr.qrBase64, 'QUJD');
    expect(qr.tip, '手机确认');
    expect(qr.expiresAt, isNotNull);
    expect(await cookieFile.exists(), isFalse,
        reason: '登录成功前不应把临时 Cookie 落盘');

    final scanned = await api.pollLogin('qr-token');
    expect(scanned.status, 'scanned');
    expect(api.isLoggedIn, isFalse);

    final confirmed = await api.pollLogin('qr-token');
    expect(confirmed.loggedIn, isTrue);
    expect(confirmed.status, 'confirm');
    expect(api.isLoggedIn, isTrue);
    expect(await cookieFile.exists(), isTrue);
    final saved = jsonDecode(await cookieFile.readAsString())
        as Map<String, dynamic>;
    expect((saved['cookies'] as Map)['sessionid'], 'session-secret');

    // 登录后的账号请求必须带 Cookie 与 CSRF 头。
    expect(csrfRequests, contains('csrf-token'));

    final restored = FanqieStoreApi(accountFile: cookieFile);
    expect(await restored.restoreSession(), isTrue);
    expect(restored.isLoggedIn, isTrue);

    await restored.logout();
    expect(restored.isLoggedIn, isFalse);
    expect(await cookieFile.exists(), isFalse);
  });

  test('书架、批量详情、阅读进度、划线摘要和单书划线解析', () async {
    final cookieFile = File('${tempDir.path}/fanqie_account.json');
    await cookieFile.writeAsString(jsonEncode(<String, dynamic>{
      'cookies': <String, String>{
        'sessionid': 'session',
        'passport_csrf_token': 'csrf',
      },
    }));
    final detailBodies = <Map<String, dynamic>>[];
    final bookmarkRequests = <Uri>[];

    final api = FanqieStoreApi(
      accountFile: cookieFile,
      httpClient: MockClient((request) async {
        final u = request.url;
        expect(request.headers['cookie'], contains('sessionid=session'));

        if (u.path == '/api/reader/book/progress') {
          return _ok(<Map<String, dynamic>>[
            <String, dynamic>{
              'book_id': '1',
              'item_id': '11',
              'index': 12,
              'read_progress': 0.42,
              'read_timestamp': 1766700000,
            },
          ]);
        }
        if (u.path == '/reading/bookapi/bookshelf/info/v:version/') {
          return _ok(<String, dynamic>{
            'book_shelf_info': <Map<String, dynamic>>[
              <String, dynamic>{'book_id': '1', 'add_shelf_time': 1766},
              <String, dynamic>{'book_id': '2'},
            ],
          });
        }
        if (u.path == '/api/bookshelf/multidetail') {
          detailBodies.add(jsonDecode(request.body) as Map<String, dynamic>);
          return _ok(<String, dynamic>{
            'detail_list': <Map<String, dynamic>>[
              <String, dynamic>{
                'book_id': '1',
                'book_name': '书架书一',
                'author': '作者',
                'thumb_url': 'https://img/1.jpg',
                'title': '第 12 章',
                'real_chapter_order': 12,
                'serial_count': 100,
              },
              <String, dynamic>{
                'book_id': '2',
                'book_name': '书架书二',
                'title': '第 3 章',
              },
            ],
          });
        }
        if (u.path == '/reading/reader/bookmark/personal_list/') {
          return _ok(<String, dynamic>{
            'personal_bookmark_data': <Map<String, dynamic>>[
              <String, dynamic>{
                'data': <String, dynamic>{
                  'book_id': '1',
                  'book_name': '书架书一',
                  'author': '作者',
                },
                'underline_num': 7,
                'bookmark_num': 2,
                'notes_num': 3,
                'update_time': 1766700000,
              },
            ],
            'has_more': 0,
            'next_offset': 20,
          });
        }
        if (u.path == '/reading/reader/bookmark/list/') {
          bookmarkRequests.add(u);
          expect(u.queryParameters['book_id'], '1');
          expect(u.queryParameters['next_id'], '0');
          return _ok(<String, dynamic>{
            'bookmark_data': <Map<String, dynamic>>[
              <String, dynamic>{
                'bookmark_id': 'b1',
                'book_id': '1',
                'item_id': '11',
                'bookmark_form_type': 2,
                'para_content': '这是划线正文',
                'line_pos': 3,
                'modify_time': 1766700000,
                'item_info': <String, dynamic>{'title': '第 12 章'},
              },
              <String, dynamic>{
                'bookmark_id': 'n1',
                'book_id': '1',
                'bookmark_form_type': 1,
                'para_content': '这是笔记，不应进入划线列表',
              },
            ],
            'has_more': true,
            'next_offset': 20,
            'next_id': '2',
          });
        }
        return http.Response('not found', 404);
      }),
    );
    expect(await api.restoreSession(), isTrue);

    final progress = await api.getProgress();
    expect(progress.single.bookId, '1');
    expect(progress.single.progressPercent, '42%');

    final shelf = await api.getShelf();
    expect(shelf.map((e) => e.bookId), <String>['1', '2']);
    final detailed = await api.getBookDetails(
      shelf,
      progress: progress,
    );
    expect(detailed.first.name, '书架书一');
    expect(detailed.first.currentChapter, '第 12 章');
    expect(detailed.first.chapterOrder, 12);
    expect(detailed.first.serialCount, 100);
    expect(detailed.first.itemId, '11');
    expect(detailBodies.single['books'], hasLength(2));

    final summaries = await api.getBookmarkSummaries();
    expect(summaries.items.single.underlineCount, 7);
    expect(summaries.items.single.noteCount, 3);
    expect(summaries.hasMore, isFalse);

    final bookmarks = await api.getBookmarks('1');
    expect(bookmarks.items, hasLength(1));
    expect(bookmarks.items.single.content, '这是划线正文');
    expect(bookmarks.items.single.chapterTitle, '第 12 章');
    expect(bookmarks.hasMore, isTrue);
    expect(bookmarks.nextOffset, 20);
    expect(bookmarks.nextId, '2');
    expect(bookmarkRequests.single.queryParameters['version_code'], '74132');
  });

  test('401 和登录业务码转成 AuthException，并清空内存登录态', () async {
    final cookieFile = File('${tempDir.path}/auth.json');
    await cookieFile.writeAsString(jsonEncode(<String, dynamic>{
      'cookies': <String, String>{'sessionid': 'expired'},
    }));
    final api = FanqieStoreApi(
      accountFile: cookieFile,
      httpClient: MockClient((request) async {
        if (request.url.path == '/api/reader/book/progress') {
          return _json(<String, dynamic>{
            'code': -1,
            'message': '请先登录',
          }, status: 200);
        }
        return http.Response('', 404);
      }),
    );
    await api.restoreSession();
    expect(api.isLoggedIn, isTrue);

    await expectLater(
      api.getProgress(),
      throwsA(isA<FanqieAuthException>()),
    );
    expect(api.isLoggedIn, isFalse);
  });

  test('Cookie 解析只保留番茄域名与合法名称值', () {
    final cookies = parseSetCookies(
      'sessionid=abc-123; Domain=fanqienovel.com; Path=/ , '
      'track=evil; Domain=example.com; Path=/ , '
      'hostonly=xyz; Path=/',
      requestHost: 'fanqienovel.com',
    );
    expect(cookies['sessionid'], 'abc-123');
    expect(cookies['hostonly'], 'xyz');
    expect(cookies.containsKey('track'), isFalse);

    final thirdParty = parseSetCookies(
      'a=1; Domain=.other.com',
      requestHost: 'fanqienovel.com',
    );
    expect(thirdParty, isEmpty);
  });

  test('字段类型漂移和空数组不会让模型解析崩溃', () {
    final item = FanqieBookItem.fromJson(<String, dynamic>{
      'book_id': 123,
      'book_name': 456,
      'author': <String, dynamic>{'name': '对象作者'},
      'tags': <dynamic>[
        <String, dynamic>{'name': '标签A'},
        '标签B',
        null,
      ],
      'word_number': 'not-a-number',
      'read_progress': '0.7',
      'category_v2': <dynamic>[
        <String, dynamic>{'category_name': '男频'},
        '都市',
      ],
    });
    expect(item.id, '123');
    expect(item.name, '456');
    expect(item.author, '对象作者');
    expect(item.tags, <String>['标签A', '标签B']);
    expect(item.wordCount, 'not-a-number');
    expect(item.progress, 0.7);
    expect(item.category, '男频 / 都市');

    final page = FanqieSearchPage.fromRaw(<String, dynamic>{
      'items': <dynamic>[
        <String, dynamic>{'book_id': '1', 'title': '有效'},
        <String, dynamic>{'title': '无 ID'},
      ],
      'cursor': 99,
      'has_more': 1,
    });
    expect(page.items, hasLength(1));
    expect(page.cursor, '99');
    expect(page.hasMore, isTrue);

    final categories = FanqieStoreApi(
      httpClient: MockClient((_) async => _ok(null)),
    );
    expect(categories.categories, throwsA(isA<FanqieFormatException>()));
  });
}

extension on http.Response {
  http.Response copyWith({Map<String, String>? headers}) {
    return http.Response(
      body,
      statusCode,
      headers: <String, String>{
        ...this.headers,
        ...?headers,
      },
    );
  }
}
