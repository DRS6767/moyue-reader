/// 七猫网页端公开接口整合测试（全离线：MockClient 注入，不连真网）。
///
/// 覆盖：网页搜索与 App 搜索合并去重、网页详情/简介/首章预览、相关推荐、
/// 目录 is_vip 合并与兜底、VIP 章不请求/不绕过、网页免费正文回退、
/// 网页分类兜底与 HTML 解析、游客态登录请求头。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/qimao_client.dart';
import 'package:moyue_reader/data/qimao_store_api.dart';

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

const Book _qmBook = Book(
  name: '高武：无限进化，从草蛇到吞天龙君',
  author: '踏雪印',
  bookUrl: 'https://www.qimao.com/book/14613735/',
  sourceUrl: 'https://www.qimao.com',
  sourceName: '七猫免费小说',
);

void main() {
  group('网页搜索合并', () {
    test('App 4 页 + 网页 3 页并发合并去重，网页字段归一化', () async {
      final webPages = <String>[];
      final client = QimaoClient(
        httpClient: MockClient((req) async {
          if (req.url.host == 'api-bc.wtzw.com' &&
              req.url.path == '/search/v1/words') {
            final page = req.url.queryParameters['page'];
            if (page == '1') {
              return _searchResp(<Map<String, dynamic>>[
                _bk('100', '凡人修仙传', author: '忘语'),
              ]);
            }
            return _searchResp(const <Map<String, dynamic>>[]);
          }
          if (req.url.host == 'www.qimao.com' &&
              req.url.path == '/api/search/result') {
            expect(req.url.queryParameters['keyword'], '凡人');
            final page = req.url.queryParameters['page']!;
            webPages.add(page);
            if (page == '1') {
              return _json(<String, dynamic>{
                'data': <String, dynamic>{
                  'page_data': <String, dynamic>{
                    'count': '182',
                    'page': '1',
                    'page_size': '15',
                  },
                  'search_list': <Map<String, dynamic>>[
                    // 与 App 结果重复：保留先出现的 App 条目。
                    <String, dynamic>{
                      'book_id': '100',
                      'title': '凡人修仙传（网页重复）',
                      'author': '忘语',
                    },
                    <String, dynamic>{
                      'book_id': '200',
                      'title': "<i class='red'>凡人</i>修仙：赠送机缘",
                      'author': '凡人修仙',
                      'intro': '网页简介',
                      'image_link': 'https://cdn.example/200.jpg',
                      'category2_name': '东方玄幻',
                      'latest_chapter_title': '第100章 结束',
                      'words_num': '36.22万字',
                      'is_over_txt': '完结',
                      'update_time': '2025-05-14 15:16:43',
                    },
                  ],
                },
              });
            }
            if (page == '2') {
              return _json(<String, dynamic>{
                'data': <String, dynamic>{
                  'search_list': <Map<String, dynamic>>[
                    <String, dynamic>{
                      'book_id': '201',
                      'title': '凡人仙骨',
                      'author': '某作者',
                      'is_over_txt': '连载',
                      'words_num': '12.5万字',
                    },
                  ],
                },
              });
            }
            return _json(<String, dynamic>{
              'data': <String, dynamic>{'search_list': const []},
            });
          }
          return http.Response('not found', 404);
        }),
      );
      final books = await QimaoRepository(client).search('凡人');
      expect(webPages.toSet(), <String>{'1', '2', '3'});
      final ids = <String>[for (final b in books) QimaoRepository.bookIdOf(b)];
      expect(ids.toSet().length, ids.length, reason: '两路重复书号必须去重');
      expect(ids, containsAll(<String>['100', '200', '201']));
      final b200 = books.firstWhere((b) => QimaoRepository.bookIdOf(b) == '200');
      expect(b200.name, '凡人修仙：赠送机缘');
      expect(b200.bookUrl, 'https://www.qimao.com/book/200/');
      expect(b200.status, '完结');
      expect(b200.wordCount, '36.22万字');
      expect(b200.updateTime, '2025-05-14');
      expect(b200.kind, '东方玄幻');
      final b201 = books.firstWhere((b) => QimaoRepository.bookIdOf(b) == '201');
      expect(b201.status, '连载中');
    });

    test('App 搜索全失败但网页有结果时不抛错', () async {
      final client = QimaoClient(
        httpClient: MockClient((req) async {
          if (req.url.path == '/search/v1/words') {
            return http.Response('boom', 500);
          }
          if (req.url.path == '/api/search/result') {
            return _json(<String, dynamic>{
              'data': <String, dynamic>{
                'search_list': <Map<String, dynamic>>[
                  <String, dynamic>{'book_id': '300', 'title': '网页书'},
                ],
              },
            });
          }
          return http.Response('', 404);
        }),
      );
      final books = await QimaoRepository(client).search('网页');
      expect(books.map((b) => QimaoRepository.bookIdOf(b)), <String>['300']);
    });
  });

  group('网页详情、简介与首章预览', () {
    test('bookInfo 合并 App 详情 + 网页主信息 + 网页简介', () async {
      final client = QimaoClient(
        httpClient: MockClient((req) async {
          if (req.url.path == '/api/v4/book/detail') {
            return _json(<String, dynamic>{
              'data': <String, dynamic>{
                'book': <String, dynamic>{
                  'id': 14613735,
                  'title': '高武：无限进化，从草蛇到吞天龙君',
                  'author': '踏雪印',
                  'image_link': 'https://cdn.example/app.jpg',
                },
              },
            });
          }
          if (req.url.path == '/api/book-detail/main-info') {
            expect(req.url.queryParameters['book_id'], '14613735');
            return _json(<String, dynamic>{
              'data': <String, dynamic>{
                'book_detail': <String, dynamic>{
                  'book_id': '14613735',
                  'title': '高武：无限进化，从草蛇到吞天龙君',
                  'author': '踏雪印',
                  'image_link': 'https://cdn.example/web.jpg',
                  'words_num': '11.18',
                  'category_1_name': '都市',
                  'category_2_name': '都市高武',
                  'score': '8.0',
                  'is_over': '0',
                  'latest_chapter_title': '第55章 猎兽团大战蜥王！',
                  'update_time': '2026-12-27 23:26:03',
                },
              },
            });
          }
          if (req.url.path == '/api/book-detail/intro') {
            return _json(<String, dynamic>{
              'data': <String, dynamic>{
                'intro': '网页简介',
                'first_chapter_title': '第1章 无限进化的小蛇！',
                'first_chapter_content': '<p>第一段</p><p>第二段</p>',
              },
            });
          }
          return http.Response('', 404);
        }),
      );
      final info = await QimaoRepository(client).bookInfo(_qmBook);
      expect(info.intro, '网页简介');
      expect(info.rating, '8.0');
      expect(info.kind, '都市高武');
      expect(info.wordCount, '11.18万字');
      expect(info.updateTime, '2026-12-27');
      expect(info.status, '连载中');
      expect(info.lastChapter, '第55章 猎兽团大战蜥王！');
      expect(info.coverUrl, 'https://cdn.example/app.jpg');
      expect(info.tags, contains('都市高武'));
    });

    test('intro 解析首章 HTML 段落与实体', () async {
      final client = QimaoClient(
        httpClient: MockClient((req) async {
          expect(req.url.path, '/api/book-detail/intro');
          return _json(<String, dynamic>{
            'data': <String, dynamic>{
              'intro': '简介&nbsp;正文',
              'first_chapter_title': '第1章  无限进化的小蛇！',
              'first_chapter_content':
                  '<p>第一段&nbsp;内容</p><p>第二段<br/>换行</p>',
              'continue_read_url':
                  'https://www.qimao.com/shuku/14613735-1793882968/',
            },
          });
        }),
      );
      final intro = await QimaoRepository(client).intro('14613735');
      expect(intro, isNotNull);
      expect(intro!.intro, '简介 正文');
      expect(intro.firstChapterTitle, '第1章 无限进化的小蛇！');
      expect(intro.firstChapterParagraphs, <String>['第一段 内容', '第二段', '换行']);
      expect(intro.hasPreview, isTrue);
      expect(intro.continueReadUrl, contains('/shuku/14613735-1793882968/'));
    });

    test('recommend 将 book_read_url 映射成 Book 并排除当前书', () async {
      final client = QimaoClient(
        httpClient: MockClient((req) async {
          expect(req.url.path, '/api/book-detail/recommend');
          return _json(<String, dynamic>{
            'data': <String, dynamic>{
              'list': <Map<String, dynamic>>[
                <String, dynamic>{
                  'title': '我医武双绝，体内有尊神农鼎',
                  'author': '月辰',
                  'image_link': 'https://cdn.example/rec.jpg',
                  'short_comment': '精彩推荐',
                  'book_read_url': 'https://www.qimao.com/shuku/13674141/',
                },
                <String, dynamic>{
                  'title': '自己',
                  'book_read_url': 'https://www.qimao.com/shuku/14613735/',
                },
                <String, dynamic>{
                  'title': '无书号',
                  'book_read_url': 'https://www.qimao.com/shuku/',
                },
              ],
            },
          });
        }),
      );
      final out = await QimaoRepository(client).recommend('14613735');
      expect(out.length, 1);
      expect(out.first.name, '我医武双绝，体内有尊神农鼎');
      expect(out.first.author, '月辰');
      expect(out.first.intro, '精彩推荐');
      expect(out.first.bookUrl, 'https://www.qimao.com/book/13674141/');
      expect(out.first.sourceUrl, kQimaoSourceUrl);
    });
  });

  group('目录 is_vip 与正文', () {
    test('app 目录合并网页 is_vip 标记，VIP 章直接提示且不请求正文', () async {
      final requests = <Uri>[];
      final client = QimaoClient(
        httpClient: MockClient((req) async {
          requests.add(req.url);
          if (req.url.path == '/api/v1/chapter/chapter-list') {
            return _json(<String, dynamic>{
              'data': <String, dynamic>{
                'chapter_lists': <Map<String, dynamic>>[
                  {'id': '1', 'title': '第1章 免费', 'chapter_sort': '1'},
                  {'id': '2', 'title': '第2章 付费', 'chapter_sort': '2'},
                ],
              },
            });
          }
          if (req.url.path == '/qimaoapi/api/book/chapter-list') {
            expect(req.url.queryParameters['book_id'], '14613735');
            return _json(<String, dynamic>{
              'data': <String, dynamic>{
                'chapters': <Map<String, dynamic>>[
                  {'id': '1', 'title': '第1章 免费', 'is_vip': '0', 'chapter_sort': '1'},
                  {'id': '2', 'title': '第2章 付费', 'is_vip': '1', 'chapter_sort': '2'},
                ],
              },
            });
          }
          return http.Response('', 404);
        }),
      );
      final repo = QimaoRepository(client);
      final toc = await repo.toc(_qmBook);
      expect(toc.length, 2);
      expect(toc[0].isVip, isFalse);
      expect(toc[1].isVip, isTrue);
      expect(toc[1].url, 'https://www.qimao.com/chapter/14613735/2');
      requests.clear();
      await expectLater(
        repo.content(toc[1]),
        throwsA(isA<QimaoChapterLockedException>()),
      );
      expect(requests, isEmpty, reason: 'VIP 章不得再请求正文接口');
    });

    test('App 目录失败时使用网页目录兜底（含 is_vip）', () async {
      final client = QimaoClient(
        httpClient: MockClient((req) async {
          if (req.url.path == '/api/v1/chapter/chapter-list') {
            return http.Response('boom', 500);
          }
          if (req.url.path == '/qimaoapi/api/book/chapter-list') {
            return _json(<String, dynamic>{
              'data': <String, dynamic>{
                'chapters': <Map<String, dynamic>>[
                  {'id': '9', 'title': '第9章', 'is_vip': '1'},
                ],
              },
            });
          }
          return http.Response('', 404);
        }),
      );
      final toc = await QimaoRepository(client).toc(_qmBook);
      expect(toc.length, 1);
      expect(toc.first.isVip, isTrue);
      expect(toc.first.url, 'https://www.qimao.com/chapter/14613735/9');
    });

    test('App 正文失败回退网页 NUXT chapterData 解析免费正文', () async {
      final paths = <String>[];
      final client = QimaoClient(
        httpClient: MockClient((req) async {
          paths.add(req.url.path);
          if (req.url.host == 'api-ks.wtzw.com') {
            return http.Response('boom', 500);
          }
          if (req.url.path == '/shuku/14613735-1793882968/') {
            return http.Response.bytes(
              utf8.encode(
                r'''<html><script>window.__NUXT__=(function(a){return {data:{chapterData:"\u003Cp\u003E网页免费正文\u003C\u002Fp\u003E\u003Cp\u003E第二段\u003C\u002Fp\u003E",chapter_id:a}}})</script></html>''',
              ),
              200,
              headers: const <String, String>{'content-type': 'text/html'},
            );
          }
          return http.Response('', 404);
        }),
      );
      final chapter = const Chapter(
        name: '第1章',
        url: 'https://www.qimao.com/chapter/14613735/1793882968',
      );
      final out = await QimaoRepository(client).content(chapter);
      expect(out, <String>['网页免费正文', '第二段']);
      expect(paths, contains('/shuku/14613735-1793882968/'));
    });

    test('网页阅读页为加密 base64（无 HTML）时抛出 VIP 提示而不是解密', () async {
      final client = QimaoClient(
        httpClient: MockClient((req) async {
          if (req.url.host == 'api-ks.wtzw.com') {
            return http.Response('boom', 500);
          }
          if (req.url.path == '/shuku/14613735-2/') {
            return http.Response(
              '<script>chapterData:"${'A' * 80}",chapter_id:a</script>',
              200,
            );
          }
          return http.Response('', 404);
        }),
      );
      const chapter = Chapter(
        name: '第2章',
        url: 'https://www.qimao.com/chapter/14613735/2',
      );
      await expectLater(
        QimaoRepository(client).content(chapter),
        throwsA(isA<QimaoChapterLockedException>()),
      );
    });

    test('Chapter JSON 往返保留 isVip，默认 false 不写字段', () {
      const vip = Chapter(name: '第2章', url: 'u2', isVip: true);
      final j = vip.toJson();
      expect(j['isVip'], isTrue);
      expect(Chapter.fromJson(j).isVip, isTrue);
      const free = Chapter(name: '第1章', url: 'u1');
      expect(free.toJson().containsKey('isVip'), isFalse);
      expect(Chapter.fromJson(free.toJson()).isVip, isFalse);
    });
  });

  group('网页分类兜底与 HTML 解析', () {
    test('App 分类失败回退网页 select-option 与 HTML 分类页', () async {
      final calls = <Uri>[];
      final client = QimaoClient(
        httpClient: MockClient((req) async {
          calls.add(req.url);
          if (req.url.path == '/api/v5/category/index') {
            return http.Response('boom', 500);
          }
          if (req.url.path == '/api/classify/select-option') {
            return _json(<String, dynamic>{
              'data': <String, dynamic>{
                'category': <Map<String, dynamic>>[
                  {'id': 'a', 'name': '全部', 'type': 'category', 'children': []},
                  {'id': '1', 'name': '现代言情', 'type': 'category', 'children': []},
                  {'id': '203', 'name': '都市', 'type': 'category', 'children': []},
                ],
              },
            });
          }
          if (req.url.path == '/shuku/a-1-a-a-a-a-a-click-1/') {
            return http.Response.bytes(
              utf8.encode(
                r'''<html><script>var a={bookList:[{index:b,book_id:"11891991",latest_chapter_url:"https:\u002F\u002Fwww.qimao.com\u002Fshuku\u002F",latest_chapter_title:"第450章",read_url:"https:\u002F\u002Fwww.qimao.com\u002Fbook\u002F11891991\u002F",is_over_txt:i,words_num:"95.35万字",image_link:"https:\u002F\u002Fcdn.example\u002F1.jpg",author:"星星向荣",author_url:"https:\u002F\u002Fwww.qimao.com\u002Fzuozhe\u002F",title:"离婚夜",category2_name:h,category_url:j,update_time:l,update_time_txt:"2026-12-27 11:51:04",intro:"简介，含逗号"},{book_id:"11891992",title:"完结书",author:"作者二",is_over_txt:"完结",words_num:"10万字"}],foo:1};</script></html>''',
              ),
              200,
            );
          }
          return http.Response('', 404);
        }),
      );
      final api = QimaoStoreApi(client: client);
      final groups = await api.categoryGroups(genderTab: 1);
      expect(groups.length, 1);
      expect(groups.first.title, '网页分类');
      expect(groups.first.items.map((e) => e.id).toList(), <String>['1', '203']);
      expect(groups.first.items.every((e) => e.type == 'web'), isTrue);

      final page = await api.categoryBooks(
        genderTab: 1,
        categoryId: '1',
        categoryType: 'web',
        page: 1,
      );
      expect(page.books.length, 2);
      expect(page.hasMore, isFalse);
      final first = page.books.first;
      expect(first.id, '11891991');
      expect(first.name, '离婚夜');
      expect(first.author, '星星向荣');
      expect(first.coverUrl, 'https://cdn.example/1.jpg');
      expect(first.wordCount, '95.35万字');
      expect(first.intro, '简介，含逗号');
      expect(first.updateTime, '2026-12-27');
      expect(page.books[1].status, '完结');
      expect(
        calls.any((u) => u.path == '/shuku/a-1-a-a-a-a-a-click-1/'),
        isTrue,
      );
    });

    test('parseClassifyHtml 无 bookList 返回空', () {
      expect(QimaoStoreApi.parseClassifyHtml('<html></html>'), isEmpty);
    });
  });

  test('游客态登录：请求头、空 body、裸 JWT（不带 Bearer）', () async {
    http.Request? seen;
    final client = QimaoClient(
      httpClient: MockClient((req) async {
        seen = req;
        return _json(<String, dynamic>{
          'data': <String, dynamic>{
            'id': '887443032',
            'token': 'eyJhbGciOiJSUzI1NiJ9.payload.signature',
            'tourist_mode': 1,
          },
        });
      }),
    );
    final session = await client.touristLogin();
    expect(session, isNotNull);
    expect(session!.uid, '887443032');
    expect(session.token.length, greaterThan(10));
    expect(session.authHeaders['Authorization'], session.token);
    expect(session.authHeaders['Authorization']!.startsWith('Bearer '), isFalse);
    expect(seen!.method, 'POST');
    expect(seen!.url.host, 'xiaoshuo.wtzw.com');
    expect(seen!.url.path, '/api/v1/login/tourist');
    expect(seen!.headers['channel'], 'a1');
    expect(seen!.headers['app-version'], '75700');
    expect(seen!.headers['application-id'], 'com.kmxs.reader');
    expect(seen!.headers['platform'], 'android');
    expect(seen!.headers['reg'], 'cn');
    expect(seen!.headers['is-white'], '0');
    expect(seen!.headers['net-env'], '1');
    expect(seen!.body, '{}');
  });

  test('详情/推荐 UI 接入与合规红线', () {
    final detail = File('lib/ui/detail_page.dart').readAsStringSync();
    expect(detail, contains('QimaoPreviewStrip'));
    expect(detail, contains('visible[i].isVip'));
    expect(detail, contains("'VIP'"));
    final recommend = File('lib/ui/book_recommend_strip.dart').readAsStringSync();
    expect(recommend, contains('相关推荐'));
    expect(recommend, contains('QimaoRepository'));
    for (final path in <String>[
      'lib/data/qimao_client.dart',
      'lib/data/qimao_store_api.dart',
      'lib/ui/qimao_preview_strip.dart',
      'lib/ui/book_recommend_strip.dart',
    ]) {
      final src = File(path).readAsStringSync();
      for (final banned in <String>[
        'AdBusinessConfig',
        'isVipUser',
        'd54.f14112a',
        'MITM',
        'lwxsw7.org',
      ]) {
        expect(src.contains(banned), isFalse, reason: '$path 不应包含 $banned');
      }
    }
  });
}