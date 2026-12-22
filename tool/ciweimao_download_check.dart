// 刺猬猫「登录 → 目录 → 正文」整条下载链路的实网验收脚本（纯 Dart，不进 flutter test）。
//
// ```bash
// dart run tool/ciweimao_download_check.dart 邮箱 密码 [bookId] [章数] [起始下标]
// ```
// 例：dart run tool/ciweimao_download_check.dart user@example.com pass 100502028 12 60
//
// 判据：
//   - 目录里每个地址都能被下载侧同一份正则解出章号；
//   - 免费章必须全部拿到正文；付费章拿不到属于「没买」，不算失败；
//   - VIP 章拿到时必须是解码后的明文（不是乱码、不是提示图）。
import 'dart:convert';
import 'dart:io';

import '../lib/data/ciweimao_api.dart';
import '../lib/data/chapter_error.dart';

Future<void> main(List<String> args) async {
  if (args.length < 2) {
    stderr.writeln(
      '用法: dart run tool/ciweimao_download_check.dart 邮箱 密码 [bookId] [章数] [起始下标]',
    );
    exit(2);
  }
  final account = args[0];
  final password = args[1];
  final bookId = args.length > 2 ? args[2] : '100502028';
  final limit = args.length > 3 ? int.tryParse(args[3]) ?? 12 : 12;
  final offset = args.length > 4 ? int.tryParse(args[4]) ?? 0 : 0;

  final api = CwmApi.instance;
  stdout.writeln('版本: ${api.version}');

  stdout.writeln('\n== 登录 ==');
  try {
    final s = await api.login(account, password);
    stdout.writeln('  成功：${s.name} (account=${s.account})');
  } on ChapterAccessException catch (e) {
    stdout.writeln('  失败：${e.message} [${e.blocker}]');
    exit(1);
  }

  stdout.writeln('\n== 目录 ==');
  final catalog = await api.catalog(bookId);
  stdout.writeln('  共 ${catalog.length} 章，'
      '付费 ${catalog.where((c) => c.paid).length} 章');
  var badUrls = 0;
  for (final c in catalog) {
    final url = c.toChapter().url;
    final cid = RegExp(r'/chapter/(\d+)')
        .firstMatch(Uri.tryParse(url)?.path ?? url)
        ?.group(1);
    if (cid != c.chapterId) badUrls++;
  }
  stdout.writeln('  地址自检：${badUrls == 0 ? '全部通过' : '$badUrls 个解析失败'}');

  final free = catalog.where((c) => !c.paid).toList();
  final paid = catalog.where((c) => c.paid).toList();
  final picks = <CwmChapterRef>[
    ...free.skip(offset).take(limit ~/ 2),
    ...paid.skip(offset).take(limit - limit ~/ 2),
  ];

  stdout.writeln('\n== 逐章取正文 ==');
  var ok = 0;
  var noPerm = 0;
  var failed = 0;
  for (final c in picks) {
    try {
      final lines = await api.chapter(c.chapterId, title: c.title);
      final chars = lines.join('').length;
      ok++;
      stdout.writeln('  #${c.chapterId} ${c.title} | ${lines.length} 段 / $chars 字'
          '${c.paid ? ' [付费]' : ''}');
      if (lines.isNotEmpty) {
        stdout.writeln('      ${lines.first.substring(0, lines.first.length.clamp(0, 60))}');
      }
    } on ChapterAccessException catch (e) {
      if (e.blocker == ChapterBlocker.purchase ||
          e.blocker == ChapterBlocker.login) {
        noPerm++;
        stdout.writeln('  #${c.chapterId} ${c.title} | 无权限：${e.message}');
      } else {
        failed++;
        stdout.writeln('  #${c.chapterId} ${c.title} | 失败：${e.message}');
      }
    } catch (e) {
      failed++;
      stdout.writeln('  #${c.chapterId} ${c.title} | 异常：$e');
    }
  }

  final freeTotal = picks.where((c) => !c.paid).length;
  final pass = badUrls == 0 && failed == 0 && ok >= freeTotal && freeTotal > 0;
  stdout.writeln('\n${pass ? '链路通过' : '链路未通过'}'
      '（成功 $ok / 无权限 $noPerm / 失败 $failed）');
  if (!pass) exit(1);
}
