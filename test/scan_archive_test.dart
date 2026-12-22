/// 【v1.26.89】扫描归档：界面清屏不能把「扫过什么」一起抹掉。
///
/// 用户实测：`search_novels` 刚返回 `pending=12`，紧接着 `novel_scan_status`
/// 说「这个对话里没有后台扫描任务」—— 因为状态只存在会被 `clearScanUi()`
/// 清掉的那组界面字段里。这里钉住「清屏之后还查得到」。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/web_novel_service.dart';

void main() {
  final svc = WebNovelService.instance;

  setUp(() => svc.clearScanUi());

  test('开扫即归档：sessionId 能查到正在跑的任务', () {
    svc.debugSeedScan(
      keyword: '诡秘之主',
      sessionId: 'a',
      running: true,
      total: 2000,
      scanned: 300,
      added: 12,
    );
    final s = svc.scanFor('a');
    expect(s, isNotNull);
    expect(s!.keyword, '诡秘之主');
    expect(s.running, isTrue);
    expect(s.pending, 1700);
    expect(s.stateLabel, '正在扫');
  });

  test('界面清屏（发下一句时）之后，归档还在', () {
    svc.debugSeedScan(
      keyword: '诡秘之主',
      sessionId: 'a',
      running: false,
      done: true,
      total: 2000,
      scanned: 2000,
      added: 30,
      stopReason: 'auto',
    );
    svc.clearScanUi(sessionId: 'a');
    final s = svc.scanFor('a');
    expect(s, isNotNull, reason: '清的是界面状态，不是事实');
    expect(s!.running, isFalse);
    expect(s.done, isTrue);
    expect(s.stopReason, 'auto');
    expect(s.scanned, 2000);
    expect(s.stateLabel, '已结束');
  });

  test('别的会话查不到这一段（不串会话）', () {
    svc.debugSeedScan(keyword: '书甲', sessionId: 'a', running: true, total: 10);
    expect(svc.scanFor('b'), isNull);
  });

  test('pending 不会出现负数（扫过的源比总数还多的老数据）', () {
    svc.debugSeedScan(
      keyword: 'x',
      sessionId: 'a',
      running: true,
      total: 10,
      scanned: 15,
    );
    expect(svc.scanFor('a')!.pending, 0);
  });
}
