/// AI 助手 · 书架 / 外观 工具
///
/// 全部走 `AppBridge`（薄包装 AppState），阅读器是否打开都能用。
library;

import '../bridge/app_bridge.dart';
import 'tool.dart';

class ShelfTools {
  static List<Tool> all() => [
    _FnTool(
      name: 'shelf_search',
      description: '在本地书架里搜索书籍（按书名/作者/来源）。关键词为空则列出全部。',
      schema: objectSchema({
        'keyword': {'type': 'string', 'description': '书名或作者关键词'},
      }),
      handler: (a) async =>
          AppBridge.instance.searchShelf(a.str('keyword') ?? ''),
    ),
    _FnTool(
      name: 'shelf_book_info',
      description: '查看书架里某本书的信息：作者、章节数、阅读进度。',
      schema: objectSchema(
        {
          'book': {'type': 'string'},
        },
        required: ['book'],
      ),
      handler: (a) async {
        final b = a.str('book');
        if (b == null) return OpResult.fail('缺少书名。');
        return AppBridge.instance.bookInfo(b);
      },
    ),
    _FnTool(
      name: 'shelf_import',
      description: '让用户选择一个本地文件（TXT/EPUB/CBZ/PDF）导入书架。会弹出系统文件选择器。',
      schema: objectSchema(const {}),
      handler: (_) async => AppBridge.instance.importByPicker(),
    ),
    _FnTool(
      name: 'reading_stats',
      description:
          '书架统计：共几本、读完几本、在读几本、还没翻过几本、总章节数、类型分布、'
          '最近在读的 5 本。用户问「我读了多少 / 有几本没看完 / 最近在看什么 / '
          '书架多大」时用它，不要一条条翻 shelf_search 去数。',
      schema: objectSchema(const {}),
      handler: (_) async => AppBridge.instance.readingStats(),
    ),
    _FnTool(
      name: 'chapter_locate',
      description:
          '在书架某本书的**目录**里定位章节，返回章号与章名。两种问法都支持：\n'
          '  · 按序号：`query` 给「第 512 章」或「512」（问「第几章讲了什么」先用它定位）；\n'
          '  · 按关键词：`query` 给章节名里的词（如「退婚」「拜师」）。\n'
          '只读本地已缓存目录，不联网；目录没缓存时会如实说明，让用户先点开一次这本书。',
      schema: objectSchema(
        {
          'book': {'type': 'string', 'description': '书名（或书 id）'},
          'query': {'type': 'string', 'description': '章号或章节名关键词'},
          'limit': {'type': 'integer', 'description': '可选：最多返回几条，默认 10'},
        },
        required: ['book', 'query'],
      ),
      handler: (a) async {
        final b = a.str('book');
        final q = a.str('query');
        if (b == null || q == null) return OpResult.fail('要「哪本书」和「找哪一章」。');
        return AppBridge.instance.findChapter(
          b,
          q,
          limit: (a.integer('limit') ?? 10).clamp(1, 50),
        );
      },
    ),
    _FnTool(
      name: 'shelf_delete',
      description:
          '从书架删除指定书籍。同名多本时必须用 book_id 精确定位（先用 shelf_search 拿到 id）；'
          '只给书名且书架里有多本同名时会失败并列出候选，别猜。',
      schema: objectSchema({
        'book': {'type': 'string', 'description': '书名'},
        'book_id': {'type': 'string', 'description': '书的 id（精确匹配，优先于书名）'},
        'author': {'type': 'string', 'description': '作者（同名多本时用它区分）'},
        'source': {'type': 'string', 'description': '来源名（author 还不够时用）'},
      }),
      destructive: true,
      handler: (a) async {
        final id = a.str('book_id');
        final b = a.str('book');
        if (id == null && b == null) {
          return OpResult.fail('要「删哪本书」：给 book_id 或书名。');
        }
        return AppBridge.instance.deleteBook(
          (b ?? '').trim(),
          bookId: id,
          author: a.str('author'),
          source: a.str('source'),
        );
      },
    ),
    _FnTool(
      name: 'trim_book',
      description:
          '把一本**AI 抓来的本地书**截断到前 N 章，删掉后面多抓的部分。'
          '典型场景：用户让 AI「重新抓，只要第一卷」，但上一轮抓多了（把第六卷也抓进来了）。'
          '光重抓不会删旧内容，新章只会接在末尾 —— 这时先用本工具把章数截到该有的位置，'
          '再重新抓，就能得到顺序正确的书。\n'
          '只对本地书（AI 抓取 / 本地导入的）有效；书源书不能裁（目录由源站定）。',
      schema: objectSchema(
        {
          'book': {'type': 'string', 'description': '书名'},
          'keep': {'type': 'integer', 'description': '保留前几章（1 到 总章数-1）'},
        },
        required: ['book', 'keep'],
      ),
      handler: (a) async {
        final b = a.str('book');
        final k = a.integer('keep');
        if (b == null || k == null) return OpResult.fail('要「哪本书」和「保留几章」。');
        return AppBridge.instance.trimBook(b, k);
      },
    ),
    _FnTool(
      name: 'shelf_sort',
      description: '书架排序：recent=最近阅读 / title=书名 / author=作者 / progress=阅读进度 / updated=按更新。',
      schema: objectSchema(
        {
          'sort': {
            'type': 'string',
            'description': 'recent|title|author|progress|updated',
          },
        },
        required: ['sort'],
      ),
      handler: (a) async {
        final s = a.str('sort');
        if (s == null) return OpResult.fail('缺少排序方式。');
        return AppBridge.instance.setSort(s);
      },
    ),
    _FnTool(
      name: 'shelf_set_progress',
      description: '设置某本书的阅读进度到指定章节（chapter 从 1 开始）。',
      schema: objectSchema(
        {
          'book': {'type': 'string'},
          'chapter': {'type': 'integer', 'description': '章节序号，从 1 开始'},
        },
        required: ['book', 'chapter'],
      ),
      handler: (a) async {
        final b = a.str('book');
        final c = a.integer('chapter');
        if (b == null || c == null) return OpResult.fail('需要 book 和 chapter。');
        return AppBridge.instance.setProgress(b, c);
      },
    ),
    _FnTool(
      name: 'shelf_history',
      description: '查看最近的搜索/阅读历史记录。',
      schema: objectSchema(const {}),
      handler: (_) async => AppBridge.instance.history(),
    ),
    // 【v1.26.67】按状态筛书架：关键词搜不出来「哪些书没封面」这类问题。
    _FnTool(
      name: 'shelf_filter',
      description:
          '按状态筛选书架：还没有封面 / 漫画 / 小说 / 本地书 / 已读完 / 在读 / 没翻过。\n'
          '【什么时候用】用户问「我哪些书没封面 / 有哪些漫画 / 哪几本读完了 / 哪本我看都没看过」'
          '这类**状态**问题时用它 —— 这些问题关键词搜不出来。返回 items 可直接渲染成卡片条。',
      schema: objectSchema(
        {
          'filter': {
            'type': 'string',
            'description':
                '筛选条件：no_cover(无封面) | comic(漫画) | novel(小说) | local(本地书) | '
                'finished(已读完) | reading(在读) | unread(没翻过)',
          },
        },
        required: ['filter'],
      ),
      handler: (a) async {
        final f = a.str('filter');
        if (f == null) return OpResult.fail('要筛哪一类？如「无封面 / 漫画 / 已读完」。');
        return AppBridge.instance.filterShelf(f);
      },
    ),
    // 【v1.26.67】把整本书导出成 TXT/EPUB/HTML（只含已缓存章节）。
    _FnTool(
      name: 'export_book',
      description:
          '把书架上一本书导出成文件：txt(最通用) / epub(带目录，Kindle/微信读书认) / html(网页)。\n'
          '【什么时候用】用户说「把这本书导出 / 存成 EPUB / 发给我一份」。导出后文件路径会返回，'
          '你可以再调分享（如果界面支持），或直接告诉用户路径。\n'
          '【注意】只导出**已经缓存到本地**的章节正文；没抓过的章不会凭空补出来 —— '
          '若书是书源书还没下全，先提醒用户下载或抓取。',
      schema: objectSchema(
        {
          'book': {'type': 'string', 'description': '书名（可模糊）'},
          'format': {
            'type': 'string',
            'description': 'txt | epub | html，默认 txt',
          },
        },
        required: ['book'],
      ),
      handler: (a) async {
        final b = a.str('book');
        if (b == null) return OpResult.fail('要导出哪本书？');
        return AppBridge.instance.exportBook(
          b,
          format: a.str('format') ?? 'txt',
        );
      },
    ),
    _FnTool(
      name: 'app_set_theme',
      description: '切换应用外观：light=浅色 / dark=深色 / system=跟随系统。',
      schema: objectSchema(
        {
          'mode': {'type': 'string', 'description': 'light|dark|system'},
        },
        required: ['mode'],
      ),
      handler: (a) async {
        final m = a.str('mode');
        if (m == null) return OpResult.fail('缺少模式。');
        return AppBridge.instance.setTheme(m);
      },
    ),
  ];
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
