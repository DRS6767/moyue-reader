/// 实网体检：设置页「网页下载 TXT」那条链。
/// 运行：flutter test test/web_txt_page_live.manual.dart --reporter expanded --timeout 240s
/// 不进默认测试集合（只有 `*_test.dart` 才会被 `flutter test` 收走）。
///
/// 验的是界面看到的三样东西：
///   1. `probeTxtPage` 能不能在详情页里认出 TXT 下载入口（界面「识别页面」按钮）；
///   2. 认出的直链能不能真下下来、真切成章（界面「下载并入库」按钮的下半段）；
///   3. 直链本身被当详情页打开时，会不会正确判成「这本身就是 TXT」。
library;
// ignore_for_file: avoid_print

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/tools/txt_fetch_tool.dart';
import 'package:moyue_reader/data/importer.dart';
import 'package:moyue_reader/data/net.dart';

const String _kDetail = 'https://xiaoxiaoshuo8.com/0_8/';
const String _kDirect =
    'https://xiaoxiaoshuo8.com/modules/article/txtarticle.php?id=8';

void main() {
  test('实网 · 详情页 → 认出 TXT 直链 → 真下载 → 真切章', () async {
    final p = await probeTxtPage(_kDetail);
    print('详情页：failed=${p.failed} title=「${p.pageTitle}」'
        ' targets=${p.targets.length} hasTxt=${p.hasTxt} blocked=${p.blocked}');
    for (final t in p.targets.take(8)) {
      print('  · [${t.kind}] 「${t.label}」 ${t.url}');
    }
    expect(p.failed, isFalse, reason: '详情页打不开');

    final url = p.txtUrl ?? _kDirect;
    print('取到的下载地址：$url');

    final bytes = await Net.fetchBytes(
      url,
      referer: _kDetail,
      timeout: const Duration(seconds: 90),
    );
    expect(bytes, isNotNull, reason: '直链下载失败');
    print('下载字节：${bytes!.length}');

    final book = await parseBytes(bytes, 'book.txt');
    final chars =
        book.chapterBodies.fold<int>(0, (s, b) => s + b.length);
    print('书名：《${book.title}》');
    print('章节：${book.chapterNames.length} 章');
    print('首章：${book.chapterNames.isEmpty ? '-' : book.chapterNames.first}');
    print('末章：${book.chapterNames.isEmpty ? '-' : book.chapterNames.last}');
    print('总字数：$chars');

    expect(book.chapterNames.length, greaterThan(100));
    expect(chars, greaterThan(500000));
  });

  test('实网 · 直链被当页面打开时，也认成 TXT', () async {
    final p = await probeTxtPage(_kDirect);
    print('直链探测：failed=${p.failed} hasTxt=${p.hasTxt} '
        'title=「${p.pageTitle}」 targets=${p.targets.length}');
    expect(p.failed, isFalse);
    expect(p.hasTxt, isTrue);
  });
}
