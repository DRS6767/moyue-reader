/// 【手工运行·不进常规轮次】`web_article` 工具层实网验证。
///
/// 不只验抽取器，而是直接跑 `WebTools.article()` 里那个 `_WebArticleTool.run`，
/// 打印它给模型看的 `message` 原文（成功 + 失败两种），以及 data 结构。
/// 这两段文案是「好用不好用」的关键，主 agent 要逐字审。
///
/// 跑法（手动）：flutter test test/web_article_tool_live.manual.dart
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../lib/assistant/core/turn_fetch_log.dart';
import '../lib/assistant/tools/tool.dart';
import '../lib/assistant/tools/web_tools.dart';

class _Direct extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..findProxy = ((_) => 'DIRECT')
        ..connectionTimeout = const Duration(seconds: 15);
}

void main() {
  HttpOverrides.global = _Direct();
  test('web_article.run 实网：成功文案 + 失败文案', () async {
    final log = TurnFetchLog();
    final tool = WebTools.article(fetchLog: log).firstWhere(
      (t) => t.name == 'web_article',
    );

    // 1) 成功：书趣阁一个正文页
    final ok = await tool.run(
      ToolArgs({'url': 'http://shuquzw.la/0/9/9881/3080978.html'}),
    );
    // ignore: avoid_print
    print('\n========== [成功] ok=${ok.ok} ==========');
    // ignore: avoid_print
    print('---- message 原文 ----\n${ok.message}');
    // ignore: avoid_print
    print('---- data ${ok.data} ----');

    // 2) 失败：biqugen 的 JS 渲染页（抽不到正文）
    final bad = await tool.run(
      ToolArgs({'url': 'https://www.biqugen.com/book_343437/130735377.html'}),
    );
    // ignore: avoid_print
    print('\n========== [失败] ok=${bad.ok} ==========');
    // ignore: avoid_print
    print('---- message 原文 ----\n${bad.message}');
    // ignore: avoid_print
    print('---- data ${bad.data} ----');

    // 3) 同 URL 第二次抓 → 应命中本轮缓存提醒
    final cached = await tool.run(
      ToolArgs({'url': 'http://shuquzw.la/0/9/9881/3080978.html'}),
    );
    // ignore: avoid_print
    print('\n========== [缓存命中] ok=${cached.ok} ==========');
    // ignore: avoid_print
    print('---- message 原文（前 120 字）----\n'
        '${cached.message.substring(0, cached.message.length.clamp(0, 120))}…');

    expect(ok.ok, isTrue);
  }, timeout: const Timeout(Duration(minutes: 3)));
}
