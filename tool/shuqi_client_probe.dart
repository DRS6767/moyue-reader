// 书旗客户端实测探针：直接跑 ShuqiClient 打真站，验证解析。
// 用法： dart run tool/shuqi_client_probe.dart [keyword]
import 'package:moyue_reader/assistant/search/shuqi_client.dart';

Future<void> main(List<String> args) async {
  final kw = args.isNotEmpty ? args.first : '斗破苍穹';
  final c = ShuqiClient();
  print('=== 搜索 "$kw" ===  url=${'https://www.shuqi.com/search?keyword=$kw'}');
  final list = await c.search(kw);
  print('lastStatus=${c.lastStatus} lastUrl=${c.lastUrl} 命中 ${list.length} 本');
  for (final b in list.take(5)) {
    print('  · [${b.source}] ${b.name} | ${b.author} | ${b.kind} | ${b.bookUrl}');
    print('      封面=${b.coverUrl}  简介=${b.intro}');
  }

  // 取第一本详情
  if (list.isNotEmpty) {
    final id = list.first.bookUrl;
    print('\n=== 详情 ${list.first.name} ($id) ===');
    final d = await c.fetchDetail(id);
    if (d == null) {
      print('  详情 NULL (status=${c.lastStatus})');
    } else {
      print('  name=${d.name} author=${d.author}');
      print('  cover=${d.coverUrl}');
      print('  intro=${d.intro}');
      print('  kind=${d.kind} status=${d.status} wordCount=${d.wordCount}');
      print('  heat=${d.heat} tags=${d.tags} updateTime=${d.updateTime}');
      print('  source=${d.source}');

      print('\n=== 目录 ===');
      final toc = await c.toc(id);
      print('  章节 ${toc.length} 条, 前 3:');
      for (final ch in toc.take(3)) {
        print('    ${ch.name}  ->  ${ch.url}');
      }
    }
  }
}
