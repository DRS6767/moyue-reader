import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/book_query.dart';

/// 融合前的旧实现，仅作等价性基准：
/// `_width()` 一遍 → `toLowerCase()` 一遍 → 正则 `replaceAll` 一遍。
///
/// 新实现是三遍融合成一遍 + 缓存。语义必须逐字一致，否则「昨天能搜到的书
/// 今天搜不到」这种退化不会报错、只会静默丢结果，所以这里直接拿旧实现当
/// oracle 对拍，而不是手写一堆期望字符串。
String _oldNormalize(String value) {
  final width = String.fromCharCodes([
    for (final rune in value.runes)
      if (rune >= 0xff01 && rune <= 0xff5e)
        rune - 0xfee0
      else if (rune == 0x3000)
        0x20
      else
        rune,
  ]);
  return width
      .toLowerCase()
      .replaceAll(RegExp(r'[\s·・_\-—–，,。.:：()（）\[\]【】「」『』《》]'), '');
}

/// 移植自 Wenku8_Flutter/lib/book_search.dart 的行为回归。
void main() {
  group('normalizeBookText 与三遍旧实现逐字等价', () {
    // 覆盖：全角字母/数字/标点、全角空格、\s 全家桶、各类中英分隔符、
    // 书名里真出现过的写法、以及空串/纯分隔符这类退化输入。
    const cases = [
      '',
      ' ',
      '　',
      'Ｓｏｌｏ　Ｌｅｖｅｌｉｎｇ',
      'Solo Leveling',
      'solo　LEVELING',
      '刀剑・神域',
      '刀剑·神域',
      '刀剑_神域',
      '刀剑-神域',
      '刀剑—神域',
      '刀剑–神域',
      '刀剑，神域',
      '刀剑,神域',
      '刀剑。神域',
      '刀剑.神域',
      '刀剑:神域',
      '刀剑：神域',
      '刀剑（神域）',
      '刀剑(神域)',
      '刀剑[神域]',
      '刀剑［神域］',
      '刀剑【神域】',
      '刀剑「神域」',
      '刀剑『神域』',
      '刀剑《神域》',
      '  多  个   空格  ',
      'tab\t换行\n回车\r垂\t直\v换\f页',
      '１２３ＡＢＣ',
      'ＡＢＣ　１２３',
      'Re:Zero 从零开始的异世界生活',
      'Re：Ｚｅｒｏ　从零开始的异世界生活',
      '我的妹妹不可能那么可爱（第1卷）',
      '#标签　分类',
      '　　',
      '！！？？', // 不在分隔符集合里的标点要留着
      '中文 العربية',
      '日本語のタイトル・テスト',
    ];

    test('逐串对拍', () {
      for (final c in cases) {
        expect(
          normalizeBookText(c),
          _oldNormalize(c),
          reason: '输入 ${Uri.encodeComponent(c)} 归一化结果与旧实现不一致',
        );
      }
    });

    test('全角空格不是普通空格：会被当分隔符丢掉', () {
      expect(normalizeBookText('Solo　Leveling'), 'sololeveling');
      expect(normalizeBookText('Solo Leveling'), 'sololeveling');
    });

    test('全角标点先转半角再判分隔符，两类写法结果相同', () {
      expect(normalizeBookText('刀剑，神域'), normalizeBookText('刀剑,神域'));
      expect(normalizeBookText('刀剑：神域'), normalizeBookText('刀剑:神域'));
      expect(normalizeBookText('刀剑［神域］'), normalizeBookText('刀剑[神域]'));
    });

    test('不在分隔符集合里的字符必须保留', () {
      // 全角标点落在 0xFF01..0xFF5E 里 → 只做全角转半角，**不**丢
      expect(normalizeBookText('！！？？'), '!!??');
      expect(normalizeBookText('abc!?'), 'abc!?');
      // 不在全角 ASCII 区、也不在分隔符集合里的 → 原样保留
      expect(normalizeBookText('…★♥￥'), '…★♥￥');
    });

    test('缓存命中不改变语义：同一串反复取结果一致', () {
      const s = 'Ｓｏｌｏ　Ｌｅｖｅｌｉｎｇ';
      final first = normalizeBookText(s);
      for (var i = 0; i < 5; i++) {
        expect(normalizeBookText(s), first);
      }
      // 缓存不能把「不同串」串味：改一个字符就要重新算
      expect(normalizeBookText('Ｓｏｌｏ　Ｌｅｖｅｌｉｎｇ2'), '${first}2');
    });
  });

  group('BookSearch 归一化', () {
    test('全角字母数字与全角空格', () {
      expect(
        BookSearch('ＳＡＯ　１２３').terms.map((e) => e.text).toList(),
        ['sao', '123'],
      );
    });

    test('常见分隔符被忽略，刀剑神域能匹配刀剑・神域', () {
      final q = BookSearch('刀剑神域');
      expect(
        q.matches(title: '刀剑・神域', author: '', tags: ''),
        isTrue,
      );
    });

    test('多个关键词是 AND', () {
      final q = BookSearch('川原 冒险');
      expect(q.matches(title: '川原砾的冒险', author: '', tags: ''), isTrue);
      expect(q.matches(title: '川原砾', author: '', tags: ''), isFalse);
    });

    test('#前缀只匹配标签或分类', () {
      final q = BookSearch('#校园 川原');
      expect(
        q.matches(
          title: '川原的某本书',
          author: '',
          tags: '校园 青春',
        ),
        isTrue,
      );
      expect(
        q.matches(
          title: '川原的某本书',
          author: '',
          tags: '奇幻',
        ),
        isFalse,
      );
    });

    test('字段范围限定', () {
      final author = BookSearch('川原', field: BookSearchField.author);
      expect(author.matches(title: '川原', author: '别的', tags: ''), isFalse);
      expect(author.matches(title: '别的', author: '川原砾', tags: ''), isTrue);

      final id = BookSearch('1234', field: BookSearchField.id);
      expect(id.matches(title: '1234', author: '', tags: '', id: '99'), isFalse);
      expect(id.matches(title: 'x', author: '', tags: '', id: '1234'), isTrue);
    });

    test('networkWords 保留英文空格与大小写，只去 # 与全角', () {
      expect(BookSearch('Solo Leveling').networkWords, ['Solo', 'Leveling']);
      expect(BookSearch('＃校园　川原').networkWords, ['校园', '川原']);
    });
  });
}
