import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/search_native.dart';

void main() {
  test('nativeSearchChapter 在非 Android 上安全返回 null（走旧链路回落）', () {
    expect(
      nativeSearchChapter('正文', '正', '正', skipEmpty: false),
      isNull,
    );
  });

  test('SearchChapterResult 保存粗筛标记与命中列表', () {
    const r = SearchChapterResult(true, <SearchLineHit>[
      SearchLineHit(1, 2, 3),
    ]);
    expect(r.maybe, isTrue);
    expect(r.hits.single.line, 1);
    expect(r.hits.single.start, 2);
    expect(r.hits.single.len, 3);
  });

  test('全书搜索已接 han_search_chapter 合并粗筛与逐行匹配，旧 so 仍可回落', () {
    final native = File('lib/data/search_native.dart').readAsStringSync();
    expect(native, contains("lookupFunction<_ChapterC, _ChapterD>('han_search_chapter')"));
    expect(native, contains('nativeSearchChapter('));
    expect(native, contains('SearchChapterResult? searchChapter('));
    expect(native, contains('if (outLen != 8 + n * 12) return null;'));

    final search = File('lib/data/book_search.dart').readAsStringSync();
    expect(search, contains('nativeSearchChapter('));
    expect(search, contains('nativeHits ??= nativeSearchLines('));
    expect(search, contains('} else if (T2S.mayContain(raw)) {'));

    // 目录循环里的动态正则必须提到循环外，不能每章现编一次。
    final go = File('lib/data/go_site_adapters.dart').readAsStringSync();
    expect(go, contains("final cidRe = RegExp(r'/read/' + RegExp.escape(id)"));
    expect(go, contains('cidRe.firstMatch(goAttr(a, \'href\'))'));
    expect(
      RegExp(r"RegExp\(r'/read/' \+ RegExp\.escape\(id\)").allMatches(go).length,
      1,
    );
  });
}