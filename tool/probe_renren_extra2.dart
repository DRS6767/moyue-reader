import 'dart:io';

import 'package:moyue_reader/data/renren_api.dart';

Future<void> main() async {
  final dir = Directory('D:/tmp/renren_probe')..createSync(recursive: true);
  final api = RenrenApi.instance;
  await api.init(dir);

  final chapters = await api.chaptersAll(112);
  stdout.writeln('chapters=${chapters.length}');
  final ids = chapters.take(3).map((c) => c['chapter_id']).toList();
  stdout.writeln('ids=$ids');
  final cid = ids.isEmpty ? 0 : ids.first as int;

  final probes = <String, String>{
    '/v1/book/112/chapter/$cid/comments': 'chapter comments',
    '/v1/book/112/chapter/$cid/review': 'chapter review',
    '/v1/book/112/chapter/$cid/paragraphs': 'chapter paragraphs',
    '/v1/search?q=月关&type=author': 'search author',
    '/v1/search?q=诡秘&type=title': 'search title',
    '/v1/search/suggest?q=诡': 'suggest',
    '/v1/search/hot?q=1': 'hot word probe',
  };
  for (final e in probes.entries) {
    final q = e.key.indexOf('?');
    final path = q < 0 ? e.key : e.key.substring(0, q);
    final query = q < 0
        ? null
        : <String, Object?>{
            for (final kv in e.key.substring(q + 1).split('&'))
              kv.split('=')[0]: kv.split('=')[1],
          };
    try {
      final j = await api.raw(path, query: query);
      final data = j['data'];
      final shape = data is Map
          ? 'Map(${data.keys.take(14).join(",")})'
          : data is List
          ? 'List(${data.length})'
          : '$data';
      stdout.writeln('OK   $path  ${e.value}  code=${j['code']}  data=$shape');
    } catch (err) {
      stdout.writeln('ERR  $path  ${e.value}  $err');
    }
  }
}
