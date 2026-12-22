import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/config/scroll_follow.dart';

/// 对话页「跟随输出 / 别拽我」的判据。
///
/// 这一条判错，症状是用户报的「上滑看历史，模型还在输出就一路把我拖回底部」；
/// 判太宽（容差给大），症状是小圆钮永远不出现、上滑根本停不住。
void main() {
  test('贴底：下方没得滚了', () {
    expect(sticksToBottom(0), isTrue);
  });

  test('容差边界是闭区间：正好 28 还算贴底，28.1 就不算', () {
    expect(sticksToBottom(28), isTrue);
    expect(sticksToBottom(28.1), isFalse);
  });

  test('差几像素（异步内容把列表又撑长了一点）仍算贴底', () {
    // 封面卡 / 代码块这类异步定高的内容落地后，jumpTo 的位置往往差 3~6dp。
    for (final d in [1.0, 3.5, 6.0, 12.0, 27.5]) {
      expect(sticksToBottom(d), isTrue, reason: '差 $d dp 应视为仍在跟随');
    }
  });

  test('上滑看历史：下方剩一大截，不再跟随', () {
    expect(sticksToBottom(120), isFalse);
    expect(sticksToBottom(900), isFalse);
  });

  test('越界回弹（负数）算贴底：手还按在底部，松手就回去', () {
    // iOS Bouncing 物理下 pixels 会超过 maxScrollExtent，extentAfter 为负。
    // 这时若判成「离开底部」，模型在回弹那一瞬间吐的字就不再跟随，
    // 用户会看到内容停在离底部几十像素的地方不动。
    expect(sticksToBottom(-8), isTrue);
    expect(sticksToBottom(-64), isTrue);
  });

  test('容差可覆盖（平板/超大字号下想要更松或更紧）', () {
    expect(sticksToBottom(40, slack: 48), isTrue);
    expect(sticksToBottom(40, slack: 24), isFalse);
  });

  test('默认容差锁在 28：调大会让「永远贴底」，整条上滑就失效了', () {
    expect(kStickSlack, 28);
  });
}
