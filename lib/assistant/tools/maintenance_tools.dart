/// AI 助手 · 后台任务与磁盘缓存工具
///
/// 【用户口径】「后台在干嘛 / 停一下」「缓存占了多少 G / 清一清」这两类问题，
/// 以前 AI 完全答不了：`TaskBoard` 里明明挂着在跑的任务、`OfflineCenter`
/// 里明明有实时进度、磁盘上明明堆着几百兆缓存，但模型一个都看不见。
///
/// 这里补四个工具：
///  - `task_status`：只读，一次看清「谁在后台干活、干到第几章」；
///  - `stop_task`：停掉正在跑的下载任务（全源扫描另有 `stop_novel_scan`）；
///  - `cache_report`：只读，按书汇总缓存占用，标出孤儿（书已删）与久未读的；
///  - `clean_cache`：按范围清缓存（孤儿 / 久未读 / 某本书），destructive。
///
/// 全部落到既有公开方法（`TaskBoard` / `OfflineCenter` / `app.listCache` /
/// `app.deleteCacheFiles`），不改任何业务代码。
library;

import '../../data/task_board.dart';
import '../../main.dart' show app, offline;
import 'tool.dart';

class MaintenanceTools {
  static List<Tool> all() => [
    // ---------------- 后台任务总览（只读） ----------------
    _FnTool(
      name: 'task_status',
      description:
          '查看**本机后台正在跑的任务**：离线下载/缓存音频/导出、AI 抓整本等。'
          '返回每个任务的标题、类别、进度（第几/共几章、百分比）、是否已结束、'
          '失败原因。用户问「后台在干嘛 / 下到哪了 / 还有任务在跑吗」时用它，'
          '不要凭空猜。',
      schema: objectSchema(const {}),
      handler: (a) async {
        final tasks = TaskBoard.instance.tasks;
        final prog = offline.progress;
        final running = tasks.where((t) => !t.finished).toList();

        // 主体：TaskBoard 里还在跑的
        final lines = <String>[];
        final items = <Map<String, dynamic>>[];
        for (final t in tasks) {
          final pct = t.total > 0 ? '${(t.done * 100 / t.total).round()}%' : '';
          final state = t.finished ? (t.error != null ? '失败' : '已完成') : '进行中';
          final detail = t.detail.isNotEmpty ? '（${t.detail}）' : '';
          final err = t.error != null ? '，原因：${t.error}' : '';
          lines.add(
            '《${t.title}》${t.kind} · $state '
            '${t.total > 0 ? '${t.done}/${t.total} $pct' : ''}$detail$err',
          );
          items.add({
            'id': t.id,
            'title': t.title,
            'kind': t.kind,
            'done': t.done,
            'total': t.total,
            'finished': t.finished,
            'error': t.error,
          });
        }

        // 兜底：OfflineCenter 有进度但没进 TaskBoard（老链路）也报一句
        if (prog != null && !prog.finished) {
          final dup = running.any((t) => t.title == prog.title);
          if (!dup) {
            lines.add('《${prog.title}》离线任务 · 进行中 ${prog.detail}');
          }
        }

        if (lines.isEmpty) {
          return OpResult.ok(
            '现在后台没有在跑的任务。',
            data: {'items': const [], 'running': 0},
          );
        }
        return OpResult.ok(
          '后台共 ${running.length} 个在跑：\n${lines.join('\n')}',
          data: {'items': items, 'running': running.length},
        );
      },
    ),

    // ---------------- 停掉后台任务（destructive） ----------------
    _FnTool(
      name: 'stop_task',
      description:
          '停掉正在跑的后台**下载/缓存/导出**任务（离线中心那一类）。'
          '用户说「别下了 / 停一下下载 / 缓存够了」时用它。'
          '【注意】后台「全源扫描」用另一个工具 `stop_novel_scan`，不要混。'
          '已经下好的章节不会丢，停了随时能再继续。',
      schema: objectSchema(const {}),
      destructive: true,
      handler: (a) async {
        final running = TaskBoard.instance.tasks.where((t) => !t.finished);
        if (running.isEmpty && !offline.running) {
          return OpResult.ok('现在没有在跑的后台下载任务，不用停。');
        }
        final names = running.map((t) => '《${t.title}》').join('、');
        offline.cancel();
        return OpResult.ok(
          '已停止后台下载${names.isNotEmpty ? '：$names' : ''}。'
          '已经下好的章节都保留，需要时再下会接着补缺。',
        );
      },
    ),

    // ---------------- 缓存占用报告（只读） ----------------
    _FnTool(
      name: 'cache_report',
      description:
          '统计本机**章节/漫画缓存的占用**：总共多少、按书分开各占多少、'
          '哪些是「书已移出书架」的孤儿缓存、哪些书「很久没读」。'
          '用户问「缓存占了多少 / 哪个书最占地方 / 能不能清点空间」时用它。\n'
          '返回每本书的字节数与最近访问时间，可直接据此建议清理。',
      schema: objectSchema({
        'stale_days': {
          'type': 'integer',
          'description': '可选：多少天没碰算「久未读」，默认 30',
        },
      }),
      handler: (a) async {
        final staleDays = (a.integer('stale_days') ?? 30).clamp(1, 3650);
        final groups = await app.listCache();
        final comics = await app.listComicCache();

        var totalBytes = 0;
        var orphanBytes = 0;
        var staleBytes = 0;
        final now = DateTime.now().millisecondsSinceEpoch;
        final staleCut = staleDays * 86400000;
        final books = <Map<String, dynamic>>[];

        for (final g in groups) {
          totalBytes += g.bytes;
          final age = g.lastDownloadedAt > 0 ? now - g.lastDownloadedAt : -1;
          final stale = age < 0 || age > staleCut;
          if (g.orphan) orphanBytes += g.bytes;
          if (!g.orphan && stale) staleBytes += g.bytes;
          books.add({
            'title': g.bookName,
            'orphan': g.orphan,
            'chapters': g.chapters.length,
            'bytes': g.bytes,
            'stale': stale,
            'last_read_at': g.lastDownloadedAt,
          });
        }
        for (final c in comics) {
          totalBytes += c.bytes;
          final age = c.lastDownloadedAt > 0 ? now - c.lastDownloadedAt : -1;
          final stale = age < 0 || age > staleCut;
          if (stale) staleBytes += c.bytes;
          books.add({
            'title': c.bookName,
            'orphan': false,
            'comic': true,
            'chapters': c.chapters.length,
            'bytes': c.bytes,
            'stale': stale,
            'last_read_at': c.lastDownloadedAt,
          });
        }

        if (books.isEmpty) {
          return OpResult.ok(
            '本机没有缓存的章节或漫画，不占空间。',
            data: {'total_bytes': 0, 'books': const []},
          );
        }

        // 按占用从大到小排，前面的就是「最占地方」的
        books.sort((x, y) => (y['bytes'] as int).compareTo(x['bytes'] as int));
        final top = books
            .take(8)
            .map((b) {
              final mb = ((b['bytes'] as int) / 1048576).toStringAsFixed(1);
              final tag = b['orphan'] == true
                  ? ' · 书已删'
                  : (b['stale'] == true ? ' · 久未读' : '');
              return '《${b['title']}》$mb MB${(b['chapters'] as int)} 章$tag';
            })
            .join('\n');

        return OpResult.ok(
          '本机缓存共 ${_gb(totalBytes)}（${groups.length} 本书 + '
          '${comics.length} 部漫画）。其中「书已删的孤儿缓存」${_gb(orphanBytes)}、'
          '「超过 $staleDays 天没读的」${_gb(staleBytes)}。\n'
          '最占地方的前几本：\n$top\n'
          '要清就说「清掉孤儿缓存 / 清掉久没读的 / 清某本书」，我用 clean_cache 处理。',
          data: {
            'total_bytes': totalBytes,
            'orphan_bytes': orphanBytes,
            'stale_bytes': staleBytes,
            'stale_days': staleDays,
            'books': books,
          },
        );
      },
    ),

    // ---------------- 清缓存（destructive） ----------------
    _FnTool(
      name: 'clean_cache',
      description:
          '清理本机缓存，三种范围（选一个）：\n'
          '  · scope=orphan：只清「书已移出书架」的孤儿缓存（最安全，推荐先用这个）；\n'
          '  · scope=stale：清「超过 stale_days 天没读」的缓存（默认 30 天）；\n'
          '  · scope=book + book=书名：只清某一本书的缓存。\n'
          '删除后阅读进度、书签、划线**都不受影响**，下次读会重新联网取。\n'
          '这是不可逆操作 —— 只在用户明确说「清掉 / 删缓存 / 腾点空间」时用，'
          '并且优先建议 orphan。',
      schema: objectSchema(
        {
          'scope': {
            'type': 'string',
            'description': 'orphan（孤儿缓存）| stale（久未读）| book（指定书）',
          },
          'book': {'type': 'string', 'description': 'scope=book 时的书名（可模糊）'},
          'stale_days': {
            'type': 'integer',
            'description': 'scope=stale 时多少天算久未读，默认 30',
          },
        },
        required: ['scope'],
      ),
      destructive: true,
      handler: (a) async {
        final scope = (a.str('scope') ?? '').trim().toLowerCase();
        if (!['orphan', 'stale', 'book'].contains(scope)) {
          return OpResult.fail('scope 只能是 orphan / stale / book 之一。');
        }
        final staleDays = (a.integer('stale_days') ?? 30).clamp(1, 3650);
        final groups = await app.listCache();
        final now = DateTime.now().millisecondsSinceEpoch;
        final staleCut = staleDays * 86400000;

        final paths = <String>[];
        final hitTitles = <String>[];
        int freed = 0;

        if (scope == 'book') {
          final want = (a.str('book') ?? '').trim();
          if (want.isEmpty) return OpResult.fail('scope=book 时要给 book 书名。');
          final k = _norm(want);
          final matched = groups.where((g) => _norm(g.bookName).contains(k));
          if (matched.isEmpty) {
            return OpResult.fail('书架/缓存里没有名字含「$want」的书。');
          }
          for (final g in matched) {
            for (final c in g.chapters) {
              paths.add(c.path);
            }
            freed += g.bytes;
            hitTitles.add(g.bookName);
          }
        } else {
          for (final g in groups) {
            final age = g.lastDownloadedAt > 0 ? now - g.lastDownloadedAt : -1;
            final hit = scope == 'orphan'
                ? g.orphan
                : (!g.orphan && (age < 0 || age > staleCut));
            if (!hit) continue;
            for (final c in g.chapters) {
              paths.add(c.path);
            }
            freed += g.bytes;
            hitTitles.add(g.bookName);
          }
        }

        if (paths.isEmpty) {
          return OpResult.ok(
            scope == 'orphan' ? '没有孤儿缓存可清（书架上的书都还在）。' : '没有符合条件的缓存可清。',
          );
        }
        final n = await app.deleteCacheFiles(paths);
        return OpResult.ok(
          '已清理 ${hitTitles.length} 本书的缓存（$n 个章节文件），'
          '释放约 ${_gb(freed)}：${hitTitles.take(10).map((t) => '《$t》').join('、')}'
          '${hitTitles.length > 10 ? ' 等' : ''}。'
          '阅读进度、书签、划线都没动，下次读会重新联网取。',
          data: {'deleted_files': n, 'freed_bytes': freed, 'books': hitTitles},
        );
      },
    ),
  ];

  static String _gb(int bytes) {
    if (bytes >= 1073741824) {
      return '${(bytes / 1073741824).toStringAsFixed(2)} GB';
    }
    return '${(bytes / 1048576).toStringAsFixed(1)} MB';
  }

  static String _norm(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[\s\u3000·\.。，,]'), '');
}

class _FnTool extends Tool {
  _FnTool({
    required this.name,
    required this.description,
    required this.schema,
    required this.handler,
    this.destructive = false,
  });
  @override
  final String name;
  @override
  final String description;
  final Map<String, dynamic> schema;
  final Future<OpResult> Function(ToolArgs) handler;
  @override
  final bool destructive;
  @override
  Map<String, dynamic> get parametersSchema => schema;
  @override
  Future<OpResult> run(ToolArgs args) => handler(args);
}
