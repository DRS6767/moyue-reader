import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/core/t2s.dart';

void main() {
  setUpAll(T2S.warmUp);

  group('词表完整性', () {
    test('词表已加载且规模合理', () {
      final (chars, phrases) = T2S.size;
      expect(chars, greaterThan(3000), reason: '单字表不该少于 3000 条');
      expect(phrases, greaterThan(400), reason: '词组表不该少于 400 条');
      expect(T2S.ready, isTrue);
    });
  });

  group('一对多字必须靠词组兜底', () {
    // 这条是 Copycopy 的原始缺陷：它 map['著'] = '着' 且没有词组表，
    // 「著名」被转成「着名」。我们的词表把 著 放进单字表，同时把
    // 著名/著作/土著 等锁定为原文，因此必须先查词组。
    test('著名 / 著作 / 原著 保持原样', () {
      for (final w in ['著名', '著作', '原著', '名著', '巨著', '显著', '土著']) {
        final src = w.replaceAll('显', '顯');
        expect(T2S.convert(src), src, reason: '「$src」不该被转');
      }
    });

    test('睡著 / 看著 的语言助词仍转成 着', () {
      expect(T2S.convert('他睡著了'), '他睡着了');
      expect(T2S.convert('看著我'), '看着我');
      expect(T2S.convert('站著說話'), '站着说话');
    });

    test('乾隆 / 乾坤 不被单字表的 乾:干 误伤', () {
      expect(T2S.convert('乾隆皇帝'), '乾隆皇帝');
      expect(T2S.convert('乾坤大挪移'), '乾坤大挪移');
      expect(T2S.convert('乾乾淨淨'), '干干净净');
      expect(T2S.convert('乾杯'), '干杯');
    });

    test('藉 一对多：借口转借，慰藉保持', () {
      expect(T2S.convert('藉口'), '借口');
      expect(T2S.convert('憑藉'), '凭借');
      expect(T2S.convert('慰藉'), '慰藉');
      expect(T2S.convert('狼藉'), '狼藉');
    });

    test('臺 / 檯 / 颱 都归台，但颱風要转成台风', () {
      expect(T2S.convert('臺灣'), '台湾');
      expect(T2S.convert('檯燈'), '台灯');
      expect(T2S.convert('颱風'), '台风');
    });
  });

  group('异体人称', () {
    test('妳 牠 祂 有对应简体', () {
      expect(T2S.convert('妳好'), '你好');
      expect(T2S.convert('牠跑了'), '它跑了');
      expect(T2S.convert('祂說'), '他说');
    });
  });

  group('整句与阅读场景', () {
    test('轻小说标题整串转换', () {
      expect(
        T2S.convert('輕小說漫畫連載'),
        '轻小说漫画连载',
      );
    });

    test('长篇混排不破坏标点与数字', () {
      const src = '第３章　他說：「這個世界很大，我們走吧。」\n'
          '她點了點頭，然後轉身離開，留下我一個人在原地。';
      const want = '第３章　他说：「这个世界很大，我们走吧。」\n'
          '她点了点头，然后转身离开，留下我一个人在原地。';
      expect(T2S.convert(src), want);
    });

    test('已经是简体的文本原样返回同一个对象', () {
      const src = '这本来就是一个简体句子，没有任何需要转换的字。';
      expect(identical(T2S.convert(src), src), isTrue);
    });

    test('空串与纯符号不出错', () {
      expect(T2S.convert(''), '');
      expect(T2S.convert('123，。！？\n\t'), '123，。！？\n\t');
      expect(T2S.convert('abc'), 'abc');
    });

    test('繁體字在最末一位也不丢尾', () {
      expect(T2S.convert('一二三國'), '一二三国');
      expect(T2S.convert('國'), '国');
    });
  });

  group('边界', () {
    test('手术后的 术 不误转（術→术 本来就是它）', () {
      // 術 → 术 是正解；这里只是钉住「不要反向把 术 改成 術」。
      expect(T2S.convert('手術'), '手术');
      expect(T2S.convert('手术'), '手术');
    });

    // 扩展 B 区字在 UTF-16 里占两个 code unit。用 `codeUnitAt` 当 key 会让
    // 这 66 个生僻异体**全部失配**（只能取到高位代理 0xD8xx）—— 而台版
    // 古籍正文里最容易撞上的就是它们。这条钉住按码点匹配。
    //
    // 两种宽度变化都要覆盖：𧶧(2 单元) → 䞎(1 单元) 是「变窄」，
    // 𨭎(2) → 𬭳(2) 是「等宽但值不同」。只测一种会漏掉 substring 掐位错。
    test('扩展 B 区生僻字也能转换（代理对）', () {
      expect(T2S.convert('𧶧'), '䞎', reason: '2 单元 → 1 单元');
      expect(T2S.convert('他有𧶧產'), '他有䞎产', reason: '夹在普通字里');
      expect(T2S.convert('𨭎'), '𬭳', reason: '2 单元 → 2 单元');
    });

    test('代理对字前后不丢字、不多字', () {
      const src = '前𧶧後';
      final out = T2S.convert(src);
      // 原 1+2+1=4 单元；𧶧→䞎 变窄后是 1+1+1=3 单元
      expect(src.length, 4);
      expect(out, '前䞎后');
      expect(out.length, 3);
    });

    test('生僻字 + 普通繁体混排', () {
      expect(T2S.convert('這個𧶧產是國寶'), '这个䞎产是国宝');
    });

    test('生僻字在末位也不吞掉前一个字', () {
      expect(T2S.convert('國𨭎'), '国𬭳');
    });

    test('转换是幂等的', () {
      const src = '這是一個測試，關於乾隆與著名的故事。';
      final once = T2S.convert(src);
      final twice = T2S.convert(once);
      expect(once, '这是一个测试，关于乾隆与著名的故事。');
      expect(twice, once);
      expect(identical(twice, once), isTrue, reason: '第二次应原样返回');
    });
  });

  group('mayContain：粗筛只认真正会改写的字', () {
    test('纯简体正文（含「一」「上」「手」「落」）不该命中', () {
      // 这几个字在词组表里是「一坏:一坯」「上逕:上迳」「手鍊:手链」
      // 「落雁沈魚:落雁沉鱼」的首字，但它们本身**从头到尾都不变**。
      // 以前按首字算可转，任何中文正文都命中，全文搜索慢 80 倍。
      const src = '他抬头看了看天色，远处山脊上的云层压得很低，像要落雨。'
          '少年握紧了手里的木剑，一步一步朝石阶上走去。';
      expect(T2S.mayContain(src), isFalse);
      expect(identical(T2S.convert(src), src), isTrue);
    });

    test('真繁体命中', () {
      expect(T2S.mayContain('這是一個測試'), isTrue);
      expect(T2S.mayContain('國'), isTrue);
    });

    test('只在词组里才变的那一位也算可转', () {
      // 「坏」在单字表里没有映射，但「一坏→一坯」会改它；
      // 粗筛若只看单字表就会漏掉这条词组转换。
      expect(T2S.mayContain('一坏'), isTrue);
      expect(T2S.convert('一坏'), '一坯');
    });

    test('粗筛保守：词组锁定的字仍算可转（主循环再精确判）', () {
      // 「著」单字是 著:着，会改；「土著」靠词组锁定不改。
      // 粗筛只能保守返回 true —— 它回答的是「有没有可能」，
      // 精确判定在词组匹配那一层。宁可多跑一次主循环，不可漏转。
      expect(T2S.mayContain('土著'), isTrue);
      expect(T2S.convert('土著'), '土著');
    });

    test('词组里第二位才变：那个字放行，不变的字不放行', () {
      // 「落雁沈魚 → 落雁沉鱼」：落/雁 不变，沈/魚 变。
      // 按首字收会漏掉这条（首字「落」永远不变），按位收才对。
      expect(T2S.mayContain('落雁沈魚'), isTrue);
      expect(T2S.convert('落雁沈魚'), '落雁沉鱼');
      expect(T2S.mayContain('落雁'), isFalse);
    });

    test('空串与纯 ASCII', () {
      expect(T2S.mayContain(''), isFalse);
      expect(T2S.mayContain('abc 123'), isFalse);
    });
  });
}
