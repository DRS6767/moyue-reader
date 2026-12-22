// 验证：用导入的 login_token + account 走 App 正文链路。
import 'dart:io';

import '../lib/data/chapter_error.dart';
import '../lib/data/ciweimao_api.dart';

Future<void> main(List<String> args) async {
  // 用法: dart run tool/cwm_import_verify.dart <手机App的login_token> <account>
  if (args.isEmpty) { stderr.writeln('用法: dart run tool/cwm_import_verify.dart <login_token> <account>'); return; }
  final token = args[0];
  final account = args.length > 1 ? args[1] : '';
  final api = CwmApi.instance;
  try {
    final s = await api.importSession(manualToken: token, manualAccount: account);
    stdout.writeln('导入会话: ${s.name} / ${s.account}');
    final paras = await api.chapter('107297359', title: '我家还蛮大的');
    stdout.writeln('正文段落数: ${paras.length}');
    stdout.writeln('首段: ${paras.first.substring(0, paras.first.length.clamp(0, 80))}');
  } on ChapterAccessException catch (e) {
    stdout.writeln('失败 [${e.blocker}]: ${e.message}');
  }
}
