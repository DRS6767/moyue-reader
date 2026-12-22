import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/reader/page_turn/book_curl_view.dart';

/// 卷曲翻页拖拽时只应重画几何，不应每帧 setState 重建底页 deck。
/// 旧实现每次 onRequestRender 都 setState，120 次拖动会把 pageBuilder 和
/// 三张底页组件重建上百遍；这里直接数 pageBuilder 调用次数。
void main() {
  testWidgets('卷曲翻页：拖拽只重画不复建底页', (WidgetTester tester) async {
    int builds = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 300,
            height: 460,
            child: BookCurlView(
              pageCount: 5,
              index: 1,
              dual: false,
              paperColor: Colors.white,
              contentRevision: 'v1',
              pageBuilder: (BuildContext ctx, int v, bool right) {
                builds++;
                return ColoredBox(
                  color: Colors.amber,
                  child: Center(child: Text('p$v-$right')),
                );
              },
              onIndexChanged: (_) {},
            ),
          ),
        ),
      ),
    ));
    // 等首帧截取贴图完成，随后清空计数，只统计拖拽阶段。
    for (int i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    final Finder view = find.byType(BookCurlView);
    final Offset topLeft = tester.getTopLeft(view);
    builds = 0;
    final TestGesture gesture =
        await tester.startGesture(topLeft + const Offset(220, 230));
    for (int i = 0; i < 120; i++) {
      await gesture.moveBy(const Offset(-1.0, 0));
      await tester.pump();
    }
    expect(builds, 0, reason: '拖拽 120 步不应重建任何底页组件');
    await gesture.up();
    await tester.pumpAndSettle();
    expect(builds, 0, reason: '松手回弹动画也不应重建底页组件');
  });
}