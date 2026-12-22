// 指定书目/章节的刺猬猫端到端验证：登录 → 目录 → 定位章节 → 正文解密。
//
// dart run tool/cwm_target_check.dart [bookId] [章节标题] [账号] [密码]
// 例：
//   dart run tool/cwm_target_check.dart 100250086 我家还蛮大的 [账号] [密码]
import 'dart:io';

import '../lib/data/chapter_error.dart';
import '../lib/data/ciweimao_api.dart';

Future<void> main(List<String> args) async {
  final bookId = args.isNotEmpty ? args[0] : '100250086';
  final wanted = args.length > 1 ? args[1] : '我家还蛮大的';
  final account = args.length > 2 ? args[2] : '';
  final password = args.length > 3 ? args[3] : '';

  final api = CwmApi.instance;
  stdout.writeln('app_version=${api.version}');

  if (account.isNotEmpty) {
    stdout.writeln('\n== 登录 ==');
    try {
      final s = await api.login(account, password);
      stdout.writeln('  成功 name=${s.name} account=${s.account}');
    } on ChapterAccessException catch (e) {
      stdout.writeln('  失败 ${e.message} [${e.blocker}]');
    } catch (e) {
      stdout.writeln('  异常 $e');
    }
  } else {
    stdout.writeln('\n== 登录 == 跳过（匿名）');
  }

  stdout.writeln('\n== 目录 book=$bookId ==');
  final List<CwmChapterRef> catalog;
  try {
    catalog = await api.catalog(bookId);
  } catch (e) {
    stdout.writeln('  失败 $e');
    exit(1);
  }
  stdout.writeln('  共 ${catalog.length} 章，付费 ${catalog.where((c) => c.paid).length} 章');

  final exact = <CwmChapterRef>[];
  final partial = <CwmChapterRef>[];
  for (var i = 0; i < catalog.length; i++) {
    final c = catalog[i];
    if (c.title == wanted) exact.add(c);
    if (c.title.contains(wanted)) partial.add(c);
  }
  final found = exact.isNotEmpty ? exact : partial;
  if (found.isEmpty) {
    stdout.writeln('  未找到标题含「$wanted」的章节');
    for (final c in catalog.skip(68).take(10)) {
      stdout.writeln('    #${catalog.indexOf(c) + 1} ${c.title}');
    }
    exit(2);
  }
  for (final c in found) {
    final i = catalog.indexOf(c) + 1;
    stdout.writeln('  命中 #$i ${c.chapterId} ${c.title} paid=${c.paid} '
        'url=${c.toChapter().url}');
  }

  stdout.writeln('\n== 正文 ==');
  for (final c in found) {
    try {
      final lines = await api.chapter(c.chapterId, title: c.title);
      final text = lines.join('\n');
      stdout.writeln('  #${c.chapterId} ${c.title} | ${lines.length} 段 / ${text.length} 字');
      stdout.writeln('  首段: ${lines.first.substring(0, lines.first.length.clamp(0, 120))}');
      stdout.writeln('  末段: ${lines.last.substring(0, lines.last.length.clamp(0, 120))}');
    } on ChapterAccessException catch (e) {
      stdout.writeln('  #${c.chapterId} ${c.title} | 失败 ${e.message} '
          '[${e.blocker}]');
    } catch (e) {
      stdout.writeln('  #${c.chapterId} ${c.title} | 异常 $e');
    }
  }
}
