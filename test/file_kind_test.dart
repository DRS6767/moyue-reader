import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/file_kind.dart';
import 'package:moyue_reader/data/importer.dart' show decodeText;

Uint8List bytes(List<int> b) => Uint8List.fromList(b);

/// `PK\x03\x04` + 30 字节固定头（后面字节随便） + 第一个条目名。
///
/// 真实局部文件头是 4 字节标识 + 26 字节固定字段，文件名紧随其后。
/// 判据只在明文里找条目名，所以中间的固定字段填 0 就行。
Uint8List zipHead(String firstEntry) {
  return bytes([
    0x50, 0x4B, 0x03, 0x04, //
    ...List.filled(26, 0),
    ...utf8.encode(firstEntry),
  ]);
}

void main() {
  group('sniffKind 认魔数', () {
    test('PDF 在开头', () {
      expect(sniffKind(ascii.encode('%PDF-1.7\n...')), FileKind.pdf);
    });

    test('PDF 头垫在 1024 字节内仍认得出', () {
      final b = bytes([...List.filled(900, 0x20), ...ascii.encode('%PDF-1.4')]);
      expect(sniffKind(b), FileKind.pdf);
    });

    test('PDF 头超出 1024 不认（不是我们该救的样本）', () {
      final b = bytes([...List.filled(1500, 0x20), ...ascii.encode('%PDF-1.4')]);
      expect(sniffKind(b), isNot(FileKind.pdf));
    });

    test('EPUB：zip 头 + mimetype', () {
      final b = zipHead('mimetypeapplication/epub+zip');
      expect(sniffKind(b), FileKind.epub);
    });

    test('EPUB：zip 头 + META-INF/container.xml', () {
      expect(sniffKind(zipHead('META-INF/container.xml')), FileKind.epub);
    });

    test('普通 ZIP 不误判成 EPUB', () {
      expect(sniffKind(zipHead('photos/001.jpg')), FileKind.zip);
    });

    test('EPUB 的 mimetype 被压缩：靠尾部中央目录认出来', () {
      // 很多打包工具照压 mimetype，头部看不到 application/epub+zip。
      // 末尾中央目录里条目名是明文，container.xml 一定在。
      final head = zipHead('xxxx');
      final tail = ascii.encode(
        'PK\x01\x02\x14\x00\x00\x00\x08\x00zzMETA-INF/container.xml',
      );
      expect(sniffKind(head, tail: tail), FileKind.epub);
    });

    test('JAR 有 META-INF 但不是 EPUB', () {
      final tail = ascii.encode(
        'PK\x01\x02META-INF/container.xmlMETA-INF/MANIFEST.MF',
      );
      expect(sniffKind(zipHead('a.class'), tail: tail), FileKind.zip);
    });

    test('DOCX 认成 docx 而不是 zip', () {
      expect(sniffKind(zipHead('[Content_Types].xml')), FileKind.docx);
    });

    test('RAR v4 / v5', () {
      expect(
        sniffKind(bytes([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x00])),
        FileKind.rar,
      );
      expect(
        sniffKind(bytes([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x01, 0x00])),
        FileKind.rar,
      );
    });

    test('7Z', () {
      expect(
        sniffKind(bytes([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C])),
        FileKind.sevenZip,
      );
    });

    test('MOBI：头 60 字节处的 BOOKMOBI', () {
      final b = bytes([...List.filled(60, 0), ...ascii.encode('BOOKMOBI')]);
      expect(sniffKind(b), FileKind.mobi);
    });

    test('PNG / JPEG / GIF 判成图片', () {
      expect(sniffKind(bytes([0x89, 0x50, 0x4E, 0x47, 1, 2])), FileKind.image);
      expect(sniffKind(bytes([0xFF, 0xD8, 0xFF, 0xE0])), FileKind.image);
      expect(sniffKind(ascii.encode('GIF89a...')), FileKind.image);
    });

    test('空文件 / 随机二进制判 unknown', () {
      expect(sniffKind(const <int>[]), FileKind.unknown);
      final rnd = bytes([for (var i = 0; i < 512; i++) (i * 37) & 0xFF]);
      expect(sniffKind(rnd), FileKind.unknown);
    });
  });

  group('文本判据不误伤中文老编码', () {
    test('UTF-8 中文', () {
      expect(sniffKind(utf8.encode('第一章 风起\n\n他抬手...')), FileKind.txt);
    });

    test('GBK 中文（无 NUL、无 utf8 合法性）', () {
      // 「第一章」的 GBK 字节：B5 DA D2 BB D5 C2
      final gbk = bytes([0xB5, 0xDA, 0xD2, 0xBB, 0xD5, 0xC2, 0x0A, 0x41]);
      expect(sniffKind(gbk), FileKind.txt);
    });

    test('UTF-8 BOM', () {
      expect(sniffKind(bytes([0xEF, 0xBB, 0xBF, 0x41])), FileKind.txt);
    });

    test('UTF-16LE BOM', () {
      expect(sniffKind(bytes([0xFF, 0xFE, 0x41, 0x00])), FileKind.txt);
    });

    test('无 BOM 的 UTF-16LE（ASCII 为主）', () {
      final b = bytes([
        for (final c in ascii.encode('hello world, this is a plain text file.'))
          ...[c, 0],
      ]);
      expect(sniffKind(b), FileKind.txt);
      expect(utf16ByteOrder(b), 1);
    });

    test('无 BOM 的 UTF-16BE', () {
      final b = bytes([
        for (final c in ascii.encode('hello world, this is a plain text file.'))
          ...[0, c],
      ]);
      expect(utf16ByteOrder(b), 2);
    });
  });

  group('安装包不进书架：.apk 与伪装成 .cbz 的 apk', () {
    test('zip 头 + AndroidManifest.xml → apk', () {
      final b = zipHead('AndroidManifest.xml');
      expect(sniffKind(b), FileKind.apk);
    });

    test('zip 头 + classes.dex → apk', () {
      expect(sniffKind(zipHead('classes.dex')), FileKind.apk);
    });

    test('中央目录在文件尾也能认（resources.arsc 只在尾巴可见）', () {
      final head = zipHead('a.jpg');
      final tail = ascii.encode('resources.arsc');
      expect(sniffKind(head, tail: tail), FileKind.apk);
    });

    test('.apk 声明 → 直接拒绝，且不给新后缀', () {
      final s = judgeImport(head: zipHead('classes.dex'), declaredExt: 'apk');
      // 后缀白名单先命中（比读内容更早一步）；两种路径都是「ext 为空 + 拒绝」。
      expect(s.kind, anyOf(FileKind.apk, FileKind.unknown));
      expect(s.ext, isEmpty);
      expect(s.note, anyOf(contains('安装包'), contains('不支持的文件类型')));
    });

    test('把 .apk 改名成 .cbz → 内容嗅探照样拒', () {
      final s = judgeImport(head: zipHead('AndroidManifest.xml'), declaredExt: 'cbz');
      expect(s.kind, FileKind.apk);
      expect(s.ext, isEmpty);
      expect(s.note, contains('安装包'));
    });

    test('可执行后缀白名单外的（.exe/.so/.bat）不看内容先拒', () {
      for (final ext in ['exe', 'so', 'bat', 'msi', 'jar', 'dex']) {
        final s = judgeImport(head: utf8.encode('随便'), declaredExt: ext);
        expect(s.kind, FileKind.unknown, reason: ext);
        expect(s.ext, isEmpty, reason: ext);
        expect(s.note, contains('不支持的文件类型'), reason: ext);
      }
    });

    test('正常 cbz（只有图片）仍然当漫画', () {
      final s = judgeImport(head: zipHead('001.jpg'), declaredExt: 'cbz');
      expect(s.kind, FileKind.zip);
      expect(s.ext, 'cbz');
    });
  });

  group('judgeImport：后缀与内容打架时听内容', () {
    test('.txt 装着 PDF → 改判 pdf 并给提示', () {
      final s = judgeImport(
        head: ascii.encode('%PDF-1.6'),
        declaredExt: 'txt',
      );
      expect(s.kind, FileKind.pdf);
      expect(s.ext, 'pdf');
      expect(s.rewrittenFrom('txt'), isTrue);
      expect(s.note, contains('PDF'));
    });

    test('.txt 装着 EPUB → 改判 epub', () {
      final s = judgeImport(
        head: zipHead('mimetypeapplication/epub+zip'),
        declaredExt: 'txt',
      );
      expect(s.kind, FileKind.epub);
      expect(s.ext, 'epub');
      expect(s.note, contains('EPUB'));
    });

    test('.epub 里其实是纯文本 → 按 txt 读', () {
      final s = judgeImport(
        head: utf8.encode('第一章 开始\n正文正文'),
        declaredExt: 'epub',
      );
      expect(s.kind, FileKind.txt);
      expect(s.ext, 'txt');
      expect(s.note, contains('纯文本'));
    });

    test('.zip 装着 RAR → 改判 rar', () {
      final s = judgeImport(
        head: bytes([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x00]),
        declaredExt: 'zip',
      );
      expect(s.kind, FileKind.rar);
      expect(s.ext, 'rar');
    });

    test('.zip 装着 EPUB → 改判 epub（漫画分支别抢）', () {
      final s = judgeImport(
        head: zipHead('mimetypeapplication/epub+zip'),
        declaredExt: 'zip',
      );
      expect(s.kind, FileKind.epub);
      expect(s.ext, 'epub');
    });

    test('.cbr 里其实是 ZIP', () {
      final s = judgeImport(head: zipHead('a.jpg'), declaredExt: 'cbr');
      expect(s.kind, FileKind.zip);
      expect(s.ext, 'zip');
    });

    test('声明 cbz + zip 内容 → 不改名，保持 cbz', () {
      final s = judgeImport(head: zipHead('a.jpg'), declaredExt: 'cbz');
      expect(s.kind, FileKind.zip);
      expect(s.ext, 'cbz');
      expect(s.rewrittenFrom('cbz'), isFalse);
    });

    test('没有扩展名 + 文本 → txt，并说明', () {
      final s = judgeImport(head: utf8.encode('正文'), declaredExt: '');
      expect(s.ext, 'txt');
      expect(s.note, isNotEmpty);
    });

    test('没有扩展名 + EPUB → epub', () {
      final s = judgeImport(
        head: zipHead('META-INF/container.xml'),
        declaredExt: '',
      );
      expect(s.ext, 'epub');
      expect(s.note, contains('EPUB'));
    });

    test('docx 声明不因内容是 zip 被改判', () {
      final s = judgeImport(
        head: zipHead('[Content_Types].xml'),
        declaredExt: 'docx',
      );
      expect(s.kind, FileKind.docx);
      expect(s.ext, 'docx');
      expect(s.rewrittenFrom('docx'), isFalse);
    });

    test('pdf 声明不做内容判定（容器可能带加密头）', () {
      final s = judgeImport(head: bytes([0, 0, 0, 1]), declaredExt: 'pdf');
      expect(s.ext, 'pdf');
      expect(s.rewrittenFrom('pdf'), isFalse);
    });

    test('图片无论声明什么都拦', () {
      final s = judgeImport(
        head: bytes([0x89, 0x50, 0x4E, 0x47]),
        declaredExt: 'txt',
      );
      expect(s.kind, FileKind.image);
      expect(s.note, contains('图片'));
    });

    test('.txt 里是二进制：不拦，但提示可能乱码', () {
      final rnd = bytes([for (var i = 0; i < 512; i++) (i * 91) & 0xFF]);
      final s = judgeImport(head: rnd, declaredExt: 'txt');
      expect(s.ext, 'txt');
      expect(s.note, contains('乱码'));
    });

    test('未知后缀 + 二进制 → 拦（ext 为空）', () {
      final rnd = bytes([for (var i = 0; i < 512; i++) (i * 91) & 0xFF]);
      final s = judgeImport(head: rnd, declaredExt: 'dat');
      expect(s.kind, FileKind.unknown);
      expect(s.ext, isEmpty);
    });
  });

  group('decodeText', () {
    test('UTF-16LE BOM 的中文能解回来', () {
      final raw = <int>[];
      for (final u in '第一章 风起'.codeUnits) {
        raw..add(u & 0xFF)..add(u >> 8);
      }
      final b = bytes([0xFF, 0xFE, ...raw]);
      expect(decodeText(b), '第一章 风起');
    });

    test('UTF-16BE BOM', () {
      final raw = <int>[];
      for (final u in '风起'.codeUnits) {
        raw..add(u >> 8)..add(u & 0xFF);
      }
      expect(decodeText(bytes([0xFE, 0xFF, ...raw])), '风起');
    });

    test('UTF-16LE 无 BOM（ASCII 为主）', () {
      final b = bytes([
        for (final c in ascii.encode('plain ascii text')) ...[c, 0],
      ]);
      expect(decodeText(b), 'plain ascii text');
    });

    test('UTF-8 的路径不被 UTF-16 抢走', () {
      expect(decodeText(utf8.encode('中文正文')), '中文正文');
    });

    test('GBK 回退仍在', () {
      final b = bytes([0xB5, 0xDA, 0xD2, 0xBB, 0xD5, 0xC2]);
      expect(decodeText(b), '第一章');
    });
  });

  group('文件名工具', () {
    test('stripExtension', () {
      expect(stripExtension('a.b.txt'), 'a.b');
      expect(stripExtension('noext'), 'noext');
      expect(stripExtension('.hidden'), '.hidden');
    });

    test('swapExtension', () {
      expect(swapExtension('《书》.txt', 'epub'), '《书》.epub');
      expect(swapExtension('download', 'epub'), 'download.epub');
      expect(swapExtension('a.tar.gz', 'zip'), 'a.tar.zip');
    });
  });
}
