import 'dart:convert';
import 'dart:io';

import 'package:moyue_reader/data/renren_api.dart';

Future<void> main() async {
  final dir = Directory('D:/tmp/renren_probe')..createSync(recursive: true);
  final api = RenrenApi.instance;
  await api.init(dir);

  Future<void> show(String label, String path, [Map<String, Object?>? q]) async {
    try {
      final j = await api.raw(path, query: q);
      final data = j['data'];
      stdout.writeln('--- ' + label + ' code=' + (j['code'] ?? '?').toString());
      if (data is Map) {
        stdout.writeln('keys=' + data.keys.toList().toString());
        final list = data['list'];
        if (list is List) {
          stdout.writeln('list=' + list.length.toString());
          if (list.isNotEmpty && list.first is Map) {
            stdout.writeln('item=' + jsonEncode(list.first));
          }
        }
      } else if (data is List) {
        stdout.writeln('list=' + data.length.toString());
        if (data.isNotEmpty) stdout.writeln('item=' + jsonEncode(data.first));
      } else {
        stdout.writeln('data=' + data.toString());
      }
    } catch (e) {
      stdout.writeln('--- ' + label + ' ERR ' + e.toString());
    }
  }

  await show('list new', '/v1/request/list', {'tab': 'new', 'page': 1});
  try {
    final j = await api.raw('/v1/request/detail', query: {'id': 259});
    stdout.writeln('detail259=' + jsonEncode(j['data']));
  } catch (e) {
    stdout.writeln('detail ERR ' + e.toString());
  }
  await show('list hot', '/v1/request/list', {'tab': 'hot', 'page': 1});
}
