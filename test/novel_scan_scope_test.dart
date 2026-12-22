/// 后台「全源扫描」的进度卡必须**按会话归属**。
///
/// 用户报的现象：一个对话里跑完的扫描，切到别的、不相干的对话，那条
/// 「全源扫描已结束」的卡片还挂在那里。根因是 `WebNovelService` 是全局单例，
/// 扫描状态没有归属，而进度卡组件在**每个**对话页里都渲染。
///
/// 修法：扫描记住发起它的会话 id（`scanSessionId`），只有这个会话才显示
/// 那条卡 / 才能用 `novel_scan_status` 问到它。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/web_novel_service.dart';

void main() {
  final s = WebNovelService.instance;

  tearDown(() {
    // 复位，避免影响别的用例（单例是全局的）
    s.debugSeedScan(keyword: '', sessionId: '');
  });

  test('没有扫描任务时，任何会话都判不属于自己', () {
    s.debugSeedScan(keyword: '', sessionId: '');
    expect(s.scanBelongsTo('A'), isFalse);
    expect(s.scanBelongsTo(null), isFalse);
  });

  test('扫描归属 A：只有 A 显示，B 不显示（核心回归）', () {
    s.debugSeedScan(keyword: '遮天', sessionId: 'A', running: false, done: true);
    expect(s.scanBelongsTo('A'), isTrue, reason: '发起它的那个对话要显示');
    expect(s.scanBelongsTo('B'), isFalse, reason: '别的对话不该看到这条卡');
    expect(s.scanBelongsTo(null), isFalse);
  });

  test('无归属的老状态（scanSessionId 为空）保守不显示', () {
    s.debugSeedScan(keyword: '旧任务', sessionId: '', running: true, total: 10);
    expect(s.scanBelongsTo('A'), isFalse);
    expect(s.scanBelongsTo(null), isFalse);
    expect(s.scanBelongsTo(''), isFalse);
  });

  // 【v1.26.29】用户要「全源扫描已结束后，在一个会话内发起下一次提问就不要
  // 再出现了」，还要「所有后台任务都能手动停止」，且「已经够多了别空转」。
  group('扫描收尾 / 手动停止 / 自主收工（v1.26.29）', () {
    test('clearScanUi 清掉指定会话的结束态卡（下一轮提问不再显示）', () {
      s.debugSeedScan(keyword: '遮天', sessionId: 'A', done: true);
      expect(s.scanKeyword, '遮天');
      s.clearScanUi(sessionId: 'A');
      expect(s.scanKeyword, isEmpty, reason: '清掉后卡彻底消失');
      expect(s.scanBelongsTo('A'), isFalse);
    });

    test('clearScanUi 不误清别的会话的任务', () {
      s.debugSeedScan(keyword: '遮天', sessionId: 'A', running: true, total: 5);
      s.clearScanUi(sessionId: 'B');
      expect(s.scanKeyword, '遮天', reason: 'B 清不动 A 的任务');
      expect(s.scanBelongsTo('A'), isTrue);
    });

    test('stopScan 在跑到一半时置停止原因，界面据此收卡', () {
      s.debugSeedScan(keyword: '遮天', sessionId: 'A', running: true, total: 100);
      expect(s.scanning, isTrue);
      s.stopScan(reason: 'user');
      expect(s.scanStopReason, 'user');
    });

    test('stopScan 对空闲是空操作（不会伪造停止原因）', () {
      s.debugSeedScan(keyword: '', sessionId: '');
      s.stopScan(reason: 'user');
      expect(s.scanStopReason, isEmpty);
    });

    test('自主收工的原因可被识别（scanStoppedEnough）', () {
      s.debugSeedScan(
        keyword: '遮天',
        sessionId: 'A',
        done: true,
        stopReason: 'auto',
      );
      expect(s.scanStoppedEnough, isTrue);
      s.debugSeedScan(keyword: '遮天', sessionId: 'A', done: true, stopReason: 'budget');
      expect(s.scanStoppedEnough, isFalse);
    });
  });
}
