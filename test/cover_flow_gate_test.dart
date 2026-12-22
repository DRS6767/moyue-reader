/// 封面出图闸门：一次一张、严格按顺序（v1.26.5）。
///
/// 用户口径：「书架图片可以一张张的加载，加载的慢也可以，但是要有顺序
/// 一张张加载，不要一下子全部加载出来。」
///
/// 这组测试钉住排队制的**决策逻辑**（纯 Dart，不依赖 widget）：
/// 1. 一次只放一张，第二张必须等第一张 release；
/// 2. 放行顺序 = 领票顺序（视觉顺序），不是「谁先就绪」；
/// 3. 滚动中一律不放行，停稳后自动续上；
/// 4. 队首迟迟没就绪，超时后允许已就绪的后继先过（防堵死）；
/// 5. release 幂等，不会把队列弄乱。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/cover_flow_gate.dart';

void main() {
  setUp(() => CoverFlowGate.reset());
  tearDown(() => CoverFlowGate.reset());

  test('滚动中 shouldFetch=false，停稳后恢复 true', () {
    expect(CoverFlowGate.shouldFetch, isTrue);
    CoverFlowGate.setScrolling(true);
    expect(CoverFlowGate.shouldFetch, isFalse);
    CoverFlowGate.setScrolling(false);
    expect(CoverFlowGate.shouldFetch, isTrue);
  });

  test('滚动状态变化只在真正翻转时通知', () {
    var notifications = 0;
    CoverFlowGate.scrolling.addListener(() => notifications++);

    CoverFlowGate.setScrolling(true);
    expect(notifications, 1);
    CoverFlowGate.setScrolling(true); // 重复设置不该再通知
    expect(notifications, 1);
    CoverFlowGate.setScrolling(false);
    expect(notifications, 2);
  });

  test('一次只放一张：第二张必须等第一张 release', () {
    final a = CoverFlowGate.join();
    final b = CoverFlowGate.join();

    CoverFlowGate.request(a);
    CoverFlowGate.request(b);

    expect(a.granted, isTrue, reason: '队首就绪即放行');
    expect(b.granted, isFalse, reason: '一次只出一张');
    expect(CoverFlowGate.active, 1);
    expect(CoverFlowGate.queued, 1, reason: 'a 已出队，b 还在排队');

    CoverFlowGate.release(a);
    expect(b.granted, isTrue, reason: '前一张出完才轮到下一张');
    expect(CoverFlowGate.active, 1);

    CoverFlowGate.release(b);
    expect(CoverFlowGate.active, 0);
    expect(CoverFlowGate.queued, 0);
  });

  test('放行顺序 = 领票顺序，与谁先就绪无关', () {
    final a = CoverFlowGate.join();
    final b = CoverFlowGate.join();
    final c = CoverFlowGate.join();

    // 后领票的先就绪：仍然必须等 a、b。
    CoverFlowGate.request(c);
    CoverFlowGate.request(b);
    expect(a.granted, isFalse);
    expect(b.granted, isFalse);
    expect(c.granted, isFalse, reason: '队首未就绪，谁都不能超车');

    CoverFlowGate.request(a);
    expect(a.granted, isTrue);
    expect(b.granted, isFalse);

    CoverFlowGate.release(a);
    expect(b.granted, isTrue, reason: 'b 的票号比 c 小，先出');
    expect(c.granted, isFalse);

    CoverFlowGate.release(b);
    expect(c.granted, isTrue);
    CoverFlowGate.release(c);
  });

  test('滚动中不放行，停稳后自动续上', () {
    final a = CoverFlowGate.join();
    CoverFlowGate.setScrolling(true);
    CoverFlowGate.request(a);

    expect(a.granted, isFalse, reason: '滚动期一张都不出');
    expect(CoverFlowGate.active, 0);

    CoverFlowGate.setScrolling(false);
    expect(a.granted, isTrue, reason: '停稳即续上，不需要再 request 一次');
    CoverFlowGate.release(a);
  });

  test('release 幂等：重复释放不会放行第二张', () {
    final a = CoverFlowGate.join();
    final b = CoverFlowGate.join();
    CoverFlowGate.request(a);
    CoverFlowGate.request(b);

    CoverFlowGate.release(a);
    expect(b.granted, isTrue);
    CoverFlowGate.release(a); // 多余释放
    expect(CoverFlowGate.active, 1, reason: 'active 仍是被放行的 b');
    CoverFlowGate.release(b);
    expect(CoverFlowGate.active, 0);
  });

  test('放弃的票立刻让位（dispose / 换 url 不堵队列）', () {
    final a = CoverFlowGate.join();
    final b = CoverFlowGate.join();
    CoverFlowGate.request(a);
    CoverFlowGate.request(b);
    expect(a.granted, isTrue);

    CoverFlowGate.abandon(a); // 还没出图就被回收
    expect(b.granted, isTrue, reason: '下一张立刻顶上');
    CoverFlowGate.release(b);
    expect(CoverFlowGate.queued, 0);
  });

  test('没有封面地址的票不会卡住队首', () {
    final a = CoverFlowGate.join(); // 这张永不 request
    final b = CoverFlowGate.join();
    CoverFlowGate.abandon(a);
    CoverFlowGate.request(b);
    expect(b.granted, isTrue);
    CoverFlowGate.release(b);
  });

  test('一次只出一张：maxActive 恒为 1', () {
    expect(CoverFlowGate.maxActive, 1, reason: '用户要「一张张」，不是「两张并发」');
  });

  test('往回滚：后领票但位置更靠前的封面先出', () {
    // 模拟：先看到第 10 行，往回滚出第 3 行（新 build，票号更大）。
    final row10 = CoverFlowGate.join(order: 10);
    final row3 = CoverFlowGate.join(order: 3);

    CoverFlowGate.request(row10);
    CoverFlowGate.request(row3);

    expect(row3.granted, isTrue, reason: '顺序按书架位置，不按谁先 build');
    expect(row10.granted, isFalse);

    CoverFlowGate.release(row3);
    expect(row10.granted, isTrue);
    CoverFlowGate.release(row10);
  });

  test('续读卡 order:-1 排在最前（负数不破坏排序）', () {
    final cell0 = CoverFlowGate.join(order: 0);
    final recent = CoverFlowGate.join(order: -1);

    CoverFlowGate.request(cell0);
    CoverFlowGate.request(recent);

    expect(recent.granted, isTrue, reason: '置顶的续读卡先出图');
    expect(cell0.granted, isFalse);
    CoverFlowGate.release(recent);
    expect(cell0.granted, isTrue);
    CoverFlowGate.release(cell0);
  });

  group('不看位置：离屏的书照样出图（v1.26.14 撤掉可视窗口）', () {
    test('排在很后面的封面，前面没人挡着时立刻放行', () {
      // 第 300 格早就滑出屏幕了，但它仍然要出图 —— 用户口径是「不要在其他书
      // 远离屏幕了就关掉他封面的加载，一直在内存中」。
      final far = CoverFlowGate.join(order: 300);
      CoverFlowGate.request(far);
      expect(far.granted, isTrue, reason: '离屏不是不加载的理由');
      CoverFlowGate.release(far);
    });

    test('队列里混着离屏与在屏的，仍然按书架位置先后出图', () {
      final far = CoverFlowGate.join(order: 400);
      final onScreen = CoverFlowGate.join(order: 401);

      CoverFlowGate.request(far);
      CoverFlowGate.request(onScreen);

      // 一次一张：靠前的先出，靠后的等 —— 顺序与可见性无关。
      expect(far.granted, isTrue);
      expect(onScreen.granted, isFalse);
      CoverFlowGate.release(far);
      expect(onScreen.granted, isTrue);
      CoverFlowGate.release(onScreen);
    });

    test('离屏的票卡住也不会把在屏的堵死（超时后绪位先过）', () {
      final stuck = CoverFlowGate.join(order: 10); // 没 request = 没字节
      final ready = CoverFlowGate.join(order: 11);
      CoverFlowGate.request(ready);
      expect(ready.granted, isFalse, reason: '队首还没就绪，先给它宽限');
      // 宽限由 overdueMs 定时器触发，这里直接验证「没有窗口这回事」：
      // 只要前面那张没就绪，后面就排在它后面，而不是被判定成不可见。
      expect(CoverFlowGate.headId, 10);
      CoverFlowGate.abandon(stuck);
      expect(ready.granted, isTrue);
      CoverFlowGate.release(ready);
    });
  });
}
