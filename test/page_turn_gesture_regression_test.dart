import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/reader/page_turn/page_turn_view.dart';

void main() {
  // 短边 300，提交阈值为 105。起翻和反拖的净位移都超过阈值。
  for (final (direction, delta, next) in const [
    ('左', Offset(-130, 0), true),
    ('右', Offset(130, 0), false),
    ('上', Offset(0, -130), true),
    ('下', Offset(0, 130), false),
  ]) {
    testWidgets('向$direction拖过半再反拖越过起点，不误翻且下一次拖动正常', (tester) async {
      final controller = PageTurnController();
      final changes = <int>[];
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox(
              width: 300,
              height: 400,
              child: PageTurnView(
                pageCount: 5,
                index: 2,
                controller: controller,
                paperColor: Colors.white,
                itemBuilder: (_, i) => Text('p$i'),
                onChanged: changes.add,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final origin = tester.getCenter(find.byType(PageTurnView));
      final gesture = await tester.startGesture(origin);
      await gesture.moveTo(origin + delta * 0.4);
      await gesture.moveTo(origin + delta);
      await tester.pump();
      final frame = controller.debugFrame!;
      expect(frame.next, next);
      expect(frame.t, next ? greaterThan(0.5) : lessThan(0.5));

      await gesture.moveTo(origin - delta);
      await tester.pump();
      final reversed = controller.debugFrame!;
      await gesture.up();
      await tester.pumpAndSettle();
      expect(changes, isEmpty);
      expect(reversed.t, next ? 0.0 : 1.0);

      await tester.dragFrom(origin, -delta);
      await tester.pumpAndSettle();
      expect(changes, <int>[next ? 1 : 3]);
    });
  }
}
