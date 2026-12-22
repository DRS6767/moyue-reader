import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/listen_detach.dart';

void main() {
  group('ListenDetach.sessionAlive', () {
    bool check({
      bool mine = true,
      bool stopped = false,
      bool playing = true,
      bool building = false,
      bool hasSession = true,
    }) =>
        ListenDetach.sessionAlive(
          mine: mine,
          stopped: stopped,
          playing: playing,
          building: building,
          hasSession: hasSession,
        );

    test('本书会话正在播 → 活着', () {
      expect(check(), isTrue);
    });

    test('停止后不算活着（胶囊必须收起）', () {
      expect(check(stopped: true), isFalse);
    });

    test('别的书的会话不算', () {
      expect(check(mine: false), isFalse);
    });

    test('暂停 / 合成中仍算会话活着（胶囊收起与否由「暂停且面板已关」决定）', () {
      // 暂停不算「关闭听书」：用户可能只在面板里暂停一下，或关掉面板但
      // 后台仍在播。这里只判会话还在不在，别在这里收紧。
      expect(check(playing: false), isTrue); // hasSession 兜底
      expect(check(playing: false, hasSession: false, building: true), isTrue);
      expect(
        check(playing: false, building: false, hasSession: false),
        isFalse,
      );
    });
  });

  group('ListenDetach.closedForReading — 收起胶囊的判据', () {
    bool closed({
      bool playing = true,
      bool building = false,
      bool sheetOpen = true,
    }) =>
        ListenDetach.closedForReading(
          playing: playing,
          building: building,
          sheetOpen: sheetOpen,
        );

    test('暂停 + 面板关 → 关闭，胶囊收起（不挡正文）', () {
      expect(closed(playing: false, sheetOpen: false), isTrue);
    });

    test('关掉面板但后台还在播 → 不算关闭，胶囊继续显示（边听边读靠它跳回）', () {
      expect(closed(playing: true, sheetOpen: false), isFalse);
    });

    test('在面板里暂停、面板还开着 → 不算关闭，胶囊继续显示', () {
      expect(closed(playing: false, sheetOpen: true), isFalse);
    });

    test('合成中即便面板关了也不收起', () {
      expect(closed(playing: false, building: true, sheetOpen: false), isFalse);
    });
  });

  group('ListenDetach 状态机', () {
    test('会话不活着时翻页不脱离', () {
      final d = ListenDetach();
      expect(d.onUserPaging(false), isFalse);
      expect(d.detached, isFalse);
      expect(d.shouldShow(true), isFalse);
    });

    test('播着的时候手动翻页 → 脱离，胶囊出现', () {
      final d = ListenDetach();
      expect(d.onUserPaging(true), isTrue);
      expect(d.detached, isTrue);
      expect(d.shouldShow(true), isTrue);
    });

    test('重复翻页只触发一次状态变化（不会每页都 setState）', () {
      final d = ListenDetach();
      expect(d.onUserPaging(true), isTrue);
      expect(d.onUserPaging(true), isFalse);
      expect(d.onUserPaging(true), isFalse);
    });

    test('点「原进度」/「从本页听」恢复跟页', () {
      final d = ListenDetach();
      d.onUserPaging(true);
      d.reset();
      expect(d.detached, isFalse);
      expect(d.shouldShow(true), isFalse);
      // 归位后再次翻页仍可重新脱离
      expect(d.onUserPaging(true), isTrue);
    });

    test('朗读停止后胶囊隐藏，即便状态没来得及 reset', () {
      final d = ListenDetach();
      d.onUserPaging(true);
      expect(d.shouldShow(false), isFalse);
    });
  });

  group('firstLineAtOffset', () {
    test('连续空段的起点相同，定位到最后一个相同的起点', () {
      const starts = [1, 1, 1, 5, 7, 7];
      expect(firstLineAtOffset(starts, 1), 2);
      expect(firstLineAtOffset(starts, 4), 2);
      expect(firstLineAtOffset(starts, 7), 5);
    });

    test('空表返回 0', () {
      expect(firstLineAtOffset(const [], 100), 0);
    });

    test('页起点正好等于某段起点 → 就是那一段', () {
      const starts = [0, 32, 70, 105];
      expect(firstLineAtOffset(starts, 0), 0);
      expect(firstLineAtOffset(starts, 32), 1);
      expect(firstLineAtOffset(starts, 70), 2);
      expect(firstLineAtOffset(starts, 105), 3);
    });

    test('页从段落中间切开 → 返回包含该偏移的那一段', () {
      const starts = [0, 32, 70, 105];
      expect(firstLineAtOffset(starts, 40), 1);
      expect(firstLineAtOffset(starts, 99), 2);
      expect(firstLineAtOffset(starts, 500), 3);
    });

    test('负数偏移也安全', () {
      expect(firstLineAtOffset(const [0, 32, 70], -5), 0);
    });
  });
}
