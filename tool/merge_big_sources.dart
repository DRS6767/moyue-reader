// 把大订阅包里「两轮实测都通」的源并进 assets/sources_extra.json。
//
// 输入：.health/subs/big_ok2.json（第二轮的体检产物）+ big_ok_report2.json（结论）
// 规则：按站点（host 去 www）去重，一个站只留一条（书最多、正文最长的那条）；
//       已经存在于 sources.json / sources_extra.json 的站点跳过；只收第二轮 ok 的。
// 输出：写回 sources_extra.json，并打印新增 URL 供清理死源黑名单。
import 'dart:convert';
import 'dart:io';

String hostOf(String u) {
  try {
    final h = Uri.parse(u).host.toLowerCase();
    return h.startsWith('www.') ? h.substring(4) : h;
  } catch (_) {
    return u;
  }
}

void main() {
  final extra = (jsonDecode(File('assets/sources_extra.json').readAsStringSync())
          as List)
      .cast<Map<String, dynamic>>();
  final main = jsonDecode(File('assets/sources.json').readAsStringSync()) as List;
  final probed = (jsonDecode(
              File('.health/subs/big_ok2.json').readAsStringSync()) as List)
      .cast<Map<String, dynamic>>();
  final report = jsonDecode(
      File('.health/subs/big_ok_report2.json').readAsStringSync()) as Map;
  final detail = (report['detail'] as Map).cast<String, dynamic>();

  final knownHosts = <String>{
    for (final j in extra) hostOf(j['bookSourceUrl'] as String? ?? ''),
    for (final j in main.cast<Map>()) hostOf(j['bookSourceUrl'] as String? ?? ''),
  };

  final candidates = <String, Map<String, dynamic>>{};
  final score = <String, List<int>>{};
  for (final j in probed) {
    final url = j['bookSourceUrl'] as String? ?? '';
    final d = detail[url] as Map?;
    if (d == null || d['state'] != 'ok') continue;
    final h = hostOf(url);
    if (knownHosts.contains(h)) continue;
    final b = (d['books'] as num?)?.toInt() ?? 0;
    final p = (d['pages'] as num?)?.toInt() ?? 0;
    final prev = score[h];
    final better = prev == null ||
        b > prev[0] ||
        (b == prev[0] && p > prev[1]) ||
        (b == prev[0] && p == prev[1] && url.length < (candidates[h]!['bookSourceUrl'] as String).length);
    if (better) {
      candidates[h] = j;
      score[h] = [b, p];
    }
  }

  final added = <String>[];
  candidates.forEach((h, j) {
    final d = detail[j['bookSourceUrl']] as Map;
    added.add(j['bookSourceUrl'] as String);
    extra.add({
      'bookSourceName': j['bookSourceName'],
      'bookSourceUrl': j['bookSourceUrl'],
      'bookSourceGroup': '小说·大包',
      'bookSourceType': 0,
      'enabled': true,
      'searchUrl': j['searchUrl'],
      'cleanTxt': j['cleanTxt'] ?? '',
      'cleanTag': j['cleanTag'] ?? '',
      'ruleSearch': j['ruleSearch'],
      'ruleBookInfo': j['ruleBookInfo'],
      'ruleToc': j['ruleToc'],
      'ruleContent': j['ruleContent'],
      'bookSourceComment':
          '全量/三舞大包两轮实测通过 | 搜 ${d['books']} 本 / 目录 ${d['toc']} 章 / 正文 ${d['pages']} 字',
      'healthMs': d['ms'],
    });
  });

  File('assets/sources_extra.json').writeAsStringSync(
    const JsonEncoder.withIndent('  ').convert(extra),
  );
  File('.health/subs/added_urls.json').writeAsStringSync(
    const JsonEncoder.withIndent('  ').convert(added),
  );
  stdout.writeln('新增 ${added.length} 条，总计 ${extra.length} 条');
  for (final a in added) {
    stdout.writeln('  + $a');
  }
}
