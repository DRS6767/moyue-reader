import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/content_cleaner.dart';
import 'package:moyue_reader/assistant/search/chapter_compare.dart';

void main() {
  group('ContentCleaner · 正文广告清洗', () {
    test('行内网址被剃掉，正文原样保留', () {
      final out = ContentCleaner.clean(
        '他握紧了剑柄。\n'
        '更多章节请访问 www.biquge79.com 阅读\n'
        '远处传来马蹄声。',
      );
      expect(out.contains('www.biquge79.com'), isFalse);
      expect(out.contains('他握紧了剑柄。'), isTrue);
      expect(out.contains('远处传来马蹄声。'), isTrue);
      // 「更多章节请访问」不是整行推广（以「更多」开头），网址剃完只剩它
      expect(out.contains('更多章节请访问'), isTrue);
    });

    test('整行推广被删掉', () {
      final out = ContentCleaner.clean(
        '第一章 雪夜\n'
        '一秒记住【笔趣阁】\n'
        '风从北面吹进来。\n'
        '本章未完，请点击下一页继续阅读\n'
        '（本章完）',
      );
      expect(out, '第一章 雪夜\n风从北面吹进来。');
    });

    test('正文里真出现「求收藏」的长句不误删', () {
      const body = '他笑着说，这一章写得很累，如果各位看官觉得还行，'
          '就求收藏求推荐票支持一下作者吧，后面还有更精彩的剧情等着大家。';
      final out = ContentCleaner.clean(body);
      expect(out, body);
    });

    test('用户自定义正则生效，非法正则不炸', () {
      final out = ContentCleaner.clean(
        '正文本行。\n'
        '【作者的话】今晚加更\n',
        userRules: ['^【作者的话】', '((((坏正则'],
      );
      expect(out, '正文本行。');
    });

    test('裸域名也剃，小数与普通英文不受影响', () {
      final out = ContentCleaner.clean(
        '比例是 3.5 倍，see you later。\n'
        '本站地址 abc123.net/read 请收藏',
      );
      expect(out.contains('3.5'), isTrue);
      expect(out.contains('see you later'), isTrue);
      expect(out.contains('abc123.net'), isFalse);
    });

    test('compile 支持 ## 前缀与 /…/ 包裹', () {
      expect(ContentCleaner.compile('##广告')?.hasMatch('这是广告'), isTrue);
      expect(ContentCleaner.compile('/广[告吿]/')?.hasMatch('广告'), isTrue);
      expect(ContentCleaner.compile('((('), isNull);
    });

    test('合并推广正则后各类整行推广仍全部剔除', () {
      final out = ContentCleaner.clean(
        '正文一。\n'
        '一秒记住本站\n'
        '手机用户请浏览 m.xx.com\n'
        '本章未完\n'
        '（本章完）\n'
        '（本章已完结）\n'
        '百度搜索 书名\n'
        '求收藏\n'
        '最新章节地址\n'
        '正文二。',
      );
      expect(out, '正文一。\n正文二。');
      expect(ContentCleaner.isPromoLine('正文里提到求收藏但整句很长不会被误判'), isFalse);
      expect(ContentCleaner.isPromoLine('请记住本站${'a' * 50}'), isFalse);
    });

    test('stripUrls 无点号但含 :// 的地址也要剃，普通文本原样', () {
      expect(ContentCleaner.stripUrls('请看 HTTP://LOCALHOST 结尾'), '请看 结尾');
      expect(ContentCleaner.stripUrls('比例 3.5 倍'), '比例 3.5 倍');
      expect(ContentCleaner.stripUrls('： 正文没有网址'), '正文没有网址');
    });

    test('validUserRules 只保留 Dart 编译通过的规则，供 native 判断是否回落', () {
      ContentCleaner.applyUserRules([
        '^【作者的话】',
        '((((坏正则',
        r'第(?=\d)章',
        '   ',
      ]);
      expect(
        ContentCleaner.validUserRules,
        ['^【作者的话】', r'第(?=\d)章'],
        reason: 'lookahead 在 Dart 合法、Rust 不支持，必须继续传给 native 以触发回落',
      );
      ContentCleaner.applyUserRules(const []);
      expect(ContentCleaner.validUserRules, isEmpty);
    });
  });

  group('CompareVerdict · 不按正版章数一票否决', () {
    AuthorityToc authority(int count) => AuthorityToc(
          sourceName: '番茄',
          bookName: '恶役少爷',
          count: count,
          titles: const [],
        );

    test('盗版 500 章 / 正版 800 章，标题都对得上 → 不拦', () {
      final v = CompareVerdict(
        authority: authority(800),
        scrapedCount: 500,
        samples: const [
          SampleCheck(0, '第一章 雪夜', '第一章 雪夜', true),
          SampleCheck(1, '第二章 来客', '第二章 来客', true),
          SampleCheck(2, '第三章 旧事', '第三章 旧事', true),
          SampleCheck(3, '第四章 出门', '第四章 出门', true),
        ],
      );
      expect(v.ratio, lessThan(0.70));
      expect(v.blocked, isFalse, reason: '章数少只该提示，不该拦');
      expect(v.short, isTrue, reason: '仍要提醒用户这站更新慢');
    });

    test('标题大面积错位 → 拦', () {
      final v = CompareVerdict(
        authority: authority(300),
        scrapedCount: 290,
        samples: const [
          SampleCheck(0, '第一章 雪夜', '第一章 剑来', false),
          SampleCheck(1, '第二章 来客', '第二章 问道', false),
          SampleCheck(2, '第三章 旧事', '第三章 下山', false),
          SampleCheck(3, '第四章 出门', '第四章 归途', false),
        ],
      );
      expect(v.blocked, isTrue);
    });

    test('权威源章数太少（新书）不参与判断', () {
      final v = CompareVerdict(authority: authority(12), scrapedCount: 5);
      expect(v.blocked, isFalse);
    });
  });
}
