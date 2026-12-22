/// 实时工具卡退场规则（v1.26.82）。
///
/// 实时层漏一张卡，时间线里就会出现「同一张卡出现两次」；清多了，正在跑的
/// 那一步会凭空消失（用户以为任务卡死）。两头都不许错，所以抽成纯函数钉住。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/core/live_tools_trim.dart';

void main() {
  group('keepLiveTools', () {
    test('全部已有结果 → 一张不留（换阶段时实时层清空）', () {
      expect(
        keepLiveTools([
          for (final _ in [0, 1, 2]) true,
        ]),
        isEmpty,
      );
    });

    test('全部还没结果 → 全部保留（正在执行的那几步不能消失）', () {
      expect(keepLiveTools([false, false, false]), [0, 1, 2]);
    });

    test('混合：只收有结果的，保留顺序不变', () {
      // 0 已完成、1 在跑、2 已完成、3 在跑
      expect(keepLiveTools([true, false, true, false]), [1, 3]);
    });

    test('第一个还在跑、后面都完成 → 只留第一个', () {
      expect(keepLiveTools([false, true, true]), [0]);
    });

    test('最后一个还在跑 → 只留最后一个（长任务常见：扒完才收）', () {
      expect(keepLiveTools([true, true, false]), [2]);
    });

    test('空列表 → 空列表', () {
      expect(keepLiveTools(const []), isEmpty);
    });
  });

  group('keepUnsettledLiveTools（v1.26.85 交棒判据）', () {
    test('已落盘的 callId → 不画（历史卡接手，避免同一张卡出现两遍）', () {
      expect(
        keepUnsettledLiveTools(['c1', 'c2'], {'c1', 'c2'}),
        isEmpty,
        reason: 'toolResult 先到、append 后到，两次通知之间不能两张都画',
      );
    });

    test('还没落盘 → 照常画（那是正在执行的那一步）', () {
      expect(keepUnsettledLiveTools(['c1'], const <String>{}), [0]);
    });

    test('混着来：只留没落盘的，顺序不变', () {
      expect(
        keepUnsettledLiveTools(['c1', 'c2', 'c3', 'c4'], {'c2', 'c4'}),
        [0, 2],
      );
    });

    test('callId 为 null / 空串 → 保留（没有身份就不敢判它已落盘）', () {
      expect(keepUnsettledLiveTools([null, ''], {'c1'}), [0, 1]);
    });

    test('空列表 → 空列表', () {
      expect(keepUnsettledLiveTools(const [], {'c1'}), isEmpty);
    });
  });
}