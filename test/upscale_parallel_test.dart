// 分带并行 vs 串行：逐字节一致性 + 耗时对比（一次性验证，可留作回归）。
//
// 跑法：flutter test test/upscale_parallel_test.dart
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/manga/upscale.dart';

Uint8List synth(int w, int h, {bool alpha = false, int seed = 7}) {
  final rnd = Random(seed);
  final b = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = (y * w + x) * 4;
      final base = ((x ~/ 8 + y ~/ 8) % 2 == 0) ? 40 : 210;
      b[i] = (base + rnd.nextInt(30)).clamp(0, 255);
      b[i + 1] = (base + rnd.nextInt(30)).clamp(0, 255);
      b[i + 2] = (base + rnd.nextInt(30)).clamp(0, 255);
      b[i + 3] = alpha ? (rnd.nextBool() ? 255 : rnd.nextInt(120)) : 255;
    }
  }
  return b;
}

int firstDiff(Uint8List a, Uint8List b) {
  final n = a.length < b.length ? a.length : b.length;
  for (var i = 0; i < n; i++) {
    if (a[i] != b[i]) return i;
  }
  if (a.length != b.length) return n;
  return -1;
}

void main() {
  test('分带并行与串行逐字节一致（含奇数尺寸/极扁/有 alpha）', () async {
    const cases = [
      (60, 40, 120, 80),
      (37, 53, 111, 159),
      (200, 24, 500, 60),
      (48, 64, 96, 128),
    ];
    var checked = 0;
    for (final (sw, sh, dw, dh) in cases) {
      for (final alpha in [false, true]) {
        for (final k in UpscaleKernel.values) {
          final src = synth(sw, sh, alpha: alpha);
          final serial =
              scaleRgba(src, sw, sh, dw, dh, kernel: k, sharpen: 0.35);
          final par = await scaleRgbaParallel(
            src, sw, sh, dw, dh,
            kernel: k, sharpen: 0.35,
          );
          final d = firstDiff(serial.$1, par.$1);
          expect(d, -1,
              reason: '不一致 alpha=$alpha k=${k.name} '
                  '${sw}x$sh→${dw}x$dh 首个差异字节=$d');
          expect(serial.$2, par.$2, reason: 'hasAlpha 不一致 k=${k.name}');
          checked++;
        }
      }
    }
    // ignore: avoid_print
    print('一致性检查通过：$checked 组配置逐字节相同');
  });

  test('大图走真实 isolate 兜底，与串行逐字节一致且不卡死', () async {
    // 768×1024 = 786k px > 120k 并行阈值，会真正进入多 isolate 纯 Dart 路径。
    // 这里不断言墙钟「并行必须更快」：JIT 冷启动、CPU 配额受限时纯 Dart
    // 分带可能比串行慢；Android 正式版走原生优先，纯 Dart 仅作降级兜底。
    const sw = 384, sh = 512, dw = 768, dh = 1024;
    final src = synth(sw, sh, seed: 3);
    final serial = scaleRgba(src, sw, sh, dw, dh);
    final s1 = Stopwatch()..start();
    final par = await scaleRgbaParallel(src, sw, sh, dw, dh);
    s1.stop();
    expect(firstDiff(serial.$1, par.$1), -1);
    expect(serial.$2, par.$2);
    // ignore: avoid_print
    print('大图 isolate 兜底一致：${dw}x$dh，${s1.elapsedMilliseconds}ms（含 isolate 启动）');
  }, timeout: const Timeout(Duration(seconds: 120)));
}
