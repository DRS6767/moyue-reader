import 'package:flutter_test/flutter_test.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:moyue_reader/assistant/ui/render/markdown_view.dart';
import 'package:moyue_reader/core/url_text.dart';

/// Markdown 解析缓存：同一段文字只解析一次。
///
/// 这条缓存修的是一个很具体的浪费：对话页任何 `setState`（包括「在输入框里
/// 打一个字」）都会重建整列消息，而 `_MarkdownBody.build` 原来是**每次重建
/// 都重新解析整棵语法树**。一百条消息的老会话里，打一个字要重解析一百份
/// Markdown。缓存之后只有「文字真变了」的那条会重解析。
void main() {
  setUp(() {
    clearMarkdownCache();
    // 计数器是进程级全局量，不清零的话每个用例都会看到前面用例的累计值。
    debugMarkdownParseCount = 0;
  });

  test('同一段文字第二次拿的是同一份 AST（没有重解析）', () {
    const src = '## 标题\n\n正文 **加粗**，还有 `code`。\n';
    final a = parseMarkdownCached(src);
    final b = parseMarkdownCached(src);
    expect(identical(a, b), isTrue);
    expect(debugMarkdownParseCount, 1);
  });

  test('文字变了才重解析：流式 60 个片段 = 60 次解析，但每段只解析一次', () {
    final buf = StringBuffer();
    for (var i = 0; i < 60; i++) {
      buf.write('第 $i 段：内容还在往外吐。\n\n');
      parseMarkdownCached(buf.toString());
      // 每个片段被上屏那一刻会 build 一到多次（节流补帧、选中态变化…）
      parseMarkdownCached(buf.toString());
      parseMarkdownCached(buf.toString());
    }
    expect(debugMarkdownParseCount, 60);
  });

  test('不同文字各自一条，不会互相顶掉', () {
    final a = parseMarkdownCached('# A');
    final b = parseMarkdownCached('# B');
    expect(identical(a, b), isFalse);
    expect(parseMarkdownCached('# A'), same(a));
    expect(debugMarkdownParseCount, 2);
  });

  test('缓存有上限：写满后被淘汰的老条目会重新解析，条目数不会无限涨', () {
    // 写 max + 8 条不同的文字
    for (var i = 0; i < kMarkdownCacheMax + 8; i++) {
      parseMarkdownCached('# 第 $i 条');
    }
    expect(debugMarkdownCacheSize, lessThanOrEqualTo(kMarkdownCacheMax));

    // 最早那条应该已经被整批淘汰掉了
    final before = debugMarkdownParseCount;
    parseMarkdownCached('# 第 0 条');
    expect(debugMarkdownParseCount, before + 1);
  });

  // 注意：**不能**用 `'A' * 100000` 这种「一整段没有空格的长串」来凑体积 ——
  // markdown 解析器在超长无分隔行上是二次复杂度（实测 4KB 单串要 880ms、
  // 8KB 要 3.5s），直接把测试进程跑死。用「多段正常中文」拼出同样的体积。
  String bigDoc(int approxBytes) {
    final buf = StringBuffer();
    var i = 0;
    while (buf.length < approxBytes) {
      buf.write('第 ${i++} 段：模型回答里常见的中文段落，有标点，也有换行。\n\n');
    }
    return buf.toString();
  }

  test('字符预算：几条长文就能把缓存压到预算以内，不会攒出几十兆', () {
    for (var i = 0; i < 6; i++) {
      parseMarkdownCached('$i${bigDoc(100 * 1024)}');
    }
    expect(debugMarkdownCacheChars, lessThanOrEqualTo(kMarkdownCacheBudget));
    expect(debugMarkdownCacheSize, lessThan(6));
  });

  test('单条比整个预算还大：不缓存，但也不影响这次解析结果', () {
    final huge = bigDoc(kMarkdownCacheBudget + 4096);
    final nodes = parseMarkdownCached(huge);
    expect(nodes, isNotEmpty);
    expect(debugMarkdownCacheSize, 0);
    expect(debugMarkdownCacheChars, 0);
  });

  group('超长无分隔串（解析器在这上面会退化成二次复杂度）', () {
    test('4KB 以上的连续 ASCII 串判为病态', () {
      expect(hasHugeUnbrokenRun('A' * 5000), isTrue);
      expect(hasHugeUnbrokenRun('https://example.com/${'a' * 6000}'), isTrue);
      expect(hasHugeUnbrokenRun('9' * 5000), isTrue);
    });

    test('正常正文不受影响：中文、带空格的英文、短链接', () {
      expect(hasHugeUnbrokenRun('中文正文，有标点也有换行。\n' * 500), isFalse);
      expect(hasHugeUnbrokenRun('word ' * 3000), isFalse);
      expect(hasHugeUnbrokenRun('http://a.cn/短链'), isFalse);
      expect(hasHugeUnbrokenRun(''), isFalse);
    });

    test('含围栏代码块时跳过判断：代码里的长行是正常且快的', () {
      expect(hasHugeUnbrokenRun('```\n${'A' * 9000}\n```'), isFalse);
    });
  });

  test('空文本也能缓存（空会话刚发第一条时不至于每次重建都解析）', () {
    final a = parseMarkdownCached('');
    expect(parseMarkdownCached(''), same(a));
    expect(debugMarkdownParseCount, 1);
  });

  test('命中缓存比重新解析快一个量级（这是这条缓存存在的理由）', () {
    final src = StringBuffer();
    for (var i = 0; i < 120; i++) {
      src.write('## 第 $i 节\n\n');
      src.write('- 列表项，带 `inline code` 和 [链接](https://example.com)\n');
      src.write('> 引用一行，中文正文大约这么长，模拟模型回答的常见段落。\n\n');
    }
    final text = src.toString();
    expect(text.length, greaterThan(4000));

    // 预热（把缓存放进去）
    parseMarkdownCached(text);

    const rounds = 50;
    final sw = Stopwatch()..start();
    for (var i = 0; i < rounds; i++) {
      parseMarkdownCached(text);
    }
    sw.stop();
    final cached = sw.elapsedMicroseconds;

    final sw2 = Stopwatch()..start();
    for (var i = 0; i < rounds; i++) {
      md.Document(
        extensionSet: md.ExtensionSet.gitHubFlavored,
        encodeHtml: false,
      ).parse(text);
    }
    sw2.stop();
    final raw = sw2.elapsedMicroseconds;

    // 50 次命中缓存基本就是 50 次 Map 查找，正常在 1ms 内；
    // 直接解析 4KB 的 Markdown 单次就上百微秒。
    expect(cached, greaterThan(0));
    expect(
      cached * 3,
      lessThan(raw),
      reason: '缓存 ${cached}us vs 直接解析 ${raw}us（$rounds 轮）',
    );
  });

  group('裸 URL 切分（链接可点的基础）', () {
    test('中英混排里的裸 URL 被切出来', () {
      final segs = splitUrlSegments('看这个 https://example.com/book/1 挺全的');
      final links = segs.where((s) => s.isLink).toList();
      expect(links.length, 1);
      expect(links.single.text, 'https://example.com/book/1');
    });

    test('中文标点/汉字处截止，不把中文吞进链接', () {
      final segs = splitUrlSegments('目录在https://a.com/list，从这里开始');
      final links = segs.where((s) => s.isLink).toList();
      expect(links.single.text, 'https://a.com/list');
    });

    test('英文句号结尾不并入链接', () {
      final segs = splitUrlSegments('见 https://a.com/x.html. 完');
      final links = segs.where((s) => s.isLink).toList();
      expect(links.single.text, 'https://a.com/x.html');
    });

    test('没有 URL 的普通文字原样返回一段', () {
      final segs = splitUrlSegments('就是一段普通中文，没有链接');
      expect(segs.length, 1);
      expect(segs.single.isLink, isFalse);
      expect(segs.single.text, '就是一段普通中文，没有链接');
    });

    test('多个链接都能切出来', () {
      final segs = splitUrlSegments('a https://a.com b https://b.com/c d');
      final links = segs.where((s) => s.isLink).map((s) => s.text).toList();
      expect(links, ['https://a.com', 'https://b.com/c']);
    });
  });
}
