// flutter test --no-pub test/bench/reading_hotspots_test.dart -r expanded
// 只断言结果一致。耗时单独输出，避免 CI 负载影响测试结论。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/chapter_images.dart';
import 'package:moyue_reader/data/models.dart';

void main() {
  test('阅读器按章查划线、按书查书签、判断图文混排', () async {
    const size = 10000;
    const books = 200;
    final ids = List.generate(books, (i) => 'source|book/$i');
    final data = List.generate(
      size,
      (i) => {
        'bookId': ids[i % books],
        'chapterIndex': i ~/ books,
        'lineIndex': i % 17,
        'pageIndex': i % 10,
        'createdAt': i,
      },
    );
    final dir = await Directory.systemTemp.createTemp('reading-bench-');
    addTearDown(() => dir.delete(recursive: true));
    await File('${dir.path}/state.json')
        .writeAsString(jsonEncode({'underlines': data, 'bookmarks': data}));
    final state = AppState();
    await state.init(dir);
    // 保存旧版的普通 List 类型与查询表达式，不让只读视图影响基线。
    final marks = List<UnderlineMark>.of(state.underlines);
    final bookmarks = List<Bookmark>.of(state.bookmarks);
    expect(marks, hasLength(size));
    expect(bookmarks, hasLength(size));
    final cold = Stopwatch()..start();
    final first = state.underlinesOf(ids.first, 0);
    cold.stop();
    final firstUs = cold.elapsedMicroseconds;
    cold
      ..reset()
      ..start();
    final firstBook = state.bookmarksOf(ids.first);
    cold.stop();
    expect(first.single, same(marks.first));
    expect(firstBook, hasLength(50));
    // ignore: avoid_print
    print(
      'cold index+query: marks=${firstUs}us bookmarks=${cold.elapsedMicroseconds}us',
    );
    _compare('underlinesOf', (i) {
      final id = ids[i % books];
      final chapter = i % 55;
      return marks
          .where((e) => e.bookId == id && e.chapterIndex == chapter)
          .toList()
          .length;
    }, (i) => state.underlinesOf(ids[i % books], i % 55).length);
    _compare('bookmarksOf', (i) {
      final id = ids[i % books];
      return bookmarks.where((e) => e.bookId == id).toList().length;
    }, (i) => state.bookmarksOf(ids[i % books]).length);
    final chapters = [
      List.generate(3000, (i) => '第 $i 段正文'),
      [...List.generate(2999, (i) => '第 $i 段正文'), imageLine('epub:0')],
    ];
    final layouts = chapters.map(ChapterImageLayout.of).toList();
    _compare(
      'mixed layout',
      (i) => hasImageLine(chapters[i % 2]) ? 1 : 0,
      (i) => layouts[i % 2] == ChapterImageLayout.mixed ? 1 : 0,
    );
  });
}

void _compare(String label, int Function(int) before, int Function(int) after) {
  const reps = 1000;
  (int, int) run(int Function(int) query) {
    var total = 0;
    final timer = Stopwatch()..start();
    for (var i = 0; i < reps; i++) {
      total += query(i);
    }
    return (timer.elapsedTicks, total);
  }

  final expected = run(before).$2;
  expect(run(after).$2, expected);
  final old = <int>[], current = <int>[];
  for (var r = 0; r < 7; r++) {
    final a = run(r.isEven ? before : after);
    final b = run(r.isEven ? after : before);
    expect(a.$2, expected);
    expect(b.$2, expected);
    old.add(r.isEven ? a.$1 : b.$1);
    current.add(r.isEven ? b.$1 : a.$1);
  }
  old.sort();
  current.sort();
  final ms = 1000 / Stopwatch().frequency;
  // ignore: avoid_print
  print(
    '$label, $reps queries: ${(old[3] * ms).toStringAsFixed(3)}ms -> '
    '${(current[3] * ms).toStringAsFixed(3)}ms '
    '(${(old[3] / current[3]).toStringAsFixed(1)}x)',
  );
}
