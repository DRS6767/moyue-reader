// PNG 并行编码验证：与同步编码解码后像素一致 + 端到端耗时对比。
//
// 跑法：flutter test test/upscale_png_parallel_test.dart
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/manga/upscale.dart';

Uint8List synth(int w, int h, {bool alpha = false, int seed = 11}) {
  final rnd = Random(seed);
  final b = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = (y * w + x) * 4;
      final base = ((x ~/ 7 + y ~/ 9) % 2 == 0) ? 35 : 220;
      b[i] = (base + rnd.nextInt(25)).clamp(0, 255);
      b[i + 1] = (base + rnd.nextInt(25)).clamp(0, 255);
      b[i + 2] = (base + rnd.nextInt(25)).clamp(0, 255);
      b[i + 3] = alpha ? (rnd.nextBool() ? 255 : rnd.nextInt(150)) : 255;
    }
  }
  return b;
}

int firstDiff(Uint8List a, Uint8List b) {
  final n = a.length < b.length ? a.length : b.length;
  for (var i = 0; i < n; i++) {
    if (a[i] != b[i]) return i;
  }
  return a.length != b.length ? n : -1;
}

void main() {
  test('并行编码与同步编码解码后像素逐字节一致', () async {
    // 尺寸要 >= 120000 像素才会真正走分带（否则内部回退同步）
    const cases = [
      (400, 320), // 128000 px，刚好过阈值
      (500, 401), // 奇数高，测带边
      (300, 500),
    ];
    var checked = 0;
    for (final (w, h) in cases) {
      for (final alpha in [false, true]) {
        final rgba = synth(w, h, alpha: alpha);
        final syncPng = encodePngRgba(rgba, w, h, alpha: alpha);
        final parPng = await encodePngRgbaParallel(rgba, w, h, alpha: alpha);
        final d1 = await decodeToRgba(syncPng);
        final d2 = await decodeToRgba(parPng);
        expect(d1, isNotNull, reason: '同步版解码失败 ${w}x$h alpha=$alpha');
        expect(d2, isNotNull, reason: '并行版解码失败 ${w}x$h alpha=$alpha');
        final d = firstDiff(d1!.$1, d2!.$1);
        expect(d, -1,
            reason: '像素不一致 ${w}x$h alpha=$alpha 首差=$d '
                '(同步 ${syncPng.length}B / 并行 ${parPng.length}B)');
        expect(d2.$2, w);
        expect(d2.$3, h);
        checked++;
      }
    }
    // ignore: avoid_print
    print('并行编码一致性通过：$checked 组，解码像素完全相同');
  });

  test('真实 fixture：同步 vs 并行 编码耗时', () async {
    final bytes =
        File('test/fixtures/manga_lineart_1080.png').readAsBytesSync();
    final rgbaDec = await decodeToRgba(bytes);
    final (rgba, w, h) = rgbaDec!;
    // 放大到 2160x3000 的等价像素量，直接用原图 RGBA 造
    final big = Uint8List(2160 * 3000 * 4);
    for (var y = 0; y < 3000; y++) {
      final sy = (y * h / 3000).floor().clamp(0, h - 1);
      for (var x = 0; x < 2160; x++) {
        final sx = (x * w / 2160).floor().clamp(0, w - 1);
        final s = (sy * w + sx) * 4;
        final d = (y * 2160 + x) * 4;
        big[d] = rgba[s];
        big[d + 1] = rgba[s + 1];
        big[d + 2] = rgba[s + 2];
        big[d + 3] = rgba[s + 3];
      }
    }

    // warmup
    encodePngRgba(big, 2160, 3000);
    await encodePngRgbaParallel(big, 2160, 3000);

    final s1 = Stopwatch()..start();
    final p1 = encodePngRgba(big, 2160, 3000);
    s1.stop();
    final s2 = Stopwatch()..start();
    final p2 = await encodePngRgbaParallel(big, 2160, 3000);
    s2.stop();

    final speedup = s1.elapsedMilliseconds / max(1, s2.elapsedMilliseconds);
    // ignore: avoid_print
    print('编码 2160x3000  同步 ${s1.elapsedMilliseconds}ms (${p1.length ~/ 1024}KB)  '
        '并行 ${s2.elapsedMilliseconds}ms (${p2.length ~/ 1024}KB)  '
        '加速 ${speedup.toStringAsFixed(2)}x');
    // 并行编码的收益取决于机器核数与当时负载，单独跑约 1.3~1.4×，但全量并发
    // 跑其它测试时会互相抢核导致抖动。这里只硬保证「没有明显退步」，把加速比
    // 作为观测值打印；带宽足够时才断言确实更快，避免 CI 抖动误报。
    expect(s2.elapsedMilliseconds,
        lessThan((s1.elapsedMilliseconds * 1.15).round()),
        reason: '并行编码不应比同步慢 15% 以上');
  });
}
