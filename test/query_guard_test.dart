/// 检索词守卫的测试。
///
/// 守的是用户实测报的那件事：书名「恶役少爷怎么可能会是圣女」被拆成「恶」发出去，
/// 回来一屏汉字条目。工具层必须在发出请求之前就拦住，并把原话退回去。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:moyue_reader/assistant/search/query_guard.dart';

void main() {
  group('judge', () {
    test('完整书名通过', () {
      expect(QueryGuard.ok('恶役少爷怎么可能会是圣女'), isTrue);
      expect(QueryGuard.judge('恶役少爷怎么可能会是圣女'), QueryVerdict.ok);
    });

    test('两字书名通过（三体 / 活着 / 斗罗）', () {
      expect(QueryGuard.ok('三体'), isTrue);
      expect(QueryGuard.ok('活着'), isTrue);
    });

    test('单字被拦：一个汉字、一个字母、一个数字都算', () {
      expect(QueryGuard.judge('恶'), QueryVerdict.single);
      expect(QueryGuard.judge('A'), QueryVerdict.single);
      expect(QueryGuard.judge('7'), QueryVerdict.single);
    });

    test('带书名号的单字也算单字（《恶》不该放行）', () {
      expect(QueryGuard.judge('《恶》'), QueryVerdict.single);
      expect(QueryGuard.judge('「恶」'), QueryVerdict.single);
    });

    test('空 / 纯标点', () {
      expect(QueryGuard.judge(''), QueryVerdict.empty);
      expect(QueryGuard.judge('   '), QueryVerdict.empty);
      expect(QueryGuard.judge('《》'), QueryVerdict.punctuationOnly);
      expect(QueryGuard.judge('——'), QueryVerdict.punctuationOnly);
    });

    test('日文 / 韩文书名照样计数', () {
      expect(QueryGuard.ok('제12장 아침'), isTrue);
      expect(QueryGuard.ok('この素晴らしい世界'), isTrue);
    });

    test('null 当空处理', () {
      expect(QueryGuard.judge(null), QueryVerdict.empty);
    });
  });

  group('拒绝话术', () {
    test('单字拒绝里必须出现「整串」和用户原话', () {
      final msg = QueryGuard.rejectMessage(
        '恶',
        original: '帮我下载恶役少爷怎么可能会是圣女',
      );
      expect(msg, contains('1 个字'));
      expect(msg, contains('整串'));
      expect(msg, contains('帮我下载恶役少爷怎么可能会是圣女'));
    });

    test('没有用户原话时也能给出可执行的改法', () {
      final msg = QueryGuard.rejectMessage('恶');
      expect(msg, contains('整串'));
      expect(msg, isNot(contains('null')));
    });

    test('用户真在问一个字时，给的是「字 + 拼音」这种写法', () {
      final msg = QueryGuard.rejectMessage('饕', original: '饕怎么读');
      expect(msg, contains('饕 拼音'));
      expect(msg, isNot(contains('书名整串')));
    });

    test('asksAboutChar 只认「问字」的短语', () {
      expect(QueryGuard.asksAboutChar('饕怎么读'), isTrue);
      expect(QueryGuard.asksAboutChar('恶字什么意思'), isTrue);
      expect(QueryGuard.asksAboutChar('帮我下载恶役少爷'), isFalse);
      expect(QueryGuard.asksAboutChar(''), isFalse);
    });
  });
}
