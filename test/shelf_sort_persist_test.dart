/// 书架排序字段的持久化：老状态文件没有这个字段时必须安全回落，
/// 写回之后必须真的落盘（否则用户选了排序、重启就丢）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/app_state.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/shelf/shelf_view.dart';

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('moyue_state_');
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  /// 造一个只有最小字段的 state.json（模拟已经装了旧版本的用户）。
  Future<void> writeState(Map<String, dynamic> j) async {
    await File('${dir.path}/state.json').writeAsString(jsonEncode(j));
  }

  Map<String, dynamic> readState() =>
      jsonDecode(File('${dir.path}/state.json').readAsStringSync())
          as Map<String, dynamic>;

  test('老状态文件没有 shelfSort：回落到最近阅读，不抛', () async {
    await writeState({
      'v': 2,
      'shelf': [
        ShelfItem(
          book: const Book(
            name: '旧书',
            bookUrl: 'http://x/1',
            sourceUrl: 'http://s',
            sourceName: 's',
          ),
        ).toJson(),
      ],
      'history': <String>[],
    });

    final app = AppState();
    await app.init(dir);

    expect(app.shelf.length, 1);
    expect(app.shelfSort, 0);
    expect(shelfSortOf(app.shelfSort), ShelfSort.recent);
  });

  test('选了排序后 save：state.json 里带上 shelfSort', () async {
    await writeState({'v': 2, 'shelf': <dynamic>[], 'history': <String>[]});

    final app = AppState();
    await app.init(dir);
    app.shelfSort = ShelfSort.progress.index;
    await app.save();

    expect(readState()['shelfSort'], ShelfSort.progress.index);
  });

  test('重启后排序选择还在', () async {
    await writeState({'v': 2, 'shelf': <dynamic>[], 'history': <String>[]});

    final a = AppState();
    await a.init(dir);
    a.shelfSort = ShelfSort.title.index;
    await a.save();

    final b = AppState();
    await b.init(dir);
    expect(shelfSortOf(b.shelfSort), ShelfSort.title);
  });

  test('越界 / 非法 shelfSort 不崩，落到最近阅读', () async {
    await writeState({
      'v': 2,
      'shelf': <dynamic>[],
      'history': <String>[],
      'shelfSort': 99,
    });

    final app = AppState();
    await app.init(dir);
    // 落盘的值原样保留（不擅自改写用户数据），但读取时判据会兜住
    expect(app.shelfSort, 99);
    expect(shelfSortOf(app.shelfSort), ShelfSort.recent);
  });
}