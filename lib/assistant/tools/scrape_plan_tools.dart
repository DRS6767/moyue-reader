/// AI 助手 · `scrape_plan` 工具：扒书四步状态的读写口
///
/// 【为什么不塞进 `scrape_tools.dart` 的 `ScrapeTools.all()`】
/// 那个文件里 `all()` 只列了 `_ScrapeBookTool`，同一时间有别人在那份文件里加
/// 章数核对工具。为了不撞车，这个工具单独一支、自己一个 `all()`，
/// 在 `agent.dart` 里用 `...ScrapePlanTools.all()` 拼进基础工具集。
///
/// 【它存在的理由】
/// 用户的口径是死的四步（问清 → 给链接等确认 → 确认就扒 → 扒完请校对）。
/// 模型靠「记忆」推流程会跑偏：实测会两路并发、会在用户已点过某个站之后
/// 又去找第二个站。所以每一步做完就调一次本工具落状态，下一轮读
/// [stageBrief] 拿到「只做这一步」的那句话。
library;

import '../core/scrape_plan.dart';
import 'tool.dart';

class ScrapePlanTools {
  static List<Tool> all() => [_ScrapePlanTool()];
}

class _ScrapePlanTool extends Tool {
  @override
  String get name => 'scrape_plan';

  @override
  String get description =>
      '扒书进度板：记下「这本书走到第几步」，并把下一步该做什么原样告诉你。\n'
      '【什么时候调】**每完成一步就调一次**，不要靠记忆推流程：\n'
      '  · 用户报出要扒哪本 → `set` stage=verifying（先把书名记下，再问作者/章数/字数）；\n'
      '  · 三样问齐了 → `set` stage=site_proposed（表示「要去找一个站了」）；\n'
      '  · 找到一个站、把链接给了用户 → `set` stage=site_proposed 且带上 `site_url`；\n'
      '  · 用户说「对」、开始扒 → `set` stage=scraping；\n'
      '  · 扒完入库 → `set` stage=awaiting_proof 且带 `book_id`；\n'
      '  · 用户校对后说「对」→ `set` stage=done；\n'
      '  · 用户说「这个站不对」→ `reject_site` 记下地址（同站以后不许再提）。\n'
      '【get】读当前进度：返回里 `brief` 就是「下一步只做什么」的一句话，照它做。\n'
      '【reset】换书 / 用户说「不扒了」时清空。\n'
      '参数缺省的字段不会覆盖已有值，只补不改。';

  @override
  Map<String, dynamic> get parametersSchema => objectSchema(
    {
      'action': {
        'type': 'string',
        'description': 'get（读进度）/ set（推进阶段）/ reject_site（记下被否的站）/ reset（清空）',
      },
      'stage': {
        'type': 'string',
        'description':
            'set 时用：idle / verifying / site_proposed / scraping / '
            'awaiting_proof / done',
      },
      'book_name': {'type': 'string', 'description': '书名（用户给的原话整串）'},
      'author': {'type': 'string', 'description': '作者（用户说的）'},
      'chapter_count': {'type': 'integer', 'description': '用户说的「大概多少章」'},
      'word_count': {
        'type': 'string',
        'description': '用户说的「大概多少字」，原样记（如「120万字」）',
      },
      'site_url': {'type': 'string', 'description': '候选站的详情页地址（就是发给用户点开确认的那个）'},
      'toc_url': {'type': 'string', 'description': '目录页地址（scrape_book 用）'},
      'book_id': {'type': 'string', 'description': '入库后的书架 id'},
      'rejected_url': {
        'type': 'string',
        'description': 'reject_site 时用：用户说「不对」的那个站（给个页面地址就行）',
      },
    },
    required: const ['action'],
  );

  @override
  Future<OpResult> run(ToolArgs args) async {
    final action = (args.str('action') ?? 'get').toLowerCase().trim();
    final store = ScrapePlanStore.instance;
    final sid = args.sessionId;

    switch (action) {
      case 'get':
        final s = store.of(sid);
        return OpResult.ok(
          '${stageBrief(s)}\n'
          '${_detailLine(s)}',
          data: {...s.toData(), 'brief': stageBrief(s)},
        );

      case 'reset':
        store.reset(sid);
        final s = store.of(sid);
        return OpResult.ok(
          '已清空这本书的扒书进度。${stageBrief(s)}',
          data: {...s.toData(), 'brief': stageBrief(s)},
        );

      case 'reject_site':
        final s = store.of(sid);
        final url = args.str('rejected_url') ?? s.siteUrl;
        if (url == null || url.trim().isEmpty) {
          return OpResult.fail('要记哪个站不对？把那个站的地址给我（`rejected_url`）。');
        }
        s.rejectedSites.add(url.trim());
        // 被否的站就从「候选站」上摘掉，避免模型下一轮又把它交出去。
        if (s.siteUrl != null && isRejected(s, s.siteUrl!)) {
          s.siteUrl = null;
          s.tocUrl = null;
        }
        return OpResult.ok(
          '记下了：${url.trim()} 这个站用户说不对，以后不许再提这个站。'
          '下一步换**另一个**站（web_search 换个关键词 / 换个站名），'
          '找到后同样把链接给用户确认。',
          data: {...s.toData(), 'brief': stageBrief(s)},
        );

      case 'set':
        final s = store.of(sid);
        final st = parseStage(args.str('stage'));
        if (st == null && args.str('stage') != null) {
          return OpResult.fail(
            '不认识的阶段「${args.str('stage')}」。用 '
            'idle / verifying / site_proposed / scraping / awaiting_proof / done。',
          );
        }
        // 只补不改：模型这一轮只想推阶段，不必把上轮记过的书名再抄一遍。
        final name = args.str('book_name');
        if (name != null) s.bookName = name;
        final author = args.str('author');
        if (author != null) s.author = author;
        final chapters = args.integer('chapter_count');
        if (chapters != null) s.chapterCount = chapters;
        final words = args.str('word_count');
        if (words != null) s.wordCount = words;
        final site = args.str('site_url');
        if (site != null) {
          if (isRejected(s, site)) {
            return OpResult.fail(
              '这个站（${site.trim()}）用户已经说过不对了，别再交给他。'
              '换另一个站再找一次。',
              data: {...s.toData(), 'brief': stageBrief(s)},
            );
          }
          s.siteUrl = site;
        }
        final toc = args.str('toc_url');
        if (toc != null) s.tocUrl = toc;
        final id = args.str('book_id');
        if (id != null) s.bookId = id;
        if (st != null) s.stage = st;

        final brief = stageBrief(s);
        return OpResult.ok(
          '${_stageName(s.stage)} · $brief\n'
          '${_detailLine(s)}',
          data: {...s.toData(), 'brief': brief},
        );

      default:
        return OpResult.fail(
          '不认识的 action「$action」。用 get / set / reject_site / reset。',
        );
    }
  }

  /// 阶段的中文名字（给模型回话用，不让它自己翻译）。
  static String _stageName(ScrapeStage st) => switch (st) {
    ScrapeStage.idle => '未开始',
    ScrapeStage.verifying => '确认书目中',
    ScrapeStage.siteProposed => '等用户确认站',
    ScrapeStage.scraping => '扒书中',
    ScrapeStage.awaitingProof => '等用户校对',
    ScrapeStage.done => '已完成',
  };

  /// 已记下的字段一行（模型据此判断「还缺什么要问」）。
  static String _detailLine(ScrapeSession s) {
    final bits = <String>[
      if (s.bookName.trim().isNotEmpty) '书名《${s.bookName.trim()}》',
      if (s.author?.trim().isNotEmpty ?? false) '作者 ${s.author!.trim()}',
      if (s.chapterCount != null) '约 ${s.chapterCount} 章',
      if (s.wordCount?.trim().isNotEmpty ?? false) '约 ${s.wordCount!.trim()}',
      if (s.siteUrl?.trim().isNotEmpty ?? false) '候选站 ${s.siteUrl!.trim()}',
      if (s.bookId?.trim().isNotEmpty ?? false) '书架 id ${s.bookId!.trim()}',
      if (s.rejectedSites.isNotEmpty) '已否掉的站 ${s.rejectedSites.length} 个',
    ];
    if (bits.isEmpty) return '（还没有记下任何信息）';
    return '已记下：${bits.join(' · ')}';
  }
}
