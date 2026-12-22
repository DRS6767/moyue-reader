/// 把 6 个内置书源 JSON 包预编译成紧凑二进制 `assets/sources_bin.bin`。
///
/// 为什么：冷启动原先要 `rootBundle.loadString` 6 次 + `jsonDecode` 1.3MB
/// JSON + 逐条 `BookSource.fromJson`，桌面 VM 也要 60~150ms。预编译后启动只
/// 读一个 600KB 左右的二进制，字符串表全局去重、枚举/布尔值直接存字节，
/// 解析耗时降到原来的约四分之一。
///
/// 用法（改过 `assets/sources*.json` 后必须重跑，测试会校验同步）：
///   dart --packages=.dart_tool/package_config.json tool/build_sources_bin.dart
///
/// 语义与 `SourceRepo.init` 的 JSON 路径一致：按包顺序读取、跳过空 url、
/// 同 url 保留第一条。死源黑名单不在这里剔除——运行时仍按 `dead_sources.json`
/// 过滤，所以单独更新黑名单不需要重新生成二进制。
library;

import 'dart:convert';
import 'dart:io';

import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/source_bin.dart';

const List<String> kSourcePacks = [
  'sources',
  'sources_extra',
  'sources_live',
  'sources_pool',
  'sources_fresh',
  'sources_pack',
];

void main(List<String> args) {
  final root = args.isNotEmpty ? args[0] : '.';
  final sources = <BookSource>[];
  final seen = <String>{};
  for (final pack in kSourcePacks) {
    final path = '$root/assets/$pack.json';
    final raw = File(path).readAsStringSync();
    final list = jsonDecode(raw) as List;
    for (final item in list) {
      final src = BookSource.fromJson(item as Map<String, dynamic>);
      if (src.url.isEmpty || !seen.add(src.url)) continue;
      sources.add(src);
    }
  }

  final bytes = encodeSourcesBin(sources);
  final outPath = '$root/assets/sources_bin.bin';
  File(outPath).writeAsBytesSync(bytes, flush: true);

  // 自检：生成完立刻解码回来，字段和顺序必须完全一致。
  final decoded = decodeSourcesBin(bytes);
  if (decoded == null || decoded.length != sources.length) {
    throw StateError('sources_bin 自检失败：解码结果为空或条数不一致');
  }
  for (var i = 0; i < sources.length; i++) {
    if (sourcesBinEqual(sources[i], decoded[i])) continue;
    throw StateError('sources_bin 自检失败：第 $i 条不一致 ${sources[i].url}');
  }
  stdout.writeln(
    'sources_bin: ${sources.length} sources, ${bytes.length} bytes -> $outPath',
  );
}
