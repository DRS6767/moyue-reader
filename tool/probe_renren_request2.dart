import 'dart:convert';
import 'dart:io';

import 'package:moyue_reader/data/renren_api.dart';

Future<void> main() async {
  final dir = Directory('D:/tmp/renren_probe')..createSync(recursive: true);
  final api = RenrenApi.instance;
  await api.init(dir);

  final ids = <int>[];
  for (final tab in ['new', 'hot', 'all']) {
    final j = await api.raw('/v1/request/list', query: {'tab': tab, 'page': 1});
    final data = j['data'];
    final list = data is Map ? data['list'] : null;
    if (list is! List) continue;
    for (final e in list) {
      if (e is! Map) continue;
      final reply = (e['reply'] ?? '').toString();
      final likes = (e['likes'] as num?)?.toInt() ?? 0;
      if (reply.isNotEmpty || likes > 6) ids.add((e['id'] as num).toInt());
    }
  }
  stdout.writeln('candidates=' + ids.take(4).toString());
  for (final id in ids.take(3)) {
    final j = await api.raw('/v1/request/detail', query: {'id': id});
    stdout.writeln('=== id=' + id.toString() + ' ' + jsonEncode(j['data']));
  }
}
