import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/manga/upscale.dart';

/// 2×2 同色块占比。最近邻放大后**每一格都是 2×2 纯同色** → 100%。
/// 插值放大（任何非最近邻核）在边缘处必然打破这一点 → 显著低于 100%。
/// 这是「不是拿最近邻糊弄」最硬的一条判据，比 PSNR 稳：PSNR 对
/// 「2× 放大再 2× 缩回」这种往返恰好恒等，测不出差别。
/// 去重后的颜色数（RGB 三通道打包成 int）。
int _distinctColors(Uint8List rgba, int w, int h) {
  final set = <int>{};
  for (var i = 0; i < w * h * 4; i += 4) {
    set.add((rgba[i] << 16) | (rgba[i + 1] << 8) | rgba[i + 2]);
  }
  return set.length;
}

double _blockRatio(Uint8List rgba, int w, int h) {
  var same = 0, total = 0;
  for (var y = 0; y + 1 < h; y += 2) {
    for (var x = 0; x + 1 < w; x += 2) {
      final p = (y * w + x) * 4, q = (y * w + x + 1) * 4;
      final r = ((y + 1) * w + x) * 4, s = ((y + 1) * w + x + 1) * 4;
      total++;
      var eq = true;
      for (var c = 0; c < 3; c++) {
        if (!(rgba[p + c] == rgba[q + c] &&
            rgba[p + c] == rgba[r + c] &&
            rgba[p + c] == rgba[s + c])) {
          eq = false;
          break;
        }
      }
      if (eq) same++;
    }
  }
  return total == 0 ? 0 : same / total;
}

void main() {
  late Uint8List lineart; // 360×500 真线条素材（细排线 / 网点 / 小字）
  late Uint8List flat; // 360×500 纯色占位图（cbz 里那种）

  setUpAll(() {
    lineart = File('test/fixtures/manga_lineart.png').readAsBytesSync();
    flat = File('test/fixtures/manga_sample.png').readAsBytesSync();
  });

  test('尺寸 = 输入 × scale，输出是合法 PNG 且能被引擎解回', () async {
    final r = await upscaleImageReport(lineart, scale: 2);
    expect(r, isNotNull);
    final rep = r!;
    print('[case1] $rep');
    expect(rep.width, 360 * 2);
    expect(rep.height, 500 * 2);
    // PNG 魔数
    expect(rep.png.sublist(0, 8),
        [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
    // 引擎真能解回来，且尺寸对
    final back = await decodeToRgba(rep.png);
    expect(back, isNotNull);
    expect(back!.$2, 720);
    expect(back.$3, 1000);
  });

  test('判据二：插值核会造出过渡色，最近邻不会（颜色数）', () async {
    // 【为什么不用 PSNR】试过三轮都不可靠：
    //   1) 「放大再缩回」对 2× 整数倍是恒等变换，最近邻白拿 99dB；
    //   2) 「降采样再放大，与高清真值比」→ 最近邻反而最高（24.87 vs
    //      lanczos 24.62），因为 PSNR 只惩罚**模糊**，不惩罚**块状**，
    //      而线条图的块状恰恰是最近邻最大的问题；
    //   3) PSNR 天生不适合量线条 / 二值化主导的画面。
    //
    // 真正区分「插值」和「复制」的判据是**颜色数**：原图每个像素只有
    // 自己的颜色，最近邻放大后颜色集合**一模一样**（一个不多）；插值核
    // 在两个不同颜色的像素之间必然造出新颜色，颜色数一定显著增加。
    // 这条判据不靠观感、不靠指标调参，二值都能判。
    final (src, sw, sh) = (await decodeToRgba(lineart))!;
    final srcColors = _distinctColors(src, sw, sh);
    print('原图颜色数：$srcColors');

    final counts = <UpscaleKernel, int>{};
    for (final k in [
      UpscaleKernel.nearest,
      UpscaleKernel.bilinear,
      UpscaleKernel.catmullRom,
      UpscaleKernel.lanczos3,
    ]) {
      final o = scaleRgbaUint8(src, sw, sh, sw * 2, sh * 2,
          kernel: k, sharpen: 0);
      counts[k] = _distinctColors(o, sw * 2, sh * 2);
      print('${k.name.padRight(11)} 放大后颜色数=${counts[k]}  '
          '块状率=${(_blockRatio(o, sw * 2, sh * 2) * 100).toStringAsFixed(2)}%');
    }

    expect(counts[UpscaleKernel.nearest], srcColors,
        reason: '最近邻是纯复制，颜色数必须和原图一模一样');
    expect(counts[UpscaleKernel.bilinear]!, greaterThan(srcColors),
        reason: '双线性必须造出过渡色');
    expect(counts[UpscaleKernel.lanczos3]!,
        greaterThan(counts[UpscaleKernel.bilinear]!),
        reason: '6 taps 的 Lanczos 比 4 taps 双线性能造出更多过渡色');
    expect(counts[UpscaleKernel.catmullRom]!, greaterThan(srcColors));
  });

  test('判据三：2×2 同色块占比 —— 最近邻 100%，插值必须打破', () async {
    final (src, sw, sh) = (await decodeToRgba(lineart))!;
    final near = scaleRgbaUint8(src, sw, sh, sw * 2, sh * 2,
        kernel: UpscaleKernel.nearest, sharpen: 0);
    final lanc = scaleRgbaUint8(src, sw, sh, sw * 2, sh * 2,
        kernel: UpscaleKernel.lanczos3, sharpen: kDefaultSharpenAmount);
    final rNear = _blockRatio(near, sw * 2, sh * 2);
    final rLanc = _blockRatio(lanc, sw * 2, sh * 2);
    print('2×2 同色块占比：nearest=${(rNear * 100).toStringAsFixed(2)}%  '
        'lanczos3=${(rLanc * 100).toStringAsFixed(2)}%');
    expect(rNear, greaterThan(0.99));
    expect(rLanc, lessThan(0.80));
  });

  test('耗时实测：两档核 × 三种原图尺寸（各跑 3 次取中位）', () async {
    final big = File('test/fixtures/manga_lineart_1080.png').readAsBytesSync();
    final midPng = (await upscaleImageReport(lineart, scale: 2))!.png;
    for (final (label, b) in [
      ('360x500   小图', lineart),
      ('720x1000  中图', midPng),
      ('1080x1500 条漫', big),
    ]) {
      for (final k in [UpscaleKernel.catmullRom, UpscaleKernel.lanczos3]) {
        final ms = <int>[];
        UpscaleReport? last;
        for (var i = 0; i < 3; i++) {
          last = await upscaleImageReport(b, scale: 2, kernel: k);
          ms.add(last!.elapsed.inMilliseconds);
        }
        ms.sort();
        print('[bench] $label ${k.name.padRight(11)} '
            '${last!.width}x${last.height} median=${ms[1]}ms '
            '(${ms.join("/")}) ${last.png.lengthInBytes}B');
      }
    }
  });

  test('upscaleToWidth：原图够宽返回 null；不够则只放大到刚好铺满', () async {
    expect(await upscaleToWidth(lineart, 300), isNull);
    final r = await upscaleToWidth(lineart, 720, maxScale: 2);
    expect(r, isNotNull);
    expect(r!.width, 720); // 正好 2×
    expect(r.height, 1000);

    // 屏宽 935、原图 720 → 只放大 1.30×，不是硬 2×
    final mid = (await upscaleImageReport(lineart, scale: 2))!.png; // 720×1000
    final r2 = await upscaleToWidth(mid, 935);
    expect(r2, isNotNull);
    expect(r2!.width, 935);
    expect(r2.height, (1000 * 935 / 720).round());
    print('1.30x 放大：${r2.width}x${r2.height} '
        '${r2.elapsed.inMilliseconds}ms');
    // 超过 maxScale 时夹住，绝不放到 3× 去
    final r3 = await upscaleToWidth(lineart, 2000, maxScale: 2);
    expect(r3!.width, 720);
  });

  test('坏字节不炸：返回原始字节', () async {
    final junk = Uint8List.fromList([1, 2, 3, 4, 5]);
    final out = await upscaleImage(junk);
    expect(out, junk);
    expect(await upscaleImageReport(junk), isNull);
  });

  test('纯色图：放大后仍然纯色（不引进噪声）', () async {
    final (src, sw, sh) = (await decodeToRgba(flat))!;
    final out = scaleRgbaUint8(src, sw, sh, sw * 2, sh * 2,
        kernel: UpscaleKernel.lanczos3, sharpen: 0.35);
    final (r0, g0, b0) = (out[0], out[1], out[2]);
    var dev = 0;
    for (var i = 0; i < out.length; i += 4) {
      if ((out[i] - r0).abs() > 1 ||
          (out[i + 1] - g0).abs() > 1 ||
          (out[i + 2] - b0).abs() > 1) {
        dev++;
      }
    }
    print('纯色图放大：偏离基准色的像素 $dev / ${out.length ~/ 4}');
    expect(dev, 0);
  });
}
