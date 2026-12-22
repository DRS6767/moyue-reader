import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/app_history.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/reading_cache_cleaner.dart';
import 'package:moyue_reader/lit/lit_models.dart';
import 'package:moyue_reader/lit/lit_repo.dart';

class _SideEffectApp extends AppState {
  Future<void> Function()? afterPlan;

  @override
  Future<EphemeralCachePlan> planEphemeralCacheClear(Set<String> keys) async {
    final p = await super.planEphemeralCacheClear(keys);
    await afterPlan?.call();
    return p;
  }
}

class _ConstantKeyApp extends AppState {
  @override
  String bookKeyOf(Book b) => 'aaaa';
}

class _ThrowPlanApp extends AppState {
  @override
  Future<EphemeralCachePlan> planEphemeralCacheClear(Set<String> keys) async {
    throw const FileSystemException('unreadable');
  }
}

Book mkBook(String slug) => Book(
  name: '书$slug',
  author: '作者',
  bookUrl: 'https://example.com/book/$slug',
  sourceUrl: 'https://example.com',
  sourceName: '测试源',
);

HistoryEntry mkEntry(Book book, int updatedAt, {HistoryKind? kind}) {
  final k = kind ?? HistoryKind.novel;
  return HistoryEntry(
    id: '${k.name}:${book.id}',
    kind: k,
    title: book.name,
    book: book,
    updatedAt: updatedAt,
  );
}

late Directory root;

String sep() => Platform.pathSeparator;

void writeFile(String path, [String content = 'x']) {
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(content);
}

Future<AppState> newApp([AppState? reuse]) async {
  final a = reuse ?? AppState();
  await a.init(root);
  await a.prepareCache();
  await a.prepareImageCache();
  await a.prepareComicCache();
  return a;
}

void main() {
  setUp(() async {
    ReadingCacheCleaner.resetForTest();
    ReadingCacheCleaner.debugEntries = null;
    ReadingCacheCleaner.debugIsDownloading = null;
    AppState.debugDeleteOverride = null;
    AppState.debugCacheScanEntries = 0;
    AppState.debugCacheRootScans = 0;
    LitRepo.debugListFiles = () async => const <LitFile>[];
    root = await Directory.systemTemp.createTemp('maodie_ephemeral_');
  });

  tearDown(() async {
    ReadingCacheCleaner.resetForTest();
    ReadingCacheCleaner.debugEntries = null;
    ReadingCacheCleaner.debugIsDownloading = null;
    AppState.debugDeleteOverride = null;
    LitRepo.debugListFiles = null;
    try {
      if (await root.exists()) await root.delete(recursive: true);
    } catch (_) {}
  });

  // 清单对照 + 遍历次数测试在 ephemeral_cache_plan_test.dart
  group('cleaner run', () {
    final now = DateTime(2026, 12, 20, 12);
    final old = now.subtract(const Duration(hours: 6)).millisecondsSinceEpoch;
    final fresh = now.subtract(const Duration(hours: 1)).millisecondsSinceEpoch;

    test('到期且不在架：正文/图片/清单/漫画全清，toc 与别的书保留，再跑不扫盘', () async {
      final app = await newApp();
      final book = mkBook('a1');
      final key = app.bookKeyOf(book);
      final cache = app.cacheDir!.path;
      final img = '${root.path}${sep()}chapters${sep()}img';
      final comic = app.comicRoot!.path;
      final txt = '$cache${sep()}${key}_0.txt';
      final imgDir = '$img${sep()}${key}_0';
      final manifest = '$cache${sep()}dl_$key.json';
      final comicDir = '$comic${sep()}$key';
      writeFile(txt);
      writeFile('$imgDir${sep()}0.png');
      writeFile(manifest);
      writeFile('$comicDir${sep()}0${sep()}1.jpg');
      writeFile('$cache${sep()}other_0.txt');
      final toc = '${root.path}${sep()}toc${sep()}$key.json';
      writeFile(toc, '[]');
      final entry = mkEntry(book, old);
      ReadingCacheCleaner.debugEntries = () => [entry];

      AppState.debugCacheRootScans = 0;
      await ReadingCacheCleaner.runOnce(now: now, state: app);

      expect(File(txt).existsSync(), isFalse);
      expect(Directory(imgDir).existsSync(), isFalse);
      expect(File(manifest).existsSync(), isFalse);
      expect(Directory(comicDir).existsSync(), isFalse);
      expect(File('$cache${sep()}other_0.txt').existsSync(), isTrue);
      expect(File(toc).existsSync(), isTrue);
      expect(ReadingCacheCleaner.cleanedStampOf(entry.id), old);

      AppState.debugCacheRootScans = 0;
      await ReadingCacheCleaner.runOnce(now: now, state: app);
      expect(AppState.debugCacheRootScans, 0);
    });

    test('保留边界：未到 5 小时、正好到 cutoff 都不删', () async {
      final app = await newApp();
      final cache = app.cacheDir!.path;
      final bFresh = mkBook('f');
      final bEdge = mkBook('e');
      final bOld = mkBook('o');
      writeFile('$cache${sep()}${app.bookKeyOf(bFresh)}_0.txt');
      writeFile('$cache${sep()}${app.bookKeyOf(bEdge)}_0.txt');
      writeFile('$cache${sep()}${app.bookKeyOf(bOld)}_0.txt');
      final cutoff =
          now.subtract(ReadingCacheCleaner.retention).millisecondsSinceEpoch;
      final entries = [
        mkEntry(bFresh, fresh),
        mkEntry(bEdge, cutoff),
        mkEntry(bOld, cutoff - 1),
      ];
      ReadingCacheCleaner.debugEntries = () => entries;
      await ReadingCacheCleaner.runOnce(now: now, state: app);
      expect(File('$cache${sep()}${app.bookKeyOf(bFresh)}_0.txt').existsSync(), isTrue);
      expect(File('$cache${sep()}${app.bookKeyOf(bEdge)}_0.txt').existsSync(), isTrue);
      expect(File('$cache${sep()}${app.bookKeyOf(bOld)}_0.txt').existsSync(), isFalse);
    });

    test('在架 / 在读 / PDF / 下载中 全受保护；解除后清理', () async {
      final app = await newApp();
      final cache = app.cacheDir!.path;
      final shelfBook = mkBook('shelf');
      writeFile('$cache${sep()}${app.bookKeyOf(shelfBook)}_0.txt');
      await app.addToShelf(shelfBook);

      final activeBook = mkBook('active');
      writeFile('$cache${sep()}${app.bookKeyOf(activeBook)}_0.txt');
      ReadingCacheCleaner.enter(activeBook);

      final pdfBook = mkBook('pdf');
      writeFile('$cache${sep()}${app.bookKeyOf(pdfBook)}_0.txt');

      final dlBook = mkBook('dl');
      writeFile('$cache${sep()}${app.bookKeyOf(dlBook)}_0.txt');

      final entries = [
        mkEntry(shelfBook, old),
        mkEntry(activeBook, old),
        mkEntry(pdfBook, old, kind: HistoryKind.pdf),
        mkEntry(dlBook, old),
      ];
      ReadingCacheCleaner.debugEntries = () => entries;
      ReadingCacheCleaner.debugIsDownloading = (b) => b.id == dlBook.id;

      await ReadingCacheCleaner.runOnce(now: now, state: app);
      for (final b in [shelfBook, activeBook, pdfBook, dlBook]) {
        expect(
          File('$cache${sep()}${app.bookKeyOf(b)}_0.txt').existsSync(),
          isTrue,
          reason: '${b.name} 受保护',
        );
        expect(ReadingCacheCleaner.cleanedStampOf('novel:${b.id}'), 0);
      }

      ReadingCacheCleaner.leave(activeBook);
      ReadingCacheCleaner.debugIsDownloading = null;
      await ReadingCacheCleaner.runOnce(now: now, state: app);
      expect(File('$cache${sep()}${app.bookKeyOf(activeBook)}_0.txt').existsSync(), isFalse);
      expect(File('$cache${sep()}${app.bookKeyOf(dlBook)}_0.txt').existsSync(), isFalse);
      expect(File('$cache${sep()}${app.bookKeyOf(shelfBook)}_0.txt').existsSync(), isTrue);
      expect(File('$cache${sep()}${app.bookKeyOf(pdfBook)}_0.txt').existsSync(), isTrue);

      await app.removeFromShelf(shelfBook);
      await ReadingCacheCleaner.runOnce(now: now, state: app);
      expect(File('$cache${sep()}${app.bookKeyOf(shelfBook)}_0.txt').existsSync(), isFalse);
    });

    test('同一本书多条历史（小说+听书）都到期：一次清完、两条都记', () async {
      final app = await newApp();
      final book = mkBook('multi');
      final tp = '${app.cacheDir!.path}${sep()}${app.bookKeyOf(book)}_0.txt';
      writeFile(tp);
      final e1 = mkEntry(book, old);
      final e2 = mkEntry(book, old - 10, kind: HistoryKind.audio);
      ReadingCacheCleaner.debugEntries = () => [e1, e2];
      await ReadingCacheCleaner.runOnce(now: now, state: app);
      expect(File(tp).existsSync(), isFalse);
      expect(ReadingCacheCleaner.cleanedStampOf(e1.id), old);
      expect(ReadingCacheCleaner.cleanedStampOf(e2.id), old - 10);
    });

    test('同键不同书 / 与受保护书同键：整键跳过', () async {
      final app = await newApp(_ConstantKeyApp());
      final tp = '${app.cacheDir!.path}${sep()}aaaa_0.txt';
      writeFile(tp);
      final a = mkBook('dupA');
      final b = mkBook('dupB');
      final entries = [mkEntry(a, old), mkEntry(b, old)];
      ReadingCacheCleaner.debugEntries = () => entries;
      await ReadingCacheCleaner.runOnce(now: now, state: app);
      expect(File(tp).existsSync(), isTrue);
      expect(ReadingCacheCleaner.cleanedStampOf(entries.first.id), 0);

      ReadingCacheCleaner.resetForTest();
      await app.addToShelf(b);
      final onlyA = [mkEntry(a, old)];
      ReadingCacheCleaner.debugEntries = () => onlyA;
      await ReadingCacheCleaner.runOnce(now: now, state: app);
      expect(File(tp).existsSync(), isTrue);
    });

    test('清单到真删之间加入书架：推迟', () async {
      final app = _SideEffectApp();
      await newApp(app);
      final book = mkBook('midShelf');
      final tp = '${app.cacheDir!.path}${sep()}${app.bookKeyOf(book)}_0.txt';
      writeFile(tp);
      final entry = mkEntry(book, old);
      ReadingCacheCleaner.debugEntries = () => [entry];
      app.afterPlan = () => app.addToShelf(book);
      await ReadingCacheCleaner.runOnce(now: now, state: app);
      expect(File(tp).existsSync(), isTrue);
      expect(ReadingCacheCleaner.cleanedStampOf(entry.id), 0);
    });

    test('清单到真删之间历史刷新：推迟', () async {
      final app = _SideEffectApp();
      await newApp(app);
      final book = mkBook('midHis');
      final tp = '${app.cacheDir!.path}${sep()}${app.bookKeyOf(book)}_0.txt';
      writeFile(tp);
      final entry = mkEntry(book, old);
      var current = [entry];
      ReadingCacheCleaner.debugEntries = () => List.of(current);
      app.afterPlan = () async {
        current = [mkEntry(book, now.millisecondsSinceEpoch)];
      };
      await ReadingCacheCleaner.runOnce(now: now, state: app);
      expect(File(tp).existsSync(), isTrue);
      expect(ReadingCacheCleaner.cleanedStampOf(entry.id), 0);
    });

    test('逐项删除途中被重新打开：立即停下，余项下一轮', () async {
      final app = await newApp();
      final book = mkBook('midDel');
      final key = app.bookKeyOf(book);
      final cache = app.cacheDir!.path;
      final f0 = '$cache${sep()}${key}_0.txt';
      final f1 = '$cache${sep()}${key}_1.txt';
      writeFile(f0);
      writeFile(f1);
      final entry = mkEntry(book, old);
      ReadingCacheCleaner.debugEntries = () => [entry];

      var deleted = 0;
      AppState.debugDeleteOverride = (path, dir) async {
        deleted++;
        if (deleted == 1) ReadingCacheCleaner.enter(book);
        await File(path).delete();
      };
      await ReadingCacheCleaner.runOnce(now: now, state: app);
      expect(deleted, 1);
      expect(File(f0).existsSync(), isFalse);
      expect(File(f1).existsSync(), isTrue);
      expect(ReadingCacheCleaner.cleanedStampOf(entry.id), 0);

      AppState.debugDeleteOverride = null;
      ReadingCacheCleaner.leave(book);
      await ReadingCacheCleaner.runOnce(now: now, state: app);
      expect(File(f1).existsSync(), isFalse);
      expect(ReadingCacheCleaner.cleanedStampOf(entry.id), old);
    });

    test('部分删除失败：不记、不挡别的书；下一轮只补剩下的', () async {
      final app = await newApp();
      final cache = app.cacheDir!.path;
      final bad = mkBook('bad');
      final good = mkBook('good');
      final bad0 = '$cache${sep()}${app.bookKeyOf(bad)}_0.txt';
      final bad1 = '$cache${sep()}${app.bookKeyOf(bad)}_1.txt';
      final good0 = '$cache${sep()}${app.bookKeyOf(good)}_0.txt';
      writeFile(bad0);
      writeFile(bad1);
      writeFile(good0);
      final eBad = mkEntry(bad, old);
      final eGood = mkEntry(good, old);
      ReadingCacheCleaner.debugEntries = () => [eBad, eGood];

      AppState.debugDeleteOverride = (path, dir) async {
        if (path == bad1) throw const FileSystemException('in use');
        await File(path).delete();
      };
      await ReadingCacheCleaner.runOnce(now: now, state: app);
      expect(File(bad0).existsSync(), isFalse);
      expect(File(bad1).existsSync(), isTrue);
      expect(File(good0).existsSync(), isFalse);
      expect(ReadingCacheCleaner.cleanedStampOf(eBad.id), 0);
      expect(ReadingCacheCleaner.cleanedStampOf(eGood.id), old);

      AppState.debugDeleteOverride = null;
      final plan = await app.planEphemeralCacheClear({app.bookKeyOf(bad)});
      expect(plan.totalTargets, 1);
      await ReadingCacheCleaner.runOnce(now: now, state: app);
      expect(File(bad1).existsSync(), isFalse);
      expect(ReadingCacheCleaner.cleanedStampOf(eBad.id), old);
    });

    test('清单遍历抛错：不动文件不记，下一轮恢复', () async {
      final app = _SideEffectApp();
      await newApp(app);
      final book = mkBook('scanFail');
      final tp = '${app.cacheDir!.path}${sep()}${app.bookKeyOf(book)}_0.txt';
      writeFile(tp);
      final entry = mkEntry(book, old);
      ReadingCacheCleaner.debugEntries = () => [entry];

      final failing = _ThrowPlanApp();
      await newApp(failing);
      await ReadingCacheCleaner.runOnce(now: now, state: failing);
      expect(File(tp).existsSync(), isTrue);
      expect(ReadingCacheCleaner.cleanedStampOf(entry.id), 0);
      expect(ReadingCacheCleaner.debugRunning, isFalse);

      await ReadingCacheCleaner.runOnce(now: now, state: app);
      expect(File(tp).existsSync(), isFalse);
      expect(ReadingCacheCleaner.cleanedStampOf(entry.id), old);
    });
  });
}