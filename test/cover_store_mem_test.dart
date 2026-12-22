// CoverStore 内存 LRU 回归用例（v1.24.7）。
//
// 背景：v1.24.7 之前 `_remember()` 的淘汰判据同时看「条数」和「字节」：
//
//   while (_mem.length > memMax || _memBytes > memMaxBytes) { ... }
//
// `memMax = 300` 意味着书架超过 300 本后，每加一张新封面就把最早那张挤出内存。
// 挤出的后果不只是「下次要重读盘」——重读盘会得到**一个新的 `Uint8List` 实例**，
// 而 `Image.memory` 内部 `MemoryImage` 的 `==` / `hashCode` 是按字节对象身份算的，
// 实例一换 key 就变，哪怕那张解码图还躺在 imageCache 里也命中不了，只能重新解码。
// 用户看到的「老是加载书籍、一加载就卡」很大一块源于此。
//
// 本文件把这三点锁死：
//   1. 条数远超旧上限（300）也不淘汰 —— 只有字节上限能触发淘汰；
//   2. 同一 url 两次 load 必须返回**同一个字节实例**（imageCache key 稳定）；
//   3. 字节上限本身仍然生效（超限淘汰最久未用）。
//
// 反向验证：把 `_remember()` 的判据改回 `_mem.length > memMax || ...` 并把
// `memMax` 改回 300，用例 1 立刻转红。

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/cover_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  final store = CoverStore.instance;

  String fileName(String key) =>
      sha1.convert(utf8.encode(key)).toString().substring(0, 32);

  // 预置一张磁盘封面（走 _readDisk 路径，和真实冷启动一致）。
  //
  // 前 3 字节写成 JPEG 魔数：`CoverStore` 现在会按魔数校验，全填 7 的字节
  // 会被当成「404 页 / 风控页」直接删掉，测不到缓存行为。这里要测的是内存
  // 淘汰规则，所以给一个合法的图片头。
  void put(String key, int size) {
    final b = Uint8List.fromList(List<int>.filled(size, 7));
    if (size >= 3) {
      b[0] = 0xFF;
      b[1] = 0xD8;
      b[2] = 0xFF;
    }
    File('${dir.path}/${fileName(key)}').writeAsBytesSync(b);
  }

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('cs_mem');
    store.evictAll();
    await store.init(dir);
  });

  tearDown(() {
    store.evictAll();
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('内存不按条数淘汰：320 张封面全部留在内存（v1.24.7 回归）', () async {
    const n = 320;
    final urls = <String>[for (var i = 0; i < n; i++) 'http://mem/$i'];
    for (final u in urls) {
      put(u, 64); // 64B × 320 ≈ 20KB，远低于 40MB 字节上限
    }
    final first = await store.load(urls[0]);
    for (var i = 1; i < n; i++) {
      await store.load(urls[i]);
    }
    expect(store.peek(urls[0]), isNotNull,
        reason: '条数 320 已超旧 memMax(300)，但字节远低于上限 → 不该淘汰');
    expect(identical(store.peek(urls[0]), first), isTrue,
        reason: '未淘汰则应返回同一个字节实例');
  });

  test('同一 url 两次 load 返回同一个字节实例（imageCache key 稳定）', () async {
    put('http://same/a', 128);
    final a = await store.load('http://same/a');
    final b = await store.load('http://same/a');
    expect(a, isNotNull);
    expect(identical(a, b), isTrue,
        reason: '第二次命中内存必须返回同一 Uint8List 实例，'
            '否则 MemoryImage key 变、imageCache 命中不了、重新解码');
  });

  test('字节上限仍然生效：超限时淘汰最久未用', () async {
    const per = 1 << 20; // 每张 1MB
    final count = (CoverStore.memMaxBytes ~/ per) + 2; // 略超字节上限
    final urls = <String>[for (var i = 0; i < count; i++) 'http://big/$i'];
    for (final u in urls) {
      put(u, per);
    }
    for (final u in urls) {
      await store.load(u);
    }
    expect(store.peek(urls.first), isNull,
        reason: '总字节超过 memMaxBytes 后，最久未用的应被淘汰');
    expect(store.peek(urls.last), isNotNull,
        reason: '最近使用的一定还在');
  });
  // 【v1.33.x】AI 换封面存的是 `file://` 本地文件。以前这条路径完全绕开
  // CoverStore：书架格子滚出视口再滚回来时 peek() 永远 miss → 重新读文件
  // （新的 Uint8List 实例）→ imageCache key 变 → 重新解码，表现为「一滑就闪」。
  test('file:// 封面进内存：load / peek / warmFromDisk 都是同一实例', () async {
    final f = File('${dir.path}/ai_cover.img');
    final bytes = Uint8List.fromList(List<int>.filled(96, 9));
    bytes[0] = 0x89;
    bytes[1] = 0x50;
    bytes[2] = 0x4E;
    bytes[3] = 0x47; // PNG 魔数，过 looksLikeImage
    f.writeAsBytesSync(bytes);
    final url = 'file://${f.path}';

    final a = await store.load(url);
    final b = await store.load(url);
    expect(a, isNotNull);
    expect(identical(a, b), isTrue, reason: '同 URL 必须返回同一字节实例');
    expect(identical(store.peek(url), a), isTrue,
        reason: '格子重建时 peek 必须同步命中，否则会重新读文件并重新解码');
    expect(await store.hasDisk(url), isTrue);
    expect(await store.cachedFile(url), isNotNull);

    store.evictAll();
    final warmed = await store.warmFromDisk([url]);
    expect(warmed, 1, reason: '冷启动预热必须包含 file:// 封面');
    expect(identical(store.peek(url), a), isFalse,
        reason: 'evictAll 后是新读的一份字节，但之后必须稳定');
    final again = store.peek(url);
    expect(again, isNotNull);
    expect(identical(store.peek(url), again), isTrue);
  });
}
