import 'package:flutter_test/flutter_test.dart';

import '../lib/data/go_site_adapters.dart';
import '../lib/data/models.dart';

void main() {
  test('go 适配器实网冒烟', () async {
    final src = BookSource.fromJson({
      'bookSourceName': '起点（go）',
      'bookSourceUrl': 'https://m.qidian.com',
      'goSite': 'qidian',
    });
    final books = await GoSiteAdapters.search(src, '重生').timeout(
      const Duration(seconds: 40),
    );
    // ignore: avoid_print
    print('SMOKE_RESULT=${books.length} FIRST=${books.isEmpty ? '' : books.first.name}');
    expect(books, isNotEmpty);
  }, timeout: const Timeout(Duration(minutes: 2)));
}
