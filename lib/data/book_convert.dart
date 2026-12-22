/// 电子书格式转换：TXT ⇄ EPUB。
///
/// 为什么需要它：本项目里所有「抓下来 / 导入的书」最终都以「章节列表」的形式
/// 存在（`files/books/<key>/<i>.txt`），这对本 App 够了，但用户一旦想把书带走
/// —— 传到别的阅读器、发给朋友、备份 —— 手里只有一堆碎片或一个裸 TXT。
/// 裸 TXT 没有目录、没有书名页，很多阅读器会把它当一坨文本。
///
/// 这里只做两件真正被用到的事：
///   · **TXT / 章节列表 → EPUB3**：带目录（nav）、书名页、每章一个 XHTML；
///   · **EPUB → TXT**：给「我只想要纯文本」的场景。
///
/// 不做的：MOBI / AZW3 / PDF。这些要么有专利格式、要么是版式文档，
/// 硬转出来的东西比原文件更糟 —— 宁可报「不支持」，也不产出一个坏文件。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'zip_native.dart' as zn;

/// 转换结果。
class ConvertedBook {
  final String path;
  final int bytes;
  final String format; // epub | txt
  final int chapters;
  const ConvertedBook({
    required this.path,
    required this.bytes,
    required this.format,
    required this.chapters,
  });
}

/// 一章：标题 + 正文（正文按行给，段落边界不外泄给调用方）。
class ConvertChapter {
  final String title;
  final List<String> lines;
  const ConvertChapter(this.title, this.lines);
}

/// 支持的输出格式（也是 `convert_book` 的参数白名单）。
const kConvertTargets = {'epub', 'txt'};

/// 把「书名 + 章节」打成 EPUB3 的字节。
///
/// 结构是手写的最小合法集：`mimetype`（**不压缩**，规范要求）、
/// `META-INF/container.xml`、`OEBPS/content.opf`、`OEBPS/nav.xhtml`、
/// 每章一个 `OEBPS/text/chNNNN.xhtml`。没有 toc.ncx —— EPUB3 的 nav 就是
/// 目录，主流阅读器（含本 App、KOReader、Apple Books、微信读书导入）都认。
Uint8List buildEpubBytes({
  required String title,
  String author = '',
  String intro = '',
  List<ConvertChapter> chapters = const [],
  Uint8List? cover,
}) {
  final safeTitle = title.trim().isEmpty ? '未命名' : title.trim();
  final list = chapters.isEmpty
      ? [
          ConvertChapter('正文', const ['（这本书没有正文）']),
        ]
      : chapters;

  final files = <String, List<int>>{};

  // ---- 每章一个 XHTML ----
  final spineIds = <String>[];
  final manifest = StringBuffer();
  final navItems = StringBuffer();
  for (var i = 0; i < list.length; i++) {
    final id = 'ch${i.toString().padLeft(4, '0')}';
    final href = 'text/$id.xhtml';
    spineIds.add(id);
    manifest.writeln(
      '    <item id="$id" href="$href" '
      'media-type="application/xhtml+xml"/>',
    );
    navItems.writeln(
      '      <li><a href="$href">${_esc(list[i].title)}</a></li>',
    );
    files['OEBPS/$href'] = utf8.encode(
      _chapterXhtml(list[i], list[i].title, ''),
    );
  }

  // ---- 封面（可选）----
  var coverItem = '';
  var coverMeta = '';
  if (cover != null && cover.isNotEmpty) {
    final isPng =
        cover.length > 8 &&
        cover[0] == 0x89 &&
        cover[1] == 0x50 &&
        cover[2] == 0x4E &&
        cover[3] == 0x47;
    final ext = isPng ? 'png' : 'jpg';
    final mime = isPng ? 'image/png' : 'image/jpeg';
    files['OEBPS/cover.$ext'] = cover;
    coverItem =
        '    <item id="cover-image" href="cover.$ext" media-type="$mime" '
        'properties="cover-image"/>\n';
    coverMeta = '    <meta name="cover" content="cover-image"/>\n';
  }

  final opf = StringBuffer()
    ..writeln('<?xml version="1.0" encoding="utf-8"?>')
    ..writeln(
      '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" '
      'unique-identifier="bookid">',
    )
    ..writeln('  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">')
    ..writeln(
      '    <dc:identifier id="bookid">${_bookId(safeTitle)}</dc:identifier>',
    )
    ..writeln('    <dc:title>${_esc(safeTitle)}</dc:title>')
    ..writeln('    <dc:language>zh-CN</dc:language>');
  if (author.trim().isNotEmpty) {
    opf.writeln('    <dc:creator>${_esc(author.trim())}</dc:creator>');
  }
  if (intro.trim().isNotEmpty) {
    opf.writeln('    <dc:description>${_esc(intro.trim())}</dc:description>');
  }
  opf
    ..write(coverMeta)
    ..writeln('    <meta property="dcterms:modified">${_nowStamp()}</meta>')
    ..writeln('  </metadata>')
    ..writeln('  <manifest>')
    ..writeln(
      '    <item id="nav" href="nav.xhtml" '
      'media-type="application/xhtml+xml" properties="nav"/>',
    )
    ..writeln('    <item id="css" href="style.css" media-type="text/css"/>')
    ..write(coverItem)
    ..write(manifest)
    ..writeln('  </manifest>')
    ..writeln('  <spine>');
  for (final id in spineIds) {
    opf.writeln('    <itemref idref="$id"/>');
  }
  opf
    ..writeln('  </spine>')
    ..writeln('</package>');

  final nav =
      '''<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="zh-CN" lang="zh-CN">
<head><meta charset="utf-8"/><title>目录</title></head>
<body>
  <nav epub:type="toc" id="toc">
    <h1>目录</h1>
    <ol>
${navItems.toString().trimRight()}
    </ol>
  </nav>
</body>
</html>
''';

  final container = '''<?xml version="1.0" encoding="utf-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>
''';

  final css = '''
body { margin: 0 6%; line-height: 1.75; font-size: 1em; }
h2 { font-size: 1.15em; margin: 1.2em 0 0.8em; font-weight: 600; }
p { text-indent: 2em; margin: 0 0 0.55em; }
''';

  final archive = Archive();
  final nativeEntries = <zn.ZipEntry>[];
  void add(String name, List<int> bytes, {bool compress = true}) {
    final f = ArchiveFile(name, bytes.length, bytes);
    f.compress = compress;
    archive.addFile(f);
    nativeEntries.add(
      zn.ZipEntry(
        name,
        bytes is Uint8List ? bytes : Uint8List.fromList(bytes),
        compress: compress,
      ),
    );
  }

  // mimetype 必须第一个、且不压缩 —— 否则部分阅读器直接判「不是 EPUB」。
  add('mimetype', utf8.encode('application/epub+zip'), compress: false);
  add('META-INF/container.xml', utf8.encode(container));
  add('OEBPS/content.opf', utf8.encode(opf.toString()));
  add('OEBPS/nav.xhtml', utf8.encode(nav));
  add('OEBPS/style.css', utf8.encode(css));
  files.forEach((k, v) => add(k, v));

  // 原生优先（Rust miniz_oxide），失败回落纯 Dart archive。
  final native = zn.nativeZipBuild(nativeEntries);
  if (native != null) return native;
  final zipped = ZipEncoder().encode(archive);
  if (zipped == null) throw StateError('打包 EPUB 失败（压缩返回空）');
  return Uint8List.fromList(zipped);
}

/// 把章节拼成可读的 TXT（UTF-8）。
String buildTxtText({
  required String title,
  String author = '',
  String intro = '',
  List<ConvertChapter> chapters = const [],
}) {
  final b = StringBuffer()
    ..writeln('《${title.trim().isEmpty ? '未命名' : title.trim()}》');
  if (author.trim().isNotEmpty) b.writeln('作者：${author.trim()}');
  if (intro.trim().isNotEmpty) {
    b
      ..writeln()
      ..writeln(intro.trim());
  }
  b.writeln();
  for (final c in chapters) {
    b
      ..writeln(c.title)
      ..writeln();
    for (final l in c.lines) {
      b.writeln(l);
    }
    b.writeln();
  }
  return b.toString();
}

/// 落盘：写到 [dir] 下的安全文件名，返回结果。
Future<ConvertedBook> writeConverted({
  required Directory dir,
  required String title,
  required String format,
  required String text, // format == txt 时用
  Uint8List? epubBytes, // format == epub 时用
  required int chapters,
}) async {
  if (!await dir.exists()) await dir.create(recursive: true);
  final base = safeFileBase(title);
  final path = '${dir.path}/$base.$format';
  final file = File(path);
  final bytes = format == 'epub'
      ? (epubBytes ?? Uint8List(0))
      : utf8.encode(text);
  await file.writeAsBytes(bytes, flush: true);
  return ConvertedBook(
    path: path,
    bytes: bytes.length,
    format: format,
    chapters: chapters,
  );
}

final RegExp _kSafeFileBadRe = RegExp(r'[\\/:*?"<>|\r\n\t]');

/// 文件名去掉非法字符并截断（各系统对文件名长度都有限制）。
String safeFileBase(String s) {
  var t = s.replaceAll(_kSafeFileBadRe, '_').trim();
  if (t.isEmpty) t = '未命名';
  // 留出 `.epub` 与可能的 `(1)` 后缀，60 字符对中文书名足够。
  return t.length > 60 ? t.substring(0, 60) : t;
}

// ---------------- 内部 ----------------

String _chapterXhtml(ConvertChapter c, String title, String extraCss) {
  final b = StringBuffer()
    ..writeln('<?xml version="1.0" encoding="utf-8"?>')
    ..writeln('<!DOCTYPE html>')
    ..writeln(
      '<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="zh-CN" lang="zh-CN">',
    )
    ..writeln('<head>')
    ..writeln('  <meta charset="utf-8"/>')
    ..writeln('  <title>${_esc(title)}</title>')
    ..writeln('  <link rel="stylesheet" type="text/css" href="../style.css"/>')
    ..writeln('</head>')
    ..writeln('<body>')
    ..writeln('  <h2>${_esc(title)}</h2>');
  for (final line in c.lines) {
    final t = line.trim();
    if (t.isEmpty) continue;
    b.writeln('  <p>${_esc(t)}</p>');
  }
  b
    ..writeln('</body>')
    ..writeln('</html>');
  return b.toString();
}

String _esc(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

/// 书籍标识。用书名 + 时间戳：同一本书反复转换不该被阅读器当成同一本
/// （否则第二版永远打不开「新的那本」）。
String _bookId(String title) {
  final seed = '$title|${DateTime.now().microsecondsSinceEpoch}';
  var h = 0;
  for (final c in utf8.encode(seed)) {
    h = (h * 31 + c) & 0x7fffffff;
  }
  return 'urn:moyue:$h';
}

String _nowStamp() {
  final n = DateTime.now().toUtc();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${n.year}-${two(n.month)}-${two(n.day)}'
      'T${two(n.hour)}:${two(n.minute)}:${two(n.second)}Z';
}
