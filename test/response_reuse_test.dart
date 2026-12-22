// D4：详情 / 目录响应复用回归。
//
// 接到生产入口 `SourceRepo.loadBookInfo` / `SourceRepo.loadToc`：
//   · 同一次动作内，GET/URL/请求头/Referer/身份/Cookie 完全一致时，
//     目录复用详情页已抓的响应，底层只抓一次；
//   · 换动作（新 scope）不跨次缓存；
//   · 换地址 / 换登录代次 / 换规则版本都不命中旧响应；
//   · 异常结果不进复用缓存，备用路径与错误展示保持原样。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/net.dart';
import 'package:moyue_reader/data/response_reuse.dart';
import 'package:moyue_reader/data/source_cookies.dart';
import 'package:moyue_reader/data/source_repo.dart';

BookSource _src({
  String url = 'https://example.com',
  String tocUrl = '',
  Map<String, String> ruleToc = const {},
}) => BookSource(
      name: '测试源',
      url: url,
      searchUrl: '$url/search?q=%s',
      tocUrl: tocUrl,
      ruleToc: ruleToc,
    );

Book _book({String url = 'https://example.com/book/1'}) => Book(
      name: '复用测试书',
      bookUrl: url,
      sourceUrl: 'https://example.com',
      sourceName: '测试源',
    );

class _FakeRepo extends SourceRepo {
  _FakeRepo(this.src);

  final BookSource src;
  final List<String> fetchedUrls = [];
  int calls = 0;
  bool failNext = false;

  @override
  Future<FetchResult> fetchDetailPage(
    String url, {
    String? referer,
    Map<String, String>? headers,
  }) async {
    calls++;
    fetchedUrls.add(url);
    if (failNext) throw StateError('网络断了');
    return FetchResult('<html>body $url</html>', url, 200);
  }

}

void main() {
  test('同一动作内详情与目录身份一致：底层只抓一次，目录复用详情响应', () async {
    final repo = _FakeRepo(_src());
    final scope = ActionResponseScope();

    await repo.loadBookInfo(_book(), repo.src, reuse: scope);
    final toc = await repo.loadToc(_book(), repo.src, reuse: scope);

    expect(repo.calls, 1, reason: '同一页面两次读取应复用一次响应');
    expect(repo.fetchedUrls.length, 1);
    expect(toc, isList);
  });

  test('换动作（新 scope）不跨次缓存：详情与目录各抓一次', () async {
    final repo = _FakeRepo(_src());

    await repo.loadBookInfo(_book(), repo.src, reuse: ActionResponseScope());
    await repo.loadToc(_book(), repo.src, reuse: ActionResponseScope());

    expect(repo.calls, 2, reason: '两个动作之间不允许复用');
  });

  test('目录有独立地址：URL 不同，不复用详情响应', () async {
    final repo = _FakeRepo(_src(tocUrl: '/toc/%s'));

    await repo.loadBookInfo(_book(), repo.src, reuse: ActionResponseScope());
    await repo.loadToc(_book(), repo.src, reuse: ActionResponseScope());

    expect(repo.calls, 2);
    expect(repo.fetchedUrls, contains('https://example.com/book/1'));
    expect(repo.fetchedUrls.any((u) => u.contains('/toc/')), isTrue);
  });

  test('登录代次变化：同 scope 也不命中旧响应', () async {
    final repo = _FakeRepo(_src());
    final scope = ActionResponseScope();

    await repo.loadBookInfo(_book(), repo.src, reuse: scope);
    await SourceCookies.importHeader(repo.src.url, 'sid=account-2', confirm: true);
    addTearDown(() => SourceCookies.clear(repo.src.url));
    await repo.loadToc(_book(), repo.src, reuse: scope);

    expect(repo.calls, 2, reason: '换了登录会话不能复用旧页面');
  });

  test('规则版本变化：同 scope 不命中旧响应', () async {
    final repo = _FakeRepo(_src());
    final scope = ActionResponseScope();
    final other = _src(ruleToc: const {'chapterList': 'div.toc li', 'chapterName': 'a@text'});

    await repo.loadBookInfo(_book(), repo.src, reuse: scope);
    await repo.loadToc(_book(), other, reuse: scope);

    expect(repo.calls, 2, reason: '规则变了不能复用旧规则抓到的页面');
  });

  test('详情请求失败：异常向上抛，不写入复用缓存，目录再抓一次', () async {
    final repo = _FakeRepo(_src());
    final scope = ActionResponseScope();
    repo.failNext = true;
    await expectLater(
      repo.loadBookInfo(_book(), repo.src, reuse: scope),
      throwsA(isA<StateError>()),
    );
    repo.failNext = false;
    Object? tocError;
    try {
      await repo.loadToc(_book(), repo.src, reuse: scope);
    } catch (e) {
      tocError = e;
    }
    expect(tocError, isNull, reason: '目录不应抛错：$tocError');
    expect(repo.calls, 2, reason: '失败响应不能被当成功结果复用');
  });
}
