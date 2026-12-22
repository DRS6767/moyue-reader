// C1：正文共享请求回归。
//
// 覆盖生产入口 chapter_source.fetchChapterLines / loadChapterLines：
//   - 前台、预取、听书、下载四个调用者同一章只发一次请求、只写一次盘
//   - 失败共享、失败不缓存、异常/写盘失败后可以重新请求
//   - 身份不同（换章址、换规则、登录代次、强刷）不共享在途请求
//   - 清缓存 / 目录替换之后，旧在途请求不能把旧正文写回缓存
//   - 本地书、轻小说文库、混排/图片写失败两条状态（正文可用 / 是否落盘）
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/chapter_source.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/source_cookies.dart';
import 'package:moyue_reader/data/source_repo.dart';
import 'package:moyue_reader/main.dart' as m;
import 'package:moyue_reader/wenku/wenku_binder.dart';
import 'package:moyue_reader/wenku/wenku_repository.dart';
import 'package:moyue_reader/wenku/wenku_session.dart';

class _CountingApp extends AppState {
  int writes = 0;
  int localReads = 0;
  bool failWrites = false;

  @override
  Future<bool> writeCached(ShelfItem item, int index, List<String> lines) {
    writes++;
    if (failWrites) return Future<bool>.value(false);
    return super.writeCached(item, index, lines);
  }

  @override
  Future<List<String>> readLocalChapter(String bookKey, int index) {
    localReads++;
    return super.readLocalChapter(bookKey, index);
  }
}

class _FakeSources extends SourceRepo {
  BookSource src = BookSource(
    name: '测试源',
    url: 'https://example.com',
    ruleContent: const {'content': 'v1'},
  );
  final Map<String, Completer<List<String>>> gates = {};
  final Map<String, List<String>> responses = {};
  final Set<String> fail = <String>{};
  final Map<String, int> loads = {};
  int totalLoads = 0;

  void reset() {
    gates.clear();
    responses.clear();
    fail.clear();
    loads.clear();
    totalLoads = 0;
    src = BookSource(
      name: '测试源',
      url: 'https://example.com',
      ruleContent: const {'content': 'v1'},
    );
  }

  @override
  BookSource? sourceByUrl(String? url) => url == src.url ? src : null;

  @override
  Future<List<String>> loadContent(Chapter ch, BookSource src) async {
    totalLoads++;
    loads[ch.url] = (loads[ch.url] ?? 0) + 1;
    final gate = gates[ch.url];
    if (gate != null) return gate.future;
    if (fail.contains(ch.url)) throw StateError('网络断了');
    return responses[ch.url] ?? ['正文 ${ch.url}'];
  }
}

class _FakeWenku extends WenkuRepository {
  _FakeWenku() : super(WenkuSession());

  final Map<String, Completer<List<String>>> gates = {};
  final Map<String, int> loads = {};
  int totalLoads = 0;

  void reset() {
    gates.clear();
    loads.clear();
    totalLoads = 0;
  }

  @override
  Future<List<String>> chapterLines({
    required int bookId,
    required int groupId,
    required int chapterId,
  }) async {
    totalLoads++;
    final key = '$bookId:$groupId:$chapterId';
    loads[key] = (loads[key] ?? 0) + 1;
    final gate = gates[key];
    if (gate != null) return gate.future;
    return ['文库正文 $key'];
  }
}

void main() {
  late Directory dir;
  final app = _CountingApp();
  final fake = _FakeSources();
  final fakeWenku = _FakeWenku();
  var seq = 0;

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('chapter_source_shared_');
    m.app = app;
    m.sources = fake;
    m.wenku = fakeWenku;
    await app.init(dir);
    await app.prepareCache();
    await app.prepareImageCache();
    await app.prepareLocalBooks();
  });

  tearDownAll(() async {
    // Windows 上偶发目录刚写完就删除报「目录非空」；重试几次并吞掉最终错误，
    // 不让清理阶段的偶发 I/O 抖动把一个已通过的文件判挂。
    for (var i = 0; i < 6; i++) {
      try {
        if (!await dir.exists()) break;
        await dir.delete(recursive: true);
        break;
      } catch (_) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
  });

  setUp(() {
    fake.reset();
    fakeWenku.reset();
    app
      ..writes = 0
      ..localReads = 0
      ..failWrites = false;
  });

  Future<void> waitFor(bool Function() condition) async {
    for (var i = 0; i < 500; i++) {
      if (condition()) return;
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    fail('等待条件超时');
  }

  ShelfItem item({
    String? slug,
    List<String>? urls,
    String sourceUrl = 'https://example.com',
    String? bookUrl,
  }) {
    final id = slug ?? 'book-${++seq}';
    final book = Book(
      name: '共享测试 $id',
      author: '测试作者',
      bookUrl: bookUrl ?? 'https://example.com/book/$id',
      sourceUrl: sourceUrl,
      sourceName: sourceUrl == 'wenku' ? '轻小说文库' : '测试源',
    );
    final list = urls ?? ['https://example.com/c/$id/0', 'https://example.com/c/$id/1'];
    return ShelfItem(
      book: book,
      chapters: [
        for (var i = 0; i < list.length; i++)
          Chapter(name: '第 ${i + 1} 章', url: list[i]),
      ],
      chapterCount: list.length,
      chapterIndex: 0,
    );
  }

  test('四个调用者同一章：只发一次请求、只写一次盘，随后命中缓存', () async {
    final it = item();
    final url = it.chapters[0].url;
    final gate = Completer<List<String>>();
    fake.gates[url] = gate;

    final foreground = fetchChapterLines(it, 0);
    final prefetch = fetchChapterLines(it, 0);
    final listen = loadChapterLines(it, 0);
    final download = loadChapterLines(it, 0);
    await Future<void>.delayed(Duration.zero);
    expect(fake.totalLoads, 1, reason: '四个调用者只应发一次正文请求');
    expect(app.writes, 0);

    gate.complete(['第一段。', '第二段。']);
    final results = await Future.wait([
      foreground,
      prefetch,
      listen,
      download,
    ]);
    final lines = (results[0] as ChapterLinesResult).lines;
    expect(lines, ['第一段。', '第二段。']);
    expect((results[1] as ChapterLinesResult).lines, lines);
    expect(results[2], lines);
    expect(results[3], lines);
    expect(app.writes, 1, reason: '同一章只写一次盘');
    expect(await app.hasCached(it, 0), isTrue);
    expect(await app.readCached(it, 0), ['第一段。', '第二段。']);

    final again = await fetchChapterLines(it, 0);
    expect(again.fromCache, isTrue);
    expect(fake.totalLoads, 1);
    expect(app.writes, 1);
  });

  test('失败共享、不写缓存；异常结束后下一次可以重新请求', () async {
    final it = item();
    final url = it.chapters[0].url;
    final gate = Completer<List<String>>();
    fake.gates[url] = gate;

    final read = fetchChapterLines(it, 0);
    final download = loadChapterLines(it, 0);
    final expectRead = expectLater(read, throwsA(isA<StateError>()));
    final expectDownload = expectLater(download, throwsA(isA<StateError>()));
    await Future<void>.delayed(Duration.zero);
    expect(fake.totalLoads, 1);

    gate.completeError(StateError('网络断了'));
    await Future.wait([expectRead, expectDownload]);
    expect(app.writes, 0);
    expect(await app.hasCached(it, 0), isFalse);

    fake.gates.remove(url);
    fake.responses[url] = ['恢复后的正文'];
    final retry = await loadChapterLines(it, 0);
    expect(retry, ['恢复后的正文']);
    expect(fake.totalLoads, 2);
    expect(app.writes, 1);
    expect(await app.hasCached(it, 0), isTrue);
  });

  test('同索引换章址不共享，旧章址结果不能覆盖新章址缓存', () async {
    final slug = 'swap-${++seq}';
    final oldItem = item(slug: slug, urls: ['https://example.com/old']);
    final newItem = item(slug: slug, urls: ['https://example.com/new']);
    final oldGate = Completer<List<String>>();
    final newGate = Completer<List<String>>();
    fake.gates['https://example.com/old'] = oldGate;
    fake.gates['https://example.com/new'] = newGate;

    final oldRead = fetchChapterLines(oldItem, 0);
    final newRead = fetchChapterLines(newItem, 0);
    await waitFor(
      () =>
          (fake.loads['https://example.com/old'] ?? 0) == 1 &&
          (fake.loads['https://example.com/new'] ?? 0) == 1,
    );
    expect(fake.totalLoads, 2, reason: '章址不同不能共享在途请求');

    // 新章址先完成并写盘，旧章址随后回来不能覆盖它。
    newGate.complete(['新正文']);
    final fresh = await newRead;
    expect(fresh.persisted, isTrue);
    expect(fresh.lines, ['新正文']);
    oldGate.complete(['旧正文']);
    final stale = await oldRead;
    expect(stale.lines, ['旧正文'], reason: '旧请求仍可交给自己调用方展示');
    expect(stale.persisted, isFalse, reason: '旧请求不能再落盘');
    expect(app.writes, 1);
    expect(await app.readCached(newItem, 0), ['新正文']);
  });

  test('规则版本、登录代次、强刷各自生成不同身份，不共享在途请求', () async {
    // 规则版本变化
    final it1 = item();
    final url1 = it1.chapters[0].url;
    final gate1 = Completer<List<String>>();
    fake.gates[url1] = gate1;
    final a1 = fetchChapterLines(it1, 0);
    await waitFor(() => (fake.loads[url1] ?? 0) == 1);
    fake.src = BookSource(
      name: '测试源',
      url: 'https://example.com',
      ruleContent: const {'content': 'v2'},
    );
    final a2 = fetchChapterLines(it1, 0);
    await waitFor(() => (fake.loads[url1] ?? 0) == 2);
    expect(fake.totalLoads, 2, reason: '正文规则变了不能复用旧在途请求');
    gate1.complete(['规则正文']);
    final r1 = await a1;
    final r2 = await a2;
    expect(r1.persisted, isFalse);
    expect(r2.persisted, isTrue);
    expect(app.writes, 1);
    fake.src = BookSource(
      name: '测试源',
      url: 'https://example.com',
      ruleContent: const {'content': 'v1'},
    );

    // 登录会话代次变化
    final it2 = item();
    final url2 = it2.chapters[0].url;
    final gate2 = Completer<List<String>>();
    fake.gates[url2] = gate2;
    final beforeLogin = fetchChapterLines(it2, 0);
    await waitFor(() => (fake.loads[url2] ?? 0) == 1);
    await SourceCookies.importHeader(
      'https://example.com',
      'sid=new-account',
      confirm: true,
    );
    final afterLogin = fetchChapterLines(it2, 0);
    await waitFor(() => (fake.loads[url2] ?? 0) == 2);
    expect(
      fake.loads[url2],
      2,
      reason: '登录代次变了不能复用旧会话的在途请求',
    );
    gate2.complete(['登录后正文']);
    final oldLogin = await beforeLogin;
    final newLogin = await afterLogin;
    expect(oldLogin.persisted, isFalse, reason: '旧会话结果不能落盘');
    expect(newLogin.persisted, isTrue);
    expect(await app.readCached(it2, 0), ['登录后正文']);

    // 强制刷新
    final it3 = item();
    final url3 = it3.chapters[0].url;
    final gate3 = Completer<List<String>>();
    fake.gates[url3] = gate3;
    final oldNormal = fetchChapterLines(it3, 0);
    await waitFor(() => (fake.loads[url3] ?? 0) == 1);
    final forced = fetchChapterLines(it3, 0, force: true);
    await waitFor(() => (fake.loads[url3] ?? 0) == 2);
    expect(fake.loads[url3], 2, reason: '强刷不能复用普通在途请求');
    gate3.complete(['强刷正文']);
    final staleNormal = await oldNormal;
    final forcedResult = await forced;
    expect(forcedResult.persisted, isTrue);
    expect(staleNormal.persisted, isFalse);
    expect(await app.readCached(it3, 0), ['强刷正文']);
  });

  test('清掉单章缓存后，在途旧请求不写回；下一次重新请求', () async {
    final it = item();
    final url = it.chapters[0].url;
    final gate = Completer<List<String>>();
    fake.gates[url] = gate;

    final stale = fetchChapterLines(it, 0);
    await waitFor(() => (fake.loads[url] ?? 0) == 1);
    await app.clearChapterCache(it, 0);
    gate.complete(['旧缓存正文']);
    final res = await stale;
    expect(res.lines, ['旧缓存正文']);
    expect(res.persisted, isFalse);
    expect(await app.hasCached(it, 0), isFalse);
    expect(app.writes, 0);

    fake.gates.remove(url);
    fake.responses[url] = ['重新下载正文'];
    final fresh = await loadChapterLines(it, 0);
    expect(fresh, ['重新下载正文']);
    expect(fake.totalLoads, 2);
    expect(await app.readCached(it, 0), ['重新下载正文']);
  });

  test('目录替换后，旧目录在途请求不写回同一章缓存', () async {
    final book = Book(
      name: '目录替换测试',
      author: '测试作者',
      bookUrl: 'https://example.com/book/toc-${++seq}',
      sourceUrl: 'https://example.com',
      sourceName: '测试源',
    );
    final oldUrl = 'https://example.com/toc/old';
    final newUrl = 'https://example.com/toc/new';
    await app.addToShelf(
      book,
      chapters: [Chapter(name: '旧第一章', url: oldUrl)],
    );
    final shelfItem = app.find(book)!;
    final oldGate = Completer<List<String>>();
    fake.gates[oldUrl] = oldGate;

    final stale = fetchChapterLines(shelfItem, 0);
    await waitFor(() => (fake.loads[oldUrl] ?? 0) == 1);
    await app.touch(
      book,
      chapters: [Chapter(name: '新第一章', url: newUrl)],
    );
    oldGate.complete(['旧目录正文']);
    final res = await stale;
    expect(res.persisted, isFalse);
    expect(await app.hasCached(shelfItem, 0), isFalse);

    fake.responses[newUrl] = ['新目录正文'];
    final freshItem = app.find(book)!;
    final fresh = await loadChapterLines(freshItem, 0);
    expect(fresh, ['新目录正文']);
    expect(await app.readCached(freshItem, 0), ['新目录正文']);
  });

  test('写盘失败：前台仍拿到正文，下载报错，不缓存，恢复后可重试', () async {
    final it = item();
    final url = it.chapters[0].url;
    final gate = Completer<List<String>>();
    fake.gates[url] = gate;
    app.failWrites = true;

    final read = fetchChapterLines(it, 0);
    final download = loadChapterLines(it, 0);
    final expectDownload = expectLater(
      download,
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          '正文写入缓存失败',
        ),
      ),
    );
    await waitFor(() => (fake.loads[url] ?? 0) == 1);
    gate.complete(['正文可用但没写进去']);
    final readResult = await read;
    expect(readResult.lines, ['正文可用但没写进去']);
    expect(readResult.persisted, isFalse);
    await expectDownload;
    expect(app.writes, 1);
    expect(await app.hasCached(it, 0), isFalse);

    fake.gates.remove(url);
    fake.responses[url] = ['正文可用但没写进去'];
    app.failWrites = false;
    final retry = await loadChapterLines(it, 0);
    expect(retry, ['正文可用但没写进去']);
    expect(fake.totalLoads, 2);
    expect(await app.hasCached(it, 0), isTrue);
  });

  test('混排图片落盘失败：正文仍可用但不冒充已下载，重试可恢复', () async {
    final it = item();
    final url = it.chapters[0].url;
    final group = 'img${++seq}';
    fake.responses[url] = ['正文', 'image://$group:0'];

    final res = await fetchChapterLines(it, 0);
    expect(res.lines, ['正文', 'image://$group:0']);
    expect(res.persisted, isFalse, reason: '图片没落盘，整章不算下载成功');
    expect(await app.hasCached(it, 0), isFalse);
    expect(app.writes, 1);

    await expectLater(
      loadChapterLines(it, 0),
      throwsA(isA<StateError>()),
    );
    expect(fake.totalLoads, 2);

    fake.responses[url] = ['纯文本正文'];
    final ok = await loadChapterLines(it, 0);
    expect(ok, ['纯文本正文']);
    expect(await app.hasCached(it, 0), isTrue);
  });

  test('本地书：并发共享同一笔读取，缺失章节抛错且补文件后可读', () async {
    final key = 'local${++seq}';
    final localDir = Directory('${dir.path}/local/$key');
    await localDir.create(recursive: true);
    await File('${localDir.path}/0.txt').writeAsString('本地第一段。\n本地第二段。');
    final it = item(
      slug: 'local-$key',
      sourceUrl: 'local',
      bookUrl: 'local://$key',
      urls: ['local://$key/0', 'local://$key/1'],
    );

    final a = fetchChapterLines(it, 0);
    final b = loadChapterLines(it, 0);
    final results = await Future.wait([a, b]);
    expect((results[0] as ChapterLinesResult).lines, ['本地第一段。', '本地第二段。']);
    expect(results[1], ['本地第一段。', '本地第二段。']);
    expect(app.localReads, 1, reason: '本地书并发也只读一次文件');
    expect(app.writes, 0, reason: '本地书不复制到章节缓存');
    expect(fake.totalLoads, 0);

    final missingA = fetchChapterLines(it, 1);
    final missingB = loadChapterLines(it, 1);
    final eA = expectLater(missingA, throwsA(isA<StateError>()));
    final eB = expectLater(missingB, throwsA(isA<StateError>()));
    await Future.wait([eA, eB]);
    expect(app.localReads, 2, reason: '同一缺失章节也只读一次');

    await File('${localDir.path}/1.txt').writeAsString('补上的第二章。');
    final recovered = await loadChapterLines(it, 1);
    expect(recovered, ['补上的第二章。']);
  });

  test('轻小说文库：并发共享请求；登录/镜像代次变化不共享', () async {
    final book = Book(
      name: '文库书',
      author: '作者',
      bookUrl: 'https://www.wenku8.cc/book/123.htm',
      sourceUrl: WenkuBinder.sourceUrl,
      sourceName: WenkuBinder.sourceName,
    );
    final it = ShelfItem(
      book: book,
      chapters: [
        Chapter(name: '第一章', url: WenkuBinder.chapterUrl(123, 1, 456)),
      ],
      chapterCount: 1,
      chapterIndex: 0,
    );
    final key = '123:1:456';
    final gate = Completer<List<String>>();
    fakeWenku.gates[key] = gate;

    final a = fetchChapterLines(it, 0);
    final b = fetchChapterLines(it, 0);
    final c = loadChapterLines(it, 0);
    await waitFor(() => fakeWenku.totalLoads == 1);
    expect(fakeWenku.totalLoads, 1);
    gate.complete(['文库第一段']);
    final results = await Future.wait([a, b, c]);
    expect((results[0] as ChapterLinesResult).lines, ['文库第一段']);
    expect((results[1] as ChapterLinesResult).lines, ['文库第一段']);
    expect(results[2], ['文库第一段']);
    expect(app.writes, 1);

    // 切换镜像（站点/登录代次变化）：强刷不能复用旧身份；普通读取命中缓存。
    fakeWenku.session.setBase('https://www.wenku8.net');
    fakeWenku.gates.remove(key);
    final forced = await fetchChapterLines(it, 0, force: true);
    expect(fakeWenku.totalLoads, 2);
    expect(forced.persisted, isTrue);
    expect(forced.lines, ['文库正文 $key']);
  });
}