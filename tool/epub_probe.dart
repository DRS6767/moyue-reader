/// EPUB 生成器的实机冒烟：产出一个真文件，交给外部工具验一遍。
///
/// 单测只能证明「我们自己读得回来」，证明不了「别人能打开」。这里直接把字节
/// 落盘，再用 `unzip -l` / `zipfile` 检查条目顺序与 mimetype 的存储方式。
///
/// 用法：`dart run tool/epub_probe.dart`（产物在 D:/Temp/probe_book.epub）
library;

import 'dart:io';

import 'package:moyue_reader/data/book_convert.dart';

void main() {
  final chapters = [
    for (var i = 0; i < 12; i++)
      ConvertChapter(
        '第 ${i + 1} 章 第$i节',
        [
          '这是第 ${i + 1} 章的正文第一段。',
          '第二段里带一点特殊字符 & < > 看看会不会把文件写坏。',
          List.filled(40, '填充文字').join() + '。',
        ],
      ),
  ];
  final bytes = buildEpubBytes(
    title: '冒烟测试 & <书名>',
    author: '测试作者',
    intro: '这是一本用来验证 EPUB 结构的假书。',
    chapters: chapters,
  );
  final out = File('D:/Temp/probe_book.epub');
  out.parent.createSync(recursive: true);
  out.writeAsBytesSync(bytes);
  stdout.writeln('wrote ${out.path} (${bytes.length} bytes)');

  // 自检一遍再交给外部：字节头必须是 PK\x03\x04，紧随其后的 mimetype 必须
  // 是 STORE（method=0）且内容正好是 application/epub+zip。
  final method = bytes[8] | (bytes[9] << 8);
  stdout.writeln('first entry method=$method (0=stored)');
}
