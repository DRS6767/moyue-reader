/// 走 App 内 SourceRepo 钩子的番茄全链路探针（不进默认 flutter test 套件）。
///
/// 用法：
///   cd /d/NovelApp
///   unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY all_proxy
///   flutter test tool/fanqie_source_probe_test.dart
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/fanqie_client.dart';
import 'package:moyue_reader/data/source_repo.dart';

void main() {
  test('番茄独家书《十日终焉》走搜索 → 目录 → 正文', () async {
    final dir = Directory('D:/NovelApp/build/fanqie_probe_profile');
    await dir.create(recursive: true);

    final client = FanqieClient();
    await client.init(dir);
    final repo = FanqieRepository(client);

    // 与 main.dart 完全一致的注册方式。
    final sources = SourceRepo();
    sources.registerBuiltin(repo.bookSource());
    SourceRepo.fanqieSearch = repo.search;
    SourceRepo.fanqieBookInfo = repo.bookInfo;
    SourceRepo.fanqieToc = repo.toc;
    SourceRepo.fanqieContent = repo.content;
    final src = sources.enabled.firstWhere(
      (s) => s.url == FanqieRepository.sourceUrl,
      orElse: () => throw StateError('番茄书源没有注册成功'),
    );

    final books = await sources.searchOne(src, '十日终焉');
    expect(
      books.isNotEmpty,
      isTrue,
      reason: '诊断：${client.lastErrors.join(' / ')}',
    );
    final book = books.firstWhere(
      (b) => b.name == '十日终焉',
      orElse: () => books.first,
    );
    stdout.writeln('搜索命中 ${books.length}，选中 ${book.name} / ${book.bookUrl}');

    final toc = await sources.loadToc(book, src);
    expect(toc.length, greaterThan(100), reason: '目录章节数异常');
    stdout.writeln('目录 ${toc.length} 章，首章 ${toc.first.name}');

    final paragraphs = await sources.loadContent(toc.first, src);
    expect(paragraphs.isNotEmpty, isTrue);
    stdout.writeln('正文 ${paragraphs.length} 段，开头：${paragraphs.first.substring(0, paragraphs.first.length.clamp(0, 60))}');
  }, timeout: const Timeout(Duration(minutes: 3)));
}
