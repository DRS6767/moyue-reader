// 用网页登录得到的 login_token 注入会话文件，验证付费章正文解密。
// dart run tool/cwm_token_verify.dart [login_token] [chapter_id]
import 'dart:convert';
import 'dart:io';

import '../lib/data/chapter_error.dart';
import '../lib/data/ciweimao_api.dart';

Future<void> main(List<String> args) async {
  final token = args.isNotEmpty ? args[0] : 'eab3b58355695345fdbd89b83c2cc102';
  final cid = args.length > 1 ? args[1] : '107297359';
  final account = args.length > 2 ? args[2] : '26135262';
  final device = 'ciweimao_261352620000001';

  final dir = Directory('D:/NovelApp/tool/.cwm_verify');
  await dir.create(recursive: true);
  final sf = File('${dir.path}/ciweimao_session.json');
  await sf.writeAsString(jsonEncode({
    'deviceToken': device,
    'loginToken': token,
    'account': account,
    'name': '书客8713785',
  }));

  final api = CwmApi.instance;
  await api.init(dir);
  stdout.writeln('注入会话 token=${token.substring(0, 8)}... account=$account');

  stdout.writeln('\n== 正文 chapter=$cid ==');
  try {
    final lines = await api.chapter(cid, title: '我家还蛮大的');
    final text = lines.join('\n');
    stdout.writeln('  ${lines.length} 段 / ${text.length} 字');
    stdout.writeln('  首段: ${lines.first.substring(0, lines.first.length.clamp(0, 150))}');
    stdout.writeln('  末段: ${lines.last.substring(0, lines.last.length.clamp(0, 150))}');
  } on ChapterAccessException catch (e) {
    stdout.writeln('  失败 ${e.message} [${e.blocker}]');
  } catch (e) {
    stdout.writeln('  异常 $e');
  }

  // 清理临时会话
  try { await dir.delete(recursive: true); } catch (_) {}
}
