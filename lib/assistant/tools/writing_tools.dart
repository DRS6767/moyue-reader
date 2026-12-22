/// AI 助手 · 手工扒书的落库口
///
/// 【用户要的核心场景】盗版站/公共站没有下载按钮、也写不出书源规则时，
/// 用户愿退而求其次：「进书本详情页，点第一章复制，进书架创建对应章节数量，
/// 粘贴进第一章，再点回网址识别第二章、复制、粘贴……最笨的方法，不要批量抓取」。
///
/// `web_article` 负责「识别这一页的正文」；这里负责「把它落到书架那本书的第 N 章」。
/// 两个工具合起来就是一页一页手工扒书的完整闭环：
///   1. `manual_book_ensure`  —— 建/找一本手工书，可选先铺好 N 个空章壳；
///   2. `manual_chapter_write` —— 抓到一章就写进指定章号，超出自动补壳。
///
/// 【为什么不并进 scrape_book】`scrape_book` 是「给一个目录页，全自动抓整本」。
/// 这里是「AI 自己一页一页看、一页一页写」的**手动**通道 —— 两者刻意分开：
/// 手动通道让模型每一步都有机会核对（这页是不是正文、章号对不对），
/// 自动通道则是甩手掌柜。别拿这里循环扒整本（那是 scrape_book 的活）。
library;

import '../../data/app_state.dart';
import '../../data/models.dart';
import '../../main.dart' show app;
import 'tool.dart';

class ManualScrapeTools {
  static List<Tool> all() => [
    _ManualBookEnsureTool(),
    _ManualChapterWriteTool(),
  ];
}

/// 在书架上找一本「手工扒的书」。先按 book_id / bookUrl 精确命中，
/// 再按书名在**本地手工书**里找。找不到返回 null。
Book? _resolveManualBook(String who) {
  final q = who.trim();
  if (q.isEmpty) return null;
  // 1) book_id（形如 `manual|local://<key>`）或 bookUrl（`local://<key>`）
  for (final it in app.shelf) {
    final b = it.book;
    if (b.id == q || b.bookUrl == q) return b;
  }
  // 2) 按书名：只在本地书里找，避免命中远端同名源书。
  for (final it in app.shelf) {
    final b = it.book;
    if (b.bookUrl.startsWith('local://') && b.name == q) return b;
  }
  return null;
}

class _ManualBookEnsureTool extends Tool {
  @override
  String get name => 'manual_book_ensure';

  @override
  String get description =>
      '【手工扒书 · 第一步：建/找书】在书架上准备好一本「手工扒的书」，同名同来源的书已存在'
      '就直接返回它（幂等，不会建出第二本）。\n'
      '`chapters` 可选：先按目录页看到的章数把空章壳铺好，之后每抓到一章用 '
      '`manual_chapter_write` 按章号填进去。\n'
      '【这是「一次一章」的手工口子，不是整本抓取】要自动抓整本请用 `scrape_book`。';

  @override
  Map<String, dynamic> get parametersSchema => objectSchema(
    {
      'title': {'type': 'string', 'description': '书名（会作为书架上的书名，也是后续找书的依据）'},
      'author': {'type': 'string', 'description': '可选：作者'},
      'intro': {'type': 'string', 'description': '可选：简介'},
      'chapters': {
        'type': 'integer',
        'description': '可选：先铺几章空壳（目录页有多少章就填多少），之后逐章填正文',
      },
    },
    required: ['title'],
  );

  @override
  bool get destructive => false;

  @override
  Future<OpResult> run(ToolArgs args) async {
    final title = args.str('title');
    if (title == null) return OpResult.fail('要建哪本书？给个书名。');
    final author = args.str('author') ?? '';
    final intro = args.str('intro') ?? '';
    final shells = (args.integer('chapters') ?? 0).clamp(0, 100000);

    try {
      final book = await app.ensureLocalBook(
        title,
        author: author,
        intro: intro,
      );
      if (shells > 0) {
        await app.fillLocalChapterSlots(book, [
          for (var i = 0; i < shells; i++) '第 ${i + 1} 章',
        ]);
      }
      final count = (await app.readLocalChapters(
        AppState.localKeyOf(book.bookUrl),
      )).length;
      return OpResult.ok(
        '已备好《${book.name}》，现在 $count 章。'
        '接下来每抓到一章，用 manual_chapter_write 按章号写进去。',
        data: {
          'book': book.name,
          'book_id': book.id,
          'bookUrl': book.bookUrl,
          'chapters': count,
        },
      );
    } catch (e) {
      return OpResult.fail('建书失败：$e');
    }
  }
}

class _ManualChapterWriteTool extends Tool {
  @override
  String get name => 'manual_chapter_write';

  @override
  String get description =>
      '【手工扒书 · 第二步：写一章】把刚用 `web_article` 抽到的正文，写进书架上那本书的'
      '指定章号（1 基）。章号超出当前章数会自动补空壳，不会报错。\n'
      '`body` 必须是**真正的正文**：为空、或不足 50 字会被拒绝（那多半抓成了导航页/简介页，'
      '重抓那一章再来）。\n'
      '【一次一章，别循环扒整本】这是手工口子；整本自动抓用 `scrape_book`。写之前先 '
      '`manual_book_ensure` 把书准备好。';

  @override
  Map<String, dynamic> get parametersSchema => objectSchema(
    {
      'book': {
        'type': 'string',
        'description': '书名，或 manual_book_ensure 返回的 book_id',
      },
      'index': {'type': 'integer', 'description': '章号，从 1 开始（第 1 章 = 1）'},
      'title': {'type': 'string', 'description': '这一章的章名（如「第三章 夜行」），可留空'},
      'body': {'type': 'string', 'description': '这一章的正文纯文本'},
    },
    required: ['book', 'index', 'body'],
  );

  @override
  bool get destructive => false;

  @override
  Future<OpResult> run(ToolArgs args) async {
    final who = args.str('book');
    if (who == null) return OpResult.fail('要写进哪本书？给书名或 book_id。');
    final index = args.integer('index');
    if (index == null) return OpResult.fail('要写第几章？给个章号（从 1 开始）。');
    if (index < 1) return OpResult.fail('章号从 1 开始，$index 不对。');
    var body = args.str('body') ?? '';
    // 「字数」按去空白后的可见字符算：抓成整页空白也算空。
    final visible = body.replaceAll(RegExp(r'\s+'), '');
    if (visible.length < 50) {
      return OpResult.fail(
        '这一章正文只有 ${visible.length} 字，不像正文（可能抓到的是导航页）。'
        '要不要重抓？',
        data: {'chars': visible.length, 'rejected': true},
      );
    }
    final title = args.str('title') ?? '';

    final book = _resolveManualBook(who);
    if (book == null) {
      return OpResult.fail(
        '书架上没有《$who》这本手工书。先调 manual_book_ensure 把它建出来，再写章节。',
      );
    }
    try {
      await app.setLocalChapter(book, index - 1, title, body);
      final count = (await app.readLocalChapters(
        AppState.localKeyOf(book.bookUrl),
      )).length;
      final name = title.trim().isEmpty ? '第 $index 章' : title.trim();
      return OpResult.ok(
        '《${book.name}》第 $index 章 已入 ${visible.length} 字（共 $count 章）',
        data: {
          'book': book.name,
          'index': index,
          'title': name,
          'chars': visible.length,
          'chapters': count,
        },
      );
    } catch (e) {
      return OpResult.fail('写章节失败：$e');
    }
  }
}
