/// AI 助手 · 诊断工具（找 bug 用）
///
/// 【用户口径】「加工具找 bug」——AI 除了回答业务问题，还要能**帮用户定位
/// App 出的问题**：闪退、某个按钮没反应、下载老失败、书源搜不到……
///
/// 以前 AI 看不到任何运行时线索。这里给两条只读通道：
///  - `app_diagnostics`：读运行时错误日志（未捕获异常 + 业务主动上报的失败），
///    外加环境快照（版本、书源/书架规模、后台任务）。用户说「帮我看看哪里出
///    问题了」时先拉这个。
///  - 它**只读**，不改任何东西；记录在 `ErrorLog` 里（见 core/error_log.dart）。
library;

import '../../core/error_log.dart';
import '../../core/version.dart';
import '../../data/task_board.dart';
import '../../main.dart' show app, sources;
import '../bridge/app_bridge.dart';
import 'tool.dart';

class DiagnoseTools {
  static List<Tool> all() => [
    _FnTool(
      name: 'app_diagnostics',
      description:
          '查看 App **运行时的错误记录与环境快照**，用来帮用户定位问题（闪退 / 功能没反应 / '
          '下载失败 / 书源异常等）。\n'
          '【什么时候用】用户说「最近老闪退 / 刚才报错了 / xx 功能点不动 / 帮我看看是不是有 bug」'
          '时，先调它拿线索，再结合书架/书源/缓存等工具进一步诊断。\n'
          '【返回】**最近一条错误信息 + 堆栈前几行**（新的在前），以及版本号、书源数、'
          '书架规模、后台任务数等快照。默认给 20 条，可调 `limit`。\n'
          '【注意】只是「读日志」，不会修复任何东西；读完可以分析原因、给出排查建议。',
      schema: objectSchema({
        'limit': {'type': 'integer', 'description': '最多返回多少条错误记录，默认 20，上限 100'},
        'keyword': {
          'type': 'string',
          'description': '可选：只返回信息/来源里含该关键词的记录（如「下载」「书源」）',
        },
      }),
      handler: (a) async {
        final limit = (a.integer('limit') ?? 20).clamp(1, 100);
        final kw = (a.str('keyword') ?? '').trim();
        final kwLower = kw.toLowerCase();

        var records = ErrorLog.instance.all();
        if (kw.isNotEmpty) {
          records = records
              .where(
                (r) =>
                    r.message.toLowerCase().contains(kwLower) ||
                    r.source.toLowerCase().contains(kwLower),
              )
              .toList();
        }
        final picked = records.take(limit).toList();

        final env = <String, dynamic>{
          'version': kAppVersion,
          'sources': sources.all.length,
          'sources_enabled': sources.enabled.length,
          'shelf': app.shelf.length,
          'running_tasks': TaskBoard.instance.runningCount,
          'error_total': ErrorLog.instance.total,
          'error_unseen': ErrorLog.instance.unseen,
        };

        // 读日志即视为「用户已看过」；清零未读，下次有新的才会再提示。
        ErrorLog.instance.markSeen();

        if (picked.isEmpty) {
          final hint = kw.isEmpty ? '' : '（按「$kw」过滤后没有匹配记录）';
          return OpResult.ok(
            '没查到运行时错误记录$hint。'
            '环境：v${env['version']}，${env['sources_enabled']}/${env['sources']} 个书源启用，'
            '书架 ${env['shelf']} 本。\n'
            '如果用户确实遇到问题，可能是「没抛异常但行为不对」的逻辑问题 —— '
            '可以问清楚具体在哪个页面、点了什么、期望什么，再结合对应工具排查。',
            data: {'items': const [], 'env': env},
          );
        }

        final lines = <String>[];
        for (final r in picked) {
          final ts = _shortTime(r.at);
          final firstMsg = r.message.split('\n').first;
          lines.add('· [$ts][${r.source}] $firstMsg');
        }

        final unseenNote =
            env['error_unseen'] != null && (env['error_unseen'] as int) > 0
            ? '（其中 ${env['error_unseen']} 条是上次查看后新增的）'
            : '';

        return OpResult.ok(
          '共 ${records.length} 条错误记录$unseenNote，最近 ${picked.length} 条：\n'
          '${lines.join('\n')}\n\n'
          '环境：v${env['version']}，${env['sources_enabled']}/${env['sources']} 个书源启用，'
          '书架 ${env['shelf']} 本，${env['running_tasks']} 个后台任务在跑。',
          data: {
            'items': [
              for (final r in picked)
                {
                  'at': r.at.toIso8601String(),
                  'source': r.source,
                  'message': r.message,
                  if (r.stack.isNotEmpty) 'stack': r.stack,
                },
            ],
            'total': ErrorLog.instance.total,
            'env': env,
          },
        );
      },
    ),
    _FnTool(
      name: 'export_diagnostics',
      description:
          '把 App **运行时错误日志导出成一个 txt 文件**，方便用户把「崩溃现场」发给开发者或自己留档。\n'
          '【什么时候用】用户在 `app_diagnostics` 后说「帮我存下来 / 发出去 / 我要反馈给作者」，'
          '或者说「把日志导出」时调它。导出后界面会给「分享 / 打开」按钮。\n'
          '【返回】文件路径与大小。**不改任何日志内容**，只是把内存里的记录写成文件。',
      schema: objectSchema({}),
      handler: (a) async => AppBridge.instance.exportDiagnostics(),
    ),
  ];

  static String _shortTime(DateTime t) {
    final hh = t.hour.toString().padLeft(2, '0');
    final mm = t.minute.toString().padLeft(2, '0');
    final ss = t.second.toString().padLeft(2, '0');
    return '$hh:$mm:$ss';
  }
}

class _FnTool extends Tool {
  _FnTool({
    required this.name,
    required this.description,
    required this.schema,
    required this.handler,
  });
  @override
  final String name;
  @override
  final String description;
  final Map<String, dynamic> schema;
  final Future<OpResult> Function(ToolArgs) handler;
  @override
  bool get destructive => false;
  @override
  Map<String, dynamic> get parametersSchema => schema;
  @override
  Future<OpResult> run(ToolArgs args) => handler(args);
}
