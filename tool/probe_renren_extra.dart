import 'dart:io';

import 'package:moyue_reader/data/renren_api.dart';

/// 探针：人人书库还有哪些接口没接（章评 / 作者 / 热搜 / 相关推荐…）。
Future<void> main() async {
  final dir = Directory('D:/tmp/renren_probe')..createSync(recursive: true);
  final api = RenrenApi.instance;
  await api.init(dir);

  const probes = <String, Map<String, Object?>>{
    '/v1/book/112': <String, Object?>{},
    '/v1/book/112/comments': <String, Object?>{},
    '/v1/book/112/chapter/1/comments': <String, Object?>{},
    '/v1/comments': <String, Object?>{'book_id': 112, 'chapter_id': 1},
    '/v1/book/112/comments#chapter': <String, Object?>{'chapter_id': 1},
    '/v1/chapter/comments': <String, Object?>{'book_id': 112, 'chapter_id': 1},
    '/v1/book/112/author': <String, Object?>{},
    '/v1/author': <String, Object?>{'name': '月关'},
    '/v1/search': <String, Object?>{'q': '诡秘', 'type': 'author'},
    '/v1/hot': <String, Object?>{},
    '/v1/search/hot': <String, Object?>{},
    '/v1/book/112/related': <String, Object?>{},
    '/v1/recommend': <String, Object?>{'book_id': 112},
    '/v1/notice': <String, Object?>{},
    '/v1/config': <String, Object?>{},
    '/v1/book/112/progress': <String, Object?>{},
    '/v1/progress': <String, Object?>{'book_id': 112},
  };

  for (final e in probes.entries) {
    try {
      final j = await api.raw(
        e.key,
        query: e.value.isEmpty ? null : e.value,
      );
      final data = j['data'];
      final shape = data is Map
          ? 'Map(${data.keys.take(12).join(",")})'
          : data is List
          ? 'List(${data.length})'
          : '$data';
      stdout.writeln('OK   ${e.key}  code=${j['code']}  msg=${j['msg']}  data=$shape');
    } catch (err) {
      stdout.writeln('ERR  ${e.key}  $err');
    }
  }
}
