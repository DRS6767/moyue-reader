import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../lib/core/atomic_io.dart';

/// 纯 `dart:io` 测试，不碰 widget。
///
/// 病灶现场：多个写者并发写同一路径时，旧实现共用固定的 `xxx.tmp` —— A 先
/// rename 走，B 再 rename 就 `PathNotFoundException`。这里直接把那种并发
/// 打出来，要求「一个都不抛、目标文件始终是可解析的完整内容、不留 `.tmp`」。
void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('atomic_io_test');
  });

  tearDown(() {
    try {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  List<String> tmpLeftovers() => dir
      .listSync(recursive: true)
      .whereType<File>()
      .map((f) => f.path)
      .where((p) => p.endsWith('.tmp'))
      .toList();

  test('同一路径并发 24 次写入：不抛异常、内容是完整 JSON、无 .tmp 残留', () async {
    final f = File('${dir.path}/state.json');
    final pad = 'x' * 4096;
    await Future.wait([
      for (var i = 0; i < 24; i++)
        atomicWriteString(f, jsonEncode({'i': i, 'pad': pad})),
    ]);

    expect(await f.exists(), isTrue);
    final raw = await f.readAsString();
    expect(raw.length, greaterThan(0));
    // 完整可解析：不能是两个写者交错拼出来的半份。
    final decoded = jsonDecode(raw);
    expect(decoded, isA<Map>());
    expect((decoded as Map)['pad'], pad);
    expect(tmpLeftovers(), isEmpty);
  });

  test('目标文件不存在也能建出来', () async {
    final f = File('${dir.path}/created.json');
    expect(await f.exists(), isFalse);
    await atomicWriteString(f, '{"ok":true}');
    expect(await f.exists(), isTrue);
    expect(jsonDecode(await f.readAsString()), {'ok': true});
    expect(tmpLeftovers(), isEmpty);
  });

  test('父目录不存在（两级）时也能建出来', () async {
    // 目录本来可能是 `init()` 建的；用户清过缓存或迁移留半残目录时就不在了。
    final f = File('${dir.path}/a/b/c/x.json');
    expect(await f.parent.exists(), isFalse);
    await atomicWriteString(f, '{"deep":true}');
    expect(await f.exists(), isTrue);
    expect(jsonDecode(await f.readAsString()), {'deep': true});
    expect(tmpLeftovers(), isEmpty);
  });

  test('目标已存在时覆盖：内容变新', () async {
    final f = File('${dir.path}/overwrite.json');
    await atomicWriteString(f, jsonEncode({'v': 1, 'pad': 'a' * 1024}));
    expect(jsonDecode(await f.readAsString())['v'], 1);

    await atomicWriteString(f, jsonEncode({'v': 2, 'pad': 'b' * 2048}));
    final decoded = jsonDecode(await f.readAsString()) as Map;
    expect(decoded['v'], 2);
    expect(decoded['pad'], 'b' * 2048);
    expect(tmpLeftovers(), isEmpty);
  });

  test('二进制写入也走同一套：字节完整、无 .tmp 残留', () async {
    final f = File('${dir.path}/page.png');
    final bytes = List<int>.generate(2048, (i) => i % 256);
    await Future.wait([
      for (var i = 0; i < 8; i++) atomicWriteBytes(f, bytes),
    ]);
    expect(await f.readAsBytes(), bytes);
    expect(tmpLeftovers(), isEmpty);
  });
}