import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/paging.dart';

void main() {
  const style = TextStyle(fontSize: 18, height: 1.5);

  testWidgets('单页保留缩进，全空白原样返回', (tester) async {
    for (final text in ['', ' \n\u3000\t', '\u3000\u3000正文 \n']) {
      final page = paginateSlices(
        text: text,
        style: style,
        size: const Size(320, 460),
      ).single;
      expect(page.start, 0);
      expect(page.text, text.trim().isEmpty ? text : text.trimRight());
    }
  });

  testWidgets('每页一行：裁尾和跳过空白页不改变下一页的 UTF-16 偏移', (tester) async {
    const first = '\u3000\u3000甲\u{20000}  \n';
    const blank = '  \u3000\n';
    const second = '\u3000乙\u00a0\n';
    const text = '$first$blank$second\u3000丙  ';
    final pages = paginateSlices(
      text: text,
      style: style,
      size: const Size(320, 40),
    );
    expect(pages.map((p) => p.text), [
      '\u3000\u3000甲\u{20000}',
      '\u3000乙',
      '\u3000丙',
    ]);
    expect(pages.map((p) => p.start), [
      0,
      first.length + blank.length,
      first.length + blank.length + second.length,
    ]);
  });

  testWidgets('长段软折行：首屏留标题且放大字体时逐页无重叠、无遗漏', (tester) async {
    final text = '春江潮水连海平海上明月共潮生' * 80;
    final pages = paginateSlices(
      text: text,
      style: style,
      size: const Size(240, 180),
      textScaler: TextScaler.linear(1.25),
      firstPageInset: 70,
    );
    expect(pages.length, greaterThan(2));
    var offset = 0;
    for (final page in pages) {
      expect(page.start, offset);
      expect(page.text, isNotEmpty);
      expect(text.startsWith(page.text, offset), isTrue);
      offset += page.text.length;
    }
    expect(offset, text.length);
  });
}
