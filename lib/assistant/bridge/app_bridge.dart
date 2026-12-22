/// AI 助手 · 书架/书签/进度/设置桥
///
/// 薄包装旧 `AppState`：只做「调用 + 把结果翻成一句人话」。
/// **不 import 任何 UI**，不改 AppState 一行。所有能力都来自已有公开方法：
///   shelf / shelfItemForId / addToShelf / removeFromShelf / toggleBookmark /
///   bookmarksOf / removeBookmark / underlinesOf / touch / updateSettings /
///   setThemeMode / history / importLocalFile / ensureToc / find
library;

import 'dart:convert';
import 'dart:io';

import '../../core/error_log.dart';
import '../../core/native.dart';
import '../../core/source_line.dart' show stripSourceLines;
import '../../core/version.dart';
import '../../data/app_state.dart';
import '../../data/book_query.dart';
import '../../data/export_format.dart';
import '../../data/models.dart';
import '../../data/net.dart';
import '../../data/source_repo.dart' show SourceSyncResult;
import '../../data/source_sync.dart';
import '../../shelf/shelf_view.dart';
import '../../main.dart' show app, sources;
import '../tools/kind_bucket.dart';
import '../tools/shelf_filter_logic.dart';
import '../tools/tool.dart';
import 'shelf_match.dart';

final RegExp _kDropSplitRe = RegExp(r'[,，\s]+');
final RegExp _kDropRangeRe = RegExp(r'^(\d+)(?:\s*[-~]\s*(\d+))?$');
final RegExp _kMetaNameRe = RegExp(
  r'^(版权|版权信息|版权声明|免责声明|声明|关于本书|本书简介|内容简介|作品相关|'
  r'作者的话|上架感言|写在前面|前言|序言|出版信息|制作说明)',
);
final RegExp _kMetaBodyRe = RegExp(r'版权所有|侵权|ISBN|出版社|未经许可|不得转载|免责');
final RegExp _kChapterNumRe = RegExp(r'(\d+)');
final RegExp _kChapterIndexRe = RegExp(r'^\s*第?\s*\d+\s*[章回节话]?\s*$');

class AppBridge {
  AppBridge._();
  static final AppBridge instance = AppBridge._();

  // ---------------- 书架 ----------------

  /// 搜索本地书架（书名/作者/来源，同一套归一化规则）
  ///
  /// 【v1.28.x】每条结果都带 `bookId` / `author` / `source` —— `shelf_delete`
  /// 现在支持按 id 精确删，AI 必须先从这里拿到 id 才能在同名多本时定位。
  OpResult searchShelf(String keyword) {
    final q = keyword.trim();
    final hits = <Map<String, dynamic>>[];
    final query = BookSearch(q);
    for (final it in app.shelf) {
      final matches = query.matches(
        title: it.book.name,
        author: it.book.author,
        tags: it.book.tags,
      );
      if (!matches) continue;
      hits.add({
        'title': it.book.name,
        'author': it.book.author,
        'bookId': it.book.id,
        'source': it.book.sourceName,
        'cover': it.book.coverUrl,
        'chapter_index': it.chapterIndex,
        'chapter_count': it.totalChapters,
        'progress': it.progress,
        'is_comic': it.book.isComic,
      });
    }
    if (hits.isEmpty) {
      return OpResult.fail(
        q.isEmpty ? '书架是空的。' : '书架里没有找到包含「$q」的书。',
        data: {'items': const []},
      );
    }
    return OpResult.ok(
      q.isEmpty ? '书架共 ${hits.length} 本书。' : '「$q」在书架里找到 ${hits.length} 本。',
      data: {'items': hits},
    );
  }

  /// 【v1.26.67】按条件筛书架：还没封面 / 漫画 / 小说 / 已读完 / 在读 / 没翻过。
  ///
  /// 和 [searchShelf]（按关键词搜）分工不同：这个是「我哪些书还没封面」这类
  /// **状态筛选**，关键词搜不出来。返回的 items 与 searchShelf 同构，卡片条复用。
  OpResult filterShelf(String filter) {
    final label = shelfFilterLabel(filter);
    if (label == null) {
      return OpResult.fail(
        '不认识的筛选条件「$filter」。可用：无封面 / 漫画 / 小说 / 本地书 / 已读完 / 在读 / 没翻过。',
        data: {'items': const []},
      );
    }
    final items = [
      for (final it in app.shelf)
        if (shelfMatchesFilter(it, filter) == true) it,
    ];
    if (items.isEmpty) {
      return OpResult.fail('书架里没有「$label」的书。', data: {'items': const []});
    }
    return OpResult.ok(
      '「$label」的书共 ${items.length} 本：'
      '${items.take(20).map((e) => '《${e.book.name}》').join('、')}'
      '${items.length > 20 ? ' 等' : ''}。',
      data: {
        'items': [
          for (final it in items)
            {
              'title': it.book.name,
              'author': it.book.author,
              'bookId': it.book.id,
              'source': it.book.sourceName,
              'cover': it.book.coverUrl,
              'chapter_index': it.chapterIndex,
              'chapter_count': it.totalChapters,
              'is_comic': it.book.isComic,
            },
        ],
        'count': items.length,
      },
    );
  }

  /// 打开并读取书的信息（含目录数、进度）
  OpResult bookInfo(String title) {
    final it = _findByTitle(title);
    if (it == null) return OpResult.fail('书架里没有《$title》。');
    // 【v1.26.79】进度文案走互斥分桶，和 readingStats / shelf_filter 同口径：
    // 没翻过的书（chapterIndex=0）以前会显示「读到第 1 章（0%）」——明明一个字
    // 没读，却像已经在第 1 章。现在区分「还没翻过 / 读到第 N 章 / 已读完」。
    final bucket = shelfReadBucket(
      chapterCount: it.totalChapters,
      chapterIndex: it.chapterIndex,
    );
    final pct = (it.progress * 100).toStringAsFixed(0);
    final progressText = switch (bucket) {
      ShelfReadBucket.unread => '还没翻过',
      ShelfReadBucket.finished => '已读完（$pct%）',
      ShelfReadBucket.reading =>
        '读到第 ${(it.chapterIndex + 1).clamp(1, it.totalChapters)} 章（$pct%）',
    };
    return OpResult.ok(
      '《${it.book.name}》'
      '${it.book.author.isNotEmpty ? ' · ${it.book.author}' : ''}'
      '，共 ${it.totalChapters} 章，$progressText。',
      data: {
        'bookId': it.book.id,
        'title': it.book.name,
        'author': it.book.author,
        'cover': it.book.coverUrl,
        'chapter_index': it.chapterIndex,
        'chapter_count': it.totalChapters,
        'progress': it.progress,
        'readBucket': bucket.name,
        'source': it.book.sourceName,
        'isComic': it.book.isComic,
      },
    );
  }

  /// 从书架删除一本书。
  ///
  /// 【v1.28.x】以前只按书名走 `_findByTitle`，而它同名时取 `first` ——
  /// 书架里三本《斗破苍穹》就永远只删第一本，也不告诉 AI 还有两本。
  /// 现在改走 [pickShelfItem]：先认 `bookId`，再认「书名 + 作者」，然后才
  /// 按书名精确 / 包含。命中多本时**不猜**，回一条列出候选（含 id）的失败，
  /// AI 拿去追问用户、拿到 id 再调一次即可。
  Future<OpResult> deleteBook(
    String title, {
    String? bookId,
    String? author,
    String? source,
  }) async {
    final cands = [
      for (final it in app.shelf)
        ShelfCand(
          id: it.book.id,
          name: it.book.name,
          author: it.book.author,
          source: it.book.sourceName,
        ),
    ];
    final pick = pickShelfItem(
      cands,
      bookId: bookId,
      title: title,
      author: author,
      source: source,
    );

    switch (pick) {
      case ShelfPickNone(:final missingId):
        if (missingId != null) {
          return OpResult.fail(
            '书架里没有 id=$missingId 这本书。用 shelf_search 查一下准确 id。',
          );
        }
        return OpResult.fail('书架里没有《$title》。');
      case ShelfPickAmbiguous(:final candidates, :final total):
        final name = candidates.isEmpty ? title : candidates.first.name;
        final lines = [
          for (final c in candidates)
            '- id=${c.id}'
                '${c.author.trim().isNotEmpty ? ' · 作者 ${c.author}' : ''}'
                '${c.source.trim().isNotEmpty ? ' · 来源 ${c.source}' : ''}',
        ].join('\n');
        return OpResult.fail(
          '书架里有 $total 本《$name》，只给书名没法确定删哪本。'
          '请让用户确认后用它下面的 book_id 重新调用：\n$lines',
          data: {
            'ambiguous': true,
            'total': total,
            'candidates': [
              for (final c in candidates)
                {
                  'bookId': c.id,
                  'title': c.name,
                  'author': c.author,
                  'source': c.source,
                },
            ],
          },
        );
      case ShelfPickOne(:final id):
        final it = app.shelfItemForId(id);
        if (it == null) return OpResult.fail('书架里没有 id=$id 这本书。');
        await app.removeFromShelf(it.book);
        return OpResult.ok(
          '已从书架删除《${it.book.name}》'
          '${it.book.author.isNotEmpty ? '（${it.book.author}）' : ''}。',
        );
    }
  }

  /// 【v1.26.61】把一本本地书「多抓的后半截」删掉，只保留前 [keep] 章。
  ///
  /// 用户叫 AI「重新抓，只要第一卷」时，如果上一次抓多了（比如把第六卷也抓进来
  /// 了），光重抓不会删旧的 —— 新内容只会接在后面。这里给 AI 一个真正能「删」的
  /// 出口：把章数截断到 [keep]。
  Future<OpResult> trimBook(String title, int keep) async {
    final it = _findByTitle(title);
    if (it == null) return OpResult.fail('书架里没有《$title》。');
    if (!it.book.isLocal) {
      return OpResult.fail(
        '《${it.book.name}》是书源书，章节目录由源站决定，不能裁剪。'
        '要删只抓多了的，请针对 AI 抓来的本地书操作。',
      );
    }
    final total = it.totalChapters;
    if (keep <= 0 || keep >= total) {
      return OpResult.fail(
        '要保留的章数不合法：这本书现在共 $total 章，keep 应在 1~${total - 1} 之间。',
      );
    }
    final removed = await app.trimLocalBookChapters(it.book, keep);
    return OpResult.ok(
      '已把《${it.book.name}》截断到前 $keep 章，删掉 $removed 章'
      '（原 $total 章 → 现 $keep 章）。',
      data: {'kept': keep, 'removed': removed, 'before': total},
    );
  }

  /// 【v1.26.89】一键修书：删掉「不是正文」的章，剩下的重排成连续序号。
  ///
  /// 用户实测：`book_health` 判出「第 1 章是版权信息、第 2 章只有 15 字」，
  /// 修法却要用户手动串 `trim_book` + `scrape_book only` 三个工具 —— 而
  /// `trim_book` 只能从尾巴截，删不掉夹在中间的空壳章。
  ///
  /// 这里做**机械那部分**：版权/声明页、只有来源注的假章、抽出来是广告残渣
  /// 的空壳章，直接删掉并重排；**需要联网的那部分**（补真正缺的正文）留一句
  /// 明话，走 `scrape_book only`。
  ///
  /// [drop] 形如 `1,3-5`（1 基）；给了就只删这几章，不自动判断。
  Future<OpResult> repairBook(
    String title, {
    String drop = '',
    bool dryRun = false,
    bool dropMetadata = true,
    bool dropEmpty = true,
  }) async {
    final it = _findByTitle(title);
    if (it == null) return OpResult.fail('书架里没有《$title》。');
    if (!it.book.isLocal) {
      return OpResult.fail(
        '《${it.book.name}》是书源书：目录由源站决定，删了下次同步还会回来，'
        '修不了。这类书只能等源站自己修，或者用 `scrape_book` 从原站重抓一本。',
      );
    }
    final chs = it.chapters;
    if (chs.isEmpty) return OpResult.fail('《${it.book.name}》还没有目录。');
    final key = AppState.localKeyOf(it.book.bookUrl);
    final total = chs.length;

    // 用户点名要删的章
    final explicit = <int>{};
    if (drop.trim().isNotEmpty) {
      for (final part in drop.split(_kDropSplitRe)) {
        final t = part.trim();
        if (t.isEmpty) continue;
        final m = _kDropRangeRe.firstMatch(t);
        if (m == null) continue;
        final a = int.parse(m.group(1)!) - 1;
        final b = m.group(2) == null ? a : int.parse(m.group(2)!) - 1;
        for (var i = a; i <= b; i++) {
          if (i >= 0 && i < total) explicit.add(i);
        }
      }
    }

    // 自动判定：逐章读正文（8 秒预算，几百章的书也就一两百毫秒）
    final metaPages = <int>[];
    final empties = <int>[];
    final placeholders = <int>[];
    if (drop.trim().isEmpty) {
      final sw = Stopwatch()..start();
      for (var i = 0; i < total; i++) {
        if (sw.elapsedMilliseconds > 8000) break;
        final lines = await app.readLocalChapter(key, i);
        final text = lines.join('\n');
        if (text.trim().isEmpty || text.contains('本章没抓到')) {
          placeholders.add(i);
          continue;
        }
        if (dropMetadata && _looksLikeMetaPage(chs[i].name, text)) {
          metaPages.add(i);
          continue;
        }
        // 剥掉「本书抓取自…」那几行来源注后只剩几十字 → 空壳/广告残渣。
        if (dropEmpty && stripSourceLines(text).trim().length < 80)
          empties.add(i);
      }
    }

    final droppable = <int>{
      ...explicit,
      if (explicit.isEmpty) ...metaPages,
      if (explicit.isEmpty) ...empties,
    };
    if (droppable.isEmpty) {
      return OpResult.ok(
        '《${it.book.name}》没有可机械删掉的章'
        '${placeholders.isEmpty ? '' : '（但这 ${placeholders.length} 章是当初没抓到的占位，要用 scrape_book 的 only 补）'}。',
        data: {'book': it.book.name, 'dropped': 0},
      );
    }
    final list = droppable.toList()..sort();
    final names = [
      for (final i in list)
        '第 ${i + 1} 章「${chs[i].name}」${_dropReason(i, metaPages, empties, explicit)}',
    ];
    if (dryRun) {
      return OpResult.ok(
        '《${it.book.name}》可删 ${list.length} 章（dry_run，什么都没动）：\n'
        '${names.map((e) => '· $e').join('\n')}\n'
        '确认后加 dry_run=false 再调一次，我会删掉它们并把后面的章顺序前移。',
        data: {
          'book': it.book.name,
          'chapter_count': total,
          'droppable': list,
          'dry_run': true,
        },
      );
    }
    final removed = await app.dropLocalBookChapters(it.book, droppable);
    if (removed == 0) {
      return OpResult.fail('没能删（可能书被移出书架了，或文件读写失败）。');
    }
    return OpResult.ok(
      '已修《${it.book.name}》：删掉 $removed 章，现 $total 章 → '
      '${total - removed} 章，序号已重排（第 1 章就是现在的「${chs.first.name}」之后的第一条真实正文）。\n'
      '${names.map((e) => '· $e').join('\n')}'
      '${placeholders.isEmpty ? '' : '\n\n还有 ${placeholders.length} 章是「当初没抓到」的占位（第 ${placeholders.take(8).map((i) => i + 1).join('、')} 章…）：'
                '那是**真缺正文**，删了更糟。要补就用 `scrape_book` 带 `only` 重抓这几章。'}',
      data: {
        'book': it.book.name,
        'before': total,
        'after': total - removed,
        'dropped': list,
        'placeholders': placeholders,
      },
    );
  }

  /// 逐章体检：这本书的**每一章到底有没有正文**。
  ///
  /// 【为什么必须有这个工具】`scrape_book` 抓完之后，AI 需要回答一个问题：
  /// 「书架上这本书，真的是完整的吗？」以前没有工具能回答，于是它只能反复
  /// `shelf_search` / `shelf_book_info` 翻书架（用户原话：「我看他找到了书下载
  /// 完了又翻乱翻书架，又搜搜源什么的重复了好几次，无效时间」）。
  ///
  /// 这个工具一次给出所有答案：
  ///   · 总章数、有正文的章数、空章 / 占位章 / 正文过短的章（**章号列表**）；
  ///   · 每章字数分布（最短 / 最长 / 中位数），一眼看出有没有「只有几十字」的残章；
  ///   · 一句可直接执行的结论（要补哪几章 → 直接喂给 `scrape_book` 的 `only`）。
  ///
  /// 【为什么不是「只看章数」】章数对得上但每章 40 字，那是更坏的情况：
  /// 看起来完整、读起来是残书。所以这里读**正文**数（本地书读磁盘、书源书读缓存）。
  ///
  /// 时间预算 20 秒：一千章左右能全扫完；超时就扫到哪算哪，并在结果里说明
  /// 「只扫了前 N 章」，不假装全扫过。
  Future<OpResult> auditBookChapters(
    String title, {
    int shortChars = 200,
    int limit = 0,
  }) async {
    final it = _findByTitle(title);
    if (it == null) return OpResult.fail('书架里没有《$title》。');
    final chs = it.chapters;
    if (chs.isEmpty) {
      return OpResult.fail(
        '《${it.book.name}》在书架上，但**没有目录**（0 章）。'
        '这通常是入库只写了磁盘没写章节表 —— 用 `scrape_book` 重抓一次，'
        '或者告诉我，我用 `book_health` 再查一层。',
        data: {'book': it.book.name, 'chapters': 0},
      );
    }

    final isLocal = it.book.isLocal;
    final key = AppState.localKeyOf(it.book.bookUrl);
    // 【本地书但反解不出 key】正文只可能在这套 `local://<key>` 目录里。
    // 以前这里写的是 `isLocal && key.isNotEmpty` —— key 为空就落到 else
    // 分支去读书源缓存，拿到的必然是全空，于是体检报「每一章都没有正文」，
    // 而文件其实好端端在磁盘上。这种假诊断比不诊断更坏，直接说清楚。
    if (isLocal && key.isEmpty) {
      return OpResult.fail(
        '《${it.book.name}》标成本地书，但 bookUrl「${it.book.bookUrl}」'
        '不是 local://<key> 形式，找不到正文目录（不是正文丢了，是目录认不出）。\n'
        '建议：从系统里重新导入一次，或用 `fetch_txt_book` 重下一遍。',
        data: {'book': it.book.name, 'chapters': chs.length},
      );
    }
    final total = limit > 0
        ? (limit < chs.length ? limit : chs.length)
        : chs.length;

    final empty = <int>[]; // 一个字都没有
    final placeholder = <int>[]; // 「本章没抓到」这类占位
    final tooShort = <int>[]; // 有字但不足 shortChars
    final lens = <int>[];
    var scanned = 0;
    final sw = Stopwatch()..start();
    var timedOut = false;

    for (var i = 0; i < total; i++) {
      if (sw.elapsedMilliseconds > 20000) {
        timedOut = true;
        break;
      }
      String text;
      try {
        if (isLocal) {
          text = (await app.readLocalChapter(key, i)).join('\n');
        } else {
          // 书源书：读已缓存的正文（没缓存 = 没下载过，按空算）。
          final cached = await app.readCached(it, i);
          text = (cached ?? const <String>[]).join('\n').trim();
        }
      } catch (_) {
        text = '';
      }
      scanned++;
      final body = stripSourceLines(text).trim();
      if (body.isEmpty) {
        empty.add(i);
        lens.add(0);
        continue;
      }
      if (body.contains('本章没抓到')) {
        placeholder.add(i);
        lens.add(body.length);
        continue;
      }
      lens.add(body.length);
      if (body.length < shortChars) tooShort.add(i);
    }

    final ok = lens.where((n) => n >= shortChars).length;
    final bad = <int>{...empty, ...placeholder, ...tooShort}.toList()..sort();
    final sortedLens = [...lens]..sort();
    final median = sortedLens.isEmpty ? 0 : sortedLens[sortedLens.length ~/ 2];

    // 一段能直接念给用户看的话 + 一句 AI 下一步该干什么。
    final sb = StringBuffer()
      ..writeln('《${it.book.name}》· ${isLocal ? '本地书' : '书源书'}')
      ..writeln(
        '章节：共 ${chs.length} 章，本次扫了 $scanned 章${timedOut ? '（超时，只扫到这里）' : ''}',
      )
      ..writeln('有正文：$ok 章 · 不合格：${bad.length} 章')
      ..writeln(
        '字数：最短 ${sortedLens.isEmpty ? 0 : sortedLens.first} · '
        '中位 $median · 最长 ${sortedLens.isEmpty ? 0 : sortedLens.last}',
      );
    if (empty.isNotEmpty) {
      sb.writeln('完全没有正文（${empty.length} 章）：第 ${_rangeText(empty)} 章');
    }
    if (placeholder.isNotEmpty) {
      sb.writeln(
        '占位章「本章没抓到」（${placeholder.length} 章）：第 ${_rangeText(placeholder)} 章',
      );
    }
    if (tooShort.isNotEmpty) {
      sb.writeln(
        '正文过短（不足 $shortChars 字，${tooShort.length} 章）：第 ${_rangeText(tooShort)} 章',
      );
    }
    sb.writeln();
    if (bad.isEmpty) {
      sb.writeln('结论：**全部合格**，可以直接给用户看，不用补抓。');
    } else {
      sb.writeln('结论：有 ${bad.length} 章不合格。下一步（照着做，不要再翻书架）：');
      sb.writeln(
        '  `scrape_book`（toc_url 用上次那个站，only: "${_rangeText(bad)}"）只补这几章。',
      );
      sb.writeln(
        '  如果整本都短（中位数 < $shortChars），说明这个源只有前言/试读，'
        '换站重抓整本。',
      );
    }

    return OpResult.ok(
      sb.toString().trim(),
      data: {
        'book': it.book.name,
        'total': chs.length,
        'scanned': scanned,
        'timedOut': timedOut,
        'okChapters': ok,
        'badChapters': bad,
        'empty': empty,
        'placeholder': placeholder,
        'tooShort': tooShort,
        'min': sortedLens.isEmpty ? 0 : sortedLens.first,
        'median': median,
        'max': sortedLens.isEmpty ? 0 : sortedLens.last,
        'onlyHint': _rangeText(bad),
      },
    );
  }

  /// `[3,4,5,9,20]` → `3-5,9,20`（连续段压成区间，控制长度）。
  static String _rangeText(List<int> zeroBased) {
    if (zeroBased.isEmpty) return '';
    final ns = [for (final i in zeroBased) i + 1]..sort();
    final parts = <String>[];
    var start = ns.first;
    var prev = start;
    for (var k = 1; k < ns.length; k++) {
      final n = ns[k];
      if (n == prev + 1) {
        prev = n;
        continue;
      }
      parts.add(start == prev ? '$start' : '$start-$prev');
      start = n;
      prev = n;
    }
    parts.add(start == prev ? '$start' : '$start-$prev');
    // 太长就只报前 12 段，「等 N 章」收尾 —— 别把一整屏章号塞给用户。
    if (parts.length > 12) {
      return '${parts.take(12).join(',')} 等 ${zeroBased.length} 章';
    }
    return parts.join(',');
  }

  /// 这一章像不像「版权 / 声明 / 简介」这类元数据页（不是剧情）。
  static bool _looksLikeMetaPage(String name, String body) {
    final n = name.trim();
    final byName = _kMetaNameRe.hasMatch(n);
    final t = stripSourceLines(body);
    // 正文里出现「版权所有 / 侵权 / ISBN / 出版社」而且是短页 —— 剧情里
    // 写「他侵犯了版权」是长段落，不会整章只有这些。
    final byBody = t.length < 800 && _kMetaBodyRe.hasMatch(t);
    return byName || byBody;
  }

  static String _dropReason(
    int i,
    List<int> meta,
    List<int> empties,
    Set<int> explicit,
  ) {
    if (explicit.contains(i)) return '（你指定要删的）';
    if (meta.contains(i)) return '（版权/声明页，不是正文）';
    if (empties.contains(i)) return '（抽出来是空壳/导航，没有正文）';
    return '';
  }

  /// 【v1.26.67】导出整本书（TXT / EPUB / HTML），返回文件路径。
  /// 走和详情页「分享 / 导出」同一条 `exportBook`：只导出**已缓存**的正文，
  /// 没抓过的章会缺（这是既有语义，不在这里改）。导出后由模型/界面决定
  /// 怎么交给用户（`shareFile`）。
  Future<OpResult> exportBook(String title, {String format = 'txt'}) async {
    final it = _findByTitle(title);
    if (it == null) return OpResult.fail('书架里没有《$title》。');
    final fmt = ExportFormat.fromName(format);
    if (it.totalChapters == 0) {
      return OpResult.fail('《${it.book.name}》还没有目录，导不出整本。');
    }
    try {
      final f = await app.exportBook(it, wholeBook: true, format: fmt);
      final size = await f.length();
      return OpResult.ok(
        '已导出《${it.book.name}》为 ${fmt.label}'
        '（${(size / 1024).toStringAsFixed(0)} KB，只含已缓存的章节正文）：${f.path}',
        data: {
          'title': it.book.name,
          'format': fmt.name,
          'path': f.path,
          'bytes': size,
        },
      );
    } catch (e) {
      return OpResult.fail('导出失败：$e');
    }
  }

  /// 【v1.26.73】把运行时错误日志导出成一个 txt，方便用户把「崩溃现场」发出去。
  ///
  /// `app_diagnostics` 只能让 AI 自己读；用户要拿去反馈时，得有个能分享的
  /// 文件。这里复用 `export_book` 那套成品卡（分享 / 打开），数据形状保持一致。
  Future<OpResult> exportDiagnostics() async {
    try {
      final records = ErrorLog.instance.all();
      final dir = await Native.filesDir();
      final stamp = DateTime.now();
      String two(int v) => v.toString().padLeft(2, '0');
      final name =
          'runtime-errors-${stamp.year}${two(stamp.month)}${two(stamp.day)}'
          '-${two(stamp.hour)}${two(stamp.minute)}${two(stamp.second)}.txt';
      final f = File('$dir/$name');
      final buf = StringBuffer()
        ..writeln('耄耋阅读 · 运行时错误日志')
        ..writeln('版本：v$kAppVersion')
        ..writeln('导出时间：${stamp.toIso8601String()}')
        ..writeln('记录条数：${records.length}')
        ..writeln('书源：${sources.enabled.length}/${sources.all.length} 启用')
        ..writeln('书架：${app.shelf.length} 本')
        ..writeln('=' * 48);
      if (records.isEmpty) {
        buf.writeln('（没有错误记录）');
      } else {
        for (var i = 0; i < records.length; i++) {
          final r = records[i];
          buf
            ..writeln()
            ..writeln('[${i + 1}] ${r.at.toIso8601String()}  [${r.source}]')
            ..writeln(r.message);
          if (r.stack.isNotEmpty) {
            buf
              ..writeln('--- 栈 ---')
              ..writeln(r.stack);
          }
        }
      }
      await f.writeAsString(buf.toString());
      final size = await f.length();
      return OpResult.ok(
        '已导出 ${records.length} 条错误记录（${(size / 1024).toStringAsFixed(1)} KB）：${f.path}',
        data: {
          'title': '运行时错误日志',
          'format': 'txt',
          'path': f.path,
          'bytes': size,
        },
      );
    } catch (e) {
      return OpResult.fail('导出错误日志失败：$e');
    }
  }

  /// 书架排序。返回给模型/用户看的排序名。
  Future<OpResult> setSort(String sortKey) async {
    final idx = _sortIndex(sortKey);
    if (idx == null) {
      return OpResult.fail(
        '不认识的排序方式「$sortKey」。可用：最近阅读 / 书名 / 作者 / 阅读进度 / 按更新排序。',
      );
    }
    app.shelfSort = idx;
    await app.save();
    return OpResult.ok('书架已按「${ShelfSort.values[idx].label}」排序。');
  }

  /// 设置某本书的阅读进度（章节从 1 开始）
  Future<OpResult> setProgress(String title, int chapter1Based) async {
    final it = _findByTitle(title);
    if (it == null) return OpResult.fail('书架里没有《$title》。');
    final total = it.totalChapters;
    if (total <= 0) return OpResult.fail('《${it.book.name}》还没有目录，无法定位章节。');
    final idx = (chapter1Based - 1).clamp(0, total - 1);
    await app.touch(it.book, chapterIndex: idx);
    return OpResult.ok('《${it.book.name}》进度已设到第 ${idx + 1} 章（共 $total 章）。');
  }

  /// 阅读历史（最近搜索词）
  OpResult history() {
    if (app.history.isEmpty) return OpResult.ok('还没有阅读/搜索历史。');
    return OpResult.ok(
      '最近的搜索记录：${app.history.take(10).join('、')}',
      data: {'history': app.history.take(20).toList()},
    );
  }

  /// 标记本书已读 / 在读（跳到最后一章 / 第一章）
  Future<OpResult> markReadState(String title, {required bool finished}) async {
    final it = _findByTitle(title);
    if (it == null) return OpResult.fail('书架里没有《$title》。');
    final total = it.totalChapters;
    if (total <= 0) return OpResult.fail('《${it.book.name}》还没有目录。');
    final idx = finished ? total - 1 : 0;
    await app.touch(it.book, chapterIndex: idx);
    return OpResult.ok(
      finished
          ? '已把《${it.book.name}》标记为已读（第 $total 章）。'
          : '已把《${it.book.name}》标记为在读（从第 1 章开始）。',
    );
  }

  // ---------------- 导入 ----------------

  /// 让用户选一个本地文件导入（TXT/EPUB/CBZ/PDF 等）
  Future<OpResult> importByPicker() async {
    final pf = await Native.pickFile();
    if (pf == null) return OpResult.fail('已取消选择文件。');
    try {
      final r = await app.importLocalFile(pf);
      return OpResult.ok(r.message, data: {'title': r.book.name});
    } catch (e) {
      return OpResult.fail('导入失败：$e');
    }
  }

  // ---------------- 书签 / 批注 ----------------

  Future<OpResult> addBookmark({
    required String bookId,
    required String bookName,
    required String sourceName,
    required int chapterIndex,
    required String chapterName,
    int pageIndex = 0,
  }) async {
    final existed = app.hasBookmark(bookId, chapterIndex, pageIndex);
    await app.toggleBookmark(
      Bookmark(
        bookId: bookId,
        bookName: bookName,
        sourceName: sourceName,
        chapterIndex: chapterIndex,
        chapterName: chapterName,
        pageIndex: pageIndex,
        createdAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    return OpResult.ok(existed ? '这个位置原来就有书签，已更新。' : '已添加书签：$chapterName。');
  }

  Future<OpResult> removeBookmark(String bookmarkId) async {
    final all = app.bookmarks;
    final i = all.indexWhere((b) => b.id == bookmarkId);
    if (i < 0) return OpResult.fail('找不到这个书签（可能已删除）。');
    await app.removeBookmark(all[i]);
    return OpResult.ok('已删除书签。');
  }

  /// 新增一条批注（落在书签的 note 字段；没有则建一条带 note 的书签）
  Future<OpResult> addNote({
    required String bookId,
    required String bookName,
    required String sourceName,
    required int chapterIndex,
    required String chapterName,
    required String text,
    int pageIndex = 0,
  }) async {
    final note = text.trim();
    if (note.isEmpty) return OpResult.fail('批注内容不能为空。');
    final all = app.bookmarksOf(bookId);
    final existing = all.where(
      (b) => b.chapterIndex == chapterIndex && b.pageIndex == pageIndex,
    );
    if (existing.isNotEmpty) {
      await app.updateBookmarkNote(existing.first, note);
      return OpResult.ok('已更新批注：$chapterName。');
    }
    await app.toggleBookmark(
      Bookmark(
        bookId: bookId,
        bookName: bookName,
        sourceName: sourceName,
        chapterIndex: chapterIndex,
        chapterName: chapterName,
        pageIndex: pageIndex,
        note: note,
        createdAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    return OpResult.ok('已新增批注：$chapterName。');
  }

  OpResult listNotes(String bookIdOrTitle) {
    final bookId = resolveBookId(bookIdOrTitle) ?? bookIdOrTitle;
    final bms = app.bookmarksOf(bookId);
    if (bms.isEmpty) return OpResult.ok('这本书还没有书签/批注。');
    final items = [
      for (final b in bms)
        {
          'id': b.id,
          'chapter': b.chapterName,
          'chapter_index': b.chapterIndex,
          'page': b.pageIndex,
          'note': b.note,
        },
    ];
    final withNote = bms.where((b) => b.note.trim().isNotEmpty).length;
    return OpResult.ok(
      '本书共 ${bms.length} 条书签，其中 $withNote 条带批注。',
      data: {'items': items},
    );
  }

  Future<OpResult> deleteNote(String bookmarkId) => removeBookmark(bookmarkId);

  // ---------------- 设置 ----------------

  /// 当前排版设置（阅读器没打开时也能读，工具用它算 delta）
  ReaderSettings get readerSettings => app.settings;

  /// 改字号（绝对/相对）。**不依赖阅读器打开**：全局设置直接落盘，
  /// 阅读页下次 build 会用新值重排（阅读页本身监听 app.settings）。
  Future<OpResult> setFontSize({double? size, double? delta}) async {
    final cur = app.settings.fontSize;
    final target = (size ?? (cur + (delta ?? 0))).clamp(12.0, 44.0).toDouble();
    if ((target - cur).abs() < 0.01) {
      return OpResult.ok('字号已经是 ${_fmt(target)} 了。');
    }
    await app.updateSettings(fontSize: target);
    return OpResult.ok('字号已调到 ${_fmt(target)}。');
  }

  /// 改行距（绝对/相对）
  Future<OpResult> setLineHeight({double? value, double? delta}) async {
    final cur = app.settings.lineHeight;
    final target = (value ?? (cur + (delta ?? 0))).clamp(1.1, 3.0).toDouble();
    if ((target - cur).abs() < 0.005) {
      return OpResult.ok('行距已经是 ${target.toStringAsFixed(2)} 了。');
    }
    await app.updateSettings(lineHeight: target);
    return OpResult.ok('行距已调到 ${target.toStringAsFixed(2)}。');
  }

  /// 改翻页模式。0 滚动 / 1 左右滑动 / 2 覆盖 / 3 无动画 / 4 书本翻页
  Future<OpResult> setPageMode(String mode) async {
    final idx = pageModeIndexOf(mode);
    if (idx == null) {
      return OpResult.fail(
        '不认识的翻页模式「$mode」，可用：滚动 / 左右滑动 / 覆盖 / 无动画 / 书本翻页。',
      );
    }
    if (app.settings.pageMode == idx) {
      return OpResult.ok('当前已经是「${pageModeLabel(idx)}」了。');
    }
    await app.updateSettings(pageMode: idx);
    return OpResult.ok('翻页模式已切换为「${pageModeLabel(idx)}」。');
  }

  static int? pageModeIndexOf(String key) {
    final k = key.trim().toLowerCase();
    const named = {
      'scroll': 0,
      '滚动': 0,
      '上下滚动': 0,
      'vertical': 0,
      'slide': 1,
      '左右滑动': 1,
      '滑动': 1,
      'horizontal': 1,
      'cover': 2,
      '覆盖': 2,
      '左右覆盖': 2,
      'none': 3,
      '无动画': 3,
      '直接切换': 3,
      'instant': 3,
      // 4 = 书本翻页（原版 harism/android_page_curl 卷曲）。旧的「仿真卷曲 /
      // 仿真翻页」两档已删，词都指到这里 —— 助手侧的老叫法不至于报错。
      'book': 4,
      'bookcurl': 4,
      '书本翻页': 4,
      '书本': 4,
      '摊开': 4,
      'curl': 4,
      '仿真卷曲': 4,
      '卷曲': 4,
      'flip': 4,
      '仿真翻页': 4,
      '仿真': 4,
      '仿真书页': 4,
    };
    if (named.containsKey(k)) return named[k];
    final i = int.tryParse(k);
    if (i != null && i >= 0 && i <= 4) return i;
    return null;
  }

  static String pageModeLabel(int idx) => switch (idx) {
    0 => '上下滚动',
    1 => '左右滑动',
    2 => '左右覆盖',
    3 => '无动画',
    _ => '书本翻页',
  };

  Future<OpResult> setTheme(String mode) async {
    final m = switch (mode.trim()) {
      'light' || '浅色' || '白天' => 1,
      'dark' || '深色' || '夜间' => 2,
      'system' || '跟随系统' || '自动' => 0,
      _ => null,
    };
    if (m == null) return OpResult.fail('不认识的模式「$mode」，可用：浅色 / 深色 / 跟随系统。');
    await app.setThemeMode(m);
    return OpResult.ok(
      m == 0 ? '已切换为跟随系统外观。' : (m == 1 ? '已切换为浅色模式。' : '已切换为深色模式。'),
    );
  }

  /// 【v1.26.67】切换阅读纸张（正文底色），与 App 明暗是两回事。
  ///
  /// `app_set_theme` 管的是整个 App 的浅色/深色；这个只管**阅读页正文纸张**：
  /// 纸白 / 牛皮 / 夜间 / 纯黑。很多人白天地铁上看要纸白，晚上躺床上要纯黑，
  /// 和 App 外壳是不是深色无关。
  Future<OpResult> setPaperTheme(String mode) async {
    final m = paperThemeIndexOf(mode);
    if (m == null) {
      return OpResult.fail('不认识的纸张「$mode」，可用：纸白 / 牛皮 / 夜间 / 纯黑。');
    }
    if (app.settings.themeIndex == m) {
      return OpResult.ok('阅读纸张已经是「${paperThemeLabel(m)}」了。');
    }
    await app.updateSettings(themeIndex: m);
    return OpResult.ok('阅读纸张已切换为「${paperThemeLabel(m)}」。');
  }

  // ---------------- 书源管理 ----------------
  //
  // 【v1.26.6】AI 助手可以直接管书源：列清单、搜书源（含未启用的）、
  // 启用 / 关闭。全部落到 `SourceRepo`（main.dart 的全局 `sources`），
  // 与「设置 → 书源」页同一份数据、同一个 persist —— 这里改了开关，那边的
  // 列表立刻同步，反之亦然。

  /// 列出书源。[onlyEnabled] 为真只看已启用；[keyword] 按名称/地址/分组过滤
  /// （不区分大小写）。[limit] 限制返回条数（默认 50，防止几百个源刷屏）。
  OpResult listSources({
    String keyword = '',
    bool onlyEnabled = false,
    int limit = 50,
  }) {
    final q = keyword.trim().toLowerCase();
    final all = sources.all;
    final matched = <BookSource>[];
    for (final s in all) {
      if (onlyEnabled && !s.enabled) continue;
      if (q.isNotEmpty) {
        final hay = '${s.name} ${s.url} ${s.group}'.toLowerCase();
        if (!hay.contains(q)) continue;
      }
      matched.add(s);
    }
    if (matched.isEmpty) {
      return OpResult.fail(
        q.isEmpty
            ? '没有${onlyEnabled ? '已启用的' : ''}书源。'
            : '没有找到包含「$keyword」的书源（书名关键词找书源可能不对，试试站点名或分组）。',
        data: {'items': const [], 'total': all.length},
      );
    }
    final shown = matched.take(limit).toList();
    final enabledCount = all.where((s) => s.enabled).length;
    return OpResult.ok(
      '共 ${all.length} 个书源，已启用 $enabledCount 个'
      '${q.isEmpty ? '' : '，匹配「$keyword」的有 ${matched.length} 个'}'
      '${matched.length > shown.length ? '（先给你前 ${shown.length} 个）' : ''}。',
      data: {
        'total': all.length,
        'enabled': enabledCount,
        'matched': matched.length,
        'items': [for (final s in shown) _sourceJson(s)],
      },
    );
  }

  /// 启用 / 关闭一个书源。按名称**或**站点地址精确/模糊匹配。
  ///
  /// 需要登录才能用的源（[BookSource.needsLogin]）在被启用时给出提示，
  /// 让用户去书源页登录——AI 不在对话里直接拉起 WebView 登录，避免打断。
  Future<OpResult> setSourceEnabled(String nameOrUrl, bool enabled) async {
    final key = nameOrUrl.trim();
    if (key.isEmpty) return OpResult.fail('请告诉我要启用/关闭哪个书源。');
    final src = _findSource(key);
    if (src == null) {
      return OpResult.fail('没找到书源「$key」。可以让我先「列出书源」看看准确名字。');
    }
    if (!src.canSearch) {
      return OpResult.fail('《${src.name}》不是搜索型书源（没有搜索规则），开关它没有意义。');
    }
    if (src.enabled == enabled) {
      return OpResult.ok('《${src.name}》已经是${enabled ? '启用' : '关闭'}状态，无需重复操作。');
    }
    src.enabled = enabled;
    await sources.persist();
    final warn = enabled && src.needsLogin
        ? '（注意：这个源需要登录才能用，请到「设置 → 书源」里登录后再搜。）'
        : '';
    return OpResult.ok(
      '已${enabled ? '启用' : '关闭'}书源《${src.name}》。$warn',
      data: {'name': src.name, 'url': src.url, 'enabled': src.enabled},
    );
  }

  // ---------------- 书架：统计 / 找章节（v1.26.43） ----------------

  /// 书架统计：多少本、读完多少、各类型分布、最近在读。
  ///
  /// 只读本地数据，不联网。用户问「我读了多少 / 有几本没看完 / 最近在读什么」
  /// 用它回答，别去翻 shelf_search 一条条数。
  OpResult readingStats() {
    final items = app.shelf;
    if (items.isEmpty) {
      return OpResult.fail('书架还是空的，先找本书吧。');
    }
    var finished = 0;
    var started = 0;
    var unread = 0;
    var chapters = 0;
    var withToc = 0;
    final kindSamples = <String>[];
    for (final it in items) {
      final n = it.chapterCount;
      chapters += n;
      if (n > 0) withToc++;
      // 【v1.26.78 修复】原来是三个各自独立的 if，一本书能被同时计入多个桶：
      //   · 单章书（n==1, chapterIndex==0）：chapterIndex>=n-1 即 0>=0 成立，
      //     于是「读完」和「没翻过」同时 +1 —— 四宫格相加比书架总数多；
      //   · 「在读」用了 `started`（chapterIndex>0 就 +1，含已读完的），
      //     于是读完的书又被算进「在读」。
      // 现在走 [shelfReadBucket] 做互斥分桶，判据与 shelf_filter 完全一致，
      // 保证三个桶相加恒等于总数。
      switch (shelfReadBucket(chapterCount: n, chapterIndex: it.chapterIndex)) {
        case ShelfReadBucket.finished:
          finished++;
        case ShelfReadBucket.unread:
          unread++;
        case ShelfReadBucket.reading:
          started++; // 翻过但没到最后 = 在读
      }
      // 【v1.26.89】kind 里常被源站塞进「书名 · 作者 · 简介」，直接按原值
      // 统计会得到二十多个假分类（实测：「穿越漫画 · 赵玖 · 穿越南宋 · 岳飞」）。
      // 这里先收成一个短标签，再把长尾并成「其他」。
      kindSamples.add(
        normalizeKind(
          it.book.kind,
          title: it.book.name,
          author: it.book.author,
        ),
      );
    }
    final byKind = bucketKinds(kindSamples);
    final recent = [...items]
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    final top = recent.take(5).toList();

    // reading 与 started 现在语义相同（都是「翻过但没读完」），为了兼容旧卡片字段
    // 两个键都给。任何一本书只会落进 finished / reading / unread 其中一个桶。
    final reading = started;

    return OpResult.ok(
      '书架共 ${items.length} 本（$withToc 本有目录、合计 $chapters 章）：'
      '读完 $finished 本，在读 $reading 本，还没翻过 $unread 本。'
      '最近在读：${top.map((e) => '《${e.book.name}》').join('、')}。',
      data: {
        'total': items.length,
        'finished': finished,
        'started': started,
        'reading': reading,
        'unread': unread,
        'chapters': chapters,
        'byKind': byKind,
        'recent': [
          for (final e in top)
            {
              'title': e.book.name,
              'author': e.book.author,
              'chapter': e.chapterIndex + 1,
              'chapters': e.chapterCount,
              'updatedAt': e.updatedAt,
            },
        ],
      },
    );
  }

  /// 在某本书的目录里找章节：支持「第 512 章」「512」这种序号，也支持章名关键词。
  ///
  /// 只读磁盘上已有的目录（`ensureToc` 不联网）。目录还没落盘时如实说
  /// 「目录没缓存」，让用户先点开一次书，而不是假装找不到章节。
  Future<OpResult> findChapter(
    String titleOrId,
    String query, {
    int limit = 10,
  }) async {
    final key = titleOrId.trim();
    final q = query.trim();
    if (key.isEmpty || q.isEmpty) return OpResult.fail('要「哪本书」和「找哪一章」。');

    final hit = _findShelfItem(key);
    if (hit == null) {
      return OpResult.fail('书架里没有《$key》。用 shelf_search 找一下准确书名。');
    }
    var item = hit;
    if (item.chapters.isEmpty) {
      item = await app.ensureToc(item);
    }
    if (item.chapters.isEmpty) {
      return OpResult.fail(
        '《${item.book.name}》的目录还没缓存到本地（${item.chapterCount} 章），'
        '先在 App 里点开这本书一次，让目录落盘再问我。',
      );
    }

    // 序号优先：目录里的章节名五花八门，但「第 N 章」的 N 一定对得上顺序。
    final numMatch = _kChapterNumRe.firstMatch(q);
    final asIndex = _kChapterIndexRe.hasMatch(q);
    final found = <int>[];
    if (asIndex && numMatch != null) {
      final n = int.parse(numMatch.group(1)!);
      if (n >= 1 && n <= item.chapters.length) found.add(n - 1);
    } else {
      final low = q.toLowerCase();
      for (var i = 0; i < item.chapters.length; i++) {
        if (item.chapters[i].name.toLowerCase().contains(low)) {
          found.add(i);
          if (found.length >= limit) break;
        }
      }
    }
    if (found.isEmpty) {
      return OpResult.fail(
        '《${item.book.name}》的 ${item.chapters.length} 章里没有「$q」。'
        '试个更短的关键词，或者直接给章号。',
      );
    }
    final items = [
      for (final i in found.take(limit))
        {
          'index': i + 1,
          'name': item.chapters[i].name,
          'url': item.chapters[i].url,
        },
    ];
    return OpResult.ok(
      '《${item.book.name}》里找到 ${found.length} 章：'
      '${items.map((e) => '第 ${e['index']} 章 ${e['name']}').take(3).join('；')}'
      '${found.length > 3 ? '…' : ''}',
      data: {
        'title': item.book.name,
        'total': item.chapters.length,
        'items': items,
      },
    );
  }

  ShelfItem? _findShelfItem(String key) {
    final k = key.trim().toLowerCase();
    final byId = app.shelfItemForId(key.trim());
    if (byId != null) return byId;
    for (final it in app.shelf) {
      if (it.book.name.toLowerCase() == k) return it;
    }
    for (final it in app.shelf) {
      if (it.book.name.toLowerCase().contains(k)) return it;
    }
    return null;
  }

  // ---------------- 书源：导入 / 订阅 / 试跑 ----------------
  //
  // 【v1.26.42】把「书源从哪来」这件事也交给 AI：以前它只能 list / toggle
  // 我预置的那几百个源，站点改版、书在别的站、用户想加自己的源，都得等人
  // 去设置页手点。带上这四个方法以后，链路是完整的：
  //   网页探测（工具侧）→ 写规则 → source_add 落库 → source_test 试跑 →
  //   search_novels 广撒网 → fetch_novel 整本落盘。

  /// 导入书源。`text` 既可以是 Legado 书源 JSON（单条 / 数组 /
  /// `{sources:[...]}` 包装），也可以是一个 http(s) 地址（先去下载）。
  ///
  /// [enable] 为真时把这次**新落地**的源直接打开。默认为真：用户让 AI
  /// 「把这个源加上」的语义通常就是「加上并能用」；一次导入几百条的大包
  /// 由订阅那条路走（`addSubscription`），那边默认不开。
  Future<OpResult> importSources(String text, {bool enable = true}) async {
    var body = text.trim();
    if (body.isEmpty) return OpResult.fail('没有拿到书源内容。');

    // 地址还是 JSON：看开头就够了。`{` / `[` 才是 JSON 的特征。
    final looksUrl =
        (body.startsWith('http://') || body.startsWith('https://')) &&
        !body.startsWith('{') &&
        !body.startsWith('[');
    if (looksUrl) {
      final uri = Uri.tryParse(body);
      if (uri == null || !uri.hasAuthority) {
        return OpResult.fail('地址格式不对：$body');
      }
      try {
        final res = await Net.get(
          body,
          timeout: const Duration(seconds: 45),
          headers: const {'Accept': 'application/json, text/plain, */*'},
        );
        if (res.status >= 400) {
          return OpResult.fail('下载书源失败：HTTP ${res.status}（$body）');
        }
        body = res.body;
      } catch (e) {
        return OpResult.fail('下载书源失败：$e');
      }
    }

    final wanted = _sourceUrlsIn(body);
    final before = {for (final s in sources.all) s.url};
    int added;
    try {
      added = await sources.importFromJson(body);
    } on FormatException catch (e) {
      return OpResult.fail('书源格式不对：${e.message}');
    } catch (e) {
      return OpResult.fail('书源格式不对：$e');
    }
    if (added == 0) {
      return OpResult.fail('没有导入任何书源：可能是这些地址已经在库里了，或者被判成死源/空源。');
    }

    final fresh = [
      for (final s in sources.all)
        if (wanted.contains(s.url) || !before.contains(s.url)) s,
    ];
    var turnedOn = 0;
    if (enable) {
      for (final s in fresh) {
        if (!s.canSearch) continue;
        if (!s.enabled) {
          s.enabled = true;
          turnedOn++;
        }
      }
      if (turnedOn > 0) await sources.persist();
    }

    final names = [for (final s in fresh.take(5)) s.name];
    return OpResult.ok(
      '已导入 $added 个书源'
      '${names.isEmpty ? '' : '（${names.join('、')}${fresh.length > 5 ? ' 等' : ''}）'}'
      '${enable ? (turnedOn > 0 ? '，其中 $turnedOn 个已启用' : '') : '，都还关着（需要时再启用）'}。'
      '库里现在共 ${sources.all.length} 个源。',
      data: {
        'added': added,
        'enabled': turnedOn,
        'total': sources.all.length,
        'names': [for (final s in fresh.take(20)) s.name],
      },
    );
  }

  /// 列出订阅清单（含默认关闭的大包）。
  OpResult listSubscriptions() {
    final subs = sources.subscriptions;
    if (subs.isEmpty) {
      return OpResult.fail('还没有任何书源订阅。', data: {'items': const []});
    }
    return OpResult.ok(
      '共 ${subs.length} 份订阅，已启用 ${subs.where((s) => s.enabled).length} 份。',
      data: {
        'items': [
          for (final s in subs)
            {'name': s.name, 'url': s.url, 'enabled': s.enabled},
        ],
      },
    );
  }

  /// 加一条订阅并（默认）立刻拉一次。
  ///
  /// [enable] 只影响「这份订阅同步进来的源要不要直接打开」，默认 false。
  /// 大包（上千条）全开会把后续每一次搜索都拖成龟速；想让 AI 广撒网时
  /// 有更省事的办法：`search_novels` 的 `include_disabled`。
  Future<OpResult> addSubscription({
    required String url,
    String name = '',
    bool enable = false,
  }) async {
    final u = url.trim();
    final uri = Uri.tryParse(u);
    if (uri == null ||
        !uri.hasAuthority ||
        !uri.isScheme('http') && !uri.isScheme('https')) {
      return OpResult.fail('订阅地址必须是 http(s) 链接：$u');
    }
    final isNew = await sources.addSubscription(
      SourceSubscription(
        name: name.trim().isEmpty ? _hostOf(u) : name.trim(),
        url: u,
      ),
    );
    SourceSyncResult r;
    try {
      r = await sources.syncSources(onlyUrl: u);
    } catch (e) {
      return OpResult.fail('订阅已${isNew ? '保存' : '更新'}，但同步失败：$e。过一会儿可以再让我同步一次。');
    }
    if (r.fetched == 0 && r.failed.isNotEmpty) {
      return OpResult.fail('这份订阅拉不下来：${r.failed.first}。地址对不对？');
    }
    var turnedOn = 0;
    if (enable) {
      final fresh = {for (final s in r.plan.added) s.url};
      for (final s in sources.all) {
        if (!fresh.contains(s.url) || !s.canSearch || s.enabled) continue;
        s.enabled = true;
        turnedOn++;
      }
      if (turnedOn > 0) await sources.persist();
    }
    return OpResult.ok(
      '订阅「${name.trim().isEmpty ? _hostOf(u) : name.trim()}」已${isNew ? '加入' : '更新'}，'
      '上游 ${r.summary}'
      '${turnedOn > 0 ? '，新源里 $turnedOn 个已启用' : ''}。'
      '现在可以用 search_novels 搜书了（想看这些源能不能命中，传 include_disabled=true 连没启用的也一起搜）。',
      data: {
        'added': r.plan.added.length,
        'updated': r.plan.updated.length,
        'retired': r.plan.retired.length,
        'enabled': turnedOn,
        'url': u,
      },
    );
  }

  /// 内置推荐订阅清单（哪些是随 App 发的、哪些默认可开）。
  OpResult recommendSubscriptions() {
    final items = [
      for (final s in kDefaultSubscriptions)
        {'name': s.name, 'url': s.url, 'enabled': s.enabled, 'kind': s.kind},
    ];
    if (items.isEmpty) return OpResult.fail('这一版没有内置推荐订阅。');
    return OpResult.ok(
      'App 内置 ${items.length} 份推荐订阅：'
      '${items.map((e) => e['name']).join('、')}。'
      '它们已经在订阅清单里，`enabled=false` 的是大包（条目多、同步慢），'
      '需要时用 source_subscribe 的 sync + 打开开关即可。',
      data: {'items': items},
    );
  }

  /// 重新拉订阅。`url` 为空时拉全部**已启用**的订阅。
  Future<OpResult> syncSubscriptions(String url) async {
    final u = url.trim();
    try {
      final r = await sources.syncSources(onlyUrl: u.isEmpty ? null : u);
      if (r.fetched == 0 && r.failed.isEmpty) {
        return OpResult.fail(
          '没有可同步的订阅'
          '${u.isEmpty ? '（订阅都是关闭状态时不会自动拉）' : '：这份订阅可能是关着的'}。'
          '可以先用 action=list 看一下。',
        );
      }
      return OpResult.ok(
        '同步完成：${r.summary}${r.failed.isEmpty ? '' : '；失败 ${r.failed.length} 份（${r.failed.first}）'}。',
        data: {
          'fetched': r.fetched,
          'added': r.plan.added.length,
          'updated': r.plan.updated.length,
          'retired': r.plan.retired.length,
          'failed': r.failed,
        },
      );
    } catch (e) {
      return OpResult.fail('同步失败：${_tidyErr(e)}');
    }
  }

  /// 删一条订阅（不动已导入的源）。
  Future<OpResult> removeSubscription(String url) async {
    final ok = await sources.removeSubscription(url.trim());
    if (!ok) return OpResult.fail('订阅清单里没有这个地址。');
    return OpResult.ok('已从订阅清单移除（已经导入的书源都还在，不影响读书）。');
  }

  /// 拿一条**已经导入**的源试跑一次搜索，用来验证规则写没写对。
  ///
  /// 这是「AI 自己造源」的验收环节：规则写完不试，落库就是一堆搜不出东西
  /// 的死源。试跑**不改开关**，也不管这个源当前是开是关。
  Future<OpResult> testSource(String nameOrUrl, String keyword) async {
    final key = nameOrUrl.trim();
    final kw = keyword.trim();
    if (key.isEmpty || kw.isEmpty) return OpResult.fail('需要「哪个源」和「搜什么」。');
    final src = _findSource(key);
    if (src == null) {
      return OpResult.fail('没找到书源「$key」。先用 source_list 看一下准确名字。');
    }
    if (!src.canSearch) {
      return OpResult.fail('《${src.name}》没有搜索规则（searchUrl 为空），搜不了。');
    }
    try {
      final books = await sources.searchOne(src, kw);
      if (books.isEmpty) {
        return OpResult.fail(
          '《${src.name}》规则能跑通，但「$kw」搜到 0 条 —— 多半是搜索地址或 '
          'bookList 选择器不对（也可能是这本书这个站真没有）。',
          data: {
            'source': src.name,
            'url': src.url,
            'keyword': kw,
            'count': 0,
            'books': const [],
          },
        );
      }
      final items = [
        for (final b in books.take(8))
          {
            'name': b.name,
            'author': b.author,
            'bookUrl': b.bookUrl,
            'lastChapter': b.lastChapter,
          },
      ];
      return OpResult.ok(
        '《${src.name}》搜「$kw」命中 ${books.length} 条：'
        '${books.take(3).map((b) => b.name).join('、')}${books.length > 3 ? '…' : ''}。'
        '规则可用。',
        data: {
          'source': src.name,
          'url': src.url,
          'keyword': kw,
          'count': books.length,
          'books': items,
        },
      );
    } catch (e) {
      return OpResult.fail('《${src.name}》规则跑不通：${_tidyErr(e)}');
    }
  }

  /// 【v1.26.68】书源健康度报告：按健康分从差到好列出「有战绩」的源。
  ///
  /// 用户问「哪些源老失败 / 最近哪个源不灵了」时用。只读统计，
  /// 不触发任何网络请求；从没搜过的源不列（见 [SourceRepo.healthSnapshot]）。
  OpResult sourceHealth({int limit = 20}) {
    final rows = sources.healthSnapshot(limit: limit.clamp(1, 200));
    if (rows.isEmpty) {
      return OpResult.ok('还没有书源的搜索战绩（多搜几次书才会有数据）。', data: {'items': const []});
    }
    // 最差的几个（分数最低）已经在前面
    final worst = rows.where((r) => (r['score'] as int) < 0).toList();
    // 【v1.26.89】「只报不改、还误导」：-64 分的死源从来没有成功过，
    // 却挂着「已启用」，用户看不出它其实一次都没成过。现在两种情况分开说：
    // dead = 0 胜 N 败、已熔断（建议关）；slow = 有成功过但慢。
    final dead = rows.where((r) => r['dead'] == true).toList();
    final slow = rows
        .where((r) => r['score'] < 0 && r['dead'] != true)
        .toList();
    final lines = rows
        .take(10)
        .map((r) {
          final avg = r['avg_ms'] as int;
          final avgTxt = avg > 0 ? ' · 均 ${avg}ms' : ' · 一次都没成过';
          final flag = (r['enabled'] as bool) ? '' : '（已关闭）';
          final tag = r['dead'] == true ? ' 💀 已熔断' : '';
          return '《${r['name']}》$flag 成${r['ok']}/败${r['fail']}$avgTxt 分${r['score']}$tag';
        })
        .join('\n');
    final deadNote = dead.isEmpty
        ? ''
        : '\n\n💀 其中 ${dead.length} 个是**死源**（一次都没成功过、失败 20 次以上），'
              '已经被自动熔断 6 小时不参与搜索。要彻底省时间就用 source_toggle '
              '把它们关掉：${dead.take(8).map((r) => '《${r['name']}》').join('、')}'
              '${dead.length > 8 ? ' 等' : ''}。任一次 source_test 成功会自动解除熔断。';
    return OpResult.ok(
      '共 ${rows.length} 个源有搜索战绩：${dead.length} 个死源（0 胜，建议关）、'
      '${slow.length} 个负分但还在挣扎（慢或有失败）。最差的几个：\n$lines$deadNote\n\n'
      '分数越低越差。死源不用留着占预算；慢源留着也可能哪次就通了，自己判断。',
      data: {
        'items': rows,
        'worst': worst.length,
        'dead': dead.length,
        'dead_sources': [for (final r in dead) r['name']],
      },
    );
  }

  static String _hostOf(String url) {
    try {
      final h = Uri.parse(url).host;
      return h.isEmpty ? url : h;
    } catch (_) {
      return url;
    }
  }

  static String _tidyErr(Object e) {
    final s = e.toString().replaceFirst('Exception: ', '');
    return s.length > 160 ? '${s.substring(0, 160)}…' : s;
  }

  /// 从一份书源 JSON 里抽出所有 `bookSourceUrl`（用来判断「哪些是这次新的」）。
  ///
  /// 解析失败返回空集 —— 调用方本来也会在 `importFromJson` 那里拿到
  /// `FormatException`，这里不必重复报错。
  static Set<String> _sourceUrlsIn(String body) {
    final out = <String>{};
    try {
      final dynamic data = jsonDecode(body);
      final List items;
      if (data is List) {
        items = data;
      } else if (data is Map && data['sources'] is List) {
        items = data['sources'] as List;
      } else if (data is Map && data['data'] is List) {
        items = data['data'] as List;
      } else if (data is Map) {
        items = [data];
      } else {
        items = const [];
      }
      for (final e in items) {
        if (e is! Map) continue;
        final v = e['bookSourceUrl'];
        if (v is String && v.trim().isNotEmpty) out.add(v.trim());
      }
    } catch (_) {}
    return out;
  }

  BookSource? _findSource(String key) {
    final k = key.trim().toLowerCase();
    // 1) 地址完全一致
    for (final s in sources.all) {
      if (s.url.toLowerCase() == k) return s;
    }
    // 2) 名称完全一致
    for (final s in sources.all) {
      if (s.name.toLowerCase() == k) return s;
    }
    // 3) 名称包含
    for (final s in sources.all) {
      if (s.name.toLowerCase().contains(k)) return s;
    }
    // 4) 地址包含
    for (final s in sources.all) {
      if (s.url.toLowerCase().contains(k)) return s;
    }
    return null;
  }

  /// 给 AI 看的书源摘要。
  /// `type` 必须是三种之一 —— 以前是 `comic ? '漫画' : '小说'`，
  /// 加了音频类之后那样写会把音频源谎报成小说，AI 就会拿它去搜正文。
  Map<String, dynamic> _sourceJson(BookSource s) => {
    'name': s.name,
    'url': s.url,
    'group': s.group,
    'type': switch (s.type) {
      MediaKind.comic => '漫画',
      MediaKind.audio => '音频',
      MediaKind.novel => '小说',
    },
    'enabled': s.enabled,
    'can_search': s.canSearch,
    'needs_login': s.needsLogin,
  };

  // ---------------- 工具 ----------------

  /// 书名 → bookId；找不到返回 null。也接受已经是 id 的字符串。
  String? resolveBookId(String titleOrId) {
    final t = titleOrId.trim();
    if (t.isEmpty) return null;
    if (app.shelfItemForId(t) != null) return t;
    final it = _findByTitle(t);
    return it?.book.id;
  }

  ShelfItem? findByTitle(String title) => _findByTitle(title);

  ShelfItem? _findByTitle(String title) {
    final t = title.trim();
    if (t.isEmpty) return null;
    final exact = app.shelf.where((e) => e.book.name == t);
    if (exact.isNotEmpty) return exact.first;
    final fuzzy = app.shelf.where((e) => e.book.name.contains(t));
    if (fuzzy.isNotEmpty) return fuzzy.first;
    return null;
  }

  int? _sortIndex(String key) {
    final k = key.trim();
    for (var i = 0; i < ShelfSort.values.length; i++) {
      final s = ShelfSort.values[i];
      if (s.name == k || s.label == k) return i;
    }
    // 常见口语
    return switch (k) {
      '最近' || '最近阅读' => 0,
      '书名' || '按书名' => 1,
      '作者' || '按作者' => 2,
      '进度' || '阅读进度' => 3,
      '更新' || '按更新' || '更新时间' => 4,
      _ => null,
    };
  }

  static String _fmt(double v) =>
      v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(1);
}
