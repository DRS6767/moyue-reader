/// 菠萝包 App API 的**实网**联调脚本（不进 `flutter test`，要手动跑）。
///
/// ```bash
/// dart run tool/sf_live_check.dart 手机号 密码 [novelId]
/// ```
///
/// 它走的是与 App 完全相同的代码路径：[SfApi.login] → [SfApi.catalog] →
/// [SfApi.chapter]。成功时打印每章前几十个字，失败时打印状态码与消息。
///
/// 【为什么放在 tool/ 而不是 test/】
/// 单测不能联网（CI 与本地都会挂），但这个链路必须拿真账号验一次，
/// 否则「签名对不对」「设备登记够不够」只能靠猜。
library;

import 'dart:io';

import 'package:moyue_reader/data/chapter_error.dart';
import 'package:moyue_reader/data/sf_app_api.dart';

Future<void> main(List<String> args) async {
  if (args.length < 2) {
    stderr.writeln('用法: dart run tool/sf_live_check.dart 手机号 密码 [novelId]');
    exit(2);
  }
  final account = args[0];
  final password = args[1];
  final novelId = args.length > 2 ? args[2] : '730611';

  final dir = Directory('${Directory.systemTemp.path}/sf_live_check');
  if (!dir.existsSync()) dir.createSync(recursive: true);

  // 纯 Dart 环境没有 rootBundle：直接读仓库里的 assets 文件。
  final dictFile = File('assets/sfacg_content_dictionary.json');
  if (dictFile.existsSync()) {
    SfContentDictionary.loader = () => dictFile.readAsString();
  }
  await SfApi.instance.init(dir);

  stdout.writeln('== 登录 ==');
  try {
    final s = await SfApi.instance.login(account, password);
    stdout.writeln('  成功：${s.accountName.isEmpty ? '(无昵称)' : s.accountName}');
    stdout.writeln('  设备：${s.device.id}  渠道=${s.device.channel}');
    stdout.writeln('  UA  ：${s.device.userAgent}');
    stdout.writeln('  Cookie 长度：community=${s.community.length} app=${s.appSession.length}');
  } on ChapterAccessException catch (e) {
    stderr.writeln('  失败(${e.blocker.name})：${e.message}');
    exit(1);
  }

  stdout.writeln('\n== 目录 $novelId ==');
  List<SfChapterRef> list;
  try {
    list = await SfApi.instance.catalog(novelId);
  } on ChapterAccessException catch (e) {
    stderr.writeln('  失败：${e.message}');
    exit(1);
  }
  final vols = <String>{};
  for (final c in list) {
    vols.add(c.volume);
  }
  final paid = list.where((c) => c.paid).length;
  stdout.writeln('  章节 ${list.length} 章 / ${vols.length} 卷，付费 $paid 章');

  stdout.writeln('\n== 正文 ==');
  // 首个免费章 + 首个付费章，各读一遍
  final free = list.where((c) => !c.paid).toList();
  final vip = list.where((c) => c.paid).toList();
  final picks = <SfChapterRef>[
    if (free.isNotEmpty) free.first,
    if (free.length > 1) free[1],
    if (vip.isNotEmpty) vip.first,
    if (vip.length > 1) vip[1],
  ];
  var fail = 0;
  for (final c in picks) {
    final tag = c.paid ? '付费' : '免费';
    try {
      final lines = await SfApi.instance.chapter(c.chapId, title: c.title);
      final chars = lines.fold<int>(0, (a, l) => a + l.length);
      stdout.writeln('  [OK $tag] ${c.title}  ${lines.length} 段 / $chars 字');
      if (lines.isNotEmpty) {
        stdout.writeln('      ${lines.first.length > 60 ? '${lines.first.substring(0, 60)}…' : lines.first}');
      }
    } on ChapterAccessException catch (e) {
      fail++;
      stdout.writeln('  [FAIL $tag] ${c.title}  (${e.blocker.name}) ${e.message}');
    }
  }
  stdout.writeln(fail == 0 ? '\n全部通过' : '\n有 $fail 章失败');
  exit(fail == 0 ? 0 : 1);
}