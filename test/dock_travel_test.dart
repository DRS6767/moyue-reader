import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/glass/glass_motion.dart';

/// 点选切换（点击另一格）时，选择器必须**整段保持按住态**：
/// 只有按住态才有水膜（折射/色散/16dp 外扩），否则点一下就是纯平移。
Future<void> _advance(WidgetTester tester, int ms) async {
  const step = 16;
  var left = ms;
  while (left > 0) {
    await tester.pump(Duration(milliseconds: left >= step ? step : left));
    left -= step;
  }
}

void main() {
  testWidgets('点选切换：移动途中 pressProgress 仍为按住态，到位后才回弹', (tester) async {
    final drag = DampedDrag(
      vsync: const TestVSync(),
      minValue: 0,
      maxValue: 3,
      initialValue: 0,
    );

    drag.animateToValue(3);
    await _advance(tester, 96);

    expect(drag.pressProgress, greaterThan(0.5), reason: '途中必须还在按住态');
    expect(drag.value, greaterThan(0.05), reason: '已经开始移动');
    expect(drag.value, lessThan(2.9), reason: '还没到位');

    await _advance(tester, 800);

    expect(drag.value, closeTo(3, 0.05));
    expect(drag.pressProgress, lessThan(0.2), reason: '到位后回弹');
    drag.dispose();
  });

  testWidgets('点选当前项：立刻回弹，不启动移动', (tester) async {
    final drag = DampedDrag(
      vsync: const TestVSync(),
      minValue: 0,
      maxValue: 3,
      initialValue: 2,
    );

    drag.press();
    await _advance(tester, 120);
    expect(drag.pressProgress, greaterThan(0.5));

    drag.release();
    await _advance(tester, 500);

    expect(drag.value, closeTo(2, 0.01));
    expect(drag.pressProgress, lessThan(0.2));
    drag.dispose();
  });
}
