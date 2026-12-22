/// AI 助手 · 阅读器域工具（导航 / 设置 / 书签批注 / 进度）
///
/// 分工很明确：
///  - 需要**阅读器实时状态**的操作（翻页、跳章、跳页、开目录、加书签、加批注…）
///    走 `ReaderBridge.dispatch`，由阅读页实现；
///  - 只需要**书架/书签数据库**的操作（删书签、查笔记、标记已读）走 `AppBridge`。
///
/// 阅读器没打开时，前者返回可读错误，后者照常可用。
library;

import '../bridge/app_bridge.dart';
import '../bridge/reader_bridge.dart';
import 'tool.dart';

Tool _t({
  required String name,
  required String description,
  required Map<String, dynamic> schema,
  required Future<OpResult> Function(ToolArgs) handler,
  bool destructive = false,
}) => _FnTool(
  name: name,
  description: description,
  schema: schema,
  handler: handler,
  destructive: destructive,
);

/// 转发给阅读页的命令
Tool _reader(
  String name,
  String description,
  Map<String, Map<String, dynamic>> schema,
  String method, {
  List<String> required = const [],
}) => _t(
  name: name,
  description: description,
  schema: objectSchema(schema, required: required),
  handler: (a) => ReaderBridge.instance.dispatch(ReaderCommand(method, a.raw)),
);

class ReaderTools {
  static List<Tool> all() => [
    // ---------------- 导航 ----------------
    _reader(
      'reader_next_page',
      '向后翻一页（下/右）。仅在阅读器已打开时可用。',
      const {},
      'nextPage',
    ),
    _reader(
      'reader_prev_page',
      '向前翻一页（上/左）。仅在阅读器已打开时可用。',
      const {},
      'prevPage',
    ),
    _reader('reader_next_chapter', '跳到下一章。', const {}, 'nextChapter'),
    _reader('reader_prev_chapter', '回到上一章。', const {}, 'prevChapter'),
    _reader(
      'reader_goto_chapter',
      '跳转到指定章节。用 chapter（从 1 开始的序号）或 name（章节名关键词）。',
      {
        'chapter': {'type': 'integer', 'description': '章节序号，从 1 开始'},
        'name': {'type': 'string', 'description': '章节名关键词'},
      },
      'gotoChapter',
    ),
    _reader(
      'reader_goto_page',
      '在当前章内跳到指定页码（从 1 开始）。',
      {
        'page': {'type': 'integer', 'description': '页码，从 1 开始'},
      },
      'gotoPage',
      required: ['page'],
    ),
    _reader(
      'reader_goto_position',
      '跳到本书的某个百分比位置（0.0~1.0）。',
      {
        'ratio': {'type': 'number', 'description': '0.0 到 1.0'},
      },
      'gotoPosition',
      required: ['ratio'],
    ),
    _reader('reader_open_toc', '打开目录面板。', const {}, 'openToc'),
    _reader('reader_resume_last', '回到上次阅读的进度位置。', const {}, 'resumeLast'),
    _t(
      name: 'reader_book_info',
      description: '查看当前正在阅读的书：书名、章节位置、页码、进度、字号等。',
      schema: objectSchema(const {}),
      handler: (_) async {
        final s = ReaderBridge.instance.state;
        if (s == null) return OpResult.fail('阅读器没有打开。请先在书架里点开一本书。');
        return OpResult.ok(
          '正在读《${s.bookTitle}》 · 第 ${s.chapterIndex + 1}/${s.chapterCount} 章'
          '「${s.chapterName}」，第 ${s.pageIndex + 1}/${s.pageCount} 页，'
          '全书进度 ${(s.progress * 100).toStringAsFixed(1)}%。',
          data: s.toJson(),
        );
      },
    ),

    // ---------------- 设置 ----------------
    // 排版设置是**全局**的：阅读器开着就让阅读页自己重排（即时生效+toast），
    // 没开着就直接写全局设置落盘，下次打开生效。两条路都不失败。
    _t(
      name: 'reader_set_font_size',
      description: '调整正文字号。size 为绝对值(12~44)，或 delta 为相对增减（如 +2）。',
      schema: objectSchema({
        'size': {'type': 'number', 'description': '绝对字号'},
        'delta': {'type': 'number', 'description': '相对增减'},
      }),
      handler: (a) async {
        if (a.number('size') == null && a.number('delta') == null) {
          return OpResult.fail('要调成多少号字？可以给绝对值（如 20）或增减（如 +2）。');
        }
        if (ReaderBridge.instance.hasReader) {
          return ReaderBridge.instance.dispatch(
            ReaderCommand('setFontSize', a.raw),
          );
        }
        return AppBridge.instance.setFontSize(
          size: a.number('size'),
          delta: a.number('delta'),
        );
      },
    ),
    _t(
      name: 'reader_set_line_height',
      description: '调整行距倍数(1.1~3.0)。value 绝对值，或 delta 相对增减。',
      schema: objectSchema({
        'value': {'type': 'number', 'description': '绝对行距倍数'},
        'delta': {'type': 'number', 'description': '相对增减'},
      }),
      handler: (a) async {
        if (a.number('value') == null && a.number('delta') == null) {
          return OpResult.fail('要调成多少倍行距？可以给绝对值（如 1.8）或增减（如 +0.1）。');
        }
        if (ReaderBridge.instance.hasReader) {
          return ReaderBridge.instance.dispatch(
            ReaderCommand('setLineHeight', a.raw),
          );
        }
        return AppBridge.instance.setLineHeight(
          value: a.number('value'),
          delta: a.number('delta'),
        );
      },
    ),
    _t(
      name: 'reader_set_page_mode',
      description:
          '切换翻页模式：scroll=上下滚动 / slide=左右滑动 / cover=左右覆盖 / '
          'none=无动画 / book=书本翻页（仿真卷曲）。',
      schema: objectSchema(
        {
          'mode': {
            'type': 'string',
            'description': 'scroll|slide|cover|none|book',
          },
        },
        required: ['mode'],
      ),
      handler: (a) async {
        final m = a.str('mode');
        if (m == null) return OpResult.fail('要换成哪种翻页模式？');
        if (ReaderBridge.instance.hasReader) {
          return ReaderBridge.instance.dispatch(
            ReaderCommand('setPageMode', a.raw),
          );
        }
        return AppBridge.instance.setPageMode(m);
      },
    ),
    // 【v1.26.67】阅读纸张（正文底色），和 App 明暗是两回事。
    _t(
      name: 'reader_set_paper_theme',
      description:
          '切换阅读页的正文纸张底色：纸白 / 牛皮 / 夜间 / 纯黑。'
          '（注意：这是**正文纸色**，不是整个 App 的浅色/深色 —— 那个用 app_set_theme。）',
      schema: objectSchema(
        {
          'paper': {
            'type': 'string',
            'description': '纸白(paper) | 牛皮(sepia) | 夜间(night) | 纯黑(black)',
          },
        },
        required: ['paper'],
      ),
      handler: (a) async {
        final p = a.str('paper');
        if (p == null) return OpResult.fail('要换成哪种纸张？纸白 / 牛皮 / 夜间 / 纯黑。');
        return AppBridge.instance.setPaperTheme(p);
      },
    ),
    _t(
      name: 'reader_set_font',
      description: '更换阅读字体（暂不支持，会返回可读说明）。',
      schema: objectSchema(
        {
          'family': {'type': 'string'},
        },
        required: ['family'],
      ),
      handler: (_) async => OpResult.fail(
        '换字体暂不支持：正文排版统一用系统字体，换族需要改阅读器排版核心。'
        '可以用字号 / 行距 / 页边距来调观感。',
      ),
    ),

    // ---------------- 书签 / 批注 ----------------
    _reader(
      'reader_add_bookmark',
      '在当前阅读位置添加书签（阅读器已打开时可用）。',
      const {},
      'addBookmark',
    ),
    _reader(
      'reader_add_note',
      '在当前阅读位置新增一条批注。',
      {
        'text': {'type': 'string', 'description': '批注内容'},
      },
      'addNote',
      required: ['text'],
    ),
    _t(
      name: 'reader_list_notes',
      description: '查看某本书的全部书签和批注。不传 book 时查看当前打开的书。',
      schema: objectSchema({
        'book': {'type': 'string', 'description': '书名；省略则用当前打开的书'},
      }),
      handler: (a) async {
        var target = a.str('book');
        if (target == null) {
          final s = ReaderBridge.instance.state;
          if (s == null) return OpResult.fail('没有指定书名，且阅读器没打开。');
          target = s.bookId;
        }
        return AppBridge.instance.listNotes(target);
      },
    ),
    _t(
      name: 'reader_remove_bookmark',
      description: '删除指定的书签（按 id，可从 reader_list_notes 获得）。',
      schema: objectSchema(
        {
          'id': {'type': 'string'},
        },
        required: ['id'],
      ),
      destructive: true,
      handler: (a) async {
        final id = a.str('id');
        if (id == null) return OpResult.fail('缺少书签 id。');
        return AppBridge.instance.removeBookmark(id);
      },
    ),
    _t(
      name: 'reader_delete_note',
      description: '删除指定批注（按 id）。',
      schema: objectSchema(
        {
          'id': {'type': 'string'},
        },
        required: ['id'],
      ),
      destructive: true,
      handler: (a) async {
        final id = a.str('id');
        if (id == null) return OpResult.fail('缺少批注 id。');
        return AppBridge.instance.deleteNote(id);
      },
    ),

    // ---------------- 进度 ----------------
    _reader(
      'reader_record_progress',
      '记录当前阅读位置（阅读器已打开时可用）。',
      const {},
      'recordProgress',
    ),
    _t(
      name: 'reader_mark_read',
      description: '把某本书标记为已读（跳到最后一章）。需要 book 书名。',
      schema: objectSchema(
        {
          'book': {'type': 'string'},
        },
        required: ['book'],
      ),
      handler: (a) async {
        final b = a.str('book');
        if (b == null) return OpResult.fail('缺少书名。');
        return AppBridge.instance.markReadState(b, finished: true);
      },
    ),
    _t(
      name: 'reader_mark_reading',
      description: '把某本书标记为在读（从第一章开始）。需要 book 书名。',
      schema: objectSchema(
        {
          'book': {'type': 'string'},
        },
        required: ['book'],
      ),
      handler: (a) async {
        final b = a.str('book');
        if (b == null) return OpResult.fail('缺少书名。');
        return AppBridge.instance.markReadState(b, finished: false);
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
