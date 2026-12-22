import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/tts/speech_lang.dart';

void main() {
  group('detectSpeechLang', () {
    test('纯中文判中文', () {
      expect(detectSpeechLang('他推开门，看见雨还在下。'), SpeechLang.zh);
    });

    test('纯英文判英文', () {
      expect(
        detectSpeechLang('She opened the door and looked outside.'),
        SpeechLang.en,
      );
    });

    test('中文里夹一个英文单词仍是中文', () {
      // 这是最重要的一条：不能因为出现一个 iPhone 就整句换英文音色
      expect(detectSpeechLang('他掏出 iPhone 看了一眼时间。'), SpeechLang.zh);
      expect(detectSpeechLang('她回了句 OK，然后继续往前走。'), SpeechLang.zh);
    });

    test('英文里夹一个中文词仍是英文', () {
      expect(
        detectSpeechLang('He whispered "再见" and walked away.'),
        SpeechLang.en,
      );
    });

    test('整段英文为主时判英文（中文只剩人名）', () {
      expect(
        detectSpeechLang(
          'Mr. Chen said that the deal was off, and nobody argued with him.',
        ),
        SpeechLang.en,
      );
    });

    test('数字与标点不参与分母', () {
      // 「1984」四个数字若算进分母，汉字占比会被压到 40% 以下而误判
      expect(detectSpeechLang('1984 年，他 30 岁。'), SpeechLang.zh);
      expect(detectSpeechLang('1. 2. 3. 4.'), SpeechLang.zh);
    });

    test('纯标点按中文兜底', () {
      expect(detectSpeechLang('……'), SpeechLang.zh);
      expect(detectSpeechLang(''), SpeechLang.zh);
    });

    test('日文假名够多判日文', () {
      expect(
        detectSpeechLang('彼はドアを開けて、外を見ました。'),
        SpeechLang.ja,
      );
    });

    test('韩文谚文够多判韩文', () {
      expect(detectSpeechLang('그는 문을 열고 밖을 바라보았다.'), SpeechLang.ko);
    });

    test('中文里夹一个日文词不判日文', () {
      // 汉字 15 个、假名 3 个（ありがとう = 5 个字符，但中文句子本身长）——
      // 假名既不到汉字的半数，占比也远低于 18%，应留在中文
      expect(
        detectSpeechLang('他站在门口低声说了句谢谢，然后转身走进雨里。'),
        SpeechLang.zh,
      );
      // 真正的「中文夹日文单词」：汉字多、假名只是一小段
      expect(
        detectSpeechLang('他把「ありがとう」这四个字写在纸上，反复看了很久很久。'),
        SpeechLang.zh,
      );
    });
  });

  group('inspectLang', () {
    test('分类计数互不重叠', () {
      final v = inspectLang('abc 中文 123');
      expect(v.enChars, 3);
      expect(v.zhChars, 2);
      expect(v.total, 5); // 数字与空格不算
    });

    test('ratio 是主语言占比', () {
      // 「中文中文中文中文」= 8 个汉字，+ abcdef 6 个字母 = 14
      final v = inspectLang('中文中文中文中文abcdef');
      expect(v.zhChars, 8);
      expect(v.enChars, 6);
      expect(v.total, 14);
      expect(v.ratio, closeTo(8 / 14, 1e-9));
    });
  });

  group('SpeechLang', () {
    test('locale 对应关系', () {
      expect(SpeechLang.zh.locale, 'zh-CN');
      expect(SpeechLang.en.locale, 'en-US');
      expect(SpeechLang.ja.locale, 'ja-JP');
      expect(SpeechLang.ko.locale, 'ko-KR');
    });

    test('fromLocale 认地区变体', () {
      expect(SpeechLang.fromLocale('zh-HK'), SpeechLang.zh);
      expect(SpeechLang.fromLocale('zh-TW'), SpeechLang.zh);
      expect(SpeechLang.fromLocale('en-GB'), SpeechLang.en);
      expect(SpeechLang.fromLocale('ja-JP'), SpeechLang.ja);
      expect(SpeechLang.fromLocale('ko-KR'), SpeechLang.ko);
    });

    test('未知 locale 兜底中文', () {
      expect(SpeechLang.fromLocale('fr-FR'), SpeechLang.zh);
      expect(SpeechLang.fromLocale(''), SpeechLang.zh);
    });
  });

  group('splitByLang', () {
    test('中英分明的一段切成中/英/中三片', () {
      final parts = splitByLang(
        '他停下来，说了一句：This is not what I meant at all. 然后就走了。',
      );
      expect(parts.length, 3);
      expect(parts[0].lang, SpeechLang.zh);
      expect(parts[1].lang, SpeechLang.en);
      expect(parts[2].lang, SpeechLang.zh);
      expect(parts[1].text, contains('This is not what I meant'));
    });

    test('拼接后与原串一致（不丢字）', () {
      const raw = '他停下来说：This is not what I meant at all. 然后就走了。';
      final joined = splitByLang(raw).map((e) => e.text).join();
      expect(joined, raw);
    });

    test('短英文片段不单独成片', () {
      // 「OK」只有 2 个有效字符，低于 minRun=5，应并进中文片
      final parts = splitByLang('他点了点头说 OK，然后走了。');
      expect(parts.length, 1);
      expect(parts.first.lang, SpeechLang.zh);
    });

    test('纯中文只有一片', () {
      final parts = splitByLang('他推开门，看见雨还在下。');
      expect(parts.length, 1);
      expect(parts.first.lang, SpeechLang.zh);
    });

    test('纯英文只有一片', () {
      final parts = splitByLang('She opened the door and looked outside.');
      expect(parts.length, 1);
      expect(parts.first.lang, SpeechLang.en);
    });

    test('开头的短英文片并进后一片', () {
      final parts = splitByLang('OK，他说这句话的时候语气很轻。');
      expect(parts.length, 1);
      expect(parts.first.lang, SpeechLang.zh);
    });

    test('空串返回空列表', () {
      expect(splitByLang(''), isEmpty);
      expect(splitByLang('   '), isEmpty);
    });

    test('同语言相邻片会被压成一片', () {
      final parts = splitByLang('中文一。English words here.中文二。中文三。');
      // 最后两片都是中文，应合并
      for (var i = 1; i < parts.length; i++) {
        expect(parts[i].lang, isNot(parts[i - 1].lang));
      }
    });
  });
}