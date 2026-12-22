// 规则漫画源体检：直接跑 RuleComicSource 的搜索 → 详情 → 图片。
//
// 运行：
//   dart run tool/comic_rule_probe.dart
import 'dart:convert';

import 'package:moyue_reader/manga/sources/rule_comic_source.dart';

Future<void> main() async {
  const ruleJson = {
    'id': 'baozimh',
    'name': '包子漫画',
    'baseUrl': 'https://cn.bzmanga.com',
    'searchUrl': 'https://cn.bzmanga.com/search?q={keyword}',
    'searchItem': '.comics-card',
    'searchTitle': 'h3',
    'searchCover': 'amp-img@src',
    'searchLink': 'a@href',
    'detailAuthor': '.comics-detail__author',
    'detailIntro': '.comics-detail__desc',
    'detailStatus': '.tag-list',
    'chapterItem': '.comics-chapters__item',
    'pageImage': 'amp-img.comic-contain__item@data-src',
  };
  final src = RuleComicSource(MangaSourceRule.fromJson(ruleJson));
  print('rule valid=${src.rule.valid}');

  final results = await src.search('进击的巨人');
  print('search=${results.length}');
  for (final b in results.take(3)) {
    print('  ${b.title} | ${b.url} | ${b.cover}');
  }
  if (results.isEmpty) return;

  final d = await src.detail(results.first);
  print('detail chapters=${d.chapters.length} author=${d.author}');
  print('  first=${d.chapters.first.name} ${d.chapters.first.url}');
  final pages = await src.pages(d, d.chapters.first);
  print('pages=${pages.length}');
  print('  first=${pages.first.url}');
  print('json=${jsonEncode(pages.take(2).map((e) => e.url).toList())}');
}
