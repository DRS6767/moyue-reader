/// 实网复核（manual，默认不进 `flutter test` 全量）：抓一个真站的目录，跑分卷判定。
///
/// 跑法：`flutter test test/scrape_volume_live.manual.dart`
/// 不跑：文件名以 `.manual.dart` 结尾，`flutter test` 不会自动收它。
///
/// 用户报的 bug 是「扒了 700 多章、6 卷，入库只剩第一卷」。这里做实网观测：
///   1. readnovel.com《凡人修仙传》目录 —— 章名写成「第三卷 第一百九十三章 …」，
///      旧 `isVolumeTitle` 把 2253 条全判成卷、把整本目录展开成一堆正文页；
///   2. 报出 readToc → planVolumeExpansion → entries.length 三个真实数字。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:moyue_reader/assistant/search/toc_reader.dart';
import 'package:moyue_reader/assistant/tools/volume_expand.dart';

const _ua = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';

Future<String?> _get(String url) async {
  try {
    final r = await http
        .get(Uri.parse(url), headers: {'User-Agent': _ua})
        .timeout(const Duration(seconds: 25));
    if (r.statusCode >= 400) {
      stdout.writeln('HTTP ${r.statusCode} $url');
      return null;
    }
    return utf8.decode(r.bodyBytes, allowMalformed: true);
  } catch (e) {
    stdout.writeln('抓取失败 $url：$e');
    return null;
  }
}

void main() {
  test('实网：readnovel 凡人修仙传目录的分卷判定与章数', () async {
    const url = 'https://www.readnovel.com/book/22305390000123802';
    final html = await _get(url);
    if (html == null) {
      stdout.writeln('⚠️ 没跑通：readnovel 抓不下来（网络/封锁），本次不填数字。');
      return;
    }
    final toc = readToc(html, baseUrl: url);
    final vols = toc.where((e) => isVolumeTitle(e.title)).toList();
    final plan = planVolumeExpansion(toc);
    stdout
      ..writeln('LIVE readnovel bytes=${html.length}')
      ..writeln('LIVE tocChapters=${toc.length}')
      ..writeln('LIVE volumeTitles=${vols.length}  首条=${vols.isEmpty ? '' : vols.first.title}')
      ..writeln('LIVE isVolumeToc=${plan.isVolumeToc} totalVolumes=${plan.totalVolumes}')
      ..writeln('LIVE writtenChapters(=toc.length, 无链式延展)=${toc.length}')
      ..writeln('LIVE first=${toc.isEmpty ? '' : toc.first.title}')
      ..writeln('LIVE last=${toc.isEmpty ? '' : toc.last.title}');
    expect(toc.length, greaterThan(700)); // 用户说的「700 多章」
  }, timeout: const Timeout(Duration(minutes: 2)));
}