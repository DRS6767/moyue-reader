/// 导出格式：TXT / EPUB / HTML。
///
/// 【为什么三种都要】
///   * TXT —— 体积最小、任何设备都能开、导入别的阅读器最省事；
///   * EPUB —— 带目录、带章节切分、能带封面，Kindle / 微信读书 / iBooks
///     都认，长书翻起来有章节导航；
///   * HTML —— 单文件、双击就在浏览器里看，适合随手发给不做电子书的人。
///
/// 【实现要点】
/// EPUB 是 zip，规范要求第一个条目必须是 `mimetype`、内容为
/// `application/epub+zip`、且**存储不压缩**（`ArchiveFile.compress = false`）。
/// 顺序错了或压了，多数阅读器直接判「不是有效的 EPUB」。
library;

import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'export_html_native.dart' as eh;
import 'zip_native.dart' as zn;

enum ExportFormat {
  txt('TXT', 'txt', '纯文本，体积最小，什么设备都能开'),
  epub('EPUB', 'epub', '带目录与章节，Kindle / 微信读书 / iBooks 都认'),
  html('HTML', 'html', '单文件网页，双击就在浏览器里看');

  const ExportFormat(this.label, this.ext, this.hint);

  /// 界面上显示的名字
  final String label;

  /// 文件扩展名（不含点）
  final String ext;

  /// 界面上的副标题
  final String hint;

  static ExportFormat fromName(String? name) {
    for (final f in ExportFormat.values) {
      if (f.name == name) return f;
    }
    return ExportFormat.txt;
  }
}

/// 导出用的一章。
class ExportChapter {
  const ExportChapter(this.title, this.text);

  final String title;
  final String text;
}

/// 把章节列表渲染成指定格式的字节。
///
/// 纯函数：不碰文件系统、不碰网络，便于单测逐条比对。
Uint8List renderExport({
  required ExportFormat format,
  required String bookName,
  required List<ExportChapter> chapters,
  String author = '',
  String sourceName = '',
  String intro = '',
  Uint8List? coverBytes,
  String coverName = 'cover.jpg',
}) {
  switch (format) {
    case ExportFormat.txt:
      return Uint8List.fromList(
        utf8.encode(_renderTxt(bookName, chapters, author, sourceName)),
      );
    case ExportFormat.html:
      return Uint8List.fromList(
        utf8.encode(_renderHtml(bookName, chapters, author, sourceName, intro)),
      );
    case ExportFormat.epub:
      return _renderEpub(
        bookName: bookName,
        chapters: chapters,
        author: author,
        sourceName: sourceName,
        intro: intro,
        coverBytes: coverBytes,
        coverName: coverName,
      );
  }
}

/// 后台渲染：整本导出时 HTML/EPUB 的字符串拼接与压缩仍可能吃掉主线程
/// 上百毫秒，超过阈值就交给短命 isolate，避免导出瞬间掉帧。
Future<Uint8List> renderExportAsync({
  required ExportFormat format,
  required String bookName,
  required List<ExportChapter> chapters,
  String author = '',
  String sourceName = '',
  String intro = '',
  Uint8List? coverBytes,
  String coverName = 'cover.jpg',
}) {
  var total = bookName.length + author.length + sourceName.length + intro.length;
  for (final c in chapters) {
    total += c.title.length + c.text.length;
  }
  if (total < 32768) {
    return Future.value(
      renderExport(
        format: format,
        bookName: bookName,
        chapters: chapters,
        author: author,
        sourceName: sourceName,
        intro: intro,
        coverBytes: coverBytes,
        coverName: coverName,
      ),
    );
  }
  return Isolate.run(
    () => renderExport(
      format: format,
      bookName: bookName,
      chapters: chapters,
      author: author,
      sourceName: sourceName,
      intro: intro,
      coverBytes: coverBytes,
      coverName: coverName,
    ),
  );
}

// ---------------------------------------------------------------- TXT

String _renderTxt(
  String bookName,
  List<ExportChapter> chapters,
  String author,
  String sourceName,
) {
  final buf = StringBuffer()..writeln(bookName);
  if (author.isNotEmpty) buf.writeln('作者：$author');
  if (sourceName.isNotEmpty) buf.writeln('来源：$sourceName');
  buf.writeln();
  for (final c in chapters) {
    if (c.text.trim().isEmpty) continue;
    buf
      ..writeln(c.title)
      ..writeln()
      ..writeln(c.text.trimRight())
      ..writeln();
  }
  return buf.toString();
}

// ---------------------------------------------------------------- HTML

/// 单文件 HTML：所有章节顺序排下来，带锚点目录。
///
/// 刻意不用外部 CSS / JS —— 发出去的是一个文件，任何浏览器双击就能读。
String _renderHtml(
  String bookName,
  List<ExportChapter> chapters,
  String author,
  String sourceName,
  String intro,
) {
  final esc = _escape;
  final b = StringBuffer();
  b
    ..writeln('<!DOCTYPE html>')
    ..writeln('<html lang="zh-CN">')
    ..writeln('<head>')
    ..writeln('<meta charset="utf-8">')
    ..writeln(
      '<meta name="viewport" '
      'content="width=device-width, initial-scale=1">',
    )
    ..writeln('<title>${esc(bookName)}</title>')
    ..writeln('<style>')
    ..writeln(_htmlCss)
    ..writeln('</style>')
    ..writeln('</head>')
    ..writeln('<body>')
    ..writeln('<article>')
    ..writeln('<header>')
    ..writeln('<h1>${esc(bookName)}</h1>');
  if (author.isNotEmpty) b.writeln('<p class="by">${esc(author)}</p>');
  if (sourceName.isNotEmpty) {
    b.writeln('<p class="src">来源：${esc(sourceName)}</p>');
  }
  b.writeln('</header>');

  if (intro.trim().isNotEmpty) {
    b.writeln('<section class="intro">');
    for (final line in intro.trim().split('\n')) {
      if (line.trim().isEmpty) continue;
      b.writeln('<p>${esc(line.trim())}</p>');
    }
    b.writeln('</section>');
  }

  // 目录：章数很多时也不折叠，浏览器自带页内搜索够用
  if (chapters.length > 1) {
    b
      ..writeln('<nav class="toc">')
      ..writeln('<h2>目录</h2>')
      ..writeln('<ol>');
    for (var i = 0; i < chapters.length; i++) {
      b.writeln('<li><a href="#c${i + 1}">${esc(chapters[i].title)}</a></li>');
    }
    b
      ..writeln('</ol>')
      ..writeln('</nav>');
  }

  for (var i = 0; i < chapters.length; i++) {
    final c = chapters[i];
    if (c.text.trim().isEmpty) continue;
    b
      ..writeln('<section class="chapter" id="c${i + 1}">')
      ..writeln('<h2>${esc(c.title)}</h2>')
      ..write(eh.renderParagraphs(c.text))
      ..writeln('</section>');
  }

  b
    ..writeln('</article>')
    ..writeln('</body>')
    ..writeln('</html>');
  return b.toString();
}

const String _htmlCss = '''
:root { color-scheme: light dark; }
html { -webkit-text-size-adjust: 100%; }
body {
  margin: 0;
  padding: 28px 18px 64px;
  background: #f8fafc;
  color: #1a1c1e;
  font: 18px/1.75 "HarmonyOS Sans SC", "PingFang SC", "Noto Sans CJK SC", system-ui, sans-serif;
}
article { max-width: 40em; margin: 0 auto; }
header h1 { font-size: 1.55em; line-height: 1.35; margin: 0 0 .35em; }
.by, .src { margin: 0 0 .2em; font-size: .82em; color: #5f6368; }
.intro { margin: 1.6em 0; color: #444; }
.intro p { font-size: .92em; }
.toc { margin: 2em 0; padding: 14px 18px; border-radius: 14px; background: #fff; }
.toc h2 { font-size: 1em; margin: 0 0 .6em; }
.toc ol { margin: 0; padding-left: 1.3em; }
.toc li { margin: .25em 0; font-size: .92em; }
.toc a { color: #4a90d9; text-decoration: none; }
.chapter { margin: 2.4em 0 0; }
.chapter h2 { font-size: 1.12em; margin: 0 0 .8em; padding-top: 1.2em; border-top: 1px solid #e8edf2; }
.chapter p { margin: 0 0 .85em; text-indent: 2em; }
@media (prefers-color-scheme: dark) {
  body { background: #1a1c1e; color: #e8eaed; }
  .by, .src { color: #9aa0a6; }
  .intro { color: #c4c7c9; }
  .toc { background: #1e1e22; }
  .toc a { color: #7baee0; }
  .chapter h2 { border-top-color: #3d3d42; }
}
''';

// ---------------------------------------------------------------- EPUB

Uint8List _renderEpub({
  required String bookName,
  required List<ExportChapter> chapters,
  required String author,
  required String sourceName,
  required String intro,
  Uint8List? coverBytes,
  required String coverName,
}) {
  final esc = _escape;
  final bookId = _bookId(bookName, author);
  final used = <ExportChapter>[
    for (final c in chapters)
      if (c.text.trim().isNotEmpty) c,
  ];

  final archive = Archive();
  // 同时收集一份「名字 → (bytes, compress)」的线性列表，供原生 zip 直接消费。
  // archive 仅供 Dart 兜底路径使用；正常情况走原生就不必二次压缩。
  final nativeEntries = <zn.ZipEntry>[];

  void addText(String name, String content, {bool compress = true}) {
    final bytes = Uint8List.fromList(utf8.encode(content));
    final f = ArchiveFile(name, bytes.length, bytes)..compress = compress;
    archive.addFile(f);
    nativeEntries.add(zn.ZipEntry(name, bytes, compress: compress));
  }

  void addBytes(String name, Uint8List bytes, {bool compress = true}) {
    final f = ArchiveFile(name, bytes.length, bytes)..compress = compress;
    archive.addFile(f);
    nativeEntries.add(zn.ZipEntry(name, bytes, compress: compress));
  }

  // ① mimetype 必须是第一条且不压缩 —— 阅读器靠这个认 EPUB。
  addText('mimetype', 'application/epub+zip', compress: false);

  // ② META-INF/container.xml 指向 opf
  addText('META-INF/container.xml', '''<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>
''');

  // ③ EPUB3 的导航文档
  final nav = StringBuffer()
    ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
    ..writeln(
      '<html xmlns="http://www.w3.org/1999/xhtml" '
      'xmlns:epub="http://www.idpf.org/2007/ops" lang="zh-CN">',
    )
    ..writeln('<head><title>目录</title></head>')
    ..writeln('<body>')
    ..writeln('<nav epub:type="toc"><h1>目录</h1><ol>');
  for (var i = 0; i < used.length; i++) {
    nav.writeln(
      '<li><a href="ch${i + 1}.xhtml">${esc(used[i].title)}</a></li>',
    );
  }
  nav
    ..writeln('</ol></nav>')
    ..writeln('</body>')
    ..writeln('</html>');
  addText('OEBPS/nav.xhtml', nav.toString());

  // ④ 每章一个 XHTML
  for (var i = 0; i < used.length; i++) {
    final c = used[i];
    final b = StringBuffer()
      ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
      ..writeln('<!DOCTYPE html>')
      ..writeln('<html xmlns="http://www.w3.org/1999/xhtml" lang="zh-CN">')
      ..writeln('<head><title>${esc(c.title)}</title>')
      ..writeln('<link rel="stylesheet" type="text/css" href="style.css"/>')
      ..writeln('</head>')
      ..writeln('<body>')
      ..writeln('<h2>${esc(c.title)}</h2>')
      ..write(eh.renderParagraphs(c.text))
      ..writeln('</body>')
      ..writeln('</html>');
    addText('OEBPS/ch${i + 1}.xhtml', b.toString());
  }

  addText('OEBPS/style.css', _epubCss);

  final hasCover = coverBytes != null && coverBytes.isNotEmpty;
  if (hasCover) {
    addBytes('OEBPS/$coverName', coverBytes);
    addText('OEBPS/cover.xhtml', '''<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" lang="zh-CN">
<head><title>封面</title><link rel="stylesheet" type="text/css" href="style.css"/></head>
<body class="cover"><img src="${esc(coverName)}" alt="${esc(bookName)}"/></body>
</html>
''');
  }

  // ⑤ content.opf：manifest + spine
  final opf = StringBuffer()
    ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
    ..writeln(
      '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" '
      'unique-identifier="bookid">',
    )
    ..writeln('<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">')
    ..writeln('<dc:identifier id="bookid">$bookId</dc:identifier>')
    ..writeln('<dc:title>${esc(bookName)}</dc:title>')
    ..writeln('<dc:language>zh-CN</dc:language>');
  if (author.isNotEmpty) b2(opf, '<dc:creator>${esc(author)}</dc:creator>');
  if (sourceName.isNotEmpty)
    b2(opf, '<dc:source>${esc(sourceName)}</dc:source>');
  opf
    ..writeln(
      '<meta property="dcterms:modified">'
      '${_epubTime()}Z</meta>',
    )
    ..writeln(hasCover ? '<meta name="cover" content="cover-img"/>' : '')
    ..writeln('</metadata>')
    ..writeln('<manifest>')
    ..writeln(
      '<item id="nav" href="nav.xhtml" '
      'media-type="application/xhtml+xml" properties="nav"/>',
    )
    ..writeln('<item id="css" href="style.css" media-type="text/css"/>');
  for (var i = 0; i < used.length; i++) {
    opf.writeln(
      '<item id="ch${i + 1}" href="ch${i + 1}.xhtml" '
      'media-type="application/xhtml+xml"/>',
    );
  }
  if (hasCover) {
    opf.writeln(
      '<item id="cover-img" href="${esc(coverName)}" '
      'media-type="${_imageMime(coverName)}" properties="cover-image"/>',
    );
    opf.writeln(
      '<item id="coverpage" href="cover.xhtml" '
      'media-type="application/xhtml+xml"/>',
    );
  }
  opf
    ..writeln('</manifest>')
    ..writeln('<spine>');
  if (hasCover) opf.writeln('<itemref idref="coverpage"/>');
  for (var i = 0; i < used.length; i++) {
    opf.writeln('<itemref idref="ch${i + 1}"/>');
  }
  opf
    ..writeln('</spine>')
    ..writeln('</package>');
  addText('OEBPS/content.opf', opf.toString());

  // ⑥ 压成 zip：原生优先（Rust miniz_oxide，300 章 73ms/779KB），失败回落
  //    纯 Dart archive（133ms/808KB）。两者产物都经 Python zipfile 校验合法。
  final native = zn.nativeZipBuild(nativeEntries);
  if (native != null) return native;
  final zipped = ZipEncoder().encode(archive, level: Deflate.BEST_SPEED);
  if (zipped == null) {
    throw StateError('EPUB 打包失败');
  }
  return Uint8List.fromList(zipped);
}

/// 小工具：只在有值时写一行（避免 opf 里出现空标签）。
void b2(StringBuffer b, String line) => b.writeln(line);

const String _epubCss = '''
body { margin: 0 5%; font-family: "HarmonyOS Sans SC", "PingFang SC", "Noto Sans CJK SC", serif; line-height: 1.75; }
h2 { font-size: 1.1em; margin: 1.6em 0 .8em; }
p { margin: 0 0 .8em; text-indent: 2em; }
body.cover { margin: 0; padding: 0; text-align: center; }
body.cover img { max-width: 100%; max-height: 100%; }
''';

String _imageMime(String name) {
  final n = name.toLowerCase();
  if (n.endsWith('.png')) return 'image/png';
  if (n.endsWith('.webp')) return 'image/webp';
  if (n.endsWith('.gif')) return 'image/gif';
  return 'image/jpeg';
}

/// EPUB 的 unique-identifier。
///
/// 不能直接用书名：同一本书导出两次、或两本同名书，阅读器会认为是同一本。
/// 用书名 + 作者算稳定哈希，同一本书每次导出得到同一个 id（阅读器能
/// 认成「同一个条目的新版本」），不同书不会撞。
String _bookId(String bookName, String author) {
  var h = 0x811c9dc5;
  for (final b in utf8.encode('$bookName\u0000$author')) {
    h = (h ^ b) * 0x01000193 & 0xffffffff;
  }
  return 'urn:moyue:${h.toRadixString(16).padLeft(8, '0')}';
}

String _epubTime() {
  final t = DateTime.now().toUtc();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)}'
      'T${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
}

/// XML / HTML 转义（实现见 `export_html_native.dart`，单遍扫描）。
String _escape(String s) => eh.escapeHtml(s);
