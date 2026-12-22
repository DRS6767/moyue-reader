/// 番茄源命令行探针：不依赖模拟器/桌面 UI，直接走 FanqieClient / FanqieRepository。
/// 需要验证 App 内 SourceRepo 钩子链路时用 tool/fanqie_source_probe_test.dart。
///
/// 用法：
///   dart run tool/fanqie_probe.dart 十日终焉
library;

import 'dart:convert';
import 'dart:io';

import 'package:moyue_reader/data/fanqie_client.dart';

Future<void> main(List<String> args) async {
  final keyword = args.isEmpty ? '十日终焉' : args.join(' ');
  final profileDir = Directory(
    args.length > 1 ? args[1] : 'D:/NovelApp/build/fanqie_probe_profile',
  );
  await profileDir.create(recursive: true);

  final client = FanqieClient();
  await client.init(profileDir);
  final repo = FanqieRepository(client);

  stdout.writeln('== 搜索：$keyword ==');
  final books = await repo.search(keyword);
  stdout.writeln('命中 ${books.length} 本');
  for (final b in books.take(5)) {
    stdout.writeln('  ${b.name} | ${b.author} | ${b.bookUrl}');
  }
  if (client.lastErrors.isNotEmpty) {
    stdout.writeln('诊断：');
    for (final e in client.lastErrors) {
      stdout.writeln('  - $e');
    }
  }
  if (books.isEmpty) {
    exitCode = 1;
    return;
  }

  final book = books.first;
  final id = RegExp(r'/page/(\d+)').firstMatch(book.bookUrl)?.group(1) ?? '';
  stdout.writeln('\n== 目录：$id ==');
  final toc = await repo.toc(book);
  stdout.writeln('章节 ${toc.length}');
  for (final ch in toc.take(3)) {
    stdout.writeln('  ${ch.name} | ${ch.url}');
  }
  if (toc.isEmpty) {
    exitCode = 2;
    return;
  }

  stdout.writeln('\n== 正文：${toc.first.name} ==');
  try {
    final paragraphs = await repo.content(toc.first);
    stdout.writeln('段落 ${paragraphs.length}');
    if (paragraphs.isNotEmpty) {
      stdout.writeln(
        '开头：${paragraphs.first.substring(0, paragraphs.first.length.clamp(0, 120))}',
      );
    }
  } catch (e) {
    stdout.writeln('正文失败：$e');
    if (client.lastContentKeyResponse != null) {
      stdout.writeln('  registerkey=${jsonEncode(client.lastContentKeyResponse)}');
    }
    if (client.lastReaderFullResponse != null) {
      final r = client.lastReaderFullResponse!;
      stdout.writeln('  readerfull=${jsonEncode(<String, dynamic>{
        'content': r['content'] is String
            ? '${(r['content'] as String).substring(0, (r['content'] as String).length.clamp(0, 80))}'
            : r['content'],
        'crypt_status': r['crypt_status'],
        'key_version': r['key_version'],
        'compress_status': r['compress_status'],
      })}');
    }
    final req = client.lastSignedRequest;
    if (req != null) {
      stdout.writeln('最后一次签名请求：');
      stdout.writeln('  ${req['method']} ${req['url']}');
      stdout.writeln('  headers=${jsonEncode(req['headers'])}');
      final body = req['body'];
      if (body is List<int>) {
        stdout.writeln('  body=${utf8.decode(body, allowMalformed: true)}');
      }
    }
    exitCode = 3;
  }
}
