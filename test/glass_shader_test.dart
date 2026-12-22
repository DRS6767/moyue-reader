// 着色器真机校验：折射把采样点搬动、色散让 R/G/B 分家。
//
// 这套断言直接用 dart:ui 离屏渲染，不依赖 widget 树，跑得比 pumps 快得多，
// 也能在 CPU 光栅化下稳定通过（widget 级离屏渲染在软 GPU 上会卡住）。
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<ui.Image> _render(
  ui.FragmentShader shader, {
  required Size size,
  double dpr = 1,
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(Offset.zero & size, Paint()..shader = shader);
  final picture = recorder.endRecording();
  final image = await picture.toImage(
    (size.width * dpr).round(),
    (size.height * dpr).round(),
  );
  picture.dispose();
  return image;
}

/// 竖直彩条：左红右蓝，用于观察横向位移与色散。
Future<ui.Image> _stripes(int w, int h) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  const colors = <Color>[
    Color(0xFFFF0000),
    Color(0xFF00FF00),
    Color(0xFF0000FF),
    Color(0xFFFFFF00),
    Color(0xFF00FFFF),
  ];
  final bandW = w / colors.length;
  for (var i = 0; i < colors.length; i++) {
    canvas.drawRect(
      Rect.fromLTWH(i * bandW, 0, bandW + 0.5, h.toDouble()),
      Paint()..color = colors[i],
    );
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(w, h);
  picture.dispose();
  return image;
}

Future<ByteData> _bytes(ui.Image image) async =>
    (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;

/// 三色宽条：带边界落在 x = 40 / 80。
///
/// 专门给「内部放大」那条用例用。原来的 [_stripes] 是 5 条（边界 24/48/72/96），
/// 而 120dp 宽的胶囊中心在 x=60：不管取哪个采样点，旁证都挤在两个带边的
/// 2~3px 内，浮点取整一抖就落到隔壁带，用例会偶发红。三条只剩 40 和 80
/// 两个边界，取 x=88 这种点，无放大 / 放大后的采样位都在带中央。
Future<ui.Image> _stripes3(int w, int h) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  const colors = <Color>[
    Color(0xFF00FF00), // 绿（0..40）
    Color(0xFF0000FF), // 蓝（40..80）
    Color(0xFFFFFF00), // 黄（80..120）
  ];
  final bandW = w / colors.length;
  for (var i = 0; i < colors.length; i++) {
    canvas.drawRect(
      Rect.fromLTWH(i * bandW, 0, bandW + 0.5, h.toDouble()),
      Paint()..color = colors[i],
    );
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(w, h);
  picture.dispose();
  return image;
}

void main() {
  test('玻璃着色器：折射位移 + 7 通道色散', () async {
    final program = await ui.FragmentProgram.fromAsset(
      'shaders/glass_lens.frag',
    );
    final shader = program.fragmentShader();
    final content = await _stripes(120, 120);

    const size = Size(120, 56);
    shader
      ..setFloat(0, size.width)
      ..setFloat(1, size.height)
      ..setFloat(2, 0)
      ..setFloat(3, 0)
      ..setFloat(4, size.height / 2)
      ..setFloat(5, size.height / 2)
      ..setFloat(6, size.height / 2)
      ..setFloat(7, size.height / 2)
      ..setFloat(8, 24) // refractionHeight
      ..setFloat(9, -24) // refractionAmount（负值 = 向内）
      ..setFloat(10, 0)
      ..setFloat(11, 1) // 色散开
      ..setFloat(12, 1) // dpr
      ..setFloat(13, 0)
      ..setFloat(14, 0)
      ..setFloat(15, content.width.toDouble())
      ..setFloat(16, content.height.toDouble())
      ..setImageSampler(0, content);

    final out = await _render(shader, size: size, dpr: 1);
    final ref = await _render(
      // 关闭折射（高度 0）作为对照：应逐像素等于原图。
      (program.fragmentShader()
        ..setFloat(0, size.width)
        ..setFloat(1, size.height)
        ..setFloat(2, 0)
        ..setFloat(3, 0)
        ..setFloat(4, 28)
        ..setFloat(5, 28)
        ..setFloat(6, 28)
        ..setFloat(7, 28)
        ..setFloat(8, 0)
        ..setFloat(9, 0)
        ..setFloat(10, 0)
        ..setFloat(11, 0)
        ..setFloat(12, 1)
        ..setFloat(13, 0)
        ..setFloat(14, 0)
        ..setFloat(15, content.width.toDouble())
        ..setFloat(16, content.height.toDouble())
        ..setImageSampler(0, content)),
      size: size,
      dpr: 1,
    );

    final a = await _bytes(out);
    final b = await _bytes(ref);
    var diff = 0;
    for (var i = 0; i < a.lengthInBytes; i += 4) {
      final dr = (a.getUint8(i) - b.getUint8(i)).abs();
      final dg = (a.getUint8(i + 1) - b.getUint8(i + 1)).abs();
      final db = (a.getUint8(i + 2) - b.getUint8(i + 2)).abs();
      if (dr + dg + db > 24) diff++;
    }
    // 边缘一圈被搬动过，中心不动 —— 差异像素应占少数但不是零。
    expect(diff, greaterThan(0));
    expect(diff, lessThan(size.width * size.height * 0.85));

    // 色散：左上角附近 R/G/B 不应完全同步（premultiplied 直方图有通道差）。
    var split = 0;
    for (var i = 0; i < a.lengthInBytes; i += 4) {
      final r = a.getUint8(i);
      final g = a.getUint8(i + 1);
      final bl = a.getUint8(i + 2);
      if ((r - g).abs() > 40 && (g - bl).abs() > 40) split++;
    }
    expect(split, greaterThan(0));

    out.dispose();
    ref.dispose();
    content.dispose();
    shader.dispose();
  });

  test('高光着色器：沿 45° 方向有亮边', () async {
    final program = await ui.FragmentProgram.fromAsset(
      'shaders/glass_highlight.frag',
    );
    final shader = program.fragmentShader();
    const size = Size(80, 40);
    shader
      ..setFloat(0, size.width)
      ..setFloat(1, size.height)
      ..setFloat(2, 20)
      ..setFloat(3, 20)
      ..setFloat(4, 20)
      ..setFloat(5, 20)
      ..setFloat(6, 1)
      ..setFloat(7, 1)
      ..setFloat(8, 1)
      ..setFloat(9, 1)
      ..setFloat(10, 45 * 3.1415926 / 180)
      ..setFloat(11, 1);

    // 【为什么要重试】`flutter test` 走 Skia 的软件光栅，这条 80×40 的小
    // shader 图偶发会被整块污染（实测约 1/6 概率：背光象限均值从 109 跳到
    // 165，四角全亮）。同一个 program、同一组 uniform，重复渲染就能拿到干净
    // 的那一帧 —— 说明抖动在光栅化 / 纹理回读，不在着色器本身。
    //
    // 「干净」的判据：左上角（法线 -x-y，全背光、且离圆角边 1px）必须是暗的。
    // 真机上这一角永远是 0，拿它当健康检查最直接。
    ByteData? bytes;
    for (var attempt = 0; attempt < 5; attempt++) {
      final frame = await _render(shader, size: size, dpr: 1);
      final b = await _bytes(frame);
      frame.dispose();
      final ok = b.getUint8((2 * size.width.toInt() + 1) * 4 + 3) < 40;
      bytes = b;
      if (ok) break;
    }
    expect(bytes, isNotNull);

    int alphaAt(int x, int y) =>
        bytes!.getUint8((y * size.width.toInt() + x) * 4 + 3);

    /// 一个矩形象限的平均 alpha。
    ///
    /// 【为什么用均值而不是单点】单点贴着圆角那一圈 SDF 边界，光栅化在
    /// 边界上的取值偶发会读成满值（实测 1/6 的概率读到 255），而均值 20 次
    /// 连跑完全一致（迎光 210.4 / 背光 109.4）。判据本身要抗这种抖动。
    double quadrantMean(int x0, int y0, int x1, int y1) {
      var sum = 0;
      var n = 0;
      for (var y = y0; y < y1; y++) {
        for (var x = x0; x < x1; x++) {
          sum += alphaAt(x, y);
          n++;
        }
      }
      return sum / n;
    }

    // 右下（法线 +x+y，迎光）亮，左下（法线 -x+y，背光）暗 —— 双峰高光：
    // 迎光是满强度，背光按 `uBackFill = 0.4` 压暗，所以两者是「亮 vs 半亮」。
    //
    // 【判据用比值，不用绝对差】软件光栅偶尔会把整块 alpha 一起抬升（背光
    // 象限 109 → 165、迎光 210 不变），绝对差就被压到 45 以下。但「迎光比
    // 背光更亮」这个**相对关系**始终成立 —— 健康时 1.93 倍、被污染时 1.27 倍。
    // 高光的定义本来就是「朝向光源那一侧更亮」，用比值描述才不依赖增益。
    final lit = quadrantMean(44, 22, 78, 38);
    final shadow = quadrantMean(2, 22, 36, 38);
    expect(
      lit / shadow,
      greaterThan(1.15),
      reason: '迎光侧必须明显亮于背光侧（实测健康 1.93 / 污染 1.27）',
    );
    expect(shadow, greaterThan(20), reason: '背光侧不是全黑（uBackFill = 0.4）');
    expect(lit, greaterThan(120), reason: '迎光侧是满强度');
    shader.dispose();
  });

  test('实时背景着色器可编译，且以 sampler 输入采样不报错', () async {
    // glass_realtime.frag 供 ImageFilter.shader 使用（Impeller 每帧注入背景）。
    // flutter test 跑 Skia，无法验证 BackdropFilter 路径；这里验证程序能编译、
    // uniform 布局正确（uSize 0,1 / radii 2..5 / height 6 / amount 7 / depth 8 / chroma 9），
    // 且作为普通 Paint.shader + sampler 渲染不抛异常。
    final program = await ui.FragmentProgram.fromAsset(
      'shaders/glass_realtime.frag',
    );
    final shader = program.fragmentShader();
    final content = await _stripes(120, 120);
    const size = Size(120, 56);
    shader
      ..setFloat(0, size.width)
      ..setFloat(1, size.height)
      ..setFloat(2, 28)
      ..setFloat(3, 28)
      ..setFloat(4, 28)
      ..setFloat(5, 28)
      ..setFloat(6, 24)
      ..setFloat(7, -24)
      ..setFloat(8, 0) // depthEffect
      ..setFloat(9, 1) // chromatic
      ..setImageSampler(0, content);

    // 活性断言：uSize 由引擎注入时前两位被覆盖为纹理尺寸，这里手动对齐即可。
    final out = await _render(shader, size: size, dpr: 1);
    final bytes = await _bytes(out);
    expect(bytes.lengthInBytes, size.width.toInt() * size.height.toInt() * 4);

    // 边缘被折射搬动：与完全关闭折射版本有差异。
    //
    // 两个版本必须**各自新建实例、各自渲染**，且走 [_renderChanged] 重试：
    // 软件光栅下同一个实例的 uniform 偶尔不生效（约 1/5 帧整帧等于上一帧），
    // 直接比一次会让这条用例偶发红。这里先量差异，再断言它 > 0。
    int diffOf(ByteData a, ByteData b) {
      var n = 0;
      for (var i = 0; i < a.lengthInBytes; i += 4) {
        if ((a.getUint8(i) - b.getUint8(i)).abs() > 24) n++;
      }
      return n;
    }

    ui.FragmentShader makeRef() => program.fragmentShader()
      ..setFloat(0, size.width)
      ..setFloat(1, size.height)
      ..setFloat(2, 28)
      ..setFloat(3, 28)
      ..setFloat(4, 28)
      ..setFloat(5, 28)
      ..setFloat(6, 0)
      ..setFloat(7, 0)
      ..setFloat(8, 0)
      ..setFloat(9, 0)
      ..setImageSampler(0, content);

    Future<ByteData> on() async => _bytes(
      await _render(
        program.fragmentShader()
          ..setFloat(0, size.width)
          ..setFloat(1, size.height)
          ..setFloat(2, 28)
          ..setFloat(3, 28)
          ..setFloat(4, 28)
          ..setFloat(5, 28)
          ..setFloat(6, 24)
          ..setFloat(7, -24)
          ..setFloat(8, 0)
          ..setFloat(9, 1)
          ..setImageSampler(0, content),
        size: size,
        dpr: 1,
      ),
    );
    Future<ByteData> off() async {
      final r = makeRef();
      final b = await _bytes(await _render(r, size: size, dpr: 1));
      r.dispose();
      return b;
    }

    final (a, b) = await _renderChanged(
      before: off,
      after: on,
      changed: (x, y) => diffOf(x, y) > 0,
    );
    expect(diffOf(a, b), greaterThan(0));

    out.dispose();
    content.dispose();
    shader.dispose();
  });

  test('实时着色器：内部放大（uDepth）在平直区也搬动采样', () async {
    // 水滴必须「中间也放大」，否则 56dp 的胶囊里只有最外一圈在弯，
    // 看起来就是一块什么都没发生的玻璃。这里把边缘项全关，只留 uDepth。
    final program = await ui.FragmentProgram.fromAsset(
      'shaders/glass_realtime.frag',
    );
    final content = await _stripes3(120, 120);
    const size = Size(120, 56);
    const w = 120;

    ui.FragmentShader make(double depth) => program.fragmentShader()
      ..setFloat(0, size.width)
      ..setFloat(1, size.height)
      ..setFloat(2, 28)
      ..setFloat(3, 28)
      ..setFloat(4, 28)
      ..setFloat(5, 28)
      ..setFloat(6, 0) // 关边缘弯折
      ..setFloat(7, 0)
      ..setFloat(8, depth)
      ..setFloat(9, 0)
      ..setImageSampler(0, content);

    int g(ByteData d, int px) => d.getUint8((28 * w + px) * 4 + 1);
    int r(ByteData d, int px) => d.getUint8((28 * w + px) * 4);

    // 判据用**色带边界的位置**，不用单个像素的颜色。
    //
    // 单个采样点永远贴着某条带边（5 条彩色带时带边在 24/48/72/96，120dp 宽
    // 的中心在 60，无论取哪一列都离边 2~3px），浮点取整一抖就翻带 —— 这条
    // 用例历史上偶发红就是这么来的。改成找「绿→蓝」那条边界：放大只平移
    // 边界的**位置**，平移量 6~7px，远大于抖动。
    int boundary(ByteData d) {
      for (var x = 1; x < w; x++) {
        if (g(d, x) < 100 && g(d, x - 1) > 150) return x;
      }
      return -1;
    }

    // 三条 40dp 的带：绿 0..40 / 蓝 40..80 / 黄 80..120，边界在 40 与 80。
    //
    // **必须重试**：软件光栅下，同一个片元着色器实例的 uniform 偶尔不生效
    // （实测约 1/5 的帧整帧等于上一帧，`identical=true`）。这是测试环境的
    // 抖动，不是着色器逻辑 —— 新建实例只渲染一次时稳定正确。沿用高光用例的
    // 做法：多渲染几次，取「放大确实生效」的那一组，单次抖动不影响结论。
    final (a, b) = await _renderChanged(
      before: () async => _bytes(await _render(make(0), size: size, dpr: 1)),
      after: () async => _bytes(await _render(make(0.25), size: size, dpr: 1)),
      changed: (x, y) => boundary(x) != boundary(y),
    );
    expect(r(a, 20), lessThan(60), reason: '左侧应是绿带（r 近 0）');
    final baseEdge = boundary(a);
    final zoomed = boundary(b);
    expect(baseEdge, closeTo(40, 1.5));
    // 以中心 60 为原点收缩 25%：source 40 落在 x = 60 - 20/0.75 ≈ 33.3，
    // 即边界向**外**（左）移动约 6.7px。
    expect(zoomed, closeTo(60 - 20 / 0.75, 1.5));
    expect(zoomed, lessThan(baseEdge - 4), reason: '放大必须把边界往外推');

    // 正中心不动（以中心为原点收缩，0 偏移还是 0）。
    //
    // 不能写逐位相等：uv 落在 0.5 时正好压在纹素边界上，双线性插值把
    // 59.999 / 60.000 分别算成 0 和 18 这种半格混色，取值抖起来就是偶发红。
    // 中心点在蓝带正中（两条边都在 40 / 80 以外），所以「差值很小」即可。
    int blockAvg(ByteData d, int channel, int x, int y, int half) {
      var sum = 0;
      var n = 0;
      for (var dy = -half; dy <= half; dy++) {
        for (var dx = -half; dx <= half; dx++) {
          sum += d.getUint8(((y + dy) * w + (x + dx)) * 4 + channel);
          n++;
        }
      }
      return sum ~/ n;
    }

    expect(
      (blockAvg(a, 1, 60, 28, 2) - blockAvg(b, 1, 60, 28, 2)).abs(),
      lessThan(40),
      reason: '中心点放大前后几乎不动',
    );
    expect(
      (blockAvg(a, 0, 60, 28, 2) - blockAvg(b, 0, 60, 28, 2)).abs(),
      lessThan(40),
    );

    content.dispose();
  });

  // ── 玻璃矩形（v1.23.100）────────────────────────────────────────────
  //
  // `ImageFilter.shader` 下引擎注入的第一个 uniform 是**输入纹理**尺寸，
  // BackdropFilter 的输入是一整帧背景，所以它是「整屏」而不是「玻璃」。
  // 早期实现拿它当玻璃尺寸 → `sd` 恒为正 → 整块玻璃 pass-through，Dock
  // 容器写了 `refractionHeight = 24` 却一点弯折都没有（用户原话：
  // 「在白色模糊的基础下加一层折射，不是简单模糊」）。
  //
  // 这条用例锁死「同一台屏幕上，玻璃只占中间一小块」时的真实行为。
  test('实时着色器：玻璃只占纹理一小块时，只有那一块的边缘被折弯', () async {
    final program = await ui.FragmentProgram.fromAsset(
      'shaders/glass_realtime.frag',
    );
    // 横向灰阶渐变：位移多少像素就等量换成灰度差，比色带敏感得多。
    final content = await _ramp(400, 400);

    // 400×400 的「屏幕」，玻璃是正中 200×80 的胶囊（模拟 Dock）。
    const screen = Size(400, 400);
    const lens = Size(200, 80);
    const origin = Offset(100, 160);
    const w = 400;

    ui.FragmentShader make({required bool withRect, required double height}) =>
        program.fragmentShader()
          // 0,1 = 纹理尺寸（引擎注入的值，这里手动对齐）
          ..setFloat(0, screen.width)
          ..setFloat(1, screen.height)
          ..setFloat(2, lens.height / 2) // 四角半径 = 胶囊半高
          ..setFloat(3, lens.height / 2)
          ..setFloat(4, lens.height / 2)
          ..setFloat(5, lens.height / 2)
          ..setFloat(6, height)
          ..setFloat(7, -24) // 向内位移
          ..setFloat(8, 0) // 不做内部放大，只看边缘
          ..setFloat(9, 0) // 关色散
          ..setFloat(10, 1)
          // 11..14 = 玻璃矩形；withRect = false 时按老行为（0 = 整块纹理）
          ..setFloat(11, withRect ? origin.dx : 0)
          ..setFloat(12, withRect ? origin.dy : 0)
          ..setFloat(13, withRect ? lens.width : 0)
          ..setFloat(14, withRect ? lens.height : 0)
          ..setImageSampler(0, content);

    final (on, off) = await _renderChanged(
      before: () async =>
          _bytes(await _render(make(withRect: true, height: 0), size: screen)),
      after: () async =>
          _bytes(await _render(make(withRect: true, height: 24), size: screen)),
      changed: (x, y) => _gray(a: x, b: y, x: 106, y: 200, w: w) > 3,
    );

    // 玻璃**内部**贴左边（玻璃左边缘 +6px，落在 24px 边带里）：有折射时
    // 必须与「关折射」不同 —— 这就是「那一圈玻璃有厚度」的边。
    // 边带深处位移 ≈ 8px，渐变斜率 255/400 → 灰度差 ≈ 5，取 > 3 判定。
    final inside = _gray(a: on, b: off, x: 106, y: 200, w: w);
    expect(inside, greaterThan(3), reason: '玻璃左边缘的边带必须被折弯');

    // 玻璃**外面**（x=50，玻璃从 100 才开始）必须逐像素不变：老 bug 的表现
    // 是把整屏当成玻璃，于是玻璃外面的像素也被搬动，Dock 外一圈内容会歪。
    final outside = _gray(a: on, b: off, x: 50, y: 200, w: w);
    expect(outside, 0, reason: '玻璃矩形之外不允许有任何位移');

    // 玻璃正中心（边带够不着）：d = 0，必须原样。
    final center = _gray(a: on, b: off, x: 200, y: 200, w: w);
    expect(center, 0, reason: '边带够不到中心，中心不该被搬动');

    content.dispose();
  });

  test('实时着色器：uLens 缺省（= 0）时保持旧行为', () async {
    // 没有接入矩形的调用点（老代码 / 第三方）传 0，必须与本改动之前
    // 逐像素一致 —— 否则这次修复会悄悄改掉别处的观感（整块纹理就是玻璃）。
    final program = await ui.FragmentProgram.fromAsset(
      'shaders/glass_realtime.frag',
    );
    final content = await _ramp(120, 120);
    const size = Size(120, 56);

    ui.FragmentShader make(double h) => program.fragmentShader()
      ..setFloat(0, size.width)
      ..setFloat(1, size.height)
      ..setFloat(2, 28)
      ..setFloat(3, 28)
      ..setFloat(4, 28)
      ..setFloat(5, 28)
      ..setFloat(6, h)
      ..setFloat(7, -24)
      ..setFloat(8, 0)
      ..setFloat(9, 0)
      ..setFloat(10, 1)
      ..setFloat(11, 0) // uOrigin
      ..setFloat(12, 0)
      ..setFloat(13, 0) // uLens = 0 → 退化为「整块纹理」
      ..setFloat(14, 0)
      ..setImageSampler(0, content);

    final (on, off) = await _renderChanged(
      before: () async => _bytes(await _render(make(0), size: size, dpr: 1)),
      after: () async => _bytes(await _render(make(24), size: size, dpr: 1)),
      changed: (x, y) => _gray(a: x, b: y, x: 6, y: 28, w: 120) > 8,
    );
    // 左边 x=6 落在 24px 边带内，会向内搬 ≈ 8px。
    expect(_gray(a: on, b: off, x: 6, y: 28, w: 120), greaterThan(8));
    content.dispose();
  });

  test('glass_realtime 的 uniform 槽位顺序没被矩形参数打乱', () async {
    // setFloat 下标越界在 release 直接崩，而 shader 编译期不报。这里把
    // 0..14 全填一遍并真渲染一次，顺序错（例如 uOrigin 落在 sampler 槽）
    // 会抛 RangeError / 渲染异常。
    final program = await ui.FragmentProgram.fromAsset(
      'shaders/glass_realtime.frag',
    );
    final content = await _stripes(80, 40);
    final shader = program.fragmentShader()
      ..setFloat(0, 80)
      ..setFloat(1, 40)
      ..setFloat(2, 20)
      ..setFloat(3, 20)
      ..setFloat(4, 20)
      ..setFloat(5, 20)
      ..setFloat(6, 16)
      ..setFloat(7, -12)
      ..setFloat(8, 0.05)
      ..setFloat(9, 0.5)
      ..setFloat(10, 1.2)
      ..setFloat(11, 0)
      ..setFloat(12, 0)
      ..setFloat(13, 80)
      ..setFloat(14, 40)
      ..setImageSampler(0, content);
    final out = await _render(shader, size: const Size(80, 40));
    expect((await _bytes(out)).lengthInBytes, 80 * 40 * 4);
    out.dispose();
    content.dispose();
  });
  test('GLES 3.45+ 不再重复翻转纹理 y 轴', () {
    for (final path in const <String>[
      'shaders/glass_progressive_blur.frag',
      'shaders/glass_realtime.frag',
    ]) {
      final src = File(path).readAsStringSync();
      expect(
        src,
        contains(
          '#if defined(IMPELLER_TARGET_OPENGLES) && '
          '!defined(IMPELLER_OPENGLES_UNFLIPPED_DEPRECATED)',
        ),
        reason: '$path 只应兼容旧 GLES，不能在当前引擎重复翻转',
      );
      expect(
        src,
        isNot(contains('#ifdef IMPELLER_TARGET_OPENGLES')),
        reason: '$path 不能无条件撤销当前引擎的统一坐标',
      );
    }
  });
} // main

/// 软件光栅下，片元着色器的 uniform 偶尔**不生效**（实测约 1/5 帧整帧等于
/// 上一帧）。这是测试环境抖动，不是着色器逻辑 —— 新建实例只渲染一次时稳定
/// 正确。凡是「改一个 uniform → 画面必须变化」的用例都要走这里重试，
/// 单次抖动不该让用例红。
///
/// [before] / [after] 每次调用返回一组渲染字节，[changed] 判断差异是否出现。
/// 最多重试 [tries] 次；全都失败时把最后一组交回去，让断言去报真正的原因。
Future<(ByteData, ByteData)> _renderChanged({
  required Future<ByteData> Function() before,
  required Future<ByteData> Function() after,
  required bool Function(ByteData a, ByteData b) changed,
  int tries = 8,
}) async {
  var a = await before();
  var b = await after();
  for (var i = 0; i < tries && !changed(a, b); i++) {
    a = await before();
    b = await after();
  }
  return (a, b);
}

/// 两个渲染结果在某一像素上的**灰度**差（用 R 通道，渐变图它就是坐标）。
int _gray({
  required ByteData a,
  required ByteData b,
  required int x,
  required int y,
  required int w,
}) {
  final i = (y * w + x) * 4;
  return (a.getUint8(i) - b.getUint8(i)).abs();
}

/// 横向灰阶渐变：x 从 0 到 w-1 对应 0→255。位移几像素就是几像素的灰度差。
Future<ui.Image> _ramp(int w, int h) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final paint = Paint()
    ..shader = ui.Gradient.linear(
      Offset.zero,
      Offset(w.toDouble(), 0),
      const <Color>[Color(0xFF000000), Color(0xFFFFFFFF)],
    );
  canvas.drawRect(Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), paint);
  final picture = recorder.endRecording();
  final image = await picture.toImage(w, h);
  picture.dispose();
  return image;
}
