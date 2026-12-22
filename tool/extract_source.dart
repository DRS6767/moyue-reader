import 'dart:io';
import 'package:kernel/kernel.dart';
import 'package:kernel/binary/ast_from_binary.dart';

void main(List<String> args) {
  final bytes = File(args[0]).readAsBytesSync();
  final c = Component();
  final b = BinaryBuilder(ComponentFilter.includeEverything, null)
    ..readComponentFromBytes(bytes, 0, bytes.length);
  b.readComponent(c);
  for (final e in c.uriToSource.entries) {
    if (e.key.toString().contains('shelf_page.dart')) {
      stdout.write(e.value.source);
    }
  }
}
