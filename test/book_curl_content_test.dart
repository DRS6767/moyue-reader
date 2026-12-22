import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/reader/page_turn/book_curl_view.dart';

/// 书本翻页（BookCurlView）会把当前/前后页抓成贴图缓存。
/// 朗读高亮推进时只改 widget 内容、不改页码/页数：以前贴图永不重抓，
/// 卷曲页面上永远停在进入这一句时的旧高亮。这里守住「内容版本变化要重抓」。
void main() {
  testWidgets('卷曲翻页：contentRevision 变化后重抓贴图', (WidgetTester tester) async {
    final ValueNotifier<int> rev = ValueNotifier<int>(0);
    final GlobalKey boundaryKey = GlobalKey();
    await tester.pumpWidget(MaterialApp(
      home: Material(
        child: Center(
          child: RepaintBoundary(
            key: boundaryKey,
            child: SizedBox(
              width: 200,
              height: 300,
              child: AnimatedBuilder(
                animation: rev,
                builder: (BuildContext context, Widget? _) => BookCurlView(
                  pageCount: 3,
                  index: 1,
                  dual: false,
                  paperColor: Colors.white,
                  contentRevision: rev.value,
                  pageBuilder: (BuildContext ctx, int v, bool right) =>
                      ColoredBox(
                    color: v == 1
                        ? (rev.value == 0 ? Colors.red : Colors.blue)
                        : Colors.white,
                    child: Center(
                      child: Text(
                        'p$v-r${rev.value}',
                        style: const TextStyle(color: Colors.black),
                      ),
                    ),
                  ),
                  onIndexChanged: (_) {},
                ),
              ),
            ),
          ),
        ),
      ),
    ));
    for (int i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    final RenderRepaintBoundary boundary = boundaryKey.currentContext!
        .findRenderObject() as RenderRepaintBoundary;
    Future<List<int>> cornerPixel() async {
      final ui.Image img = await boundary.toImage(pixelRatio: 1);
      final ByteData? data =
          await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      img.dispose();
      // 取页角空白处，避开中间的页码文字。
      final int off = (20 * 200 + 20) * 4;
      return <int>[
        data!.getUint8(off),
        data.getUint8(off + 1),
        data.getUint8(off + 2),
      ];
    }

    List<int> before = (await tester.runAsync(cornerPixel)) ?? <int>[];
    expect(before, <int>[244, 67, 54], reason: '初始应显示红色页');

    rev.value = 1;
    await tester.pump();
    for (int i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    final List<int> after =
        (await tester.runAsync(cornerPixel)) ?? <int>[];
    expect(after, <int>[33, 150, 243], reason: '内容版本变化后应重抓成蓝色页');
  });
}
