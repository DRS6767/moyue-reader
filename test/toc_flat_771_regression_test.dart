/// 真实站目录页回归：771 条平铺章节，一条卷名都不许有。
///
/// 【这份 fixture 是怎么来的】
/// 用户报「AI 扒了 763 章、书架只剩 154 章」。他给的那本书的目录页
/// （`tool/_probe_tmp/x8_toc.html`，84KB，771 章）被存下来，是这次的真实证据。
///
/// 【当年错在哪】
/// 那本书的章名**自带了「第N卷」前缀**：
///   `第二卷 序章` / `第三卷 请假条` / `第四卷 序章（4600字）` / `第五卷 终幕`
/// 一共 11 条。`isVolumeTitle` 把它们判成卷 → `planVolumeExpansion` 看到
/// 「11 个卷里 7 个下面有章」→ 判为分卷目录 → 调用方拿**章节正文页地址**
/// 当卷页去抓 → 整份目录作废。
///
/// 书架上的 154 章不是入库丢的（771 里正好 617 条带卷前缀、154 条不带，
/// 是个巧合数字），是抓取侧这一层就已经坏了。
///
/// 【这条测试守什么】
/// 只要这 11 条里又有一条被判成卷，或整页被判成分卷目录，这条就红。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/assistant/search/toc_reader.dart';
import 'package:moyue_reader/assistant/tools/volume_expand.dart';

void main() {
  late String html;
  late TocRead read;

  setUpAll(() {
    html = File('test/fixtures/toc_flat_771.html').readAsStringSync();
    read = readTocFull(
      html,
      baseUrl: 'https://www.xuanhuange.info/book/12345/',
    );
  });

  test('771 条平铺章节能读出来，不许只剩几十条', () {
    expect(
      read.entries.length,
      greaterThanOrEqualTo(760),
      reason: '目录页有 771 章，读出来的条目数不许掉太多',
    );
  });

  test('一条卷名都不许有（这 11 条其实是章名）', () {
    final vols = [
      for (final e in read.entries)
        if (isVolumeTitle(e.title)) e.title,
    ];
    expect(
      vols,
      isEmpty,
      reason: '这些是章名自带的「第N卷」前缀，判成卷就会把整份目录搞坏：\n'
          '${vols.join('\n')}',
    );
  });

  test('整页不判成分卷目录', () {
    final plan = planVolumeExpansion(read.entries);
    expect(
      plan.isVolumeToc,
      isFalse,
      reason: '判成分卷目录后，调用方会拿章节正文页地址当卷页去抓。'
          'plan.reason = ${plan.reason}',
    );
    expect(plan.volumesToExpand, isEmpty);
  });

  test('首尾章名对得上（不是从末章倒着读的）', () {
    expect(read.entries.first.title, contains('序'));
    expect(read.entries.last.title, isNotEmpty);
  });
}