import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/glass/dock_motion.dart';

/// 数值全部从 APK 里读出来的，不是猜的：
///
/// · `classes4.dex` 的 `DampedDragAnimation.<init>`（0x003b–0x0077）：
///     `spring(1.0, 1000)` / `spring(0.5, 300)` / `spring(1.0, 1000)` /
///     `spring(0.6, 250)` / `spring(0.7, 250)`
/// · `classes5.dex 0x009312`：`const v42, #float 1.39286` 紧接
///     `DampedDragAnimation.<init>` —— 第 6 个参数 `pressedScale` = 78/56。
///
/// 这些测试**不读常量**，只验证行为：常量抄错时行为会先变。
Future<void> _advance(WidgetTester tester, int ms) async {
  const step = 16;
  var left = ms;
  while (left > 0) {
    await tester.pump(Duration(milliseconds: left >= step ? step : left));
    left -= step;
  }
}

DockMotion _motion({
  double tabWidth = 88,
  double dockWidth = 360,
  double initial = 0,
  double items = 4,
}) {
  return DockMotion(
    vsync: const TestVSync(),
    itemCount: items,
    initialValue: initial,
    tabWidth: tabWidth,
    dockWidth: dockWidth,
  );
}

void main() {
  group('按下放大：78/56', () {
    testWidgets('按住 → 水滴放大到 1.393 倍（56dp → 78dp）', (tester) async {
      final m = _motion();
      expect(m.scaleX, closeTo(1, 1e-9), reason: '静息就是 1 倍');

      m.press();
      await _advance(tester, 900);
      expect(m.scaleX, closeTo(78 / 56, 0.005));
      expect(m.scaleY, closeTo(78 / 56, 0.005));
      expect(m.pressProgress, closeTo(1, 0.01));
      m.dispose();
    });

    testWidgets('78dp 比 64dp 的 dock 栏高：上下各溢出 7dp', (tester) async {
      final m = _motion();
      m.press();
      await _advance(tester, 900);
      final dropH = m.selectorHeight * m.scaleY;
      expect(dropH, closeTo(78, 0.4));
      expect((dropH - 64) / 2, closeTo(7, 0.2));
      m.dispose();
    });

    testWidgets('松手 → 回到 1 倍，按下进度归零', (tester) async {
      final m = _motion();
      m.press();
      await _advance(tester, 900);
      m.release();
      await _advance(tester, 900);
      expect(m.scaleX, closeTo(1, 0.005));
      expect(m.scaleY, closeTo(1, 0.005));
      expect(m.pressProgress, lessThan(0.01));
      m.dispose();
    });

    testWidgets('X / Y 走不同阻尼：X 先到、过冲更多（0.6 vs 0.7）', (tester) async {
      final m = _motion();
      m.press();
      // X 的过冲峰在半个阻尼周期（≈250ms）附近。
      await _advance(tester, 250);
      expect(
        m.scaleX,
        greaterThan(m.scaleY + 0.01),
        reason: 'X 阻尼更小，同一时刻应比 Y 更「冲出去」',
      );
      await _advance(tester, 900);
      // 最终都收敛到同一个值。
      expect(m.scaleX, closeTo(m.scaleY, 0.005));
      m.dispose();
    });
  });

  group('点按：鼓着飞过去，到了才收', () {
    testWidgets('点远处那一格：位置没到之前水滴一直鼓着', (tester) async {
      final m = _motion(initial: 0, items: 4);
      m.animateToValue(3);

      await _advance(tester, 80);
      expect(m.value, lessThan(2.5), reason: '80ms 时还没走到');
      expect(m.pressProgress, greaterThan(0.4), reason: '这时不该已经收掉');

      await _advance(tester, 1200);
      expect(m.value, closeTo(3, 0.01));
      expect(m.pressProgress, lessThan(0.02), reason: '到站后必须收干净');
      expect(m.scaleX, closeTo(1, 0.01));
      m.dispose();
    });

    testWidgets('点当前这一格：没有位移就立刻收（demo 没有最短保持）', (tester) async {
      // demo `release()` 是 `awaitFrame()`，然后 `if (value != targetValue)` 才等。
      // 位移为 0 时它**不等**，直接开始收 —— 所以这里不该有「鼓满再收」的螺旋。
      // （v1.33.5 用的 Glasmio 口径有 220ms 最短抬起，那是另一套 demo，已撤回。）
      final m = _motion(initial: 2);
      m.tapPulse(2);
      await _advance(tester, 120);
      expect(m.pressProgress, lessThan(0.5), reason: '没有位移，不该一直鼓着');
      expect(m.value, closeTo(2, 0.01));

      await _advance(tester, 900);
      expect(m.pressProgress, lessThan(0.02));
      m.dispose();
    });
  });

  group('速度拉伸（demo layerBlock）', () {
    testWidgets('快速拖动 → X 拉长、Y 变扁', (tester) async {
      final m = _motion(initial: 0, items: 4, tabWidth: 88);
      m.press();
      await _advance(tester, 900);
      final held = m.scaleX;

      // 猛拖：两帧跨过一整格。
      m.updateValue(1);
      await tester.pump(const Duration(milliseconds: 16));
      m.updateValue(2);
      await tester.pump(const Duration(milliseconds: 16));

      expect(m.scaleX, greaterThan(held), reason: '甩起来时 X 必须更宽');
      expect(m.scaleY, lessThan(m.scaleX), reason: 'Y 同时被压扁');
      m.dispose();
    });

    testWidgets('慢慢拖不变形（速度同向且很小）', (tester) async {
      final m = _motion(initial: 0, items: 4, tabWidth: 88);
      m.press();
      await _advance(tester, 900);
      // 每 100ms 只走 0.02 格。
      for (var i = 0; i < 6; i++) {
        m.updateValue(0.02 * (i + 1));
        await _advance(tester, 100);
      }
      expect((m.scaleX - m.scaleY).abs(), lessThan(0.02));
      m.dispose();
    });

    testWidgets('松手后拉伸立刻消失，不留尾巴', (tester) async {
      final m = _motion(initial: 0, items: 4);
      m.press();
      m.updateValue(3);
      await _advance(tester, 32);
      m.endDrag();
      await _advance(tester, 1200);
      expect(m.scaleX, closeTo(1, 0.01));
      expect(m.scaleY, closeTo(1, 0.01));
      m.dispose();
    });
  });

  group('容器放大与跟随', () {
    testWidgets('容器：1 + 16/width × press（demo layerBlock）', (tester) async {
      final m = _motion(dockWidth: 360);
      expect(m.panelScale, closeTo(1, 1e-9));
      m.press();
      await _advance(tester, 900);
      expect(m.panelScale, closeTo(1 + 16 / 360, 0.002));
      m.dispose();
    });

    testWidgets('页面横滑 1:1 跟随，不过弹簧', (tester) async {
      final m = _motion(initial: 0, items: 4);
      m.followValue(1.37);
      expect(m.value, closeTo(1.37, 1e-9), reason: '必须立刻到位，不能有滞后');
      expect(m.scaleX, closeTo(1, 0.02));
      m.dispose();
    });

    testWidgets('slider 宽高是基准值，放大只靠 scale', (tester) async {
      final m = _motion(tabWidth: 88);
      expect(m.selectorWidth, 88, reason: 'demo 的滑块 width(tabWidthDp)');
      expect(m.selectorHeight, 56, reason: 'demo 的滑块 height(56.dp)');
      m.dispose();
    });

    test('面板宽度变化时位置按格换算，不跳格', () {
      final m = _motion(tabWidth: 88, dockWidth: 360, initial: 2);
      expect(m.value, closeTo(2, 1e-9));
      m.setLayout(tabWidth: 76, dockWidth: 312);
      expect(m.value, closeTo(2, 1e-9), reason: '宽度变了，仍停在第 2 格');
      expect(m.selectorWidth, closeTo(76, 0.01));
      m.dispose();
    });

    testWidgets('停表：一切收敛后 Ticker 必须停', (tester) async {
      final m = _motion();
      m.animateToValue(2);
      await _advance(tester, 2000);
      expect(m.isAnimating, isFalse);
      m.dispose();
    });
  });
}
