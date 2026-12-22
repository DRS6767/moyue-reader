// 分页自洽性测试：每一页单独排版后都必须放得进页面高度
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/ui/paging.dart';

void main() {
  testWidgets('分页结果不会溢出页面高度', (tester) async {
    final text = List.generate(
      60,
      (i) => '\u3000\u3000这是第 $i 段测试文本，用来验证分页算法在长文本下的边界是否稳定，'
          '包含中文标点、英文 123 与符号 —— 以及「引号」。',
    ).join('\n');

    const style = TextStyle(fontSize: 18, height: 1.75, letterSpacing: 0.1);
    const size = Size(320, 460);

    final pages = paginateText(text: text, style: style, size: size);
    expect(pages.length, greaterThan(1));

    var covered = 0;
    for (var i = 0; i < pages.length; i++) {
      final tp = TextPainter(
        text: TextSpan(text: pages[i], style: style),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: size.width);
      expect(
        tp.height,
        lessThanOrEqualTo(size.height + 0.5),
        reason: '第 ${i + 1} 页高度 ${tp.height} 超出 ${size.height}',
      );
      tp.dispose();
      covered += pages[i].replaceAll('\n', '').length;
    }

    // 不能丢字：去掉空白后页数与字数应当基本覆盖全文
    final plain = text.replaceAll('\n', '').replaceAll('\u3000', '').length;
    expect(covered, greaterThanOrEqualTo(plain - pages.length * 2));
  });

  testWidgets('短文本只有一页', (tester) async {
    const style = TextStyle(fontSize: 18, height: 1.75);
    const size = Size(320, 460);
    final pages = paginateText(
      text: '\u3000\u3000很短的一段话。',
      style: style,
      size: size,
    );
    expect(pages.length, 1);
  });

  // 23 号字 / 1.5 倍行距曾出现「最下面一行被切掉半截」：老实现用光标矩形
  // 的顶边当行顶，比行框顶边低半个行距（(34.5-23)/2 = 5.75px），
  // 每页多算 5.75px 容量，最后一行就压在页底上被裁掉。
  for (final fs in [21.0, 23.0, 24.0]) {
    testWidgets('字号 $fs / 行距 1.5 时每页都不压页底', (tester) async {
      final text = List.generate(
        120,
        (i) => '\u3000\u3000第 $i 段：巨龙种有五色邪龙、五种金属龙、五种宝石龙，'
            '路雨记忆中自己巨龙的形象是一只白色的水晶龙，她猜想自己应该是宝石龙的一种。',
      ).join('\n');
      final style = TextStyle(
        fontSize: fs,
        height: 1.5,
        letterSpacing: 0.1,
      );
      // 1920×1080 的 16:9 屏，去掉状态栏与上下留白后的正文区
      const size = Size(393, 690);

      final pages = paginateText(text: text, style: style, size: size);
      expect(pages.length, greaterThan(3));

      var covered = 0;
      for (var i = 0; i < pages.length; i++) {
        final tp = TextPainter(
          text: TextSpan(text: pages[i], style: style),
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: size.width);
        // 一行都不许压到页底：整页排完必须放得进可视高度
        expect(
          tp.height,
          lessThanOrEqualTo(size.height + 0.01),
          reason: '第 ${i + 1} 页高度 ${tp.height} 超出 ${size.height}',
        );
        tp.dispose();
        covered += pages[i].replaceAll('\n', '').replaceAll('\u3000', '').length;
      }
      final plain = text.replaceAll('\n', '').replaceAll('\u3000', '').length;
      // 不能丢字：只允许各页被 trimRight 掉的空白
      expect(covered, greaterThanOrEqualTo(plain - pages.length));
    });
  }


  // 手写/行楷字体的墨迹会画出 ascent/descent 之外，页底那半行会被
  // TextOverflow.clip 齐着切掉。安全边按 0.55em 留，压线的整行推下一页。
  testWidgets('页底留墨迹安全边，压线的行整行推到下一页', (tester) async {
    final text = List.generate(
      30,
      (i) => '\u3000\u3000第 $i 行，用来验证墨迹安全边会不会把压线的整行推到下一页。',
    ).join('\n');
    const style = TextStyle(fontSize: 23, height: 1.5, letterSpacing: 0.1);

    // 23 号 / 1.5 的行高实测 35px（34.5 向上取整）。页高取 3 行整 = 105：
    // 没有安全边时刚好塞 3 行；留 23×0.55≈12.65 的安全边后必须只剩 2 行。
    const size = Size(393, 105);

    final slices = paginateSlices(text: text, style: style, size: size);
    expect(slices.length, greaterThan(3));

    var covered = '';
    for (var i = 0; i < slices.length; i++) {
      final tp = TextPainter(
        text: TextSpan(text: slices[i].text, style: style),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: size.width);
      // 每页最多 2 行：第 3 行必须让位
      expect(
        tp.height,
        lessThanOrEqualTo(35 * 2 + 0.5),
        reason: '第 ${i + 1} 页高度 ${tp.height}，安全边没有把第 3 行挤出去',
      );
      tp.dispose();
      covered += slices[i].text.replaceAll('\n', '');
    }

    // 挤出去的行不能丢，只是挪到下一页
    final plain = text.replaceAll('\n', '').replaceAll('　', '');
    expect(covered.replaceAll('　', ''), plain);
  });

  testWidgets('每页带原文偏移，句子能映射回页码', (tester) async {
    final text = List.generate(
      40,
      (i) => '\u3000\u3000第 $i 段：分页偏移必须与原文一一对应，'
          '边听边读才能把正在读的句子翻到正确的页面。',
    ).join('\n');
    const style = TextStyle(fontSize: 18, height: 1.75);
    const size = Size(320, 460);

    final slices = paginateSlices(text: text, style: style, size: size);
    expect(slices.length, greaterThan(1));

    // 偏移必须有序，且每页内容确实是原文从该偏移开始的前缀（只少尾部空白）
    for (var i = 0; i < slices.length; i++) {
      if (i > 0) {
        expect(slices[i].start, greaterThan(slices[i - 1].start));
      }
      expect(
        text.startsWith(slices[i].text, slices[i].start),
        isTrue,
        reason: '第 ${i + 1} 页内容与偏移不匹配',
      );
    }

    // 任取一个字符偏移，按「最后一个 start <= 偏移」找页，必须落在该字符所在页
    int pageOf(int offset) {
      var target = 0;
      for (var i = 0; i < slices.length; i++) {
        if (slices[i].start <= offset) {
          target = i;
        } else {
          break;
        }
      }
      return target;
    }

    for (var i = 0; i < slices.length; i++) {
      expect(pageOf(slices[i].start), i);
    }
  });

  // 阅读页把章节名画在**第一页顶部**，标题块的高度必须从第一页的
  // 容量里扣掉，否则首行会被标题压到页底外面；而后续页仍是满高，
  // 不能因为「有一个标题」就整体少排几行。
  testWidgets('firstPageInset 只压缩第一页，后续页满高', (tester) async {
    final text = List.generate(
      40,
      (i) => '\u3000\u3000第 $i 段：标题占位只影响第一页的收行数量，其余页照旧。',
    ).join('\n');
    const style = TextStyle(fontSize: 18, height: 1.75);
    const size = Size(320, 460);
    const inset = 62.0; // 标题单行 + 20 间距

    final plain = paginateSlices(text: text, style: style, size: size);
    final insetSlices = paginateSlices(
      text: text,
      style: style,
      size: size,
      firstPageInset: inset,
    );

    // 第一页留了标题位，收的行更少 → 总页数不会变少
    expect(insetSlices.length, greaterThanOrEqualTo(plain.length));
    expect(insetSlices.first.text.length, lessThan(plain.first.text.length));

    // 第一页「文字高度 + 标题高度」不能超页高
    final tp = TextPainter(
      text: TextSpan(text: insetSlices.first.text, style: style),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: size.width);
    expect(tp.height + inset, lessThanOrEqualTo(size.height + 0.5));
    tp.dispose();

    // 后续页仍是满高：不许因为多了个标题就整体短一截
    for (var i = 1; i < insetSlices.length; i++) {
      final p = TextPainter(
        text: TextSpan(text: insetSlices[i].text, style: style),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: size.width);
      expect(
        p.height,
        lessThanOrEqualTo(size.height + 0.5),
        reason: '第 ${i + 1} 页溢出',
      );
      // 行高 18*1.75≈32：留出墨迹安全边与整行推页的余量（约两行）
      expect(
        p.height,
        greaterThan(size.height - 80),
        reason: '第 ${i + 1} 页只有 ${p.height}，比页高 ${size.height} 短太多',
      );
      p.dispose();
    }

    // 内容不丢：拼回去与原全文一致（缩进统一去掉，只比正文）
    final covered = insetSlices
        .map((s) => s.text.replaceAll('\n', '').replaceAll('\u3000', ''))
        .join();
    expect(covered, text.replaceAll('\n', '').replaceAll('\u3000', ''));
  });

  group('段落偏移估算（跳跃定位）', () {
    const font = 20.0;
    const lh = 1.6;
    // 正文宽 400 → 每行 20 个汉字
    const w = 400.0;

    double off(List<String> lines, int line, {double top = 0}) =>
        estimateParagraphOffset(
          lines: lines,
          line: line,
          fontSize: font,
          lineHeight: lh,
          contentWidth: w,
          topInset: top,
        );

    test('第 0 段等于顶部内边距', () {
      expect(off(['短'], 0, top: 50), 50);
    });

    test('一段 10 个字占一行，段高 = 行高 + 段间距', () {
      final d = off(['十个字的一段正文'], 1);
      expect(d, closeTo(font * lh + font * 0.62, 0.01));
    });

    test('长段按每行字数折行', () {
      // 42 个字 + 2 缩进 = 44 → 每行 20 → 3 行
      final text = '字' * 42;
      final d = off([text], 1);
      expect(d, closeTo(3 * font * lh + font * 0.62, 0.01));
    });

    test('空段也占一行（正文里空行是分隔，不是不存在）', () {
      expect(off([''], 1), closeTo(font * lh + font * 0.62, 0.01));
    });

    test('偏移随段号单调递增', () {
      final lines = [for (var i = 0; i < 30; i++) '第 $i 段，长度不一' * (i % 4 + 1)];
      var last = -1.0;
      for (var i = 0; i <= lines.length; i++) {
        final d = off(lines, i);
        expect(d, greaterThan(last));
        last = d;
      }
    });

    test('越界段号夹到末尾，不抛', () {
      final lines = ['甲', '乙'];
      expect(off(lines, 99), off(lines, 2));
      expect(off(lines, -5), 0);
    });

    test('宽度为 0 时不动（首帧拿不到宽度，估不准就别估）', () {
      final d = estimateParagraphOffset(
        lines: ['十个字的一段正文'],
        line: 1,
        fontSize: font,
        lineHeight: lh,
        contentWidth: 0,
        topInset: 40,
      );
      expect(d, 40);
    });

    test('空正文返回顶部内边距', () {
      expect(off(const [], 5, top: 12), 12);
    });
  });

  group('预取章号选择（N+3 续章）', () {
    test('读到第 5 章、共 100 章 → 预取 6/7/8', () {
      expect(
        prefetchChapterIndices(current: 5, total: 100),
        [6, 7, 8],
      );
    });

    test('临近全书末尾只取存在的章，不越界', () {
      expect(prefetchChapterIndices(current: 98, total: 100), [99]);
      expect(prefetchChapterIndices(current: 99, total: 100), isEmpty);
    });

    test('skip 里的章不再预取（已在缓存 / 在途）', () {
      expect(
        prefetchChapterIndices(current: 5, total: 100, skip: {6, 8}),
        [7],
      );
    });

    test('非法输入返回空', () {
      expect(prefetchChapterIndices(current: 0, total: 0), isEmpty);
      expect(prefetchChapterIndices(current: 5, total: 100, ahead: 0), isEmpty);
    });
  });

  group('距章末预取判定（剩 2 行触发）', () {
    const lh = 32.0; // 字号 20 × 行高 1.6

    test('剩不到两行 → 触发', () {
      expect(nearChapterEnd(remaining: lh * 1.5, lineHeight: lh), isTrue);
      expect(nearChapterEnd(remaining: 0, lineHeight: lh), isTrue);
      expect(nearChapterEnd(remaining: -10, lineHeight: lh), isTrue);
    });

    test('还剩两行以上 → 不触发', () {
      expect(nearChapterEnd(remaining: lh * 2, lineHeight: lh), isFalse);
      expect(nearChapterEnd(remaining: lh * 5, lineHeight: lh), isFalse);
    });

    test('行高非法时不触发（防除零 / 误触发）', () {
      expect(nearChapterEnd(remaining: 0, lineHeight: 0), isFalse);
      expect(nearChapterEnd(remaining: 0, lineHeight: -1), isFalse);
    });
  });

  group('改字号后按字符偏移找回同一页', () {
    // 新排版下每页的起始字符偏移（递增）
    const starts = [0, 300, 620, 900, 1200];

    test('偏移落在两页起点之间 → 归到前一页', () {
      expect(pageIndexForOffset(starts, 0), 0);
      expect(pageIndexForOffset(starts, 299), 0);
      expect(pageIndexForOffset(starts, 300), 1);
      expect(pageIndexForOffset(starts, 619), 1);
      expect(pageIndexForOffset(starts, 1000), 3);
    });

    test('超出最后一页起点 → 归到最后一页', () {
      expect(pageIndexForOffset(starts, 999999), 4);
    });

    test('空页表返回 0', () {
      expect(pageIndexForOffset(const [], 500), 0);
    });

    test('同一句话在不同字号下偏移不变，能被重新定位', () {
      // 模拟：旧排版用户停在偏移 620 那一页（第 2 页）；改字号后页边界变了，
      // 但 620 这个字符偏移仍指向同一句话，应落到包含它的新页。
      const newStarts = [0, 180, 360, 540, 620, 850];
      expect(pageIndexForOffset(newStarts, 620), 4);
    });
  });
}
