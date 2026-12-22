/// v1.26.30 四条回归（纯本地、不联网）：
///
///   1. `readLocalChapters`：本机书详情页靠它读 `meta.json` 目录 —— 有 / 坏 /
///      缺三态都要能开书，缺了要按 `.txt` 序号兜底而不是报「书源已被删除」；
///   2. `listCache` / `listComicCache`：下载管理页「刚下的排前面」靠文件
///      mtime 倒序 —— 以前按书名排，完全看不出新旧；
///   3. `MangaRepository.detail`：图源不在时要报「图源已经不在了」，
///      不能退回 `active` 拿别的站解析器去解析、报出与实情无关的「站点改版」；
///   4. `RecommendRepository.init`：旧缓存里躺着的 mangadex（无封面）要跳过，
///      别撑到下一轮刷新才消失。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/manga/manga_models.dart';
import 'package:moyue_reader/manga/manga_repository.dart';
import 'package:moyue_reader/recommend/recommend_repo.dart';

Future<AppState> _freshApp(Directory root) async {
  final app = AppState();
  await app.init(root);
  return app;
}

void main() {
  group('readLocalChapters（本机书目录三态）', () {
    late Directory root;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('v12630_local_');
    });

    tearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });

    test('meta.json 有 chapters → 按表还原（名字与 local://i）', () async {
      final app = await _freshApp(root);
      await app.prepareLocalBooks();
      final dir = Directory('${root.path}/local/k1')
        ..createSync(recursive: true);
      File('${dir.path}/meta.json').writeAsStringSync(
        jsonEncode({
          'chapters': ['第一章 起', '第二章 承'],
        }),
      );

      final chs = await app.readLocalChapters('k1');
      expect(chs.length, 2);
      expect(chs[0].name, '第一章 起');
      expect(chs[1].name, '第二章 承');
      expect(chs[0].url, 'local://0');
      expect(chs[1].url, 'local://1');
    });

    test('meta.json 坏掉 → 按 .txt 序号兜底，不抛异常', () async {
      final app = await _freshApp(root);
      await app.prepareLocalBooks();
      final dir = Directory('${root.path}/local/k2')
        ..createSync(recursive: true);
      File('${dir.path}/meta.json').writeAsStringSync('{ 这不是合法 json');
      // 故意缺 2.txt，只留 0 / 1 / 3：兜底必须按真实序号，不能 0..n-1 硬编号。
      for (final i in [0, 1, 3]) {
        File('${dir.path}/$i.txt').writeAsStringSync('正文$i');
      }

      final chs = await app.readLocalChapters('k2');
      expect(chs.map((c) => c.url).toList(), [
        'local://0',
        'local://1',
        'local://3',
      ]);
      expect(chs[2].name, '第 4 章');
    });

    test('没有 meta.json 但有 .txt → 兜底成功', () async {
      final app = await _freshApp(root);
      await app.prepareLocalBooks();
      final dir = Directory('${root.path}/local/k3')
        ..createSync(recursive: true);
      File('${dir.path}/0.txt').writeAsStringSync('a');
      File('${dir.path}/1.txt').writeAsStringSync('b');

      final chs = await app.readLocalChapters('k3');
      expect(chs.length, 2);
      expect(chs.first.name, '第 1 章');
    });

    test('目录不存在 / key 为空 → 返回空表（不抛）', () async {
      final app = await _freshApp(root);
      await app.prepareLocalBooks();
      expect(await app.readLocalChapters('不存在'), isEmpty);
      expect(await app.readLocalChapters(''), isEmpty);
    });
  });

  group('下载清单按 mtime 倒序（刚下的排前面）', () {
    late Directory root;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('v12630_mtime_');
    });

    tearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });

    test('listCache：新下载的两组浮顶', () async {
      final app = await _freshApp(root);
      await app.prepareCache();
      final dir = app.cacheDir!;

      final oldF = File('${dir.path}/bookOld_0.txt')
        ..writeAsStringSync('旧章节');
      final newF = File('${dir.path}/bookNew_0.txt')
        ..writeAsStringSync('新章节');
      await oldF.setLastModified(DateTime(2021, 1, 1));
      await newF.setLastModified(DateTime(2025, 6, 1));

      final groups = await app.listCache();
      expect(groups.map((g) => g.bookKey).toList(), ['bookNew', 'bookOld']);
      expect(groups.first.lastDownloadedAt, greaterThan(groups.last.lastDownloadedAt));
    });

    test('listComicCache：同样按 mtime 倒序', () async {
      final app = await _freshApp(root);
      await app.prepareComicCache();
      final dir = app.comicRoot!;

      // 结构：<comic>/<key>/<话号>/<页>
      final oldPage = File('${dir.path}/cOld/0/0');
      await oldPage.parent.create(recursive: true);
      await oldPage.writeAsBytes(List<int>.filled(64, 1));
      await oldPage.setLastModified(DateTime(2020, 3, 3));

      final newPage = File('${dir.path}/cNew/0/0');
      await newPage.parent.create(recursive: true);
      await newPage.writeAsBytes(List<int>.filled(64, 1));
      await newPage.setLastModified(DateTime(2025, 9, 9));

      final groups = await app.listComicCache();
      expect(groups.map((g) => g.bookKey).toList(), ['cNew', 'cOld']);
      expect(groups.first.lastDownloadedAt, greaterThan(groups.last.lastDownloadedAt));
    });
  });

  group('MangaRepository.detail 源缺失', () {
    test('图源不在 → notFound + 可读原因，不退回到 active', () async {
      final repo = MangaRepository();
      final brief = MangaBrief(
        id: '1',
        title: '某漫画',
        cover: 'http://c/x.jpg',
        sourceId: '图源已被用户删掉',
        url: 'http://x/detail/1',
      );
      await expectLater(
        repo.detail(brief),
        throwsA(
          isA<MangaException>()
              .having((e) => e.kind, 'kind', MangaErrorKind.notFound)
              .having((e) => e.message, 'message', contains('已经不在了')),
        ),
      );
    });
  });

  group('RecommendRepository.init 丢 mangadex', () {
    late Directory root;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('v12630_rec_');
    });

    tearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });

    test('旧缓存里 mangadex 作品恢复时被跳过，其余保留', () async {
      const md = MangaBrief(
        id: 'md1',
        title: '无封面条漫',
        cover: '',
        sourceId: 'mangadex',
        url: 'http://md/1',
      );
      const qq = MangaBrief(
        id: 'qq1',
        title: '腾讯漫画',
        cover: 'http://c/qq.jpg',
        sourceId: 'qq',
        url: 'http://qq/1',
      );
      final payload = <String, dynamic>{
        'generatedAt': 1,
        'novels': <dynamic>[],
        'manga': [
          const RecommendCard.manga(md).toJson(),
          const RecommendCard.manga(qq).toJson(),
        ],
      };
      File('${root.path}/recommend.json').writeAsStringSync(jsonEncode(payload));

      final repo = RecommendRepository(
        mangaRepo: MangaRepository(),
        loadNovels: () async => const [],
      );
      await repo.init(root);

      expect(repo.manga.length, 1);
      expect(repo.manga.single.brief!.sourceId, 'qq');
    });
  });
}
