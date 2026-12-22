/// 写作模块 · 段落切分。核心断言：切完再拼回，逐字节一致。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/writing/paragraphs.dart';

void main() {
  const body = '第一段的内容。\n\n第二段，稍微长一点，还有标点。\n\n第三段。';

  group('段落切分 · 逐字节还原', () {
    test('split → join 与原文逐字节一致（核心断言）', () {
      final ps = splitParagraphs(body);
      expect(ps.length, 3);
      final joined = ps.map((p) => p.text).join(kParagraphSeparator);
      expect(joined, body);
      expect(utf8.encode(joined), utf8.encode(body));
    });

    test('start/end 精确覆盖原文，且不重叠', () {
      final ps = splitParagraphs(body);
      final buf = StringBuffer();
      for (final p in ps) {
        expect(body.substring(p.start, p.end), p.text);
        buf.write(p.text);
        if (p.index != ps.length - 1) buf.write(kParagraphSeparator);
      }
      expect(buf.toString(), body);
      // 相邻段首尾相接
      for (var i = 1; i < ps.length; i++) {
        expect(ps[i].start, ps[i - 1].end + kParagraphSeparator.length);
      }
    });

    test('replaceParagraph 只改第 N 段，其余字节不变', () {
      final ps = splitParagraphs(body);
      final out = replaceParagraph(body, 2, '新的第三段。');
      expect(out, '第一段的内容。\n\n第二段，稍微长一点，还有标点。\n\n新的第三段。');
      expect(
        utf8.encode(out.substring(0, ps[2].start)),
        utf8.encode(body.substring(0, ps[2].start)),
      );
      expect(out.substring(ps[2].start), '新的第三段。');
    });

    test('replaceParagraph 中间段', () {
      final ps = splitParagraphs(body);
      final out = replaceParagraph(body, 1, 'X');
      expect(out, '第一段的内容。\n\nX\n\n第三段。');
      expect(out.substring(0, ps[1].start), body.substring(0, ps[1].start));
      expect(out.substring(ps[1].start + 1), body.substring(ps[1].end));
    });

    test('replaceParagraph 越界抛 RangeError', () {
      expect(() => replaceParagraph(body, 9, 'x'), throwsRangeError);
      expect(() => replaceParagraph(body, -1, 'x'), throwsRangeError);
    });
  });

  group('段落切分 · 边界', () {
    test('空正文', () {
      expect(splitParagraphs(''), isEmpty);
      expect(paragraphCount(''), 0);
      expect(() => replaceParagraph('', 0, 'x'), throwsA(isA<RangeError>()));
    });

    test('只有一段（没有分隔符）+ 段首段尾空格', () {
      const one = '  一段前后都有空格  ';
      final ps = splitParagraphs(one);
      expect(ps.length, 1);
      expect(ps.first.text, one);
      expect(ps.first.display, '一段前后都有空格');
      expect(ps.map((p) => p.text).join('\n\n'), one);
    });

    test('连续多个空行：多出来的换行留在前一段末尾，拼回一致', () {
      const multi = 'A\n\n\n\nB\n\nC';
      final ps = splitParagraphs(multi);
      expect(ps.map((p) => p.text).join('\n\n'), multi);
      // 多出来的两个换行都留在 A 段末尾，所以中间不会冒出一个空段
      expect(ps.map((p) => p.display).toList(), ['A', 'B', 'C']);
      expect(ps.first.text, 'A\n\n');
    });

    test('行内带空格的空行（A\\n \\nB）：不切，整段算一段也不吞字节', () {
      const spaced = 'A\n \nB';
      final ps = splitParagraphs(spaced);
      expect(ps.length, 1);
      expect(ps.first.text, spaced);
      expect(ps.map((p) => p.text).join('\n\n'), spaced);
    });

    test('段首段尾空格的整篇往返', () {
      const padded = '  前  \n\n\t后\t\n\n';
      final ps = splitParagraphs(padded);
      expect(ps.map((p) => p.text).join('\n\n'), padded);
      expect(utf8.encode(ps.map((p) => p.text).join('\n\n')), utf8.encode(padded));
    });

    test('以分隔符开头 / 结尾的正文也保真', () {
      for (final t in ['\n\nA', 'A\n\n', '\n\n', '\n\n\n\n']) {
        final ps = splitParagraphs(t);
        expect(ps.map((p) => p.text).join('\n\n'), t, reason: '正文=$t');
      }
    });
  });

  group('段落增删', () {
    test('deleteParagraph 首段 / 末段', () {
      expect(deleteParagraph(body, 0), '第二段，稍微长一点，还有标点。\n\n第三段。');
      expect(deleteParagraph(body, 2), '第一段的内容。\n\n第二段，稍微长一点，还有标点。');
      expect(deleteParagraph('只有一段', 0), '');
    });

    test('insertParagraphAfter 保真', () {
      final ins = insertParagraphAfter(body, 0, '插入段');
      expect(ins, '第一段的内容。\n\n插入段\n\n第二段，稍微长一点，还有标点。\n\n第三段。');
      final ps = splitParagraphs(ins);
      expect(ps.map((p) => p.text).join('\n\n'), ins);
    });
  });

  group('paragraphOutline', () {
    test('带原始段序、截断到 80 字、跳空段但序号不乱', () {
      final long = 'x' * 200;
      // 以分隔符开头 → 第 0 段是空段（会被跳过，但后面编号保持原始下标）
      final text = '\n\nA\n\n$long\n\nC';
      final lines = paragraphOutline(text).trim().split('\n');
      expect(lines[0], '[1] A');
      expect(lines[1], startsWith('[2] '));
      expect(lines[1].length, lessThan(100));
      expect(lines[1].endsWith('…'), isTrue);
      expect(lines[2], '[3] C');
    });

    test('空正文 / 全空白正文给一句人话', () {
      expect(paragraphOutline(''), contains('空正文'));
      expect(paragraphOutline('  \n\n \t'), contains('只有空白'));
    });

    test('paragraphCount 与 split 长度一致', () {
      expect(paragraphCount(body), 3);
      expect(paragraphCount('a'), 1);
    });
  });
}