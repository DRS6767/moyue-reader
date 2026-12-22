// 手指跟随高光的回归：它曾经被裁成了一个**方形亮块**。
//
// 根因：`_GlowPainter` 里用 `clipRect(Rect.fromCircle(center, radius))` 收窄
// 合成面积，而圆的外接矩形就是方块 —— 那笔均匀的 0.08 白色 plus 于是沿
// 圆四周铺出一圈硬边，dock 中间出现一个白框。
// demo 的做法是整块 `drawRect(White.copy(0.06f*progress), Plus)` 画满，
// 靠容器 Capsule 形状收边（`InteractiveHighlight`）。
//
// 这里不做 widget 级离屏渲染（CPU 光栅化下会挂几分钟），而是直接观察
// painter 画了什么：均匀提亮层必须是**整块**。
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/glass/glass_motion.dart';

/// 一次 drawRect 调用的记录。
class _Draw {
  final Paint paint;
  final Rect rect;
  const _Draw(this.paint, this.rect);
}

/// 记录 canvas 上的 drawRect / clipRect / save / restore，用于断言「有没有被裁」。
class _RecordingCanvas implements Canvas {
  final List<_Draw> rects = <_Draw>[];
  final List<Rect> clips = <Rect>[];
  int saveCount = 0;

  @override
  void drawRect(Rect rect, Paint paint) => rects.add(_Draw(paint, rect));

  @override
  void clipRect(
    Rect rect, {
    ui.ClipOp clipOp = ui.ClipOp.intersect,
    bool doAntiAlias = true,
  }) {
    clips.add(rect);
  }

  @override
  void save() => saveCount++;

  @override
  void restore() => saveCount--;

  // 其余方法测试用不到；真的被调用时抛出来，免得断言悄悄失效。
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} 未被预期调用');
}

void main() {
  const size = Size(360, 64);

  testWidgets('手指高光不被裁成方形：均匀提亮层铺满整块，没有任何 clipRect', (
    tester,
  ) async {
    final painter = GlassGlowPainter(
      progress: 1,
      position: const Offset(180, 32),
    );
    final canvas = _RecordingCanvas();
    painter.paint(canvas as Canvas, size);

    // 一帧里两笔：① 均匀提亮（0.06）② 径向光斑（0.12）。都必须是整块尺寸。
    expect(canvas.rects.length, 2);
    for (final d in canvas.rects) {
      expect(d.rect, Offset.zero & size, reason: '必须画满整块，靠容器形状收边');
    }
    // 关键：不能出现圆的外接矩形裁剪 —— 那就是「光晕变矩形」的直接成因。
    expect(canvas.clips, isEmpty);
    // save/restore 成对，否则会把下面几层一起裁掉。
    expect(canvas.saveCount, 0);
  });

  testWidgets('均匀提亮层是 0.06 × progress，plus 混合', (tester) async {
    final painter = GlassGlowPainter(
      progress: 0.5,
      position: const Offset(10, 10),
    );
    final canvas = _RecordingCanvas();
    painter.paint(canvas as Canvas, size);

    final flat = canvas.rects.first;
    expect(flat.paint.blendMode, BlendMode.plus);
    // demo `InteractiveHighlight`：整块 `White.copy(0.06f × progress)`。
    expect(flat.paint.color.a, closeTo(0.03, 1e-6)); // 0.06 × 0.5

    final spot = canvas.rects.last;
    expect(spot.paint.blendMode, BlendMode.plus);
    expect(spot.paint.shader, isNotNull);
  });

  testWidgets('progress 为 0 时整帧不画', (tester) async {
    final painter = GlassGlowPainter(
      progress: 0,
      position: const Offset(180, 32),
    );
    final canvas = _RecordingCanvas();
    painter.paint(canvas as Canvas, size);
    expect(canvas.rects, isEmpty);
  });

  testWidgets('手指位置被夹在组件范围内（越界不会把光斑推到外面）', (
    tester,
  ) async {
    // 不直接读 p，而是看径向 shader 是否被创建 —— 位置越界时仍要有光斑。
    final painter = GlassGlowPainter(
      progress: 1,
      position: const Offset(-40, 999),
    );
    final canvas = _RecordingCanvas();
    painter.paint(canvas as Canvas, size);
    expect(canvas.rects.length, 2);
    expect(canvas.rects.last.paint.shader, isNotNull);
  });
}