/// AI 助手 · 书籍格式转换工具
///
/// 一本书抓下来是「章节列表」，用户想带走它时手里却没有一个正经的电子书文件。
/// 这个工具把书架上的任何一本书导出成 EPUB（带目录/书名页/分章）或 TXT，
/// 需要时直接拉起系统分享面板，让用户存到别处或发给别人。
///
/// 为什么它是工具而不是一个设置项：翻成 EPUB 之前通常先要「找到那本书」——
/// 可能是刚抓完的网文、可能是导入的 TXT、也可能是书架上翻了一半的在线书。
/// 交给模型判断要转哪一本，比让用户在一长串书里自己找更省事。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../core/native.dart';
import '../../data/book_convert.dart';
import '../../data/chapter_source.dart';
import '../../data/importer.dart';
import '../../data/models.dart';
import '../../main.dart' show app;
import 'tool.dart';

class ConvertTools {
  static List<Tool> all() => [
    _FnTool(
      name: 'convert_book',
      description:
          '把一本书导出成 **EPUB** 或 **TXT** 文件（真正可用的电子书，带目录与分章）。\n'
          '【用在哪】用户说「导出/转换成 epub」「给我 txt」「转个格式发我」时用。\n'
          '【转哪一本】优先传 `title`（书架上的书名，模糊匹配即可，例如只给'
          '"幼龙姬"也能中）；如果用户手上是一个文件路径，就传 `file`。\n'
          '【注意】在线书（没下载过的）会一章一章去源站取，几百章要几分钟；'
          '已经在本地的书是纯本地操作，很快。EPUB 是通用格式，手机/电纸书/'
          '其它阅读器都能打开，比 TXT 更好。\n'
          '【不支持】MOBI / AZW3 / PDF —— 这些格式硬转出来是坏文件，遇到就直接'
          '告诉用户不支持，不要硬试。',
      schema: objectSchema(
        {
          'to': {
            'type': 'string',
            'description': '目标格式：epub（推荐）或 txt',
            'enum': ['epub', 'txt'],
          },
          'title': {'type': 'string', 'description': '书架上的书名（模糊匹配，取最像的那一本）'},
          'file': {
            'type': 'string',
            'description': '可选：要转换的本地文件绝对路径（与 title 二选一）',
          },
          'share': {
            'type': 'boolean',
            'description': '转完是否直接拉起系统分享面板（默认 false，只落盘）',
          },
        },
        required: ['to'],
      ),
      handler: (a) async {
        final to = (a.str('to') ?? 'epub').toLowerCase().trim();
        if (!kConvertTargets.contains(to)) {
          return OpResult.fail('只支持导出成 epub 或 txt，不支持「$to」。');
        }
        final path = a.str('file')?.trim();
        final title = a.str('title')?.trim();
        if ((path == null || path.isEmpty) &&
            (title == null || title.isEmpty)) {
          return OpResult.fail('要转换哪一本？给我书名（title）或文件路径（file）。');
        }

        try {
          final src = await _collect(
            filePath: (path?.isEmpty ?? true) ? null : path,
            title: (title?.isEmpty ?? true) ? null : title,
          );
          if (src == null) {
            return OpResult.fail(
              title == null
                  ? '找不到这个文件：$path'
                  : '书架上没有叫《$title》的书。可以先用书名搜一下，或告诉我准确书名。',
            );
          }
          if (src.chapters.isEmpty) {
            return OpResult.fail('《${src.title}》没有可导出的正文，转换会得到一个空文件。');
          }

          final dir = Directory('${await Native.filesDir()}/converted');
          if (to == 'epub') {
            final bytes = buildEpubBytes(
              title: src.title,
              author: src.author,
              intro: src.intro,
              chapters: src.chapters,
              cover: src.cover,
            );
            final r = await writeConverted(
              dir: dir,
              title: src.title,
              format: 'epub',
              text: '',
              epubBytes: bytes,
              chapters: src.chapters.length,
            );
            final shared = a.boolean('share') == true
                ? await Native.shareFile(
                    r.path,
                    mime: 'application/epub+zip',
                    subject: src.title,
                  )
                : false;
            return OpResult.ok(
              '已导出 EPUB：《${src.title}》，${r.chapters} 章，'
              '${_mb(r.bytes)}。'
              '${shared ? '已打开分享面板。' : '文件已存在应用目录里。'}'
              '路径：${r.path}',
              data: {
                'path': r.path,
                'bytes': r.bytes,
                'chapters': r.chapters,
                'format': 'epub',
                'shared': shared,
              },
            );
          }

          final text = buildTxtText(
            title: src.title,
            author: src.author,
            intro: src.intro,
            chapters: src.chapters,
          );
          final r = await writeConverted(
            dir: dir,
            title: src.title,
            format: 'txt',
            text: text,
            chapters: src.chapters.length,
          );
          final shared = a.boolean('share') == true
              ? await Native.shareFile(
                  r.path,
                  mime: 'text/plain',
                  subject: src.title,
                )
              : false;
          return OpResult.ok(
            '已导出 TXT：《${src.title}》，${r.chapters} 章，${_mb(r.bytes)}。'
            '${shared ? '已打开分享面板。' : ''}路径：${r.path}',
            data: {
              'path': r.path,
              'bytes': r.bytes,
              'chapters': r.chapters,
              'format': 'txt',
              'shared': shared,
            },
          );
        } catch (e) {
          return OpResult.fail('转换失败：$e');
        }
      },
    ),
  ];

  /// 收集要转换的内容。两条来源：本地文件 / 书架条目。
  static Future<_Src?> _collect({String? filePath, String? title}) async {
    if (filePath != null) {
      final f = File(filePath);
      if (!await f.exists()) return null;
      final name = filePath.split(Platform.pathSeparator).last;
      final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
      if (ext != 'txt' && ext != 'epub') {
        throw StateError('只能读 TXT 或 EPUB（这个文件是 ${ext.isEmpty ? '未知格式' : ext}）');
      }
      final parsed = await parseFile(PickedFile(filePath, name));
      return _Src(
        title: parsed.title,
        author: parsed.author,
        intro: parsed.intro,
        chapters: [
          for (var i = 0; i < parsed.chapterBodies.length; i++)
            ConvertChapter(
              i < parsed.chapterNames.length
                  ? parsed.chapterNames[i]
                  : '第 ${i + 1} 章',
              const LineSplitter().convert(parsed.chapterBodies[i]),
            ),
        ],
      );
    }

    final item = _findOnShelf(title!);
    if (item == null) return null;

    // 章节表可能还没加载（`chapters` 懒加载）；章节数在 `chapterCount` 里。
    final total = item.chapters.isNotEmpty
        ? item.chapters.length
        : item.chapterCount;
    if (total <= 0) {
      return _Src(
        title: item.book.name,
        author: item.book.author,
        intro: item.book.intro,
        chapters: const [],
      );
    }
    final chapters = <ConvertChapter>[];
    for (var i = 0; i < total; i++) {
      final name = item.chapters.isNotEmpty && i < item.chapters.length
          ? item.chapters[i].name
          : '第 ${i + 1} 章';
      List<String> lines;
      try {
        lines = await loadChapterLines(item, i);
      } catch (_) {
        // 单章取不到就跳过，不要整本失败 —— 用户要的是「大部分内容能带走」，
        // 而不是「有一章取不到就什么都没有」。
        continue;
      }
      if (lines.isEmpty) continue;
      chapters.add(ConvertChapter(name, lines));
    }
    return _Src(
      title: item.book.name,
      author: item.book.author,
      intro: item.book.intro,
      chapters: chapters,
      cover: await _coverOf(item.book),
    );
  }

  /// 书名模糊匹配：先精确，再「互相包含」，最后取最短的那本（避免匹配到
  /// 「书名很长但包含了关键词」的别册/合集）。
  static ShelfItem? _findOnShelf(String raw) {
    final q = raw.replaceAll(RegExp(r'[《》\s]'), '').toLowerCase();
    if (q.isEmpty) return null;
    ShelfItem? loose;
    for (final it in app.shelf) {
      final n = it.book.name.replaceAll(RegExp(r'[《》\s]'), '').toLowerCase();
      if (n == q) return it;
      if (n.contains(q) || q.contains(n)) {
        if (loose == null || n.length < loose.book.name.length) loose = it;
      }
    }
    return loose;
  }

  /// 取封面字节（本地缓存的 `cover.img`）。没有就返回 null —— EPUB 无封面
  /// 也能正常打开，不值得为它去联网。
  static Future<Uint8List?> _coverOf(Book book) async {
    final url = book.coverUrl;
    if (!url.startsWith('file://')) return null;
    try {
      final f = File(url.substring(7));
      if (!await f.exists()) return null;
      final b = await f.readAsBytes();
      return b.isEmpty ? null : b;
    } catch (_) {
      return null;
    }
  }

  static String _mb(int bytes) => bytes > 1 << 20
      ? '${(bytes / (1 << 20)).toStringAsFixed(1)} MB'
      : '${(bytes / 1024).toStringAsFixed(0)} KB';
}

class _Src {
  final String title;
  final String author;
  final String intro;
  final List<ConvertChapter> chapters;
  final Uint8List? cover;
  const _Src({
    required this.title,
    this.author = '',
    this.intro = '',
    required this.chapters,
    this.cover,
  });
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
