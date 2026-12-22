/// 附件读取与产物文件名的边界。
///
/// 这两处都是「静默出错」的高危区：读错了模型就在胡编，名字没洗干净就写不进
/// 文件系统（甚至穿越目录）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:fast_gbk/fast_gbk.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/core/artifact_store.dart';
import 'package:moyue_reader/assistant/core/attachment_reader.dart';
import 'package:moyue_reader/core/native.dart';

void main() {
  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('moyue_attach_');
  });

  tearDown(() async {
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  Future<PickedFile> write(String name, String content) async {
    final f = File('${tmp.path}/$name');
    await f.writeAsBytes(utf8.encode(content));
    return PickedFile(f.path, name);
  }

  group('附件读取', () {
    test('TXT 读成纯文本', () async {
      final f = await write('a.txt', '第一段\n第二段');
      final a = await AttachmentReader.read(f);
      expect(a.text, '第一段\n第二段');
      expect(a.chars, 7);
      expect(a.truncated, isFalse);
      expect(a.label, contains('a.txt'));
    });

    test('超长文本截断并标记', () async {
      final big = '字' * (AttachmentReader.maxChars + 500);
      final f = await write('big.txt', big);
      final a = await AttachmentReader.read(f);
      expect(a.truncated, isTrue);
      expect(a.text.length, AttachmentReader.maxChars);
      expect(a.chars, big.length);
      expect(a.label, contains('已截断'));
    });

    test('GBK 编码的 TXT 读成中文，不是一屏「锟斤拷」', () async {
      // 国内书站导出的 TXT 大多是 GBK。只按 UTF-8 解不会抛，只会全是替换
      // 字符 —— 模型拿着乱码答，用户只会觉得「AI 读不懂我发的书」。
      final bytes = gbk.encode('第一章 测试\n这是正文。');
      final f = File('${tmp.path}/gbk.txt');
      await f.writeAsBytes(bytes);
      final a = await AttachmentReader.read(PickedFile(f.path, 'gbk.txt'));
      expect(a.text, contains('第一章'));
      expect(a.text, contains('这是正文'));
      expect(a.text.contains('\uFFFD'), isFalse);
    });

    test('HTML 去标签、段落变换行', () async {
      final f = await write(
        'a.html',
        '<html><body><h1>标题</h1><p>第一段</p><p>第二段</p>'
            '<script>var x=1;</script></body></html>',
      );
      final a = await AttachmentReader.read(f);
      expect(a.text, contains('标题'));
      expect(a.text, contains('第一段'));
      expect(a.text, isNot(contains('<p>')));
      expect(a.text, isNot(contains('var x=1')));
    });

    test('PDF 直说做不了，不给乱码', () async {
      final f = await write('book.pdf', '%PDF-1.4 fake');
      expect(
        () => AttachmentReader.read(f),
        throwsA(
          isA<AttachmentException>().having(
            (e) => e.message,
            'message',
            contains('PDF'),
          ),
        ),
      );
    });

    test('后缀不认识但内容是纯文本：照读', () async {
      // 网盘下载的 `download`、`x.php`、`.bin` 里可能真是一本书。
      // v1.26.50 起按文件头判类型，能读就读，不再因为后缀陌生就拒绝。
      final f = await write('x.bin', 'abc');
      final a = await AttachmentReader.read(f);
      expect(a.text, 'abc');
    });

    test('后缀不认识且内容是二进制：报错', () async {
      final f = File('${tmp.path}/x.bin');
      // NUL 与控制字符混杂，任何文本编码都解不成人话
      await f.writeAsBytes([
        for (var i = 0; i < 400; i++) (i * 73 + 5) & 0xFF,
      ]);
      expect(
        () => AttachmentReader.read(PickedFile(f.path, 'x.bin')),
        throwsA(isA<AttachmentException>()),
      );
    });

    test('EPUB 改名成 .txt 也能按 EPUB 读', () async {
      // 站点过滤脚本、分享工具都可能改后缀。按内容判类型后，
      // 附件链路不会再把 ZIP 二进制当正文喂给模型。
      final src = File('${tmp.path}/real.epub');
      final z = ZipEncoder();
      final ar = Archive()
        ..addFile(ArchiveFile.string('mimetype', 'application/epub+zip'))
        ..addFile(
          ArchiveFile.string('META-INF/container.xml', '<container/>'),
        )
        ..addFile(
          ArchiveFile.string(
            'OEBPS/ch1.xhtml',
            '<html><body><p>第一章 正文</p></body></html>',
          ),
        );
      await src.writeAsBytes(z.encode(ar)!);
      final a = await AttachmentReader.read(PickedFile(src.path, '《书》.txt'));
      expect(a.text, contains('第一章 正文'));
    });

    test('空文件报「空文件」', () async {
      final f = await write('empty.txt', '');
      expect(
        () => AttachmentReader.read(f),
        throwsA(
          isA<AttachmentException>().having(
            (e) => e.message,
            'message',
            contains('空文件'),
          ),
        ),
      );
    });
  });

  group('产物文件名', () {
    test('路径分隔符与非法字符被替换', () {
      final s = ArtifactStore.safeFileName('../../etc/pass:wd?.md');
      expect(s.contains('/'), isFalse);
      expect(s.contains(':'), isFalse);
      expect(s.contains('?'), isFalse);
    });

    test('换行被压掉（模型很爱在名字里换行）', () {
      final s = ArtifactStore.safeFileName('第1章\n落雪.md');
      expect(s.contains('\n'), isFalse);
    });

    test('超长名字截断但保留扩展名', () {
      final s = ArtifactStore.safeFileName('${'很' * 80}.md');
      expect(s.length, lessThanOrEqualTo(60));
      expect(s.endsWith('.md'), isTrue);
    });

    test('正常名字原样保留', () {
      expect(ArtifactStore.safeFileName('第1章 落雪.md'), '第1章 落雪.md');
    });
  });
}
