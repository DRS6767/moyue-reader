/// 批 82：书荒 / 评论区图片查看器的双指捏合放大回归。
///
/// 旧实现把 InteractiveViewer 直接塞进 PageView：双指捏合时 PageView 的
/// 水平拖动识别器会和缩放手势抢竞技场，经常「一捏就翻页 / 缩不进去」。
/// 现在双指落下即锁 PageView（Listener 数指针），缩放态保持放大可拖动，
/// 双击还原 1× 后恢复横滑翻页；每页独立 TransformationController 互不串。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/theme.dart';
import 'package:moyue_reader/ui/review_images.dart';

void main() {
  testWidgets('评论区图片查看器：双指捏合放大、放大时翻页锁住、双击还原后可翻页',
      (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build(),
      home: const ReviewImageViewer(
        urls: ['https://example.com/a.jpg', 'https://example.com/b.jpg'],
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    final iv = find.byType(InteractiveViewer).first;
    final ctrl = tester.widget<InteractiveViewer>(iv).transformationController!;
    expect(ctrl.value.getMaxScaleOnAxis(), closeTo(1.0, 0.001),
        reason: '默认适配比例 1×');

    final center = const Offset(200, 400);
    final g1 = await tester.startGesture(center + const Offset(-20, 0),
        pointer: 31);
    final g2 = await tester.startGesture(center + const Offset(20, 0),
        pointer: 32);
    await tester.pump();
    expect(tester.widget<PageView>(find.byType(PageView)).physics,
        isA<NeverScrollableScrollPhysics>(),
        reason: '双指落下即锁翻页，避免捏合被 PageView 抢走');

    // 两指 40 → 140（3.5×）。
    await g1.moveTo(center + const Offset(-70, 0));
    await g2.moveTo(center + const Offset(70, 0));
    await tester.pump();
    expect(ctrl.value.getMaxScaleOnAxis(), greaterThan(1.5),
        reason: '双指张开后评论图应放大');

    // 捏合中双指同向横移也不应把页面翻走。
    await g1.moveTo(center + const Offset(80, 0));
    await g2.moveTo(center + const Offset(220, 0));
    await tester.pump();
    final pv = tester.widget<PageView>(find.byType(PageView));
    expect(pv.controller!.page ?? 0, closeTo(0, 0.01),
        reason: '捏合期间双指横移不能翻页');

    await g1.up();
    await g2.up();
    await tester.pump();
    expect(ctrl.value.getMaxScaleOnAxis(), greaterThan(1.5),
        reason: '松手后保持放大（可继续查看细节）');

    // 缩放态单指横拖也不翻页（手势交给 InteractiveViewer 平移）。
    await tester.drag(find.byType(PageView), const Offset(-250, 0));
    await tester.pump(const Duration(milliseconds: 200));
    expect(
      tester.widget<PageView>(find.byType(PageView)).controller!.page ?? 0,
      closeTo(0, 0.01),
      reason: '放大态横拖不能把图片翻走',
    );

    // 双击还原 1×。
    await tester.tapAt(center);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(center);
    await tester.pump(const Duration(milliseconds: 250));
    expect(ctrl.value.getMaxScaleOnAxis(), closeTo(1.0, 0.01),
        reason: '双击应还原到适配比例');

    // 还原后横滑翻页照旧。
    await tester.fling(find.byType(PageView), const Offset(-320, 0), 1200);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      tester.widget<PageView>(find.byType(PageView)).controller!.page,
      closeTo(1, 0.05),
      reason: '还原后单指横滑仍能翻到下一张',
    );
  });

  testWidgets('书荒 / 评论区图片网格：点击缩略图打开可捏合的全屏查看器', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.build(),
      home: const Scaffold(
        body: Center(
          child: ReviewImageGrid(urls: ['https://example.com/a.jpg']),
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 50));

    await tester.tap(find.byType(ReviewImageGrid));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byType(ReviewImageViewer), findsOneWidget,
        reason: '点缩略图应进入带 InteractiveViewer 的全屏查看器');
    expect(find.byType(InteractiveViewer), findsOneWidget);
  });
}