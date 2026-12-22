// flutter test --no-pub -r expanded tool/source_lookup_benchmark.dart
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/source_repo.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('随应用发布的书源包，离线导入和查找', () async {
    final dir = Directory.systemTemp.createTempSync('moyue_lookup_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final repo = SourceRepo();
    await repo.init(dir);
    final list = repo.all;
    final urls = list.map((s) => s.url).toList();
    final fallback = <String>[
      for (var i = 0; i < 64; i++) 'https://removed-$i.invalid/book',
      for (final s in list.where((s) => s.url.startsWith('https://')).take(64))
        'https://${Uri.parse(s.url).host}/__old_entry__',
    ];
    final pack = File('assets/sources_pack.json').readAsStringSync();
    Future<int> importPack() => SourceRepo().importFromJson(pack);

    Future<void> time(String label, Future<int> Function() run) async {
      final result = await run();
      final samples = <int>[];
      for (var i = 0; i < 9; i++) {
        final watch = Stopwatch()..start();
        final current = await run();
        samples.add(watch.elapsedMicroseconds);
        expect(current, result);
      }
      samples.sort();
      // ignore: avoid_print
      print('$label median_us=${samples[4]} checksum=$result samples=$samples');
    }

    Future<int> lookup(List<String> queries, int rounds) async {
      var checksum = 0;
      for (var i = 0; i < rounds; i++) {
        for (final query in queries) {
          checksum += repo.sourceByUrl(query)?.url.length ?? -1;
        }
      }
      return checksum;
    }

    for (final s in list) {
      expect(repo.sourceByUrl(s.url), same(s));
    }
    await time('exact ${urls.length} x 20', () => lookup(urls, 20));
    final cold = Stopwatch()..start();
    expect(repo.sourceByUrl(fallback.first), isNull);
    // ignore: avoid_print
    print(
      'first fallback (includes index build) us=${cold.elapsedMicroseconds}',
    );
    await time('legacy ${fallback.length}', () => lookup(fallback, 1));
    await time('import (JSON + insert, no disk writes)', importPack);
  }, timeout: const Timeout(Duration(minutes: 3)));
}
