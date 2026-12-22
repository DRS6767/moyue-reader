/// 番茄详情字段探针：搜索原始字段 + 目录 book_info 原始字段。
/// 用法：dart run tool/fanqie_detail_probe.dart 十日终焉
library;

import 'dart:convert';
import 'dart:io';

import 'package:moyue_reader/data/fanqie_client.dart';

void main(List<String> args) async {
  final keyword = args.isEmpty ? '十日终焉' : args.join(' ');
  final dir = Directory('D:/NovelApp/build/fanqie_detail_probe');
  await dir.create(recursive: true);
  final client = FanqieClient();
  await client.init(dir);

  stdout.writeln('== 搜索：$keyword ==');
  final raw = await client.search(keyword);
  stdout.writeln('命中 ${raw.length}');
  if (raw.isNotEmpty) {
    final b = raw.first;
    stdout.writeln('搜索项字段：${b.keys.join(', ')}');
    stdout.writeln(jsonEncode(b));
  }
  if (client.lastErrors.isNotEmpty) {
    stdout.writeln('搜索诊断：${client.lastErrors}');
  }
  if (raw.isEmpty) return;

  final id = '${raw.first['book_id'] ?? raw.first['bookId'] ?? ''}';
  stdout.writeln('\n== 目录 book_info：$id ==');
  final data = await client.catalog(id);
  stdout.writeln('目录顶层字段：${data.keys.join(', ')}');
  final info = data['book_info'];
  if (info is Map) {
    stdout.writeln('book_info 字段：${info.keys.join(', ')}');
    stdout.writeln(const JsonEncoder.withIndent('  ').convert(info));
  } else {
    stdout.writeln('book_info 不是 Map：${info.runtimeType}');
  }
  stdout.writeln('\n== 目录其它可能详情字段 ==');
  for (final k in data.keys) {
    final v = data[k];
    if (v is Map) {
      stdout.writeln('$k(${v.keys.join(', ')})');
    }
  }
}
