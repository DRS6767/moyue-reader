/// v1.26.0 封面新链路：冷启动预热 + 固定单档解码。
///
/// 钉三件事：
///  1) `CoverStore.warmFromDisk()` 只查磁盘、不联网，把字节搬进内存后
///     `peek()` 同步命中 —— 书架首帧不再一格一格蹦；
///  2) 预热跳过本地 file://（那是 File 直读，不进 CoverStore）；
///  3) `Cover` 在任何情况下都按格子宽度的**同一个低档**解码，不再有
///     「草稿档→正式档」两次解码。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/cover_store.dart';

String _diskName(String url) =>
    sha1.convert(utf8.encode(url)).toString().substring(0, 32);

Uint8List _png() {
  const b64 =
      'iVBORw0KGgoAAAANSUhEUgAAAGAAAACACAYAAABxYvLzAAAAJUlEQVR4nO3BAQ0AAADCoPdP'
      'b4gHAAAAAAAAAAAAAAAAAAAA4NsAHhgAAX0aVLQAAAAASUVORK5CYII=';
  const table =
      'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  final out = <int>[];
  var buf = 0, bits = 0;
  for (final c in b64.codeUnits) {
    final v = table.indexOf(String.fromCharCode(c));
    if (v < 0) continue;
    buf = (buf << 6) | v;
    bits += 6;
    if (bits >= 8) {
      bits -= 8;
      out.add((buf >> bits) & 0xff);
    }
  }
  return Uint8List.fromList(out);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('cover_warm_');
    await CoverStore.instance.init(dir);
  });

  tearDown(() async {
    CoverStore.instance.evictAll();
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('冷启动预热：磁盘字节进内存后 peek 同步命中，且绝不联网', () async {
    const u1 = 'https://example.com/a.jpg';
    const u2 = 'https://example.com/b.jpg';
    File('${dir.path}/${_diskName(u1)}').writeAsBytesSync(_png());
    File('${dir.path}/${_diskName(u2)}').writeAsBytesSync(_png());

    // 先用 load 把 disk 读回来建立 _mem，再 evictAll 太狠（会清磁盘），
    // 所以这里直接验证 warmFromDisk 的返回值与同步命中。
    final n = await CoverStore.instance.warmFromDisk([u1, u2, u1]);
    expect(n, 2, reason: '重复 url 只算一次');
    expect(CoverStore.instance.peek(u1), isNotNull);
    expect(CoverStore.instance.peek(u2), isNotNull);
    expect(CoverStore.instance.peek('https://example.com/missing.jpg'), isNull);
  });

  test('预热跳过本地 file:// 和空地址', () async {
    final n = await CoverStore.instance.warmFromDisk([
      '  ',
      'file:///tmp/cover.png',
      'https://example.com/missing.jpg',
    ]);
    expect(n, 0);
  });

  test('解码档位唯一：不存在草稿档 / 正式档两套', () {
    // 旧实现有 `coverScrollDecodeWidth` 低一档、滚停再升正式档。
    // 现在只有 `coverDecodeWidth` 一个函数、一组档位。
    const steps = kCoverDecodeSteps;
    expect(steps.length, 7);
    expect(steps.last, 288);
    for (var i = 1; i < steps.length; i++) {
      expect(steps[i], greaterThan(steps[i - 1]));
    }
    // 任意显示宽度只落一个档，且不超过上限。
    for (final dpr in <double>[1.0, 2.0, 2.75, 3.5]) {
      for (final w in <double>[20, 62, 105, 200, 1000]) {
        final v = coverDecodeWidth(w, dpr);
        expect(v, lessThanOrEqualTo(288));
        expect(steps, contains(v));
      }
    }
  });
}
