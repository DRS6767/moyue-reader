import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/cover_store.dart';
import 'package:moyue_reader/data/net.dart';

/// 磁盘文件名的算法要和 [CoverStore] 内部一致（只看 url）。
String _diskName(String url) =>
    sha1.convert(utf8.encode(url)).toString().substring(0, 32);

/// 造一段「像图」的字节：前 3 字节是 JPEG 魔数，其余填 7。
///
/// 【为什么不再全填 7】`CoverStore` 现在会校验魔数（见 `looksLikeImage`）：
/// 404 页 / 风控 HTML 不许进内存和磁盘。全填 7 的假字节会被当场判非法，
/// 这些用例要测的是缓存行为而不是格式校验，所以给个合法 JPEG 头。
Uint8List _bytes(int n) {
  final b = Uint8List(n);
  if (n >= 3) {
    b[0] = 0xFF;
    b[1] = 0xD8;
    b[2] = 0xFF;
    if (n > 3) b.fillRange(3, n, 7);
  }
  return b;
}

void main() {
  group('封面解码档位', () {
    test('手机书架格子落到 288 档（v1.26 降质量）', () {
      // 105dp × 2.75 ≈ 289px，向上取档；旧版是 320。
      expect(coverDecodeWidth(105, 2.75), 288);
    });

    test('列表行 62dp 落到 192 档', () {
      expect(coverDecodeWidth(62, 2.75), 192);
    });

    test('详情页大封面不超过 288 档', () {
      expect(coverDecodeWidth(1000, 3.0), 288);
    });

    test('极小尺寸给下限 96，不会解成 1px', () {
      expect(coverDecodeWidth(24, 1.0), 96);
    });

    test('档位单调：显示越宽，解码不会反而更小', () {
      for (final dpr in <double>[1.0, 2.0, 2.75, 3.5]) {
        var last = 0;
        for (final w in <double>[20, 62, 80, 105, 140, 200, 300, 500]) {
          final v = coverDecodeWidth(w, dpr);
          expect(v, greaterThanOrEqualTo(last));
          last = v;
        }
      }
      expect(coverDecodeWidth(300, 3.5), 288);
    });
  });

  group('字节缓存', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('cover_store_test_');
      await CoverStore.instance.init(dir);
    });

    tearDown(() async {
      CoverStore.instance.evictAll();
      try {
        if (await dir.exists()) await dir.delete(recursive: true);
      } catch (_) {}
    });

    test('磁盘里有就不走网络：load 直接返回同一份字节', () async {
      const url = 'https://example.com/c1.jpg';
      final b = _bytes(2048);
      await File('${dir.path}/${_diskName(url)}').writeAsBytes(b);

      final got = await CoverStore.instance.load(url, referer: null);
      expect(got, isNotNull);
      expect(got!.length, 2048);
    });

    test('第二次走内存，peek 能同步命中', () async {
      const url = 'https://example.com/c2.jpg';
      final b = _bytes(1024);
      await File('${dir.path}/${_diskName(url)}').writeAsBytes(b);

      await CoverStore.instance.load(url);
      final hit = CoverStore.instance.peek(url);
      expect(hit, isNotNull);
      expect(hit!.length, 1024);
    });

    test('evict 之后内存和磁盘都没了', () async {
      const url = 'https://example.com/c3.jpg';
      final f = File('${dir.path}/${_diskName(url)}');
      await f.writeAsBytes(_bytes(512));
      await CoverStore.instance.load(url);

      CoverStore.instance.evict(<String>[url]);
      expect(CoverStore.instance.peek(url), isNull);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(await f.exists(), isFalse);
    });

    test('磁盘缓存大小能数出来', () async {
      await File('${dir.path}/${_diskName('a')}').writeAsBytes(_bytes(100));
      await File('${dir.path}/${_diskName('b')}').writeAsBytes(_bytes(200));
      expect(await CoverStore.instance.diskSize(), 300);
    });

    test('空 url 不加载也不报错', () async {
      expect(await CoverStore.instance.load('  '), isNull);
      expect(CoverStore.instance.peek(''), isNull);
    });

    test('pin 增量 diff：只留当前书架封面，下架的移出', () async {
      CoverStore.instance.pin(<String>['a', 'b']);
      expect(CoverStore.instance.isPinned('a'), isTrue);
      expect(CoverStore.instance.isPinned('b'), isTrue);
      expect(CoverStore.instance.isPinned('c'), isFalse);

      // 同一批再 pin 一次：集合没变，结果不变（且不报错）
      CoverStore.instance.pin(<String>['a', 'b']);
      expect(CoverStore.instance.isPinned('a'), isTrue);

      // 下架 b：b 不再是钉住的
      CoverStore.instance.pin(<String>['a']);
      expect(CoverStore.instance.isPinned('b'), isFalse);
      expect(CoverStore.instance.isPinned('a'), isTrue);

      // 空串 / 空白被忽略
      CoverStore.instance.pin(<String>['']);
      expect(CoverStore.instance.isPinned(''), isFalse);
    });

    test('hasDisk 反映磁盘上有没有这张封面', () async {
      const url = 'https://example.com/ondisk.jpg';
      expect(await CoverStore.instance.hasDisk(url), isFalse);
      await File('${dir.path}/${_diskName(url)}').writeAsBytes(_bytes(300));
      expect(await CoverStore.instance.hasDisk(url), isTrue);
    });

    test('diskPeek 纯磁盘读：不联网也能拿到字节，并顺手预热内存', () async {
      const url = 'https://example.com/diskpeek.jpg';
      await File('${dir.path}/${_diskName(url)}').writeAsBytes(_bytes(4096));
      // 内存里还没有
      expect(CoverStore.instance.peek(url), isNull);
      final b = await CoverStore.instance.diskPeek(url);
      expect(b, isNotNull);
      expect(b!.length, 4096);
      // 读出来之后进内存 LRU，下一次 peek 同步命中
      expect(CoverStore.instance.peek(url), isNotNull);
    });

    test('diskPeek 内存已命中时不必读盘', () async {
      const url = 'https://example.com/memonly.jpg';
      // 只进内存（不走磁盘）：用一个临时文件 load 之后再删文件
      final f = File('${dir.path}/${_diskName(url)}');
      await f.writeAsBytes(_bytes(256));
      await CoverStore.instance.load(url);
      await f.delete();
      final b = await CoverStore.instance.diskPeek(url);
      expect(b, isNotNull);
      expect(b!.length, 256);
    });
  });

  group('坏字节不污染缓存（404 页 / 风控页）', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('cover_store_poison_');
      CoverStore.instance.evictAll();
      await CoverStore.instance.init(dir);
    });

    tearDown(() async {
      CoverStore.netFetch = (String url, String? referer) =>
          Net.fetchBytes(url, referer: referer);
      CoverStore.instance.evictAll();
      try {
        if (await dir.exists()) await dir.delete(recursive: true);
      } catch (_) {}
    });

    test('looksLikeImage 认得主流容器、认不出 HTML', () {
      expect(looksLikeImage(_bytes(16)), isTrue, reason: 'JPEG');
      expect(
        looksLikeImage(Uint8List.fromList(<int>[
          0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4,
        ])),
        isTrue,
        reason: 'PNG',
      );
      expect(
        looksLikeImage(Uint8List.fromList(<int>[
          0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, 0x57, 0x45, 0x42, 0x50,
        ])),
        isTrue,
        reason: 'WebP',
      );
      expect(
        looksLikeImage(Uint8List.fromList('<html>404</html>'.codeUnits)),
        isFalse,
        reason: 'HTML 不是图',
      );
      expect(looksLikeImage(Uint8List.fromList(<int>[1, 2, 3])), isFalse,
          reason: '太短');
    });

    test('网络取回 HTML 页 → 不返回、不进内存、不落盘', () async {
      const url = 'https://example.com/poison.jpg';
      CoverStore.netFetch = (_, _) async =>
          Uint8List.fromList('<html><body>404 Not Found</body></html>'.codeUnits);

      final got = await CoverStore.instance.load(url);
      expect(got, isNull, reason: 'HTML 不该被当成封面交出去');
      expect(CoverStore.instance.peek(url), isNull, reason: '不该进内存');
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(
        await File('${dir.path}/${_diskName(url)}').exists(),
        isFalse,
        reason: '坏字节绝不能落盘 —— 落盘又被 pin 住 = 这本书永久没封面',
      );
    });

    test('网络取回 HTML 后重试，拿到真图就能正常缓存', () async {
      const url = 'https://example.com/flaky.jpg';
      // 第一次给风控页，第二次给真图：模拟「重试就好了」。
      var call = 0;
      CoverStore.netFetch = (_, _) async {
        call++;
        return call == 1
            ? Uint8List.fromList('<html>验证</html>'.codeUnits)
            : _bytes(2048);
      };

      expect(await CoverStore.instance.load(url), isNull, reason: '第一次是坏的');
      final ok = await CoverStore.instance.load(url);
      expect(ok, isNotNull, reason: '坏字节没被缓存挡路，第二次能拿到真图');
      expect(ok!.length, 2048);
      expect(CoverStore.instance.peek(url), isNotNull);
    });

    test('磁盘上残留的坏字节（旧版本存的）读取时自愈：返回 null 并删文件', () async {
      const url = 'https://example.com/legacy_poison.jpg';
      final f = File('${dir.path}/${_diskName(url)}');
      // 旧版本没有入口校验，这种 HTML 被当成封面存了下来
      await f.writeAsBytes(Uint8List.fromList('<html>403</html>'.codeUnits));

      final got = await CoverStore.instance.diskPeek(url);
      expect(got, isNull, reason: '坏文件不该交出去');
      expect(CoverStore.instance.peek(url), isNull);
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(await f.exists(), isFalse, reason: '坏文件应被顺手清掉');
    });
  });
}
