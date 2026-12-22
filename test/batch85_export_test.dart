/// 批 85：导出段落渲染（Rust/原生兜底 + 单遍转义）与后台导出。
library;

import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/export_format.dart';
import 'package:moyue_reader/data/export_html_native.dart';

const _trickyText = '  \n\u3000第一 <a&b> "引" \'单\'  \n\n'
    '\uFEFF第二\r\n\t第三\t\n\u0085\n';

const _expectedParagraphs = '<p>第一 &lt;a&amp;b&gt; &quot;引&quot; &#39;单&#39;</p>\n'
    '<p>第二</p>\n'
    '<p>第三</p>\n';

void main() {
  test('escapeHtml 映射与旧版 5 次 replaceAll 完全一致', () {
    expect(escapeHtml('&<>"\''), '&amp;&lt;&gt;&quot;&#39;');
    expect(escapeHtml('&amp;'), '&amp;amp;');
    expect(escapeHtml('普通文本 😀'), '普通文本 😀');
    expect(escapeHtml(''), '');
  });

  test('renderParagraphsDart 按 Dart trim 语义分行并包 <p>', () {
    expect(renderParagraphsDart(_trickyText), _expectedParagraphs);
    expect(renderParagraphsDart(''), '');
    expect(renderParagraphsDart(' \r\n\t\n\u00a0\n'), '');
    expect(
      renderParagraphsDart('a \u0085 b\nx\u0085y'),
      '<p>a \u0085 b</p>\n<p>x\u0085y</p>\n',
    );
    // 与 Rust 单元测试同一组边界
    expect(
      renderParagraphsDart('  第一段 <a&b> "引" \'单\'  \r\n\n\u3000\uFEFF\n  第二段\t'),
      '<p>第一段 &lt;a&amp;b&gt; &quot;引&quot; &#39;单&#39;</p>\n<p>第二段</p>\n',
    );
  });

  test('renderParagraphs 当前平台（非 Android 走 Dart 兜底）结果一致', () {
    expect(renderParagraphs(_trickyText), _expectedParagraphs);
  });

  test('HTML 导出：特殊字符与空行处理保持原字节布局', () {
    final html = utf8.decode(
      renderExport(
        format: ExportFormat.html,
        bookName: '书',
        chapters: const [ExportChapter('章', _trickyText)],
      ),
    );
    expect(
      html,
      contains('<h2>章</h2>\n$_expectedParagraphs</section>'),
    );
    expect(html, isNot(contains('&amp;lt;')));
  });

  test('EPUB 章内 XHTML：段落渲染与 HTML 导出一致', () {
    final bytes = renderExport(
      format: ExportFormat.epub,
      bookName: '书',
      chapters: const [ExportChapter('章', _trickyText)],
    );
    final archive = ZipDecoder().decodeBytes(bytes);
    final xhtml = utf8.decode(
      archive.files.firstWhere((f) => f.name == 'OEBPS/ch1.xhtml').content
          as List<int>,
    );
    expect(xhtml, contains('<h2>章</h2>\n$_expectedParagraphs</body>'));
  });

  test('renderExportAsync：小数据同步路径与大数据 isolate 路径都与同步版一致', () async {
    const small = [ExportChapter('第一章', '短正文。\n第二段。')];
    final smallSync = renderExport(
      format: ExportFormat.html,
      bookName: '小书',
      chapters: small,
    );
    final smallAsync = await renderExportAsync(
      format: ExportFormat.html,
      bookName: '小书',
      chapters: small,
    );
    expect(smallAsync, smallSync);

    final big = List.generate(
      60,
      (i) => ExportChapter(
        '第$i章 <标题>',
        List.generate(50, (j) => '第$j段正文 & <测试> "引号"').join('\n'),
      ),
    );
    final bigSync = renderExport(
      format: ExportFormat.html,
      bookName: '大书',
      author: '作者',
      chapters: big,
    );
    final bigAsync = await renderExportAsync(
      format: ExportFormat.html,
      bookName: '大书',
      author: '作者',
      chapters: big,
    );
    expect(bigAsync, bigSync);
    expect(utf8.decode(bigAsync), contains('&lt;标题&gt;'));
  });
}