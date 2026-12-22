// 人人书库真实链路探针（联网）：注册 → 搜索 → 详情 → 目录 → 正文。
//
// 只用 `dart run tool/probe_renren.dart` 跑，不要放进 `flutter test`：
// flutter_test 会把 HttpClient 换成假实现，所有请求都返回 400。
//
// 判据：
//   · 搜索能出书名/作者 → 签名与设备注册都对；
//   · 目录条数与 detail.chapter_count 相差 ±1（源站删章导致）→ 分页正确；
//   · 正文首段是中文句子 → 换行清洗正确。
library;

import 'dart:io';

import 'package:moyue_reader/data/renren_api.dart';

Future<void> main() async {
  final api = RenrenApi.instance;
  final dir = Directory.systemTemp.createTempSync('renren_probe');
  await api.init(dir);
  stdout.writeln('did=${api.did} device=${api.hasDevice}');

  final sw = Stopwatch()..start();
  try {
    final hits = await api.search('斗罗');
    stdout.writeln('search 斗罗 -> ${hits.length} 条');
    for (final b in hits.take(3)) {
      stdout.writeln('  · ${b['title']} / ${b['author']} / ${b['word_count_text']}');
    }

    final detail = await api.bookDetail(4101);
    stdout.writeln('detail 4101 -> ${detail['title']} 章数=${detail['chapter_count']} '
        '字数=${detail['word_count_text']} 完结=${detail['is_finished']}');

    final toc = await api.chaptersAll(4101);
    stdout.writeln('toc -> ${toc.length} 章，首章=${toc.first['title']}，末章=${toc.last['title']}');

    final cid = (toc.first['chapter_id'] as num).toInt();
    final raw = await api.chapterText(4101, cid);
    final lines = RenrenApi.splitContent(raw);
    stdout.writeln('content cid=$cid -> ${lines.length} 段，${lines.join('').length} 字');
    for (final l in lines.take(3)) {
      stdout.writeln('  | ${l.length > 40 ? '${l.substring(0, 40)}…' : l}');
    }
  } catch (e, st) {
    stdout.writeln('FAILED: $e');
    stdout.writeln(st);
  } finally {
    stdout.writeln('elapsed ${sw.elapsedMilliseconds}ms');
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
    exit(0);
  }
}