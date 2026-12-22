// 验证封面字节能否正确取到（是否为有效图片、有无残留 gzip）
// 运行: dart run tool/probe_cover.dart <url> [referer]
import 'dart:io';
import 'dart:typed_data';

import '../lib/data/net.dart';

Future<void> main(List<String> args) async {
  final url = args.isNotEmpty
      ? args.first
      : 'http://www.ibiqugu.net/files/article/image/7/7877/7877s.jpg';
  final referer = args.length > 1 ? args[1] : null;
  final b = await Net.fetchBytes(url, referer: referer);
  if (b == null) {
    stdout.writeln('fetchBytes => null');
    return;
  }
  stdout.writeln('bytes=${b.length}');
  stdout.writeln('head=${_hex(b.take(8).toList())}');
  stdout.writeln(_describe(b));
}

String _hex(List<int> v) =>
    v.map((e) => e.toRadixString(16).padLeft(2, '0')).join(' ');

String _describe(Uint8List b) {
  if (b.length > 3 && b[0] == 0xFF && b[1] == 0xD8) return '判定: JPEG OK';
  if (b.length > 4 && b[0] == 0x89 && b[1] == 0x50) return '判定: PNG OK';
  if (b.length > 2 && b[0] == 0x1F && b[1] == 0x8B) return '判定: 仍是 gzip（未解压）';
  return '判定: 未知格式';
}
