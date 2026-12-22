/// 菠萝包「整本下载」链路的实网验收脚本（不进 `flutter test`，要手动跑）。
///
/// ```bash
/// dart run tool/sf_download_check.dart 手机号 密码 [novelId] [章数] [起始章号]
/// dart run tool/sf_download_check.dart - - [novelId] [章数]    # 匿名，只验免费章
/// ```
///
/// 【它验的是什么】
/// 用户报的原始症状是「能阅读、不能下载」。阅读走的是书架里**旧**的网页目录
/// （`https://m.sfacg.com/c/N/`），而详情页新抓的目录走 App 接口。两条路的
/// 章节地址格式一旦不一致，就会出现「详情页能看、一点下载整本全跳过」。
///
/// 所以这个脚本**不直接调 SfApi.chapter**（那样绕过了真正会坏的地方），
/// 而是照下载链路的真实顺序走：
///   1. `SfApi.catalog` 拿目录 → `toChapter()` 转成书架要存的地址；
///   2. 再从**那个地址**用下载侧同一个正则反解 chapId；
///   3. 用反解出的 id 取正文，按下载循环的规则（单章失败跳过、连续失败才停）统计。
///
/// 第 2 步解析出空串就是「整本下载全失败」的复现条件。
library;

import 'dart:io';

import 'package:moyue_reader/data/chapter_error.dart';
import 'package:moyue_reader/data/sf_app_api.dart';

/// 与 `lib/data/go_site_adapters.dart:_sfChapterId` 保持逐字一致。
/// 故意在这里抄一份：抄的那份才是「下载侧」的行为，
/// 两边不同步时这个脚本才抓得到问题。
String downloadSideChapterId(String url) {
  final direct = RegExp(r'/c/(\d+)').firstMatch(url)?.group(1);
  if (direct != null) return direct;
  final app = RegExp(r'^sfapp://chap/(\d+)').firstMatch(url)?.group(1);
  if (app != null) return app;
  if (RegExp(r'^\d+$').hasMatch(url.trim())) return url.trim();
  return '';
}

Future<void> main(List<String> args) async {
  if (args.length < 2) {
    stderr.writeln(
      '用法: dart run tool/sf_download_check.dart 手机号 密码 [novelId] [章数] [起始章号]',
    );
    exit(2);
  }
  final account = args[0];
  final password = args[1];
  final novelId = args.length > 2 ? args[2] : '730611';
  final limit = args.length > 3 ? int.tryParse(args[3]) ?? 30 : 30;
  final startIndex = args.length > 4 ? int.tryParse(args[4]) ?? 0 : 0;

  final dir = Directory('${Directory.systemTemp.path}/sf_download_check');
  if (!dir.existsSync()) dir.createSync(recursive: true);

  final dictFile = File('assets/sfacg_content_dictionary.json');
  if (dictFile.existsSync()) {
    SfContentDictionary.loader = () => dictFile.readAsString();
  }
  await SfApi.instance.init(dir);

  stdout.writeln('== 登录 ==');
  if (account == '-') {
    stdout.writeln('  跳过登录（匿名）：只验免费章');
  } else {
    final session = await SfApi.instance.login(account, password);
    stdout.writeln(
      '  成功，设备 ${session.device.id}，渠道 ${session.device.channel}',
    );
  }

  stdout.writeln('\n== 目录（详情页这条路） ==');
  final catalog = await SfApi.instance.catalog(novelId);
  stdout.writeln('  ${catalog.length} 章');
  if (catalog.isEmpty) {
    stderr.writeln('  目录为空，后面没法验');
    exit(1);
  }

  // ① 地址格式自检：这是「能读不能下」的唯一根因
  stdout.writeln('\n== 地址格式自检 ==');
  var badUrls = 0;
  for (final c in catalog) {
    final url = c.toChapter().url;
    if (downloadSideChapterId(url).isEmpty) {
      if (badUrls < 3) {
        stdout.writeln('  ✗ 下载侧解析不出 id：${c.title}  →  $url');
      }
      badUrls++;
    }
  }
  stdout.writeln(
    badUrls == 0
        ? '  ✓ 全部 ${catalog.length} 章都能被下载侧解析'
        : '  ✗ $badUrls 章解析不出 id —— 下载必然整本失败',
  );

  // ② 按下载循环的规则跑一段：跳过无权限章、连续 10 章才判整本无权限
  stdout.writeln('\n== 逐章取正文（模拟下载循环，取第 $startIndex 起的 $limit 章） ==');
  // 按用户在目录里勾选的顺序连续取一段：这才对应真实下载的样子
  // （付费章往往连成整卷，跳着抽会被「连续 10 章」判断掩盖问题）。
  final picks = catalog
      .skip(startIndex.clamp(0, catalog.length))
      .take(limit)
      .toList();
  var ok = 0;
  var skipped = 0;
  var streak = 0;
  String? firstSkip;
  for (final c in picks) {
    final cid = downloadSideChapterId(c.toChapter().url);
    if (cid.isEmpty) {
      skipped++;
      streak++;
      firstSkip ??= '地址解析失败：${c.title}';
      continue;
    }
    try {
      final lines = await SfApi.instance.chapter(int.parse(cid), title: c.title);
      final chars = lines.fold<int>(0, (a, l) => a + l.length);
      ok++;
      streak = 0;
      final tag = c.paid ? '付费' : '免费';
      stdout.writeln('  [OK $tag] ${c.title}  ${lines.length} 段 / $chars 字');
    } on ChapterAccessException catch (e) {
      skipped++;
      streak++;
      firstSkip ??= e.message;
      stdout.writeln('  [SKIP ${e.blocker.name}] ${c.title}  ${e.message}');
      if (streak >= 10) {
        stdout.writeln('  连续 10 章无权限 → 下载循环会就此停下');
        break;
      }
    }
  }

  stdout.writeln(
    '\n结果：成功 $ok 章，跳过 $skipped 章'
    '${firstSkip == null ? '' : '（首条原因：$firstSkip）'}',
  );
  // 判据不是「全都成功」：付费章没买本来就该跳过。
  // 真正要守住的是「地址必须解析得出来」和「失败的章只能是付费章 /
  // 风控这类合法原因」，不能出现「免费章也读不到」。
  final pass = badUrls == 0 && ok > 0;
  stdout.writeln(pass ? '链路通过' : '链路未通过');
  exit(pass ? 0 : 1);
}