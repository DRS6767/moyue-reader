import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/ios27/page_chrome.dart';
import 'package:moyue_reader/ui/ios27/progressive_blur.dart';

// 顶部渐进模糊带（v1.23.29 版）：sigma 固定 10，带高 = 状态栏 + 标题 + 34，
// 并且始终挂着——不跟滚动进度联动，页面在顶部时也是同一条带。
void main() {
  testWidgets('模糊带高度 = 状态栏 + 标题 + 34，sigma 固定 10', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PageChrome(
            headerHeight: 96,
            header: const SizedBox(height: 96, child: Text('书架')),
            content: ListView.builder(
              itemCount: 60,
              itemBuilder: (_, i) =>
                  SizedBox(height: 80, child: Text('item $i')),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final band = tester.widget<ProgressiveBlurBand>(
      find.byType(ProgressiveBlurBand),
    );
    final top = MediaQuery.paddingOf(
      tester.element(find.byType(ProgressiveBlurBand)),
    ).top;
    expect(band.height, top + 96 + PageChrome.frostSupport);
    expect(band.sigma, 10);
    expect(band.enabled, isTrue);
    if (!ui.ImageFilter.isShaderFilterSupported) {
      final blur = find.descendant(
        of: find.byType(ProgressiveBlurBand),
        matching: find.byType(BackdropFilter),
      );
      expect(tester.getSize(blur).height, top + 96);
    }

    // 高度不随滚动变化（这一版没有把 alpha / 半径接到滚动上）。
    await tester.drag(find.byType(ListView), const Offset(0, -400));
    await tester.pump();
    final after = tester.widget<ProgressiveBlurBand>(
      find.byType(ProgressiveBlurBand),
    );
    expect(after.height, band.height);
    expect(after.sigma, 10);
  });
}
