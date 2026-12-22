/// 目录选择器体检：在 App 自己的 CSS 引擎上跑候选 chapterList，
/// 看章数、首章是不是「欢迎收藏」这种占位。
///
/// 运行: flutter test test/pager_toc.manual.dart --reporter expanded
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../lib/data/rule_eval.dart';

/// host -> (书页 fixture, 候选 chapterList)
const Map<String, (String, List<String>)> kCases = {
  'www.biqu5200.com': ('www.biqu5200.com_book', [
    'class.book_list book_list2@class.col-md-3@a',
    'class.book_list2@class.col-md-3@a',
  ]),
  'm.wsskw.com': ('m.wsskw.com_book', [
    'class.chapter.1@li@a',
    'class.chapter!1@li:not(:first-child)@a',
  ]),
  'm.qudushu.com': ('qudushu_book', [
    'class.list_xm.1@ul@li@a',
    'class.list_xm!1@ul@li:not(:first-child)@a',
  ]),
  'www.fushubook.com': ('www.fushubook.com_book', ['id.newlist@a']),
  'www.biqusk.com': ('www.biqusk.com_book', [
    'id.list@tag.dd@tag.a',
    'id.list@dd:not(:first-child)@a',
  ]),
  'www.biquw.com': ('biquw_book', [
    'class.book_list@li',
    'class.book_list@li:not(:first-child)',
  ]),
  'www.xs5200.com': ('www.xs5200.com_book', [
    'id.list@tag.dd',
    'id.list@dd:not(:first-child)',
  ]),
  'www.yunxs.info': ('yunxs_book', [
    '.list_box li a',
    '.list_box li:not(:first-child) a',
  ]),
  'www.weilaitianwang.com': ('wltw_book', ['id.list@dd']),
  'www.xiguaks.com': ('www.xiguaks.com_book', ['a[href*=/segment/]']),
};

void main() {
  for (final e in kCases.entries) {
    test(e.key, () async {
      final f = File('tool/fixdump/${e.value.$1}.html');
      if (!f.existsSync()) {
        // ignore: avoid_print
        print('${e.key}: 缺 fixture');
        return;
      }
      final raw = f.readAsStringSync();
      for (final rule in e.value.$2) {
        final page = RuleDoc(raw: raw, baseUrl: 'https://x/');
        final items = await RuleEval.list(rule, page);
        final names = <String>[];
        for (final n in items.take(3)) {
          names.add((await RuleEval.str('text', n)).trim());
        }
        // ignore: avoid_print
        print('${e.key}  [$rule] 条目=${items.length} 首3=$names');
      }
    });
  }
}