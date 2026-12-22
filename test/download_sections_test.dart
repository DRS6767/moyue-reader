import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/lit/lit_models.dart';
import 'package:moyue_reader/ui/download_sections.dart';

CachedBookGroup _book(String key, List<String> paths) => CachedBookGroup(
  bookKey: key,
  bookName: '书$key',
  orphan: false,
  chapters: [
    for (var i = 0; i < paths.length; i++)
      CachedChapter(
        bookKey: key,
        index: i,
        path: paths[i],
        bytes: 100,
        bookName: '书$key',
        chapterName: '第${i + 1}章',
        downloaded: true,
      ),
  ],
);

CachedComicGroup _comic(String key, int n) => CachedComicGroup(
  bookKey: key,
  bookName: '漫画$key',
  chapters: [for (var i = 0; i < n; i++) i],
  bytes: 200,
);

class _Fakes {
  final novels = <Completer<List<CachedBookGroup>>>[];
  final comics = <Completer<List<CachedComicGroup>>>[];
  final lits = <Completer<LitListSnapshot>>[];
  final audio = <Completer<int>>[];

  int novelsCalls = 0;
  int comicsCalls = 0;
  int litsCalls = 0;
  int audioCalls = 0;
  final List<({List<LitFile> files, int revision})> shelfSyncs = [];

  void addNovels(List<CachedBookGroup> v) => novels.removeAt(0).complete(v);
  void failNovels(Object e) => novels.removeAt(0).completeError(e);
  void addComics(List<CachedComicGroup> v) => comics.removeAt(0).complete(v);
  void addLits(LitListSnapshot v) => lits.removeAt(0).complete(v);
  void addAudio(int v) => audio.removeAt(0).complete(v);

  late final DownloadSectionsController c = DownloadSectionsController(
    loadNovels: () {
      novelsCalls++;
      final cpl = Completer<List<CachedBookGroup>>();
      novels.add(cpl);
      return cpl.future;
    },
    loadComics: () {
      comicsCalls++;
      final cpl = Completer<List<CachedComicGroup>>();
      comics.add(cpl);
      return cpl.future;
    },
    loadLits: () {
      litsCalls++;
      final cpl = Completer<LitListSnapshot>();
      lits.add(cpl);
      return cpl.future;
    },
    loadAudio: () {
      audioCalls++;
      final cpl = Completer<int>();
      audio.add(cpl);
      return cpl.future;
    },
    onLitsLoaded: (files, rev) async {
      shelfSyncs.add((files: files, revision: rev));
    },
  );
}

void main() {
  test('音频统计阻塞时：已完成的正文/漫画/文献立即可用，未完成的分组不可操作；勾选只在正文刷新后校正', () async {
    final f = _Fakes();
    final c = f.c;
    c.selected.addAll({'stale', 'a/0'});
    c.load();

    // 还没任何一组回来：全都不能删 / 不能勾
    expect(c.novelsReady, isFalse);
    expect(c.canDelete(DownloadSection.novels), isFalse);
    expect(c.anyLoading, isTrue);
    c.toggleSelected('a/0');
    expect(c.selected, {'stale', 'a/0'}, reason: '正文未就绪时勾选不生效');

    // 漫画先到：漫画可用；勾选不被漫画刷新误清（等正文组自己回来校正）
    f.addComics([_comic('k1', 3)]);
    await pumpEventQueue();
    expect(c.comicsReady, isTrue);
    expect(c.canDelete(DownloadSection.comics), isTrue);
    expect(c.canDelete(DownloadSection.novels), isFalse);
    expect(c.canDelete(DownloadSection.lits), isFalse);
    expect(c.selected, {'stale', 'a/0'}, reason: '漫画刷新不动小说勾选');

    // 文献到货：同轮快照交给书架回填（含采集时的版本号）
    final lits = [
      const LitFile(
        path: '/tmp/x.pdf',
        filename: 'x.pdf',
        bytes: 7,
        modifiedAt: 0,
        title: 'X',
        author: '',
        source: '',
        ext: 'pdf',
      ),
    ];
    f.addLits((files: lits, revision: 9));
    await pumpEventQueue();
    expect(c.litsReady, isTrue);
    expect(c.canDelete(DownloadSection.lits), isTrue);
    expect(f.shelfSyncs.length, 1);
    expect(identical(f.shelfSyncs.single.files, lits), isTrue);
    expect(f.shelfSyncs.single.revision, 9);

    // 正文最后到（音频仍挂起）：正文立刻可操作，stale 勾选被校正
    f.addNovels([_book('k1', ['a/0', 'a/1'])]);
    await pumpEventQueue();
    expect(c.novelsReady, isTrue);
    expect(c.canDelete(DownloadSection.novels), isTrue);
    expect(c.selected, {'a/0'}, reason: '正文刷新完成才校正勾选');
    expect(c.allPathCount, 2);
    c.toggleAll();
    expect(c.selected, {'a/0', 'a/1'});
    c.toggleGroup(c.novels.single);
    expect(c.selected, isEmpty);

    // 音频仍阻塞：整体没全就绪，但其它分组不受影响
    expect(c.audioReady, isFalse);
    expect(c.anyLoading, isTrue);
    expect(c.totalChapters, 2);
    expect(c.totalComicPages, 3);
    expect(c.totalBytes, 200 + 200 + 7);

    f.addAudio(42);
    await pumpEventQueue();
    expect(c.audioReady, isTrue);
    expect(c.audioBytes, 42);
    expect(c.allReady, isTrue);
    expect(c.anyLoading, isFalse);
  });

  test('某组失败只影响自己；重试只重跑失败/未就绪的组', () async {
    final f = _Fakes();
    final c = f.c;
    c.load();

    f.failNovels(StateError('正文目录不可读'));
    await pumpEventQueue();
    expect(c.novelsReady, isFalse);
    expect(c.novelsError, isStateError);
    expect(c.canDelete(DownloadSection.novels), isFalse);
    expect(c.selected, isEmpty);

    f.addComics([_comic('k1', 1)]);
    f.addLits((files: const [], revision: 1));
    f.addAudio(0);
    await pumpEventQueue();
    expect(c.canDelete(DownloadSection.comics), isTrue);
    expect(c.canDelete(DownloadSection.lits), isTrue);
    expect(c.canDelete(DownloadSection.audio), isTrue);

    // 重试：只有失败的正文组重新加载，其它三组不重跑、数据不丢
    final novelsBefore = f.novelsCalls;
    final comicsBefore = f.comicsCalls;
    final litsBefore = f.litsCalls;
    final audioBefore = f.audioCalls;
    c.load(onlyFailed: true);
    expect(f.novelsCalls, novelsBefore + 1);
    expect(f.comicsCalls, comicsBefore);
    expect(f.litsCalls, litsBefore);
    expect(f.audioCalls, audioBefore);
    expect(c.comicsReady, isTrue, reason: '重试不清掉已就绪的数据');
    expect(c.litsReady, isTrue);
    expect(c.audioReady, isTrue);
    expect(c.novelsReady, isFalse, reason: '重试中的组先处于未就绪');
    expect(c.canDelete(DownloadSection.novels), isFalse);

    f.addNovels([_book('k1', ['a/0'])]);
    await pumpEventQueue();
    expect(c.novelsReady, isTrue);
    expect(c.novelsError, isNull);
    expect(c.canDelete(DownloadSection.novels), isTrue);
    expect(c.allReady, isTrue);
  });

  test('旧轮次的晚到结果不会覆盖新一轮', () async {
    final f = _Fakes();
    final c = f.c;
    c.load();
    // 第二轮发起前旧的一轮还没回来
    c.load();
    expect(f.novelsCalls, 2);
    // 先完成旧代次的结果；它必须被丢弃，不能把第二轮标成就绪
    f.addNovels([_book('old', ['old/0'])]);
    await pumpEventQueue();
    expect(c.novelsReady, isFalse, reason: '旧代次结果被丢弃');
    expect(c.novels, isEmpty);
    // 再完成第二轮
    f.addNovels([_book('new', ['new/0'])]);
    await pumpEventQueue();
    expect(c.novels.single.bookKey, 'new');
    expect(c.novelsReady, isTrue);
  });

  test('再次全量刷新时：勾选只在正文组刷新完成后校正', () async {
    final f = _Fakes();
    final c = f.c;
    c.load();
    f.addNovels([_book('k1', ['a/0', 'a/1'])]);
    f.addComics([_comic('k1', 1)]);
    f.addLits((files: const [], revision: 1));
    f.addAudio(0);
    await pumpEventQueue();
    c.toggleAll();
    expect(c.selected, {'a/0', 'a/1'});

    // 第二轮：漫画先回来，正文后回来且只剩 a/1
    c.load();
    f.addComics([_comic('k1', 2)]);
    await pumpEventQueue();
    expect(c.selected, {'a/0', 'a/1'}, reason: '正文还没刷新完，不提前清勾选');
    f.addNovels([_book('k1', ['a/1'])]);
    await pumpEventQueue();
    expect(c.selected, {'a/1'}, reason: '正文刷新完成后按真实内容校正');
    expect(c.comics.single.chapters.length, 2);
    // 收尾：完成剩余两组，避免遗留未完成 Future
    f.addLits((files: const [], revision: 2));
    f.addAudio(0);
    await pumpEventQueue();
  });

  test('空态只在正文/漫画/文献三组都就绪且为空时成立（音频阻塞不影响）', () async {
    final f = _Fakes();
    final c = f.c;
    c.load();
    expect(c.isEmpty, isFalse, reason: '还没加载完不能显示「还没有下载内容」');
    f.addNovels([]);
    f.addComics([]);
    await pumpEventQueue();
    expect(c.isEmpty, isFalse, reason: '文献还没就绪');
    f.addLits((files: const [], revision: 1));
    await pumpEventQueue();
    expect(c.isEmpty, isTrue);
    expect(c.audioReady, isFalse);
    f.addAudio(0);
    await pumpEventQueue();
  });

  group('页面接线（读源码）', () {
    late String page;

    setUp(() {
      page = File('lib/ui/download_page.dart').readAsStringSync();
    });

    test('四组各自独立加载，不再 Future.wait 等最慢的一组', () {
      expect(page, contains('DownloadSectionsController('));
      expect(page, contains('loadNovels: () => app.listCache()'));
      expect(page, contains('loadComics: () => app.listComicCache()'));
      expect(page, contains('loadAudio: () => tts.audioCacheBytes()'));
      expect(page, isNot(contains('Future.wait<Object?>')));
      expect(page, isNot(contains('_loading')));
      expect(page, isNot(contains('_loadError')));
      expect(page, contains('_sectionChildren('));
      expect(page, contains("'加载中…'"));
      expect(page, contains('加载失败：\$error'));
    });

    test('文献快照带采集时版本号，复用同轮清单回填书架', () {
      final idxRev = page.indexOf('final rev = LitRepo.revision;');
      final idxList = page.indexOf('await LitRepo.instance.listFiles();');
      expect(idxRev, greaterThan(0));
      expect(idxList, greaterThan(idxRev), reason: '先记版本再枚举');
      expect(
        page,
        contains('app.syncLitShelf(snapshot: files, snapshotRevision: rev)'),
      );
      expect(page, isNot(contains('unawaited(app.syncLitShelf())')));
    });

    test('未就绪分组不可操作：卡片删除/分享/勾选都按各自分组门控', () {
      expect(
        page,
        contains('_sections.canDelete(DownloadSection.novels) && _selected.isNotEmpty'),
      );
      expect(
        page,
        contains('if (_sections.canDelete(DownloadSection.novels) &&'),
      );
      expect(page, contains('canAct ? () => _deleteComic(g, item) : null'));
      expect(page, contains('canAct ? () => _shareComic(g, item) : null'));
      expect(page, contains('canAct ? () => _deleteGroup(g) : null'));
      expect(page, contains('canAct ? () => _shareGroup(g) : null'));
      expect(page, contains('canAct ? () => _deleteLit(f) : null'));
      expect(page, contains('canAct ? () => _shareLit(f) : null'));
      expect(page, contains('canAct ? () => _toggle(c.path) : null'));
      expect(page, contains('_sections.canDelete(DownloadSection.audio) && _audioBytes > 0'));
    });

    test('音频状态单独显示，不拖住其它分组', () {
      expect(page, contains("' · 音频统计中…'"));
      expect(page, contains("' · 音频 \${_fmt(_audioBytes)}'"));
    });
  });
}