import 'dart:io';

import 'package:moyue_reader/data/renren_api.dart';

/// 验证批量正文端点：一次 50 章是不是真能拿回来，段落切得对不对。
Future<void> main() async {
  final dir = Directory('D:/tmp/renren_probe')..createSync(recursive: true);
  final api = RenrenApi.instance;
  await api.init(dir);

  final chapters = await api.chaptersAll(112);
  final ids = [
    for (final c in chapters)
      if ((c['chapter_id'] as num?)?.toInt() != null)
        (c['chapter_id'] as num).toInt(),
  ];
  stdout.writeln('chapters=' + chapters.length.toString() + ' ids=' + ids.take(6).toString());

  final sw = Stopwatch()..start();
  final batch = await api.offlineChunks(112, ids.take(50).toList());
  sw.stop();
  stdout.writeln('batch50 ms=' + sw.elapsedMilliseconds.toString() + ' got=' + batch.length.toString());
  var totalLines = 0;
  for (final e in batch.entries) {
    totalLines += e.value.length;
  }
  final first = batch.values.isEmpty ? const <String>[] : batch.values.first;
  stdout.writeln('totalLines=' + totalLines.toString() + ' firstLen=' + first.length.toString());
  stdout.writeln('sample=' + (first.isEmpty ? '-' : first.first.substring(0, first.first.length > 40 ? 40 : first.first.length)));

  // 单章对照：逐章取一次，比较耗时与内容是否一致。
  final sw2 = Stopwatch()..start();
  final one = await api.chapterText(112, ids.first);
  sw2.stop();
  final oneLines = RenrenApi.splitContent(one);
  stdout.writeln('single ms=' + sw2.elapsedMilliseconds.toString() + ' lines=' + oneLines.length.toString());
  final same = batch[ids.first]?.length == oneLines.length;
  stdout.writeln('sameAsSingle=' + same.toString());
}
