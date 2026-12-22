import 'dart:convert';
import 'dart:io';
import 'package:moyue_reader/data/adult_gate.dart';
import 'package:moyue_reader/data/models.dart';

void main() {
  var total = 0;
  var adult = 0;
  final hits = <String>{};
  final files = ['assets/sources.json','assets/sources_extra.json','assets/sources_fresh.json','assets/sources_live.json','assets/sources_pack.json','assets/sources_pool.json'];
  for (final f in files) {
    final raw = jsonDecode(File(f).readAsStringSync());
    for (final e in raw as List) {
      final s = BookSource.fromJson(Map<String,dynamic>.from(e as Map));
      total++;
      if (s.isAdult) { adult++; hits.add('${s.name} | ${s.group} | ${s.url}'); }
    }
  }
  print('total=$total adult=$adult distinct=${hits.length}');
  for (final h in hits) print(h);
}
