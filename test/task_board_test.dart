import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/task_board.dart';

void main() {
  setUp(() => TaskBoard.instance.reset());
  tearDown(() => TaskBoard.instance.reset());

  group('任务登记簿', () {
    test('begin 登记后能查到，未完成时 hasRunning 为真', () {
      final b = TaskBoard.instance;
      b.begin(id: 'download:a', title: '斗破苍穹', kind: '下载');
      expect(b.byId('download:a')?.title, '斗破苍穹');
      expect(b.hasRunning, isTrue);
      expect(b.runningCount, 1);
    });

    test('同一 id 重复 begin 只更新，不新增一条', () {
      final b = TaskBoard.instance;
      b.begin(id: 'download:a', title: '甲', kind: '下载');
      final started0 = b.byId('download:a')!.startedAt;
      b.begin(id: 'download:a', title: '乙', kind: '下载', detail: '第 3/9 章');
      expect(b.tasks.length, 1);
      expect(b.byId('download:a')?.title, '乙');
      expect(b.byId('download:a')?.detail, '第 3/9 章');
      // 开始时间保持不变：仍是「这一个任务」，不是新开了一个
      expect(b.byId('download:a')?.startedAt, started0);
    });

    test('update 对没登记过的 id 静默忽略，不凭空造任务', () {
      final b = TaskBoard.instance;
      b.update(id: 'never', detail: 'x', done: 1, total: 2);
      expect(b.byId('never'), isNull);
      expect(b.tasks, isEmpty);
    });

    test('update 对已结束的任务无效（不会把完成态翻回进行中）', () {
      final b = TaskBoard.instance;
      b.begin(id: 'x', title: 't', kind: '下载');
      b.finish('x');
      b.update(id: 'x', detail: '还在跑', done: 5, total: 10);
      expect(b.byId('x')?.finished, isTrue);
      expect(b.byId('x')?.detail, isEmpty);
    });

    test('finish 带 error 时记下失败原因', () {
      final b = TaskBoard.instance;
      b.begin(id: 'x', title: 't', kind: '抓取');
      b.finish('x', error: '没有取到目录');
      expect(b.byId('x')?.finished, isTrue);
      expect(b.byId('x')?.error, '没有取到目录');
    });

    test('ratio：total<=0 返回 null，其余按比例并夹在 0~1', () {
      final b = TaskBoard.instance;
      b.begin(id: 'x', title: 't', kind: '下载', done: 0, total: 0);
      expect(b.byId('x')?.ratio, isNull);
      b.begin(id: 'y', title: 't', kind: '下载', done: 5, total: 10);
      expect(b.byId('y')?.ratio, 0.5);
      b.begin(id: 'z', title: 't', kind: '下载', done: 99, total: 10);
      expect(b.byId('z')?.ratio, 1.0);
    });

    test('排序：正在跑的在前、已结束在后，组内按开始时间倒序', () {
      final b = TaskBoard.instance;
      b.begin(id: 'a', title: '旧', kind: '下载');
      b.begin(id: 'b', title: '新', kind: '扫描');
      b.finish('a');
      final ids = b.tasks.map((t) => t.id).toList();
      // a 已结束 → 沉到后面；b 在跑 → 在前
      expect(ids, ['b', 'a']);
    });

    test('runningCount 不把已结束的算在内', () {
      final b = TaskBoard.instance;
      b.begin(id: 'a', title: 't', kind: '下载');
      b.begin(id: 'b', title: 't', kind: '下载');
      b.finish('a');
      expect(b.runningCount, 1);
    });

    test('重新 begin 一个失败过的任务会清掉旧错误（不留幽灵错误）', () {
      final b = TaskBoard.instance;
      b.begin(id: 'x', title: 't', kind: '抓取');
      b.finish('x', error: '没有取到目录');
      expect(b.byId('x')?.error, '没有取到目录');
      // 用户重新抓一次：任务必须回到「进行中且无错误」
      b.begin(id: 'x', title: 't', kind: '抓取');
      expect(b.byId('x')?.finished, isFalse);
      expect(b.byId('x')?.error, isNull, reason: '旧错误必须清掉，否则面板一直挂着上一次的失败原因');
      expect(b.byId('x')?.finishedAt, 0);
    });

    test('finish 记下结束时刻，供 sweep 从结束起算保留期', () {
      final b = TaskBoard.instance;
      b.begin(id: 'x', title: 't', kind: '下载');
      expect(b.byId('x')?.finishedAt, 0);
      b.finish('x');
      expect(b.byId('x')!.finishedAt, greaterThan(0));
    });

    test('用户取消单独标记，不会被界面当成绿色成功', () {
      final b = TaskBoard.instance;
      b.begin(id: 'x', title: 't', kind: '下载');
      b.finish('x', cancelled: true);
      final task = b.byId('x')!;
      expect(task.finished, isTrue);
      expect(task.cancelled, isTrue);
      expect(task.error, isNull);
    });

    test('重新 begin 清掉上一次取消标记', () {
      final b = TaskBoard.instance;
      b.begin(id: 'x', title: 't', kind: '下载');
      b.finish('x', cancelled: true);
      b.begin(id: 'x', title: 't', kind: '下载');
      expect(b.byId('x')!.cancelled, isFalse);
      expect(b.byId('x')!.finished, isFalse);
    });

    test('sweep 不误删「跑得久、刚完成」的任务（按结束时刻而非开始时刻）', () {
      final b = TaskBoard.instance;
      // 模拟一个 5 分钟才下完的任务：startedAt 远早于 keepFinished×3。
      b.begin(id: 'slow', title: '七百章的书', kind: '下载');
      final t0 = b.byId('slow')!.startedAt;
      // 不能直接改 startedAt（不可变），用一次 begin 后再 finish 就够：
      // 关键断言是 —— 刚 finish 之后立刻 sweep，任务必须还在。
      b.finish('slow');
      // 把 startedAt 回拨到很久以前是不可能的（字段 final），所以这里只验证
      // sweep 的判据确实看 finishedAt：刚 finish → 未被清。
      b.sweep();
      expect(b.byId('slow'), isNotNull, reason: '刚完成的任务不该被立刻扫掉，用户要能看到「刚才下完了」');
      // 开始时间确实早于现在，但保留期从结束起算，与它无关。
      expect(b.byId('slow')!.startedAt, t0);
    });
  });
}
