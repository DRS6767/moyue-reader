import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/lit/lit_models.dart';
import 'package:moyue_reader/lit/lit_repo.dart';

Book mkBook(String slug) => Book(
  name: '书$slug',
  author: '作者',
  bookUrl: 'https://example.com/book/$slug',
  sourceUrl: 'https://example.com',
  sourceName: '测试源',
);

String sep() => Platform.pathSeparator;

void writeFile(String path, [String content = 'x']) {
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(content);
}

late Directory root;

Future<AppState> newApp() async {
  final a = AppState();
  await a.init(root);
  await a.prepareCache();
  await a.prepareImageCache();
  await a.prepareComicCache();
  return a;
}

void main() {
  setUp(() async {
    AppState.debugDeleteOverride = null;
    AppState.debugCacheScanEntries = 0;
    AppState.debugCacheRootScans = 0;
    LitRepo.debugListFiles = () async => const <LitFile>[];
    root = await Directory.systemTemp.createTemp('maodie_ephemeral_plan_');
  });

  tearDown(() async {
    LitRepo.debugListFiles = null;
    try {
      if (await root.exists()) await root.delete(recursive: true);
    } catch (_) {}
  });

  test('清单与旧逻辑参照目标对比：规范项一致，非规范项更保守跳过', () async {
    final app = await newApp();
    final cache = app.cacheDir!.path;
    final img = '${root.path}${sep()}chapters${sep()}img';
    final comic = app.comicRoot!.path;
    final k1 = app.bookKeyOf(mkBook('one'));
    final k2 = app.bookKeyOf(mkBook('two'));

    // 规范目标
    final conforming = <String>[
      '$cache${sep()}${k1}_0.txt',
      '$cache${sep()}${k1}_10.txt',
      '$cache${sep()}${k2}_0.txt',
      '$cache${sep()}dl_$k1.json',
      '$cache${sep()}dl_$k2.json',
      '$img${sep()}${k1}_0',
      '$img${sep()}${k1}_5',
      '$img${sep()}${k2}_0',
      '$comic${sep()}$k1${sep()}0${sep()}1.jpg',
      '$comic${sep()}$k2${sep()}0${sep()}1.jpg',
    ];
    for (final p in conforming) {
      if (p.endsWith('.jpg')) {
        writeFile(p);
      } else if (p.endsWith('.json') || p.endsWith('.txt')) {
        writeFile(p);
      } else {
        Directory(p).createSync(recursive: true);
      }
    }
    writeFile('$img${sep()}${k1}_0${sep()}0.png');

    // 非规范条目：旧逻辑按前缀会误伤；新逻辑应更保守地跳过
    Directory('$cache${sep()}${k1}_0.txt.tmp').parent.createSync(recursive: true);
    Directory('$cache${sep()}${k1}_0.txt.tmp').createSync(recursive: true);
    writeFile('$cache${sep()}${k1}_x.txt');
    writeFile('$cache${sep()}${k1}abc_0.txt');
    Directory('$cache${sep()}${k1}_3.txt').createSync(recursive: true);
    writeFile('$cache${sep()}${k1}_3.txt${sep()}inner.txt');
    writeFile('$cache${sep()}dl_$k1.json.tmp');
    Directory('$img${sep()}${k1}_x').createSync(recursive: true);
    Directory('$img${sep()}${k1}abc_0').createSync(recursive: true);
    writeFile('$img${sep()}${k1}_4'); // 名字像图片目录，其实是文件
    writeFile('$comic${sep()}${k1}abc${sep()}0${sep()}1.jpg');

    var linkMade = false;
    try {
      Link('$cache${sep()}${k1}_8.txt')
          .createSync('$cache${sep()}${k1}_0.txt');
      linkMade = true;
    } catch (_) {}

    // 旧逻辑参照：每本按前缀扫正文根 / 图片根 + 确定路径的漫画组与清单
    final oldRef = <String>{};
    for (final key in [k1, k2]) {
      for (final e in Directory(cache).listSync(followLinks: false)) {
        final name = e.path.split(sep()).last;
        if (name.startsWith('${key}_') || name == 'dl_$key.json') {
          oldRef.add(e.path);
        }
      }
      for (final e in Directory(img).listSync(followLinks: false)) {
        final name = e.path.split(sep()).last;
        if (name.startsWith('${key}_')) oldRef.add(e.path);
      }
      final cg = '$comic${sep()}$key';
      if (Directory(cg).existsSync()) oldRef.add(cg);
    }

    AppState.debugCacheScanEntries = 0;
    AppState.debugCacheRootScans = 0;
    final plan = await app.planEphemeralCacheClear({k1, k2});
    expect(AppState.debugCacheRootScans, 2, reason: '正文根与图片根各扫一次');
    final newTargets = <String>{
      ...plan.allPathsFor(k1, cacheRoot: cache, imgRoot: img, comicRoot: comic),
      ...plan.allPathsFor(k2, cacheRoot: cache, imgRoot: img, comicRoot: comic),
    };

    final mustHave = conforming.where((p) => !p.endsWith('.jpg')).toSet();
    expect(newTargets.containsAll(mustHave), isTrue,
        reason: '规范目标一个都不能少: 缺 ${mustHave.difference(newTargets)}');
    expect(oldRef.containsAll(newTargets), isTrue,
        reason: '新清单不能超出旧逻辑目标');

    final skippedNames = oldRef
        .difference(newTargets)
        .map((p) => p.split(sep()).last)
        .toSet();
    final linkPath = '$cache${sep()}${k1}_8.txt';
    final linkPresent =
        linkMade || FileSystemEntity.isLinkSync(linkPath);
    final allowedSkipped = <String>{
      '${k1}_0.txt.tmp',
      '${k1}_x.txt',
      '${k1}abc_0.txt',
      '${k1}_3.txt',
      'dl_$k1.json.tmp',
      '${k1}_x',
      '${k1}abc_0',
      '${k1}_4',
      if (linkPresent) '${k1}_8.txt',
    };
    expect(allowedSkipped.containsAll(skippedNames), isTrue,
        reason: '只允许跳过非规范条目，多跳了: ${skippedNames.difference(allowedSkipped)} (linkMade=$linkMade)');
    if (linkPresent) {
      expect(skippedNames.contains('${k1}_8.txt'), isTrue, reason: '链接必须被跳过');
      expect(newTargets.any((p) => p.endsWith('${k1}_8.txt')), isFalse);
    }
    expect(newTargets.any((p) => p.contains('${k1}abc')), isFalse);
    expect(newTargets.contains(cache), isFalse);
  });

  test('B=0 不枚举；B=1/100/300 时两个根各至多遍历一次、访问数不随 B 增长', () async {
    final app = await newApp();
    final cache = app.cacheDir!.path;
    final img = '${root.path}${sep()}chapters${sep()}img';
    // 20,000 个无关条目：正文根 16k 文件 + 图片根 4k 目录
    for (var i = 0; i < 16000; i++) {
      File('$cache${sep()}zz${i}.bin').writeAsStringSync('', flush: false);
    }
    for (var i = 0; i < 4000; i++) {
      Directory('$img${sep()}zz${i}').createSync();
    }
    final books = [for (var i = 0; i < 300; i++) mkBook('bulk$i')];
    final keys = [for (final b in books) app.bookKeyOf(b)];
    for (var i = 0; i < keys.length; i++) {
      File('$cache${sep()}${keys[i]}_0.txt').writeAsStringSync('x');
      Directory('$img${sep()}${keys[i]}_0').createSync();
    }
    final totalEntries =
        Directory(cache).listSync(followLinks: false).length +
            Directory(img).listSync(followLinks: false).length;

    AppState.debugCacheRootScans = 0;
    AppState.debugCacheScanEntries = 0;
    final p0 = await app.planEphemeralCacheClear(<String>{});
    expect(p0.isEmpty, isTrue);
    expect(AppState.debugCacheRootScans, 0);
    expect(AppState.debugCacheScanEntries, 0);

    for (final b in [1, 100, 300]) {
      AppState.debugCacheRootScans = 0;
      AppState.debugCacheScanEntries = 0;
      final plan = await app.planEphemeralCacheClear(keys.take(b).toSet());
      expect(plan.totalTargets, b * 2);
      expect(AppState.debugCacheRootScans, 2, reason: 'B=$b 也各只遍历一次');
      expect(AppState.debugCacheScanEntries, totalEntries,
          reason: 'B=$b 访问数不随候选数增长（旧逻辑约 ${totalEntries * b} 次）');
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}