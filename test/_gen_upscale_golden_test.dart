import 'dart:convert';
import 'dart:io';
import 'dart:math' show Random;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/manga/upscale.dart';

/// 生成超分卷积 golden：调 Dart `scaleRgba`（串行、无 isolate），
/// 供 wasm 版 Rust 实现做像素级比对（容许 maxAbsDiff<=1，因 Lanczos 的
/// sin 在不同 libm 上有 ULP 级差异，round 后极个别像素可能差 1）。
void main() {
  test('gen upscale golden', () {
    final rnd = Random(20251201);
    Uint8List rgba(int w, int h, {bool alpha = false}) {
      final b = Uint8List(w * h * 4);
      for (var i = 0; i < w * h; i++) {
        b[i * 4] = rnd.nextInt(256);
        b[i * 4 + 1] = rnd.nextInt(256);
        b[i * 4 + 2] = rnd.nextInt(256);
        b[i * 4 + 3] = alpha ? (i % 7 == 0 ? 0 : (80 + rnd.nextInt(176))) : 255;
      }
      return b;
    }

    // 尺寸组合（涵盖放大、非整数倍、接近 1 倍、超小图）
    final cases = <(int, int, int, int)>[
      (37, 23, 74, 46),      // 小图 2x
      (64, 48, 100, 75),     // 非整数倍放大
      (50, 40, 61, 49),      // ~1.2x
      (120, 90, 180, 135),   // 1.5x
      (23, 17, 46, 34),      // 小图 alpha
      (100, 80, 150, 120),   // 1.5x alpha
      (16, 16, 32, 32),      // 最近邻典型
      (30, 20, 60, 40),      // 双线性
    ];
    final kernels = <UpscaleKernel>[
      UpscaleKernel.nearest,
      UpscaleKernel.bilinear,
      UpscaleKernel.catmullRom,
      UpscaleKernel.lanczos3,
    ];
    final sharpens = <double>[0.0, 0.35];
    final kernelIds = <String, int>{
      'nearest': 0, 'bilinear': 1, 'catmullRom': 2, 'lanczos3': 3,
    };

    final vectors = <Map<String, dynamic>>[];
    for (final (sw, sh, dw, dh) in cases) {
      final hasAlpha = sw == 23 || sw == 100;
      final src = rgba(sw, sh, alpha: hasAlpha);
      for (final k in kernels) {
        for (final sharp in sharpens) {
          final (out, alphaOut) = scaleRgba(
            src, sw, sh, dw, dh,
            kernel: k, sharpen: sharp,
          );
          vectors.add(<String, dynamic>{
            'sw': sw, 'sh': sh, 'dw': dw, 'dh': dh,
            'kernel': kernelIds[k.name]!,
            'sharpen': sharp,
            'src': src,
            'out': out,
            'hasAlpha': alphaOut,
          });
        }
      }
    }

    final f = File('tool/hanmap_rs/golden/upscale_golden.json');
    f.writeAsStringSync(jsonEncode(vectors));
    print('wrote ${vectors.length} vectors → ${f.path} '
        '(${(f.lengthSync() / 1024 / 1024).toStringAsFixed(1)}MB)');
  }, timeout: const Timeout(Duration(minutes: 5)));
}
