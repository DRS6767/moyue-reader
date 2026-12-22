import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/reader/page_turn/page_turn_view.dart';

/// 翻页引擎 = `bbd_reader_flip` 的 `bezier_page_turn`（照搬）。
///
/// 这里锁的是**行为**，不是内部常量：
///   · 哪个方向、哪一页被掀起、哪一页在底下（`_topIdx` / `_botIdx`）；
///   · 锚点纵坐标是否**连续跟手**（按在哪就是哪，这是 demo 的模型）；
///   · 翻上一页是「同一套几何的时间倒放」—— `_t` 从 1 往 0 走；
///   · 书脊守位：折痕与上下边缘的交点不能切进左侧装订区。
Widget _host({
  required int index,
  required ValueChanged<int> onChanged,
  PageTurnController? ctrl,
  int count = 6,
  double width = 300,
  double height = 400,
  double tapZone = 0.3,
}) {
  return MaterialApp(
    home: Scaffold(
      body: Center(
        child: SizedBox(
          width: width,
          height: height,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (d) {
              final x = d.localPosition.dx;
              if (x < width * tapZone) {
                ctrl?.turn(-1);
              } else if (x > width * (1 - tapZone)) {
                ctrl?.turn(1);
              }
            },
            child: PageTurnView(
              pageCount: count,
              index: index,
              controller: ctrl,
              paperColor: const Color(0xFFF3F0E9),
              itemBuilder: (_, i) => ColoredBox(
                color: Colors.white,
                child: Center(child: Text('p$i')),
              ),
              onChanged: onChanged,
            ),
          ),
        ),
      ),
    ),
  );
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  for (var i = 0; i < 40; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
  await tester.pump(const Duration(milliseconds: 50));
}

/// 控件在测试窗口里居中：页内坐标要换算成全局点。
Offset _pageToGlobal(WidgetTester tester, Offset local) =>
    tester.getRect(find.byType(PageTurnView)).topLeft + local;

void main() {
  group('点击翻页：控制器走 demo 的 turnNext / turnPrevious', () {
    testWidgets('右三分之一 → 下一页（当前页被掀起，下一页在底下）', (tester) async {
      final ctrl = PageTurnController();
      final log = <int>[];
      await tester.pumpWidget(_host(index: 1, onChanged: log.add, ctrl: ctrl));
      await tester.pump();

      final r = tester.getRect(find.byType(PageTurnView));
      await tester.tapAt(Offset(r.right - 10, r.center.dy));
      await tester.pump();
      expect(ctrl.isAnimating, isTrue);

      // 动画中途：sheet = 当前页 1，revealed = 2。
      await tester.pump(const Duration(milliseconds: 100));
      final f = ctrl.debugFrame!;
      expect(f.next, isTrue);
      expect(f.top, 1);
      expect(f.bot, 2);

      await _settle(tester);
      expect(log, <int>[2]);
    });

    testWidgets('左三分之一 → 上一页（上一页被掀起，当前页在底下）', (tester) async {
      final ctrl = PageTurnController();
      final log = <int>[];
      await tester.pumpWidget(_host(index: 3, onChanged: log.add, ctrl: ctrl));
      await tester.pump();

      final r = tester.getRect(find.byType(PageTurnView));
      await tester.tapAt(Offset(r.left + 10, r.center.dy));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      final f = ctrl.debugFrame!;
      expect(f.next, isFalse, reason: '翻上一页 = 同一几何的时间倒放');
      expect(f.top, 2, reason: '被掀起的是上一页');
      expect(f.bot, 3, reason: '底下露出来的是当前页');
      expect(f.t, lessThan(1.0), reason: '倒放：t 从 1 往 0 走');

      await _settle(tester);
      expect(log, <int>[2]);
    });

    testWidgets('点击翻页的锚点取右边缘正中（折痕竖直）', (tester) async {
      final ctrl = PageTurnController();
      await tester.pumpWidget(_host(index: 2, onChanged: (_) {}, ctrl: ctrl));
      await tester.pump();
      final r = tester.getRect(find.byType(PageTurnView));
      await tester.tapAt(Offset(r.right - 10, r.center.dy));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      final f = ctrl.debugFrame!;
      expect(f.cornerX, closeTo(300, 0.01));
      expect(f.cornerY, closeTo(200, 0.5));
      await _settle(tester);
    });

    testWidgets('翻上一页：动画从最左边起（折痕起点贴 x=0，不是页面 1/4）',
        (tester) async {
      final ctrl = PageTurnController();
      await tester.pumpWidget(_host(index: 3, onChanged: (_) {}, ctrl: ctrl));
      await tester.pump();

      ctrl.turn(-1);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));

      final f = ctrl.debugFrame!;
      // 折痕中点 = (A.x + touch.x)/2。A.x = 页宽 = 300；
      // t≈1 时触点在 far.x=-W=-300 → 折痕中点≈0（左边缘）。
      // 改动前 far.x=-0.5W → 折痕中点≈75（页面 1/4，看着像「中间」）。
      final creaseX = (f.cornerX + f.touch.dx) / 2;
      expect(f.next, isFalse);
      expect(f.t, greaterThan(0.9), reason: '这才刚起手，t 仍接近 1');
      expect(creaseX, lessThan(30),
          reason: '动画起点的折痕必须贴左边缘，实际 x=$creaseX');

      await _settle(tester);
    });

    testWidgets('翻下一页：动画终点也退到最左边（两方向共用同一轨迹）',
        (tester) async {
      final ctrl = PageTurnController();
      await tester.pumpWidget(_host(index: 2, onChanged: (_) {}, ctrl: ctrl));
      await tester.pump();

      ctrl.turn(1);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));

      final f = ctrl.debugFrame!;
      // 刚起手 t≈0，触点在 near=0.9W，折痕靠右；随着 t→1 触点退到 -W。
      // 这里只锁「共用一条轨迹」：起手折痕在右半边。
      final creaseX = (f.cornerX + f.touch.dx) / 2;
      expect(f.next, isTrue);
      expect(creaseX, greaterThan(150), reason: '下一页从右侧起翻');

      await _settle(tester);
    });

    testWidgets('自动翻页全程不被书脊守位夹住：折痕一路翻出屏幕外',
        (tester) async {
      // 旧代码把 _spineGuard 无差别套到自动段：prog<0.8 时 guard=0.26W=78px，
      // 而 far=-W 的轨迹在 t≈0.726 时折痕就走到 78px —— 于是 t∈[0.726,0.8]
      // 折痕被**钉死**在 78px，到 prog>0.8 才突然放开。用户看到的
      // 「翻一半动画消失」就是这一段：纸不动了，再突然跳走。
      //
      // 书脊守位本来只防手动斜拖拽掀装订角；自动翻页锚点固定在右边缘正中、
      // 折痕恒竖直，不该夹。修复后触点全程严格走 far/near 直线：
      //   creaseX = (A.x + T.x)/2 = (300 + (270 - 570t))/2 = 285(1-t)
      final ctrl = PageTurnController();
      await tester.pumpWidget(_host(index: 2, onChanged: (_) {}, ctrl: ctrl));
      await tester.pump();

      ctrl.turn(1);
      final samples = <({double t, double crease})>[];
      for (var i = 0; i < 50; i++) {
        await tester.pump(const Duration(milliseconds: 8));
        final f = ctrl.debugFrame;
        if (f == null || !ctrl.isAnimating) break;
        samples.add((t: f.t, crease: (f.cornerX + f.touch.dx) / 2));
      }

      // 采样必须覆盖曾被卡住的区间 t∈[0.73,0.79]。
      final mid = samples.where((s) => s.t >= 0.73 && s.t <= 0.79).toList();
      expect(mid, isNotEmpty, reason: '采样要覆盖 t≈0.75，实际 t 范围 '
          '${samples.isEmpty ? "空" : "${samples.first.t.toStringAsFixed(2)}~${samples.last.t.toStringAsFixed(2)}"}');
      for (final s in mid) {
        // 修复前 guard 会把折痕钉在 78px（0.26W），此处 t≈0.737 的轨迹值
        // 是 74.95 —— 差 3px，用 2px 容差能稳定区分「被夹」与「放开」。
        expect(s.crease, closeTo(285 * (1 - s.t), 2.0),
            reason: 't=${s.t.toStringAsFixed(3)} 自动段应严格沿轨迹，'
                '不该被 guard 钉在 78px，实际 ${s.crease.toStringAsFixed(1)}');
      }

      // 末段折痕继续走向最左（纸翻出屏幕外），不是停在中途。
      final late = samples.where((s) => s.t >= 0.88 && s.t <= 0.97).toList();
      expect(late, isNotEmpty);
      for (final s in late) {
        expect(s.crease, lessThan(42),
            reason: '末段折痕要继续退到左边缘，实际 ${s.crease.toStringAsFixed(1)}');
      }
      await _settle(tester);
    });
  });

  group('拖动：方向、锚点、进度', () {
    testWidgets('往左拖过半 → 下一页落地', (tester) async {
      final log = <int>[];
      await tester.pumpWidget(_host(index: 2, onChanged: log.add));
      await tester.pump();

      final r = tester.getRect(find.byType(PageTurnView));
      // 0.7 × min(300,400) = 210 走满，拖 150 已过半。
      await tester.dragFrom(r.center, const Offset(-150, 0));
      await _settle(tester);
      expect(log, <int>[3]);
    });

    testWidgets('往左拖不到一半 → 回弹，不翻页', (tester) async {
      final log = <int>[];
      await tester.pumpWidget(_host(index: 2, onChanged: log.add));
      await tester.pump();

      final r = tester.getRect(find.byType(PageTurnView));
      await tester.dragFrom(r.center, const Offset(-60, 0));
      await _settle(tester);
      expect(log, isEmpty);
      expect(find.text('p2'), findsWidgets);
    });

    testWidgets('往右拖过半 → 上一页落地', (tester) async {
      final log = <int>[];
      await tester.pumpWidget(_host(index: 2, onChanged: log.add));
      await tester.pump();

      final r = tester.getRect(find.byType(PageTurnView));
      await tester.dragFrom(r.center, const Offset(150, 0));
      await _settle(tester);
      expect(log, <int>[1]);
    });

    testWidgets('锚点纵坐标连续跟手：按在偏上处，锚点就在偏上处', (tester) async {
      final ctrl = PageTurnController();
      await tester.pumpWidget(_host(index: 2, onChanged: (_) {}, ctrl: ctrl));
      await tester.pump();

      final g = await tester.startGesture(
        _pageToGlobal(tester, const Offset(250, 60)),
      );
      await tester.pump();
      for (var i = 0; i < 6; i++) {
        await g.moveBy(const Offset(-18, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      final f = ctrl.debugFrame!;
      expect(f.cornerX, closeTo(300, 0.01));
      expect(f.cornerY, closeTo(60, 1), reason: '按在哪就是哪（demo 的连续锚点）');
      await g.up();
      await _settle(tester);
    });

    testWidgets('位置非常接近末端时直接画整页（避免与 commit 后跳一帧）',
        (tester) async {
      // t ≥ 0.9995 时画家改画目标页整页；这里只能从行为上确认「落地后页码对、
      // 且不残留折页中间态」。
      final log = <int>[];
      await tester.pumpWidget(_host(index: 1, onChanged: log.add));
      await tester.pump();
      final r = tester.getRect(find.byType(PageTurnView));
      await tester.dragFrom(r.center, const Offset(-260, 0));
      await _settle(tester);
      expect(log, <int>[2]);
      expect(find.text('p2'), findsWidgets);
    });
  });

  group('书脊守位：折痕不切进左侧装订区', () {
    testWidgets('贴着右边缘按、往左下狠拖，触点仍被夹在安全锥内', (tester) async {
      final ctrl = PageTurnController();
      await tester.pumpWidget(_host(index: 2, onChanged: (_) {}, ctrl: ctrl));
      await tester.pump();

      // 从右上角起手，往左下猛拖（最容易把折痕甩成切书脊的角度）。
      final g = await tester.startGesture(
        _pageToGlobal(tester, const Offset(296, 8)),
      );
      await tester.pump();
      for (var i = 0; i < 8; i++) {
        await g.moveBy(const Offset(-30, -2));
        await tester.pump(const Duration(milliseconds: 16));
      }
      final f = ctrl.debugFrame!;
      expect(f.touch.dx, lessThan(f.cornerX),
          reason: '触点必须始终在右侧锚点左边');
      // 折痕（A–T 中垂线）与上/下边缘的交点不得越过书脊守位线。
      final a = Offset(f.cornerX, f.cornerY);
      final t = f.touch;
      final dx = t.dx - a.dx;
      final rr = (t.dy - a.dy) / dx;
      final mx = (a.dx + t.dx) / 2;
      final my = (a.dy + t.dy) / 2;
      final xTop = mx + rr * my;
      final xBottom = mx - rr * (400 - my);
      expect(xTop, greaterThanOrEqualTo(-0.5));
      expect(xBottom, greaterThanOrEqualTo(-0.5));
      await g.up();
      await _settle(tester);
    });
  });

  group('页面复用', () {
    testWidgets('一次手势内页面内容只建一次（不因每帧 setState 重建整页）',
        (tester) async {
      var buildCount = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 300,
                height: 400,
                child: PageTurnView(
                  pageCount: 6,
                  index: 2,
                  paperColor: const Color(0xFFF3F0E9),
                  itemBuilder: (_, i) {
                    buildCount++;
                    return ColoredBox(color: Colors.white, child: Text('p$i'));
                  },
                  onChanged: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final before = buildCount;

      final g = await tester.startGesture(const Offset(400, 300));
      for (var i = 0; i < 6; i++) {
        await g.moveBy(const Offset(-12, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await g.up();
      await _settle(tester);

      expect(buildCount, lessThanOrEqualTo(before + 2),
          reason: '页应在手势内缓存，实际新建 $buildCount 次（起手 $before）');
    });
  });

  group('落页不闪：快照与页缓存的生命周期', () {
    testWidgets('翻页落定后父级重建，不重复建页、不把当前页拽回去',
        (tester) async {
      final log = <int>[];
      var buildCount = 0;
      int shown = 2;
      // 父级持有 index，并在 onChanged 里更新（模拟阅读页落进度后的 setState）。
      Widget host() => MaterialApp(
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 300,
                  height: 400,
                  child: PageTurnView(
                    pageCount: 6,
                    index: shown,
                    paperColor: const Color(0xFFF3F0E9),
                    itemBuilder: (_, i) {
                      buildCount++;
                      return ColoredBox(
                        color: Colors.white,
                        child: Text('p$i'),
                      );
                    },
                    onChanged: (i) {
                      log.add(i);
                      shown = i;
                    },
                  ),
                ),
              ),
            ),
          );

      await tester.pumpWidget(host());
      await tester.pump();
      final r = tester.getRect(find.byType(PageTurnView));
      await tester.dragFrom(r.center, const Offset(-150, 0));
      await _settle(tester);

      expect(log, <int>[3]);
      final afterFlip = buildCount;

      // 父级只重建、index 没变：不能把刚翻过去的 p3 拽回 p2（那一下就是闪）。
      await tester.pumpWidget(host());
      await _settle(tester);
      expect(find.text('p3'), findsWidgets);
      // 落页后 deck = [p2, p4, p3]，缓存里只缺 p4 —— 正常只新建 1 张。
      // 若 didUpdateWidget 误把进度回填当成跳页而清了缓存，会重建三张（+3）。
      expect(buildCount, lessThanOrEqualTo(afterFlip + 1),
          reason: '父级回填 index 不该清页缓存，实际新建 $buildCount 次');
    });

    testWidgets('连续翻多页：当前页始终有快照，不糊白板', (tester) async {
      final log = <int>[];
      int shown = 0;
      Widget host() => MaterialApp(
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 300,
                  height: 400,
                  child: PageTurnView(
                    pageCount: 8,
                    index: shown,
                    paperColor: const Color(0xFFF3F0E9),
                    itemBuilder: (_, i) => ColoredBox(
                      color: Colors.white,
                      child: Text('p$i'),
                    ),
                    onChanged: (i) {
                      log.add(i);
                      shown = i;
                    },
                  ),
                ),
              ),
            ),
          );

      await tester.pumpWidget(host());
      await tester.pump();
      final r = tester.getRect(find.byType(PageTurnView));

      // 连翻三页。每页落定后当前页必须还在（没被 prune 掉、也没糊白板）。
      for (int expected = 1; expected <= 3; expected++) {
        await tester.dragFrom(r.center, const Offset(-150, 0));
        await _settle(tester);
        await tester.pumpWidget(host());
        await tester.pump();
        expect(find.text('p$expected'), findsWidgets,
            reason: '第 $expected 页落定后应仍在，没被误清');
      }
      expect(log, <int>[1, 2, 3]);
    });
  });
}
