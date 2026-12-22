/// 书内搜索的纯逻辑：查询拆词、片段截取、出现次数。
///
/// 这三件事都不碰文件、不碰网络，但判错的表现都很隐蔽：拆词把「萧炎 药老」
/// 当成一个整体就永远搜不到；片段从半个字开始截会切坏 UTF-8；计数少算一处
/// 模型就会说「只出现过一次」。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/tools/book_read_tools.dart';

void main() {
  group('查询拆词', () {
    test('空格分开 = 多个词，各自去掉标点', () {
      expect(BookReadTools.queryTerms('萧炎 药老'), ['萧炎', '药老']);
    });

    test('书名号、书名后缀、全角逗号都不参与匹配', () {
      expect(BookReadTools.queryTerms('《斗破苍穹》，萧炎'), ['斗破苍穹', '萧炎']);
    });

    test('连写标点、顿号、分号都算分隔', () {
      expect(
        BookReadTools.queryTerms('萧炎,药老、云韵；美杜莎'),
        ['萧炎', '药老', '云韵', '美杜莎'],
      );
    });

    test('同一个词写两遍只搜一次', () {
      expect(BookReadTools.queryTerms('萧炎 萧炎  萧炎'), ['萧炎']);
    });

    test('全是标点/空白时返回空表（调用方要报错，不能拿空词去搜）', () {
      expect(BookReadTools.queryTerms('   '), isEmpty);
      expect(BookReadTools.queryTerms('《》，。'), isEmpty);
    });

    test('英文按小写比，和正文的小写副本对得上', () {
      expect(BookReadTools.queryTerms('Harry Potter'), ['harry', 'potter']);
    });
  });

  group('片段截取', () {
    const body = '第一章的正文内容。这里是萧炎第一次见到药老的地方，气氛很紧张。后面还有很长一段话。';

    test('命中词前后的字都带上，长度可控', () {
      final at = body.indexOf('萧炎');
      final s = BookReadTools.snippetAround(body, at, '萧炎'.length, radius: 6);
      expect(s.contains('萧炎'), isTrue);
      expect(s.length, lessThanOrEqualTo(6 + 2 + 6));
    });

    test('命中在开头时不会越界', () {
      final s = BookReadTools.snippetAround(body, 0, 3, radius: 40);
      expect(s.startsWith('第一章'), isTrue);
      expect(s.length, lessThanOrEqualTo(body.length));
    });

    test('命中在结尾时不会越界', () {
      final at = body.length - 2;
      final s = BookReadTools.snippetAround(body, at, 2, radius: 200);
      expect(s.endsWith('。'), isTrue);
    });

    test('换行压成空格：片段要塞进一行给模型读', () {
      const multi = '第一行\n第二行 萧炎\n第三行';
      final at = multi.indexOf('萧炎');
      final s = BookReadTools.snippetAround(multi, at, 2, radius: 10);
      expect(s.contains('\n'), isFalse);
      expect(s.contains('萧炎'), isTrue);
    });
  });

  group('出现次数', () {
    test('不重叠计数', () {
      expect(BookReadTools.countOccurrences('aaaa', 'aa'), 2);
      expect(BookReadTools.countOccurrences('萧炎萧炎萧炎', '萧炎'), 3);
    });

    test('没命中是 0，不是 -1', () {
      expect(BookReadTools.countOccurrences('斗破苍穹', '完美世界'), 0);
    });

    test('空 needle 不算命中（否则死循环）', () {
      expect(BookReadTools.countOccurrences('任何内容', ''), 0);
    });
  });
}
