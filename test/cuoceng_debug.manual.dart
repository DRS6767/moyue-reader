/// 单点排查：cuoceng 的目录为什么只有 4 章。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../lib/data/models.dart';
import '../lib/data/source_repo.dart';

class _Direct extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..findProxy = ((_) => 'DIRECT')
        ..connectionTimeout = const Duration(seconds: 15);
}

void main() {
  HttpOverrides.global = _Direct();
  test('cuoceng 目录', () async {
    final raw = jsonDecode(
        File('tool/candidates_g9.json').readAsStringSync()) as Map;
    final v = raw['www.cuoceng.org'] as Map;
    final src = BookSource.fromJson(Map<String, dynamic>.from(v));
    // ignore: avoid_print
    print('名称=${src.name} chapterList=${src.ruleToc['chapterList']}');
    final book = Book(
      name: '大一实习，你跑去749收容怪物',
      bookUrl:
          'https://www.cuoceng.org/book/chapter/77294407-deee-4494-bbf5-ca7b412a1c0e.html',
      sourceUrl: src.url,
      sourceName: src.name,
    );
    final toc = await SourceRepo().loadToc(book, src);
    // ignore: avoid_print
    print('章节数=${toc.length}');
    for (final c in toc.take(6)) {
      // ignore: avoid_print
      print('  ${c.name} → ${c.url}');
    }
  }, timeout: const Timeout(Duration(minutes: 2)));
}
