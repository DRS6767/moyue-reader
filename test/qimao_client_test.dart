import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/fanqie_crypto.dart' show FqBytes;
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/qimao_client.dart';

void main() {
  group('七猫书源地址与字段', () {
    const book = Book(
      name: '测试书',
      bookUrl: 'https://www.qimao.com/book/219542/',
      sourceUrl: 'https://www.qimao.com',
      sourceName: '七猫免费小说',
    );

    test('书籍 id 从 /book/<id>/ 解析', () {
      expect(QimaoRepository.bookIdOf(book), '219542');
      const foreign = Book(
        name: '别的书',
        bookUrl: 'https://example.com/read/123/',
        sourceUrl: 'https://example.com',
        sourceName: '其他源',
      );
      expect(QimaoRepository.bookIdOf(foreign), '');
    });

    test('章节 id 从 /chapter/<book>/<chapter> 解析', () {
      final ids = QimaoRepository.chapterIdsOf(
        const Chapter(
          name: '第1章',
          url: 'https://www.qimao.com/chapter/219542/16385010360001',
        ),
      );
      expect(ids.$1, '219542');
      expect(ids.$2, '16385010360001');
    });

    test('秒级更新时间格式化成 yyyy-MM-dd', () {
      final t = DateTime(2026, 1, 2, 12).millisecondsSinceEpoch ~/ 1000;
      expect(QimaoRepository.formatTime('$t'), '2026-01-02');
      expect(QimaoRepository.formatTime(''), '');
      expect(QimaoRepository.formatTime('2026-01-02'), '2026-01-02');
    });
  });

  group('七猫正文解密与清洗', () {
    final key = <int>[
      for (var i = 0; i < '32343263636238323330643730396531'.length; i += 2)
        int.parse(
          '32343263636238323330643730396531'.substring(i, i + 2),
          radix: 16,
        ),
    ];
    final client = QimaoClient();

    String encrypt(String plain) {
      final iv = Uint8List.fromList(List<int>.generate(16, (i) => i * 7 + 3));
      final ct = FqBytes.aesCbcEncrypt(utf8.encode(plain), key, iv);
      return base64Encode(<int>[...iv, ...ct]);
    }

    test('CRLF / br / &nbsp; / 短标签按旧路径清洗与分段', () {
      final raw = encrypt(
        '　　第一段\r\n　　第二段<br>第三段<br/>第四段<br />第五段&nbsp;尾巴'
        '<p class="x">短标签</p>'
        '<12345678901234567890123456789012345678901>长标签保留',
      );
      expect(client.decryptContent(raw), [
        '第一段',
        '第二段',
        '第三段',
        '第四段',
        '第五段 尾巴短标签<12345678901234567890123456789012345678901>长标签保留',
      ]);
    });

    test('空行、NBSP 与行首尾空白按旧语义裁剪', () {
      final raw = encrypt('\u00a0\n　 \r\n\t 前有空格  \n\n中间\u00a0NBSP\n　后\t');
      expect(client.decryptContent(raw), [
        '前有空格',
        '中间\u00a0NBSP',
        '后',
      ]);
    });

    test('空白输入返回空列表；非法密文保持 FormatException', () {
      expect(client.decryptContent('   '), isEmpty);
      expect(client.decryptContent(encrypt('  \n\r\n ')), isEmpty);
      expect(() => client.decryptContent('!!!'), throwsFormatException);
      expect(
        () => client.decryptContent(base64Encode(List<int>.filled(10, 1))),
        throwsFormatException,
      );
    });
  });
}
