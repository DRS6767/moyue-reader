// 逐章核对的契约测试。
//
// 这几条判据全部是**用户原话**推出来的，不许悄悄放宽：
//  · 「每扒一章，就核对一章，核对字数，再进行下一章」→ 字数不够就是不合格，
//    门槛是 200 而不是旧的 60（60 只说明「抽到了点东西」）；
//  · 用户实测故障：「有的『下一页/下一章』指向的页面没有正文」→ 残章提示页、
//    分卷索引页都必须判不合格，否则那一章会以「半截」入库、后面串行跟着断。

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/chapter_verify.dart';

/// 造一段像网文正文的文字：每段 [paraLen] 字，共 [paras] 段。
String novel(int paras, {int paraLen = 60}) {
  final line = List.filled(paraLen ~/ 2, '他说。').join();
  return List.filled(paras, line).join('\n\n');
}

void main() {
  group('verifyChapter · 正常正文', () {
    test('800 字分段正文 → 合格', () {
      final text = novel(12, paraLen: 70); // ~840 字
      final v = verifyChapter(text, titleHint: '第 12 章 假面');
      expect(v.ok, isTrue, reason: v.reason);
      expect(v.reason, '');
      expect(v.chars, greaterThanOrEqualTo(800));
    });

    test('长章里出现一次「请记住本站」水印 → 仍然合格', () {
      final text = '${novel(20)}\n\n请记住本站域名 www.example.com';
      final v = verifyChapter(text);
      expect(v.ok, isTrue, reason: v.reason);
    });

    test('chars 与 countChapterChars 口径一致', () {
      final text = novel(10);
      expect(verifyChapter(text).chars, countChapterChars(text));
    });
  });

  group('verifyChapter · 残章 / 空壳页', () {
    test('「本章未完请点下一页」短页 → 不合格', () {
      final text =
          '上一章 返回目录 下一章 加入书架\n\n'
          '本章未完，请点击下一页继续阅读\n\n'
          '最新网址：www.example.com';
      final v = verifyChapter(text, titleHint: '第 13 章');
      expect(v.ok, isFalse);
      expect(v.reason, contains('第 13 章'));
      expect(v.chars, lessThan(200));
    });

    test('300 字但含「请记住本站」→ 不合格（短章里的水印 = 只剩页脚）', () {
      final text = '${novel(4, paraLen: 70)}\n\n请记住本站域名';
      final chars = countChapterChars(text);
      expect(chars, greaterThanOrEqualTo(200));
      expect(chars, lessThan(kResidueShortChars));
      final v = verifyChapter(text);
      expect(v.ok, isFalse, reason: '含残章特征的短章不该判合格');
      expect(v.reason, contains('请记住本站'));
    });

    test('一整块无分段 400 字 → 不合格（导航/版权页的形状）', () {
      final text = List.filled(134, '他说。').join(); // 402 字，零分段
      expect(countChapterChars(text), 402);
      final v = verifyChapter(text);
      expect(v.ok, isFalse);
      expect(v.reason, contains('没有分段'));
    });

    test('付费墙短页（订阅后阅读）→ 不合格', () {
      final v = verifyChapter('订阅后阅读\n\nVIP章节，请支持作者');
      expect(v.ok, isFalse);
      expect(v.reason, isNotEmpty);
    });

    test('空串 → 不合格且字数 0', () {
      final v = verifyChapter('   \n\n  ');
      expect(v.ok, isFalse);
      expect(v.chars, 0);
    });
  });

  group('countChapterChars · 去掉空白与水印行', () {
    test('中日韩正文去掉所有空白后数字对得上', () {
      const text = '他 说：\n\n「 你 来了 。」\n\n　她点头。';
      // 非空白字符：他说：（3）+「你来了。」（6）+她点头。（4）= 13
      expect(countChapterChars(text), 13);
    });

    test('水印行不计入字数', () {
      const text = '他说。\n请记住本站域名\n她笑。';
      expect(countChapterChars(text), 6);
    });

    test('口径与 Dart trim / ECMAScript \\s / UTF-16 码元一致', () {
      // U+0085：Dart trim 认它是空白（整行纯 U+0085 会被当空行），但 \s 不认。
      expect(countChapterChars('A\u0085B'), 3);
      expect(countChapterChars('\u0085'), 0);
      // BOM 与全角空格都算 \s，不计字。
      expect(countChapterChars('\uFEFF中\u3000文'), 2);
      // 非 BMP 字符按 UTF-16 码元算 2。
      expect(countChapterChars('😀😀'), 4);
      expect(verifyChapter('😀\n😀').chars, 4);
    });

    test('CRLF / 连续换行切行与旧口径一致', () {
      const text = '他 说：\r\n\r\n「 你 来了 。」\r\n\n　她点头。';
      expect(countChapterChars(text), 13);
      final v = verifyChapter(text);
      expect(v.chars, 13);
      expect(v.ok, isFalse);
    });
  });

  group('looksLikeChapterIndex · 分卷索引页', () {
    test('一整页「第N章 xxx」条目 → 是索引页', () {
      final lines = [
        for (var i = 1; i <= 12; i++) '第 $i 章 假面$i',
      ].join('\n\n');
      expect(looksLikeChapterIndex(lines), isTrue);
    });

    test('正常正文里偶尔提到「第三章」→ 不是索引页', () {
      final text = '${novel(10)}\n\n他说第三章写得不好。\n她笑了笑。';
      expect(looksLikeChapterIndex(text), isFalse);
    });

    test('大目录（654 条章名、SF 形态「1~德行」）也要认出来', () {
      // 真 bug：旧实现「数到 5 条就 break」，比例恒被算成 5/654 → 判不出来，
      // 6557 字的 SF 分卷目录页会被当成「一章正文」抓走（实测
      // book.sfacg.com/Novel/730611/MainIndex/，7863 字 / 654 段）。
      final lines = [
        '第一卷',
        for (var i = 0; i < 653; i++)
          i == 0 ? '序章~撞大运的倒霉蛋' : '$i~德行？血脉觉醒$i',
      ].join('\n\n');
      expect(countChapterChars(lines), greaterThan(600));
      expect(looksLikeChapterIndex(lines), isTrue);
    });

    test('空文本不算索引页', () {
      expect(looksLikeChapterIndex(null), isFalse);
      expect(looksLikeChapterIndex('  '), isFalse);
    });
  });

  group('pickChapterUrl · 按章序号回目录定位', () {
    final toc = [
      for (var i = 0; i < 10; i++) TocPick('第 ${i + 1} 章 标题$i', '/c/${100 + i}.html'),
    ];

    test('序号命中的章名对得上 → 直接用它', () {
      expect(pickChapterUrl(toc, index: 3, titleHint: '第 4 章 标题3'), '/c/103.html');
    });

    test('序号对不上（目录比上次少了几条）→ 按章名精确匹配兜底', () {
      expect(pickChapterUrl(toc, index: 0, titleHint: '第 6 章 标题5'), '/c/105.html');
    });

    test('章名也对不上 → null（宁可判失败，也不硬塞一页垃圾）', () {
      expect(pickChapterUrl(toc, index: 0, titleHint: '第 999 章 不存在'), isNull);
    });

    test('给空目录 → null', () {
      expect(pickChapterUrl(const [], index: 0, titleHint: '第 1 章'), isNull);
    });
  });
}