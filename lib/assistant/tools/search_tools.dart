/// AI 助手 · 搜书下载工具
///
/// AI 调 `search_books` 拿到书单——**不直接下**。UI 把结果渲染成卡片，用户点
/// 「下载」才调 `download_book`（用户确认环节在 UI，不在工具里）。这是需求
/// 「返回书单卡片让用户确认再下载」的落地方式。
library;

import '../../data/models.dart' show ShelfItem;
import '../core/scrape_plan.dart' show userWantsWebOnly;
import '../search/book_search_service.dart';
import '../search/novel_query.dart';
import '../search/query_guard.dart';
import '../search/web_novel_service.dart';
import '../../main.dart' show app, manga;
import 'tool.dart';

class SearchTools {
  static List<Tool> all() => [
    _FnTool(
      name: 'search_books',
      description:
          '搜索书籍，返回候选书单让用户挑选（不会自动下载）。\n'
          '覆盖两类源：\n'
          '  · 电子书 / 文献：LibGen / Gutenberg / Standard Ebooks / arXiv / '
          'Z-Library / Anna\'s Archive（外文与学术书为主）；\n'
          '  · **中文网络小说**：本机启用的全部书源（几百个站点，中文网文、'
          '轻小说、连载与完结本主要在这里）。\n'
          '要下载整本中文小说时，优先用 `search_novels`（能拿到整本，且能看到'
          '每一章能不能取）；`search_books` 里的网文结果只能给书目。\n'
          '【query 怎么写】把用户说的**书名整串**原样传进来，一次搜完。'
          '不要为了"理解"把书名拆开、不要只搜其中一个字、也不要先解释书名里的字'
          '是什么意思 —— 书名本身就是一个整体（例如「遭银龙王女变成幼龙姬的我」'
          '要原样传入，不能传「遭」）。书名里带生僻字也不影响检索：'
          '源站按子串匹配，生僻字恰恰是最能唯一定位它的部分。',
      schema: objectSchema(
        {
          'query': {
            'type': 'string',
            'description': '书名或作者**整串原样**（不要拆字、不要改写、不要只取一部分）',
          },
          'source': {
            'type': 'string',
            'description':
                '可选：限定单一来源（libgen|gutenberg|se|arxiv|zlib|anna），省略=全部',
          },
        },
        required: ['query'],
      ),
      handler: (a) async {
        final q = a.str('query');
        if (q == null) return OpResult.fail('请告诉我要搜什么书。');
        // 【v1.26.92】单字/纯标点检索一律拦下：整串没命中时模型会把书名拆到
        // 只剩一个字（实测「恶役少爷怎么可能会是圣女」→ 搜「恶」），而单字在
        // 源站里总有结果（同字小说、字典页），于是它拿着无厘头结果往下走。
        if (!QueryGuard.ok(q)) {
          return OpResult.fail(
            QueryGuard.rejectMessage(q, original: a.userText),
          );
        }
        final only = a.str('source');
        try {
          final r = await BookSearchService.instance.search(
            q,
            only: only == null ? null : {only},
          );
          if (r.hits.isEmpty) {
            return OpResult.fail(
              '没有搜到《$q》的结果。'
              '${r.errors.isNotEmpty ? '（${r.errors.take(3).join('；')}）' : ''}'
              '可以换个关键词，或指定其他来源再试。',
              data: {'items': const [], 'errors': r.errors},
            );
          }
          final items = [
            for (final h in r.hits.take(30))
              {
                'key': h.key,
                'title': h.title,
                'author': h.author,
                'ext': h.ext,
                'size': h.size,
                'source': h.source,
                'year': h.year,
                'language': h.language,
                // 【v1.26.4】完整命中一起带上：UI 存进会话文件后，重启也能
                // 点卡片进详情页、入书架、下载（不必重新搜一次）。
                'hit': h.toJson(),
              },
          ];
          return OpResult.ok(
            '找到 ${r.hits.length} 条结果'
            '${r.errors.isNotEmpty ? '（部分来源未返回：${r.errors.length}）' : ''}，'
            '请看下面的书单，选一本我帮你下载入库。',
            data: {'items': items, 'errors': r.errors},
          );
        } catch (e) {
          return OpResult.fail('搜索失败：$e');
        }
      },
    ),
    _FnTool(
      name: 'download_book',
      description:
          '下载用户确认选择的那本书（用 search_books 返回的 key），下载完自动加入书架。'
          '只在用户明确说「就下这本 / 下载第 N 本」时调用。',
      schema: objectSchema(
        {
          'key': {'type': 'string', 'description': 'search_books 返回结果里的 key'},
        },
        required: ['key'],
      ),
      handler: (a) async {
        final key = a.str('key');
        if (key == null) return OpResult.fail('缺少要下载的书（key）。');
        try {
          final dl = await BookSearchService.instance.downloadAndImport(key);
          return OpResult.ok(
            '已下载并加入书架：${dl.filename}（${_mb(dl.bytes)}）。可以直接点开阅读了。',
            data: {'path': dl.path, 'filename': dl.filename, 'bytes': dl.bytes},
          );
        } catch (e) {
          return OpResult.fail('下载失败：$e');
        }
      },
    ),
    _FnTool(
      name: 'search_novels',
      description:
          '在**本机启用的全部中文网络小说书源**（几百到几千个站点）里搜索一本书。'
          '这是下载整本中文小说（含付费连载）的主力工具：它不只给书目，'
          '每条结果都带 `key`，配 `fetch_novel` 就能把整本逐章抓下来落成本地书。\n'
          '【两段式】它只等 20 秒、先跑权重最高的一批源就返回，剩下的源会在'
          '**后台继续扫**（结果会追加到索引，界面能看到进度）。所以：\n'
          '  · 返回里 `landed` 是这一轮跑过且有命中的源数，`pending` 是还在后台'
          '扫的源数；`pending > 0` 不代表失败，别跟用户说"搜完了"或"没有更多了"。\n'
          '  · 这次没搜到时，告诉用户"后台还在扫剩下的 N 个源，过几分钟再问我一次"，'
          '不要立刻断言这本书不存在；用户再问时重跑一次这个工具，索引里的新结果'
          '会直接带出来。\n'
          '【什么时候用】用户要「找/下载/爬」某本中文小说、网文、轻小说时，'
          '**先调这个**，而不是 search_books（后者也给网文书目，但拿不到'
          '「每条能不能整本下」的判定，也没有后台续扫）。\n'
          '【书名怎么写】整串原样传，不要拆字、不要只取一个字。'
          '搜不到时本工具会**自己降级**（去副标题 / 去「全文阅读」这类尾缀 / '
          '去标点）再搜，返回里会说明最后用的是哪个写法，你照实告诉用户即可。\n'
          '【广撒网】`include_disabled=true` 会连**没启用的源**一起搜（库里往往'
          '躺着几百个没开的源，用户只开了十来个）。用户说「网上找找 / 到处找找 / '
          '肯定有这书」而启用源又没命中时，带上它再搜一轮。它只影响这一轮，'
          '不会改用户的任何开关。',
      schema: objectSchema(
        {
          'query': {'type': 'string', 'description': '书名整串（原样，不要改写）'},
          'limit': {'type': 'integer', 'description': '最多返回几条候选，1~20，默认 10'},
          'source_url': {
            'type': 'string',
            'description': '可选：只搜某一个书源（用 search_novels 返回里的 sourceUrl）',
          },
          'include_disabled': {
            'type': 'boolean',
            'description': '可选：连未启用的源一起搜（广撒网），默认 false',
          },
        },
        required: ['query'],
      ),
      handler: (a) async {
        final q = a.str('query');
        if (q == null) return OpResult.fail('请告诉我要找哪本小说。');
        // 【v1.28.1】用户这轮明确说了「上网 / 不用内置源」时**软拦**一次。
        //
        // 不是硬拒绝：用户改口说「用书源试试」这座闸就自动不响了（见
        // `userWantsWebOnly` 的判据 —— 提到「书源」二字一律放行）。拦的理由是
        // 用户原话：「明确了上网搜就上网搜，俩路跑降低效率」——两路并发是双倍的
        // 请求、双倍的等待，而他明确排除的那条路跑出来他也不要。
        if (userWantsWebOnly(a.userText)) {
          return OpResult.fail(
            '用户这轮说的是「上网找」，所以这一轮不搜内置书源（两路一起跑只会更慢）。'
            '先走 `web_search` / `web_fetch` 找站，找到后用 `scrape_book` 扒；'
            '用户改口说「用书源试试」再回来调我。',
            data: {'blocked': 'web_only'},
          );
        }
        // 【v1.26.92】单字硬闸（理由同 search_books）。
        if (!QueryGuard.ok(q)) {
          return OpResult.fail(
            QueryGuard.rejectMessage(q, original: a.userText),
          );
        }
        final limit = (a.integer('limit') ?? 10).clamp(1, 20);
        final only = a.str('source_url');
        final wide = a.boolean('include_disabled') ?? false;
        try {
          var used = q;
          var r = await WebNovelService.instance.search(
            q,
            onlySourceUrl: only,
            limitPerSource: 2,
            sessionId: a.sessionId,
            includeDisabled: wide,
          );
          // 【v1.26.17】整串没结果就按变体再搜：源站的搜索是死板子串匹配，
          // 用户书名多一个「的」、带个副标题、带「全文阅读」就一条都出不来。
          // 只降级两次（时间就是电量），命中就停。
          if (r.hits.isEmpty && only == null) {
            for (final v in NovelQuery.variants(q).skip(1).take(2)) {
              final r2 = await WebNovelService.instance.search(
                v,
                limitPerSource: 2,
                sessionId: a.sessionId,
                includeDisabled: wide,
              );
              if (r2.hits.isNotEmpty) {
                r = r2;
                used = v;
                break;
              }
            }
          }
          if (r.hits.isEmpty) {
            return OpResult.fail(
              '${r.landed + r.failed} 个书源里这一轮都没有《$q》'
              '${used != q ? '（也试过「$used」）' : ''}。'
              '${r.pending > 0 ? '后台还在扫剩下的 ${r.pending} 个源，过几分钟再问我一次可能就有了。' : ''}'
              '${wide ? '' : '也可以带 include_disabled=true 把库里没启用的源一起搜一轮。'}'
              '下一步可以：① 带 include_disabled=true 广撒网；② 换一个完整写法'
              '（去掉书名里的副标题 / 去掉「全文阅读」这类尾缀，但**至少保留 4 个字**）；'
              '③ 用 web_fetch 直接打开搜到的站点找。'
              '**不要拆成单字或一两个字去搜** —— 那只会得到字典条目，不是这本书。',
              data: {'items': const [], 'pending': r.pending},
            );
          }
          final items = [for (final h in r.hits.take(limit)) h.toJson()];
          // 【v1.26.29】给卡片用：cover / sourceName 已在 toJson 里（`cover`、
          // `source`），UI 直接渲染封面卡。
          return OpResult.ok(
            '找到 ${r.hits.length} 条候选（${r.landed} 个源有命中'
            '${used != q ? '；整串《$q》没结果，是用「$used」搜到的' : ''}'
            '${r.cached > 0 ? '，其中 ${r.cached} 条来自上次搜索的索引' : ''}'
            '${r.failed > 0 ? '，${r.failed} 个源出错' : ''}）。'
            '${r.pending > 0 ? '后台还在继续扫剩余 ${r.pending} 个源，稍后可能会有更多。' : ''}\n'
            '请让用户挑一条，然后用 fetch_novel 把整本抓下来。',
            data: {
              'items': items,
              'landed': r.landed,
              'failed': r.failed,
              'pending': r.pending,
            },
          );
        } catch (e) {
          return OpResult.fail('搜索失败：$e');
        }
      },
    ),
    _FnTool(
      name: 'novel_scan_status',
      description:
          '查看后台「全源扫描」的进度：已经扫了多少个源、新增了几条候选、'
          '有没有扫完。用户问「搜完了吗 / 还有多少源 / 后台在干嘛」时用它回答，'
          '不要凭空猜。',
      schema: objectSchema({}, required: const []),
      handler: (a) async {
        final s = WebNovelService.instance;
        // 【v1.26.89】读**归档快照**而不是 `_bg*` 界面字段：那组字段会被
        // 对话页发下一句时的 `clearScanUi()` 抹掉，于是「刚搜完就问进度」
        // 会得到「你没有任务」。快照按会话留着，扫完也还在。
        final snap = s.scanFor(a.sessionId);
        if (snap == null || snap.keyword.isEmpty) {
          return OpResult.ok(
            '这个对话里还没有发起过全源扫描。'
            '用 search_novels 搜一次书就会自动在后台继续扫剩下的源；'
            '扫到的结果会攒进索引，下次搜同一个词直接秒出。',
          );
        }
        // 为什么停的：模型要知道「该不该再等」，不然会劝用户干等。
        final stopNote = snap.running
            ? ''
            : switch (snap.stopReason) {
                'auto' => '（后台已经捞到足够多的候选，为省电主动收工，别再等更多了）',
                'user' => '（用户手动停止了后台扫描）',
                'done' => '（所有源都扫完了）',
                _ => '',
              };
        // 耗时：开始到结束（还在跑时到此刻）。分钟级就够，别报秒。
        var elapsed = '';
        if (snap.startedAt > 0) {
          final end = snap.finishedAt > 0
              ? snap.finishedAt
              : DateTime.now().millisecondsSinceEpoch;
          final min = ((end - snap.startedAt) / 60000).round();
          elapsed = '，耗时 ${min <= 0 ? '不到 1' : min} 分钟';
        }
        final hits = s.scanHits;
        return OpResult.ok(
          '《${snap.keyword}》后台${snap.stateLabel}$stopNote：'
          '已扫 ${snap.scanned}/${snap.total} 个源$elapsed，'
          '新增 ${snap.added} 条候选（当前索引里 ${hits.length} 条）'
          '${snap.pending > 0 ? '，还剩 ${snap.pending} 个源没扫' : ''}。'
          '${snap.running ? '还在跑，过几分钟再问我。' : ''}',
          data: {
            'keyword': snap.keyword,
            'running': snap.running,
            'done': snap.done,
            'scanned': snap.scanned,
            'total': snap.total,
            'pending': snap.pending,
            'added': snap.added,
            'stop_reason': snap.stopReason,
            'hits': [for (final h in hits.take(20)) h.toJson()],
          },
        );
      },
    ),
    _FnTool(
      name: 'search_manga',
      description:
          '在全部**漫画图源**里搜一部漫画，返回候选列表让用户挑（不会自动下载）。'
          '每条带 `key`、书名、封面、来源。用户要「找 / 看漫画」时用它。\n'
          '【query】漫画名整串原样传（不要拆字）。搜不到就换个更完整的主干再搜。',
      schema: objectSchema(
        {
          'query': {'type': 'string', 'description': '漫画名整串（原样，不要改写）'},
          'limit': {'type': 'integer', 'description': '最多返回几条，1~20，默认 12'},
        },
        required: ['query'],
      ),
      handler: (a) async {
        final q = a.str('query');
        if (q == null) return OpResult.fail('请告诉我要找哪部漫画。');
        if (!QueryGuard.ok(q)) {
          return OpResult.fail(
            QueryGuard.rejectMessage(q, original: a.userText),
          );
        }
        final limit = (a.integer('limit') ?? 12).clamp(1, 20);
        try {
          final list = await manga.searchAll(q);
          // 只保留有封面的（AI 卡片要展示封面；没封面的用户也难辨认）。
          final withCover = [
            for (final b in list)
              if (b.cover.trim().isNotEmpty) b,
          ];
          final use = withCover.isNotEmpty ? withCover : list;
          if (use.isEmpty) {
            return OpResult.fail(
              '没有搜到《$q》的漫画结果。换个关键词再试，或确认图源已启用。',
              data: {'items': const []},
            );
          }
          final src = manga.sources;
          final items = [
            for (final b in use.take(limit))
              {
                'key': 'manga:${b.sourceId}:${b.id}',
                'title': b.title,
                'cover': b.cover,
                'source': src[b.sourceId]?.name ?? b.sourceId,
                'sourceId': b.sourceId,
                'id': b.id,
                'url': b.url,
                'latest': b.latest,
              },
          ];
          return OpResult.ok(
            '找到 ${use.length} 部漫画候选，请看下面的卡片，点进去可看详情与章话列表。',
            data: {'items': items},
          );
        } catch (e) {
          return OpResult.fail('漫画搜索失败：$e');
        }
      },
    ),
    _FnTool(
      name: 'stop_novel_scan',
      description:
          '停止正在进行的后台「全源扫描」。用户说「别扫了 / 停一下 / 够了」时用它。'
          '扫描会在已经捞到足够多候选时**自动收工**，正常情况下不用手动调；'
          '这个工具用于用户明确要求提前停、或你要主动省电/省流量时。',
      schema: objectSchema({}, required: const []),
      handler: (a) async {
        final s = WebNovelService.instance;
        if (!s.scanning) {
          return OpResult.ok('现在没有在跑的后台扫描。');
        }
        s.stopScan(reason: 'user');
        return OpResult.ok(
          '已停止《${s.scanKeyword}》的后台全源扫描。'
          '已经扫到的 ${s.scanHits.length} 条候选都留着，下次搜同一个词直接秒出。',
        );
      },
    ),
    _FnTool(
      name: 'fetch_novel',
      description:
          '把 `search_novels` 选中的那本小说**逐章抓成本地整本书**并加入书架。'
          '抓完就是一本离线可读的普通书（不依赖源站还在不在）。\n'
          '这一步会持续几十秒到几分钟（几百章），只在用户明确同意下载时调用。',
      schema: objectSchema(
        {
          'key': {'type': 'string', 'description': 'search_novels 返回里的 key'},
          'max_chapters': {
            'type': 'integer',
            'description': '可选：最多抓多少章（默认全抓；先试水可传 5）',
          },
        },
        required: ['key'],
      ),
      handler: (a) async {
        final key = a.str('key');
        if (key == null) return OpResult.fail('缺少要抓取的书（key）。');
        final cap = (a.integer('max_chapters') ?? 0).clamp(0, 100000);
        try {
          final r = await WebNovelService.instance.downloadBook(
            key,
            maxChapters: cap,
          );
          final failNote = r.failed > 0
              ? '（其中 ${r.failed} 章没取到，多为源站的付费/登录限制，已跳过）'
              : '';
          final saveNote = r.saveFailed > 0
              ? '（另有 ${r.saveFailed} 章写入缓存失败，已保留临时进度，可稍后重试）'
              : '';
          // 【v1.26.89】把目录头尾章名报出来：模型能据此判断这本书是不是
          // 「从第 800 章开始」的残缺本，用户也能一眼确认抓对了没有。
          final names = _chapterNamesNote(r.bookId ?? '', r.chapters);
          return OpResult.ok(
            '已抓完整本并加入书架：《${r.title}》，${r.chapters} 章$failNote$saveNote，'
            '共 ${_mb(r.bytes)}。$names'
            '**下一步（重要）**：'
            '1. 去「书架」点开这本书，翻几章看看正文对不对（首章、中间一章、末章）。'
            '2. 校对没问题后，**问我要不要配封面** —— 我会去内置书源里搜同名书，拿它的封面。别自己乱试接口。'
            '3. 有章节读不出正文就告诉我章号，我用 `audit_book_chapters` 定位 + `only` 只补那几章。',
            data: {
              'title': r.title,
              'chapters': r.chapters,
              'failed': r.failed,
              'bytes': r.bytes,
              'bookId': r.bookId,
            },
          );
        } catch (e) {
          final msg = e.toString().replaceFirst('Bad state: ', '');
          return OpResult.fail(msg.startsWith('已停止') ? msg : '抓取失败：$msg');
        }
      },
    ),
  ];

  /// 目录头尾章名，拼成一句给模型看的话。没有章节表时返回空串。
  static String _chapterNamesNote(String bookId, int count) {
    final it = _shelfById(bookId);
    final chs = it?.chapters ?? const [];
    if (chs.isEmpty) return '';
    final first = chs.first.name;
    final last = chs.last.name;
    if (chs.length >= 3) {
      return '目录首章是「$first」、第二章「${chs[1].name}」、末章「$last」。';
    }
    if (count > 1) return '目录从「$first」到「$last」。';
    return '目录只有一章：「$first」。';
  }

  static ShelfItem? _shelfById(String id) {
    if (id.isEmpty) return null;
    try {
      return app.shelfItemForId(id);
    } catch (_) {
      return null;
    }
  }

  static String _mb(int bytes) => bytes > 1 << 20
      ? '${(bytes / (1 << 20)).toStringAsFixed(1)} MB'
      : '${(bytes / 1024).toStringAsFixed(0)} KB';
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
