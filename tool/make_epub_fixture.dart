/// 生成一个带插图的 EPUB 测试样本（只在测试里用，不进 App 资源）。
///
/// 为什么要造而不是下载：真实 EPUB 里最坑的几处结构差异（属性单引号、
/// 路径带 `..`、图片与 xhtml 不同目录、spine 里混着 cover）恰好是
/// 「整本打不开 / 图全丢」的根因。样本把这些都塞进去，回归才有意义。
///
/// 用法：`dart run tool/make_epub_fixture.dart`
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';

/// 一个 8×8 的合法 PNG（最小体积，只验证字节链路通不通）。
final Uint8List _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAYAAADED76LAAAAF0lEQVR42mP8z8BQz0AEYBxV'
  'SF+FAA0kA/8T2a3sAAAAAElFTkSuQmCC',
);

void main() {
  final archive = Archive();

  void add(String name, String content) {
    final bytes = Uint8List.fromList(utf8.encode(content));
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  }

  void addBytes(String name, List<int> bytes) {
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  }

  // mimetype 必须是第一个条目且不压缩（EPUB 规范）
  add('mimetype', 'application/epub+zip');
  add('META-INF/container.xml', '''
<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>
''');

  // OPF 故意用单引号属性：很多导出工具（Calibre / Sigil 的老版本）这样写，
  // 只认双引号的解析器会直接判定「manifest 为空」→ 整本打不开。
  add('OEBPS/content.opf', '''
<?xml version='1.0' encoding='utf-8'?>
<package xmlns='http://www.idpf.org/2007/opf' version='2.0' unique-identifier='id'>
  <metadata>
    <dc:title xmlns:dc='http://purl.org/dc/elements/1.1/'>插图测试书</dc:title>
    <dc:creator xmlns:dc='http://purl.org/dc/elements/1.1/'>墨月</dc:creator>
    <meta name='cover' content='cover-img'/>
  </metadata>
  <manifest>
    <item id='ncx' href='toc.ncx' media-type='application/x-dtbncx+xml'/>
    <item id='c1' href='Text/ch1.xhtml' media-type='application/xhtml+xml'/>
    <item id='c2' href='Text/ch2.xhtml' media-type='application/xhtml+xml'/>
    <item id='cover-img' href='Images/cover.png' media-type='image/png'/>
    <item id='fig1' href='Images/fig1.png' media-type='image/png'/>
    <item id='fig2' href='Images/fig2.png' media-type='image/png'/>
  </manifest>
  <spine toc='ncx'>
    <itemref idref='c1'/>
    <itemref idref='c2'/>
  </spine>
</package>
''');

  add('OEBPS/toc.ncx', '''
<?xml version='1.0' encoding='utf-8'?>
<ncx xmlns='http://www.daisy.org/z3986/2005/ncx/' version='2005-1'>
  <navMap>
    <navPoint id='n1' playOrder='1'><navLabel><text>第一章 起点</text></navLabel><content src='Text/ch1.xhtml'/></navPoint>
    <navPoint id='n2' playOrder='2'><navLabel><text>第二章 插图</text></navLabel><content src='Text/ch2.xhtml'/></navPoint>
  </navMap>
</ncx>
''');

  // 第一章：纯文字（顺带验证“没有图的章节不该被塞进图片行”）
  add('OEBPS/Text/ch1.xhtml', '''
<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>第一章 起点</title></head>
<body>
<h1>第一章 起点</h1>
<p>这是第一章的正文段落，讲一些有的没的，长度足够触发保留。</p>
<p>第二段正文，同样要有足够的长度，否则会被判成空段落丢掉。</p>
</body></html>
''');

  // 第二章：文字里夹两张插图，路径写法故意用 `../Images/`（相对 xhtml 目录）
  // 和绝对包内路径（相对包根）两种，覆盖 _readEpubImage 的两条分支。
  add('OEBPS/Text/ch2.xhtml', '''
<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>第二章 插图</title></head>
<body>
<h1>第二章 插图</h1>
<p>图前的一段文字，用来验证插图行会落在正确的位置上。</p>
<img src="../Images/fig1.png" alt="插图一"/>
<p>两张图中间的文字段落，位置检查点。</p>
<img src="/OEBPS/Images/fig2.png" alt="插图二"/>
<p>图后的收尾段落，同样需要足够长度才不会被过滤。</p>
</body></html>
''');

  addBytes('OEBPS/Images/cover.png', _png);
  addBytes('OEBPS/Images/fig1.png', _png);
  addBytes('OEBPS/Images/fig2.png', _png);

  final encoded = ZipEncoder().encode(archive)!;
  final out = File('test/fixtures/测试插图.epub');
  out.writeAsBytesSync(encoded);
  stdout.writeln('写入 ${out.path}，${encoded.length} 字节');
}