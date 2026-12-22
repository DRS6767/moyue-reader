// D3：规则型目录地址（ruleBookInfo.tocUrl）那次详情页 GET 接入复用范围。
//
// 背景：`loadBookInfo` 抓详情页时把响应登记进 `ActionResponseScope`；
// `loadToc` 在 `plan.useBookInfo` 分支调 `_resolveBookInfoToc`，旧实现直接
// `Net.get` 同一详情页，同一轮里会再打一次网络。本测试固定该分支的复用行为：
//   · 同 scope、身份（URL/头/Referer/sourceUrl/规则指纹）完全一致 → 详情页只抓
//     一次，目录从复用响应里正确解析；
//   · 换 scope / scope 为 null → 各抓一次，行为同旧；
//   · 规则带 `@Header` 导致详情请求头不同 → 不复用，抓两次；
//   · 详情请求失败/异常不入库，目录仍会自己抓一次；
//   · 登录代次 / 规则版本等身份变化 → 不复用。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/net.dart';
import 'package:moyue_reader/data/response_reuse.dart';
import 'package:moyue_reader/data/source_cookies.dart';
import 'package:moyue_reader/data/source_repo.dart';

const _infoUrl = 'https://example.com/book/1';

BookSource _src({
  String url = 'https://example.com',
  Map<String, String> ruleBookInfo = const {
    'tocUrl': 'a.info-toc@href',
  },
  Map<String, String> ruleToc = const {
    'chapterList': 'div.toc a',
    'chapterName': 'text',
    'chapterUrl': 'href',
  },
}) =>
    BookSource(
      name: '测试源',
      url: url,
      searchUrl: '$url/search?q=%s',
      ruleBookInfo: ruleBookInfo,
      ruleToc: ruleToc,
    );

Book _book() => Book(
      name: '复用测试书',
      bookUrl: _infoUrl,
      sourceUrl: 'https://example.com',
      sourceName: '测试源',
    );

String _body(String url) => '''
<html><body>
<a class="info-toc" href="$url">目录页</a>
<div class="toc">
<a href="/book/1/c1">第一章 风起</a>
<a href="/book/1/c2">第二章 雨落</a>
</div>
</body></html>
''';

class _FakeRepo extends SourceRepo {
  _FakeRepo(this.src);

  final BookSource src;
  final List<String> fetchedUrls = [];
  final List<Map<String, String>?> fetchedHeaders = [];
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
    fetchedHeaders.add(headers);
    if (failNext) throw StateError('网络断了');
    return FetchResult(_body(url), url, 200);
  }
}

void main() {
  test('同 scope 先详情后目录：详情页只抓一次，目录从复用响应正确解析', () async {
    final repo = _FakeRepo(_src());
    final scope = ActionResponseScope();

    await repo.loadBookInfo(_book(), repo.src, reuse: scope);
    final toc = await repo.loadToc(_book(), repo.src, reuse: scope);

    expect(repo.calls, 1, reason: '同一详情页两次读取应复用一份响应');
    expect(repo.fetchedUrls, [_infoUrl]);
    expect(toc.length, 2, reason: '目录应解析出两个章节');
    expect(toc.first.name, '第一章 风起');
    expect(toc.first.url, 'https://example.com/book/1/c1');
    expect(toc.last.url, 'https://example.com/book/1/c2');
  });

  test('换 scope 不跨次缓存：详情与目录各抓一次', () async {
    final repo = _FakeRepo(_src());

    await repo.loadBookInfo(_book(), repo.src, reuse: ActionResponseScope());
    await repo.loadToc(_book(), repo.src, reuse: ActionResponseScope());

    expect(repo.calls, 2, reason: '两个动作之间不允许复用');
    expect(repo.fetchedUrls.where((u) => u == _infoUrl).length, 2);
  });

  test('scope 为 null：走旧路径，详情 / resolver / 目录页各抓一次', () async {
    final repo = _FakeRepo(_src());

    await repo.loadBookInfo(_book(), repo.src);
    await repo.loadToc(_book(), repo.src);

    // 旧实现：详情页 GET 一次，resolver 再 GET 一次，目录页 GET 一次；
    // 无复用范围时与旧行为一致，详情地址被请求三次。
    expect(repo.calls, 3, reason: '无复用范围时与旧实现一致');
    expect(repo.fetchedUrls.where((u) => u == _infoUrl).length, 3);
  });

  test('规则带 @Header 导致详情请求头不同：不复用，详情抓两次', () async {
    final repo = _FakeRepo(
      _src(ruleBookInfo: const {
        'tocUrl': 'a.info-toc@href@Header:{"Referer":"https://example.com/top/"}',
      }),
    );
    final scope = ActionResponseScope();

    await repo.loadBookInfo(_book(), repo.src, reuse: scope);
    final toc = await repo.loadToc(_book(), repo.src, reuse: scope);

    expect(repo.calls, 2, reason: '请求头不同，身份键不命中，应再抓一次');
    // 第二次（目录侧解析规则时）带了规则头；目录章节仍正常解析。
    expect(repo.fetchedHeaders.last, containsPair('Referer', 'https://example.com/top/'));
    expect(toc.length, 2);
  });

  test('详情请求失败：异常向上抛且不入库，目录仍自己抓一次', () async {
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
    expect(repo.calls, 2, reason: '失败响应不能被当成功结果复用，目录须自抓一次');
  });

  test('登录代次变化：同 scope 也不命中旧详情响应', () async {
    final repo = _FakeRepo(_src());
    final scope = ActionResponseScope();

    await repo.loadBookInfo(_book(), repo.src, reuse: scope);
    await SourceCookies.importHeader(repo.src.url, 'sid=account-2', confirm: true);
    addTearDown(() => SourceCookies.clear(repo.src.url));
    await repo.loadToc(_book(), repo.src, reuse: scope);

    expect(repo.calls, 2, reason: '换了登录会话不能复用旧页面');
  });

  test('规则版本变化：同 scope 不命中旧规则抓到的详情页面', () async {
    final repo = _FakeRepo(_src());
    final scope = ActionResponseScope();
    final other = _src(ruleBookInfo: const {
      'tocUrl': 'a.book-toc@href',
    });

    await repo.loadBookInfo(_book(), repo.src, reuse: scope);
    await repo.loadToc(_book(), other, reuse: scope);

    expect(repo.calls, 2, reason: '规则变了不能复用旧规则抓到的页面');
  });
}
