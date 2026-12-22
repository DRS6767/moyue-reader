/// 让 AI「读到书里的正文」——**只读**。
///
/// 【用户口径 · v1.26.18】
/// 「AI 可以看到用户下载的书的内容，但是不能修改。」
///
/// 以前模型只能看到「正在读第几章、多厚」这类元信息，用户问「这段什么意思 /
/// 帮我总结这一章 / 这个人物前面出现过吗」它只能干瞪眼。这里给一条唯一的读取
/// 通道：按书名 + 章节号（或章节名片段）取正文。
///
/// **没有对应的写入工具**，也不打算加：书是用户的文件，AI 只负责读和答，
/// 改内容属于「替他改稿」，那是另一个产品决定（写作工作台里才做）。
library;

import '../../core/source_line.dart' show stripSourceLines;
import '../../data/app_state.dart' show AppState;
import '../../data/chapter_source.dart';
import '../../data/models.dart' show ShelfItem;
import '../../main.dart' show app;
import '../bridge/app_bridge.dart';
import '../bridge/reader_bridge.dart';
import '../search/toc_reader.dart' show tocOrdinals, looksLikeFirstChapter;
import 'scrape_tools.dart' show chapterBodyTooThin;
import 'tool.dart';

class BookReadTools {
  static List<Tool> all() => [
    FnTool(
      name: 'read_book_text',
      description:
          '读取书架上某本书**某一章的正文**（只读，不能改书的内容）。\n'
          '【什么时候用】用户问「这一章讲了什么」「这段话什么意思」「帮我总结这一章」'
          '「某个人物前面出现过吗」这类需要看正文的问题时，先读再答，不要凭书名猜。\n'
          '【怎么定位】`title` 给书名（可模糊，省略 = 正在读的这本）；'
          '`chapter` 给章节序号（从 1 开始）或章节名里的几个字，省略 = 当前章。\n'
          '【注意】正文很长，默认只取前 12000 字，够概括了；要接着看后面就把 '
          '`offset` 传上一次返回的末尾位置。',
      schema: objectSchema({
        'title': {'type': 'string', 'description': '书名（可模糊；省略=正在读的这本）'},
        'chapter': {
          'type': 'string',
          'description': '章节序号（从 1 开始）或章节名片段；省略=当前章',
        },
        'offset': {
          'type': 'integer',
          'description': '从正文第几个字开始取，默认 0。用于长章节分段读',
        },
        'max_chars': {
          'type': 'integer',
          'description': '最多取多少字，默认 12000，上限 30000',
        },
      }, required: const []),
      handler: (a) async {
        final wanted = a.str('title');
        final chapterHint = a.str('chapter');
        final offset = (a.integer('offset') ?? 0).clamp(0, 1 << 30);
        final maxChars = (a.integer('max_chars') ?? 12000).clamp(500, 30000);

        // 1) 找书：先按书名模糊匹配书架
        final found = _resolveBook(wanted);
        if (found.error != null) return OpResult.fail(found.error!);
        final item = found.item!;
        if (item.chapters.isEmpty) {
          return OpResult.fail('《${item.book.name}》还没有目录，读不了正文。');
        }

        // 2) 定位章节
        var index = item.chapterIndex.clamp(0, item.chapters.length - 1);
        if (chapterHint != null) {
          final asInt = int.tryParse(chapterHint);
          if (asInt != null) {
            index = (asInt - 1).clamp(0, item.chapters.length - 1);
          } else {
            final k = _norm(chapterHint);
            final found = item.chapters.indexWhere(
              (c) => _norm(c.name).contains(k),
            );
            if (found < 0) {
              return OpResult.fail(
                '《${item.book.name}》里没有标题含「$chapterHint」的章节。'
                '目录里大约是第 ${index + 1} 章「${item.chapters[index].name}」，'
                '可以先按序号读。',
              );
            }
            index = found;
          }
        }

        // 3) 取正文：本地书读文件，远端书先看缓存再联网（与阅读器同一条链路）
        //
        // 【判据必须是 isLocal，而不是 sourceByUrl 能不能查到源】
        // `read_book_text` 报「书源已被删除」的根因就在这里：以前只按
        // sourceUrl 判断本地/远端，`fetch_txt_book` 入库的书 sourceUrl='web'，
        // 被当成远端书 → `sources.sourceByUrl('web')` 查不到 → 直接判死刑。
        // 正文其实在 `local://<key>/<i>.txt`。这里按「正文在哪」分流后，
        // 本地书只走本地文件，绝不触碰任何远端书源 / 缓存。
        final bookIsLocal = item.book.isLocal;
        final localKey = bookIsLocal
            ? AppState.localKeyOf(item.book.bookUrl)
            : '';
        if (bookIsLocal && localKey.isEmpty) {
          return OpResult.fail(
            '《${item.book.name}》是本地书，但 bookUrl「${item.book.bookUrl}」'
            '不是 local://<key> 形式，找不到正文目录（不是正文丢了，是目录认不出）。\n'
            '建议：从系统里重新导入一次；若这是 fetch_txt_book 下载的书，'
            '重新下载一遍即可。',
          );
        }
        List<String> lines = const [];
        try {
          // 本地、文库、普通书源统一走正文共享入口：与阅读页 / 预取 / 听书 /
          // 下载共享同一笔在途请求和同一次写盘，不再各拉各的正文。
          lines = await loadChapterLines(item, index);
        } catch (e) {
          final msg = e
              .toString()
              .replaceFirst('Exception: ', '')
              .replaceFirst('Bad state: ', '');
          if (msg == '书源已被删除') {
            return OpResult.fail('《${item.book.name}》的书源已被删除，读不了正文。');
          }
          return OpResult.fail('读取正文失败：$msg');
        }
        if (lines.isEmpty) {
          return OpResult.fail(
            '第 ${index + 1} 章「${item.chapters[index].name}」没有取到正文'
            '（可能是付费章 / 需要登录 / 源站改版）。',
          );
        }

        final full = lines.join('\n').trim();
        final total = full.length;
        if (offset >= total) {
          return OpResult.fail('这一章只有 $total 字，offset=$offset 已经超出末尾了。');
        }
        final end = (offset + maxChars).clamp(0, total);
        final piece = full.substring(offset, end);
        final more = end < total;

        return OpResult.ok(
          '《${item.book.name}》第 ${index + 1}/${item.chapters.length} 章'
          '「${item.chapters[index].name}」（本章 $total 字，本次取 '
          '$offset–$end 字${more ? '，还有 ${total - end} 字没取' : ''}）'
          '${more ? '。需要接着读就把 offset 传 $end' : ''}。\n\n'
          '$piece',
          data: {
            'book': item.book.name,
            'chapter_index': index + 1,
            'chapter_name': item.chapters[index].name,
            'chapter_count': item.chapters.length,
            'total_chars': total,
            'offset': offset,
            'end': end,
            'more': more,
            'text': piece,
          },
        );
      },
    ),

    // ------------------------------------------------------------------
    // 书内搜索
    // ------------------------------------------------------------------
    FnTool(
      name: 'find_in_book',
      description:
          '在一本书里按关键词**搜索位置**（只读），返回命中的章节和前后文片段。\n'
          '【什么时候用】用户问「这个人物前面出现过吗」「哪一章写过 XX」'
          '「XX 在书里出现过几次」时用这个，比一章一章读快得多；定位到章节之后'
          '再用 `read_book_text` 读那一章的完整正文。\n'
          '【搜的是什么】本地导入的书扫全部章节；在线书只扫**已经下载到本机**的'
          '章节——不联网，否则几千个请求会打爆源站，也没必要。返回第一行会写清楚'
          '扫了多少章、多少章本机没有正文。\n'
          '【多个词】用空格分开表示「同时包含」，比如 `萧炎 药老`。',
      schema: objectSchema(
        {
          'title': {'type': 'string', 'description': '书名（可模糊；省略=正在读的这本）'},
          'query': {'type': 'string', 'description': '要找的内容；多个词用空格分开（全部命中才算）'},
          'max_hits': {
            'type': 'integer',
            'description': '最多返回几处命中，默认 12，上限 30',
          },
          'scan_chapters': {
            'type': 'integer',
            'description': '最多扫多少章，默认 600，上限 2000（从第 1 章往后扫）',
          },
        },
        required: const ['query'],
      ),
      handler: (a) async {
        final raw = (a.str('query') ?? '').trim();
        if (raw.isEmpty) return OpResult.fail('要搜什么？`query` 不能为空。');
        final terms = queryTerms(raw);
        if (terms.isEmpty) {
          return OpResult.fail('「$raw」里没有可搜的字：标点和空格会被去掉。');
        }
        final maxHits = (a.integer('max_hits') ?? 12).clamp(1, 30);
        final scanLimit = (a.integer('scan_chapters') ?? 600).clamp(1, 2000);

        final found = _resolveBook(a.str('title'));
        if (found.error != null) return OpResult.fail(found.error!);
        final item = found.item!;
        if (item.chapters.isEmpty) {
          return OpResult.fail('《${item.book.name}》还没有目录，搜不了。');
        }

        final local = item.book.isLocal;
        final totalChapters = item.chapters.length;
        final limit = totalChapters < scanLimit ? totalChapters : scanLimit;
        final localKey = local ? AppState.localKeyOf(item.book.bookUrl) : '';
        final sw = Stopwatch()..start();

        var scanned = 0;
        var empty = 0;
        var hitChapters = 0;
        var hitTotal = 0;
        final blocks = <String>[];
        final dataHits = <Map<String, Object?>>[];

        for (var i = 0; i < limit; i++) {
          // 6 秒预算：本地书几百章读完也就一两百毫秒；在线书遇到图片章
          // 或碎片多的缓存会慢，别让一次搜索把整轮对话拖死。
          if (sw.elapsedMilliseconds > 6000) break;
          List<String>? lines;
          try {
            lines = local
                ? await app.readLocalChapter(localKey, i)
                : await app.readCached(item, i);
          } catch (_) {
            lines = null;
          }
          scanned = i + 1;
          if (lines == null || lines.isEmpty) {
            empty++;
            continue;
          }
          final text = lines.join('\n');
          final lower = text.toLowerCase();
          if (terms.any((t) => !lower.contains(t))) continue;

          // 多个词时取各词出现次数的**最小值**：说「共 N 处」只能按最保守的
          // 那个算，否则「萧炎 药老」会把只出现萧炎的 80 处全算进去，用户
          // 按这个数去核对会以为 AI 在编。
          var count = countOccurrences(lower, terms.first);
          for (var t = 1; t < terms.length; t++) {
            final c = countOccurrences(lower, terms[t]);
            if (c < count) count = c;
          }
          hitChapters++;
          hitTotal += count;

          // 每章最多给两段，够判断「是不是这里」；详细内容让模型自己
          // read_book_text 去读。
          final snips = <String>[];
          var from = 0;
          while (snips.length < 2) {
            final at = lower.indexOf(terms.first, from);
            if (at < 0) break;
            snips.add(snippetAround(text, at, terms.first.length));
            from = at + terms.first.length;
          }
          if (blocks.length < maxHits) {
            final b = StringBuffer()
              ..writeln('第 ${i + 1} 章「${item.chapters[i].name}」× $count');
            for (final s in snips) {
              b.writeln('  …$s…');
            }
            blocks.add(b.toString().trimRight());
            dataHits.add({
              'chapter_index': i + 1,
              'chapter_name': item.chapters[i].name,
              'count': count,
              'snippets': snips,
            });
          }
        }

        final head =
            '《${item.book.name}》扫了 $scanned/$totalChapters 章'
            '${local ? '（本地书，全文可搜）' : '（只搜已下载的章节）'}，'
            '${hitChapters > 0 ? '$hitChapters 章命中「$raw」，共 $hitTotal 处' : '没有找到「$raw」'}'
            '${empty > 0 ? '；其中 $empty 章本机没有正文' : ''}。';

        if (hitChapters == 0) {
          final why = <String>[];
          if (!local && empty > 0) {
            why.add('这本书只有 $empty 章下载到了本机，其他章节要先下载才能搜');
          }
          if (scanned < totalChapters) {
            why.add('这次只扫了前 $scanned 章，可以调大 `scan_chapters` 再试');
          }
          return OpResult.ok(
            '$head${why.isEmpty ? '' : '\n${why.map((e) => '· $e').join('\n')}'}',
            data: {
              'book': item.book.name,
              'query': raw,
              'scanned': scanned,
              'chapter_count': totalChapters,
              'hits': const <Object?>[],
            },
          );
        }

        return OpResult.ok(
          '$head\n\n${blocks.join('\n\n')}'
          '${hitChapters > blocks.length ? '\n\n（还有 ${hitChapters - blocks.length} 章命中，没全列出来）' : ''}'
          '\n\n要读某一章的完整正文就用 `read_book_text`，'
          '`chapter` 传章号，比如 ${dataHits.first['chapter_index']}。',
          data: {
            'book': item.book.name,
            'query': raw,
            'scanned': scanned,
            'chapter_count': totalChapters,
            'hit_chapters': hitChapters,
            'hit_total': hitTotal,
            'hits': dataHits,
          },
        );
      },
    ),

    // ------------------------------------------------------------------
    // 整本结构体检（AI 排查坏书用）
    // ------------------------------------------------------------------
    FnTool(
      name: 'book_health',
      description:
          '给一本书做**结构体检**（只读）：目录是不是正序、章数对不对得上、有没有'
          '空壳章 / 占位缺章 / 重复章、第 1 章是不是只有一行来源注。\n'
          '【什么时候用】用户说「这书抓乱了 / 从最后一章开始 / 第一章是空的 / '
          '章数对不上 / 帮我看看哪里不对」时先调它，再按返回的「怎么修」动手。'
          '用 `scrape_book` 抓完也建议体检一次 —— 只看章数看不出倒序。\n'
          '【返回】`order_ok`（目录是否正序）、`first_chapter`（第 1 条章名）、'
          '`chapter_count`、`words_total`（实际读到的总字数）、`dirty_chapters`'
          '（正文少得像空壳页，含章号）、`placeholder_chapters`（当初没抓到留的占位）、'
          '`missing_chapters`（本机根本没有正文的章）、`duplicate_titles`，'
          '以及一句结论 + 修法。\n'
          '【注意】在线书只读**本机已缓存**的正文，不联网；默认体检前 60 章正文。',
      schema: objectSchema({
        'title': {'type': 'string', 'description': '书名（可模糊；省略=正在读的这本）'},
        'scan_chapters': {
          'type': 'integer',
          'description': '最多读多少章正文来体检，默认 60，上限 800',
        },
      }),
      handler: (a) async {
        final found = _resolveBook(a.str('title'));
        if (found.error != null) return OpResult.fail(found.error!);
        final item = found.item!;
        final chs = item.chapters;
        if (chs.isEmpty) return OpResult.fail('《${item.book.name}》还没有目录，没法体检。');
        final scan = (a.integer('scan_chapters') ?? 60).clamp(1, 800);
        final names = [for (final c in chs) c.name];

        // ---- 1) 目录方向：章名里的序号在相邻位置上递减了多少次 ----
        final ords = tocOrdinals(names);
        final known = ords.whereType<int>().toList();
        var desc = 0;
        var asc = 0;
        for (var i = 1; i < known.length; i++) {
          if (known[i] < known[i - 1]) {
            desc++;
          } else if (known[i] > known[i - 1]) {
            asc++;
          }
        }
        final orderOk =
            !(known.length >= 5 &&
                desc > asc * 3 &&
                desc * 10 >= known.length * 6);
        final firstLooksStart = looksLikeFirstChapter(names.first);

        // ---- 2) 正文体检：空壳章 / 占位缺章 / 本机没正文 ----
        final local = item.book.isLocal;
        final localKey = local ? AppState.localKeyOf(item.book.bookUrl) : '';
        // 【isLocal 但反解不出 key】正文只可能在 `local://<key>` 目录里，
        // 反解不出说明 bookUrl 不规范（老数据 / 迁移残留）。这种书绝不能
        // 退回去读章节缓存 —— 那等于拿「远端缓存为空」当结论，用户会看到
        // 「769 章全部 missing」，而文件其实在磁盘上。直接把问题说清楚。
        if (local && localKey.isEmpty) {
          return OpResult.fail(
            '《${item.book.name}》标成本地书，但 bookUrl「${item.book.bookUrl}」'
            '不是 local://<key> 形式，找不到正文目录。\n'
            '建议：从系统里重新导入一次；若是 fetch_txt_book 下载的书，'
            '重新下载一遍即可（会生成规范的 local://<key>）。',
            data: {'book': item.book.name, 'chapter_count': chs.length},
          );
        }
        var words = 0;
        var read = 0;
        var dirty = 0;
        var placeholders = 0;
        var missingBody = 0;
        final dirtySamples = <String>[];
        final placeholderSamples = <String>[];
        final sw = Stopwatch()..start();
        for (var i = 0; i < scan && i < chs.length; i++) {
          // 6 秒预算：本地书几百章也就一两百毫秒，在线书遇到碎片缓存会慢，
          // 别让一次体检把整轮对话拖死。
          if (sw.elapsedMilliseconds > 6000) break;
          List<String>? lines;
          try {
            lines = local
                ? await app.readLocalChapter(localKey, i)
                : await app.readCached(item, i);
          } catch (_) {
            lines = null;
          }
          read = i + 1;
          if (lines == null || lines.isEmpty) {
            missingBody++;
            continue;
          }
          final text = lines.join('\n');
          words += text.length;
          if (text.contains('本章没抓到')) {
            placeholders++;
            if (placeholderSamples.length < 6) {
              placeholderSamples.add('第 ${i + 1} 章「${names[i]}」');
            }
            continue;
          }
          if (chapterBodyTooThin(text)) {
            dirty++;
            if (dirtySamples.length < 6) {
              dirtySamples.add(
                '第 ${i + 1} 章「${names[i]}」（${stripSourceLines(text).trim().length} 字）',
              );
            }
          }
        }

        // ---- 3) 重复章名（同名不同章，朗读/定位都会串） ----
        final dup = <String>[];
        final seen = <String>{};
        for (var i = 0; i < names.length; i++) {
          final k = names[i].trim();
          if (k.isEmpty) continue;
          if (!seen.add(k)) dup.add('第 ${i + 1} 章「$k」');
        }

        final issues = <String>[
          if (!orderOk)
            '目录整体是**倒序**的（相邻章号递减 $desc 次、递增 $asc 次）—— '
                '第 1 条是「${names.first}」，读到后面是越读越往前。',
          if (orderOk && !firstLooksStart)
            '第 1 条是「${names.first}」，不像全书开头（缺序章/第1章）。',
          if (dirty > 0)
            '$dirty 章正文少得像空壳页（防盗页/广告页抽出来的残渣）：'
                '${dirtySamples.join('、')}${dirty > dirtySamples.length ? ' …' : ''}',
          if (placeholders > 0)
            '$placeholders 章当初没抓到、留了占位：'
                '${placeholderSamples.join('、')}${placeholders > placeholderSamples.length ? ' …' : ''}',
          if (missingBody > 0) '$missingBody 章本机没有正文（没下载/没缓存）。',
          if (dup.isNotEmpty)
            '${dup.length} 章标题重复（同名的章在查找/朗读时会串）：'
                '${dup.take(6).join('、')}${dup.length > 6 ? ' …' : ''}',
        ];

        final fixes = <String>[
          if (!orderOk || !firstLooksStart)
            '顺序坏了：用 `scrape_book` 带 `start_url` = **第一章**的地址重抓'
                '（顺「下一章」串，天然正序）；书本里多余的旧章先 `trim_book` 截掉。',
          if (dirty > 0 || placeholders > 0)
            '缺正文的章用 `scrape_book` 的 `only` 单独补（只重抓这几章，不重下整本）。',
        ];

        final ok = issues.isEmpty;
        final head = ok
            ? '《${item.book.name}》结构正常：${chs.length} 章、第 1 章是「${names.first}」，'
                  '顺序正序${read > 0 ? '，抽查 $read 章共 $words 字' : ''}。'
            : '《${item.book.name}》有 ${issues.length} 处问题：\n'
                  '${issues.map((e) => '· $e').join('\n')}'
                  '${fixes.isEmpty ? '' : '\n\n怎么修：\n${fixes.map((e) => '· $e').join('\n')}'}';

        return OpResult.ok(
          head,
          data: {
            'book': item.book.name,
            'chapter_count': chs.length,
            'first_chapter': names.first,
            'last_chapter': names.last,
            'order_ok': orderOk,
            'first_chapter_ok': firstLooksStart,
            'asc_steps': asc,
            'desc_steps': desc,
            'words_total': words,
            'scanned': read,
            'dirty_chapters': dirty,
            'dirty_samples': dirtySamples,
            'placeholder_chapters': placeholders,
            'missing_chapters': placeholders + missingBody,
            'duplicate_chapters': dup.length,
            'duplicate_samples': dup.take(6).toList(),
            'healthy': ok,
          },
        );
      },
    ),
    // ------------------------------------------------------------------
    // 【v1.26.89】一键修书（机械那部分）
    // ------------------------------------------------------------------
    FnTool(
      name: 'book_repair',
      description:
          '修一本**本地书**的结构：删掉「不是正文」的章（版权/声明页、只有一行来源注、'
          '抽出来是广告残渣的空壳章），剩下的重排成连续序号。\n'
          '【什么时候用】`book_health` 报出「第 1 章是版权信息 / 第 2 章只有 15 字」'
          '这类问题时，直接用它清掉，不用让用户手动串 trim_book + scrape_book。\n'
          '【它不做什么】不联网、不补正文。真正「当初没抓到」的占位章会保留并在'
          '返回里列出 —— 补它们要用 `scrape_book` 的 `only`。\n'
          '【参数】`dry_run=true` 只报可删哪几章，不动磁盘（建议先跑一次）；'
          '`drop` 可指定章号（`1,3-5`），给了就只删这几章、不做自动判断。\n'
          '【不可逆】删掉的章不会进回收站，但 meta 会备份成 `meta.json.bak`。',
      schema: objectSchema({
        'title': {'type': 'string', 'description': '书名（可模糊；省略=正在读的这本）'},
        'drop': {
          'type': 'string',
          'description': '可选：指定要删的章号，如 `1` / `1,3-5`（从 1 开始）。给了就关闭自动判断',
        },
        'dry_run': {
          'type': 'boolean',
          'description': '可选：true=只报可删哪几章，不真删。默认 false',
        },
        'drop_metadata': {
          'type': 'boolean',
          'description': '可选：是否自动删版权/声明页，默认 true',
        },
        'drop_empty': {
          'type': 'boolean',
          'description': '可选：是否自动删空壳章（剥掉来源注后不足 80 字），默认 true',
        },
      }),
      handler: (a) async {
        final found = _resolveBookForWrite(a.str('title'));
        if (found.error != null) return OpResult.fail(found.error!);
        return AppBridge.instance.repairBook(
          found.name!,
          drop: a.str('drop') ?? '',
          dryRun: a.boolean('dry_run') ?? false,
          dropMetadata: a.boolean('drop_metadata') ?? true,
          dropEmpty: a.boolean('drop_empty') ?? true,
        );
      },
    ),
    // ------------------------------------------------------------------
    // 【v1.30.3】`audit_book_chapters` —— 扒完/下载完**唯一**该调的核对工具。
    //
    // 之前这个工具名只出现在系统提示词里（「扒完必调 audit_book_chapters」），
    // 但**根本没有实现**。于是 AI 想核对时只能反复 `shelf_search` /
    // `shelf_book_info` 翻书架 —— 用户原话：「我看他找到了书下载完了又翻乱翻
    // 书架，又搜搜源什么的重复了好几次，无效时间」。
    //
    // 现在它真的存在：一次读出「共 N 章 / 有正文 M 章 / 哪几章是空的或过短」，
    // 并直接给出可执行的下一步（`scrape_book` 的 only 该填什么）。
    // ------------------------------------------------------------------
    FnTool(
      name: 'audit_book_chapters',
      description:
          '逐章体检书架上的一本书：**每一章到底有没有正文、有多少字**。\n'
          '【什么时候用】`scrape_book` / `fetch_txt_book` 报完章数之后**必调一次**，'
          '用来回答「这本书是不是真的完整」。用户问「这本书齐不齐 / 有没有缺章 / '
          '怎么这么多空白」也用它。\n'
          '【返回】总章数、有正文的章数、空章/占位章/正文过短的章号，以及字数'
          '最短/中位/最长 —— 一句结论直接告诉你「要不要补、补哪几章」。\n'
          '【怎么用结论】不合格章会给出 `only` 提示串，原样喂给 `scrape_book` 的 '
          '`only` 就只补那几章。**不需要再翻书架**，这个工具已经把所有答案都给了。\n'
          '【注意】书源书只能查**已下载到本机**的章节；没下载的按空算，'
          '结果里会说明扫了多少章。',
      schema: objectSchema({
        'title': {'type': 'string', 'description': '书名（可模糊；省略=正在读的这本）'},
        'short_chars': {
          'type': 'integer',
          'description': '可选：正文少于多少字算「过短」，默认 200',
        },
        'limit': {
          'type': 'integer',
          'description': '可选：只扫前 N 章（默认 0=全部，1000 章以上建议先扫 200 章看情况）',
        },
      }),
      handler: (a) async {
        final found = _resolveBook(a.str('title'));
        if (found.error != null) return OpResult.fail(found.error!);
        return AppBridge.instance.auditBookChapters(
          found.item!.book.name,
          shortChars: a.integer('short_chars') ?? 200,
          limit: a.integer('limit') ?? 0,
        );
      },
    ),
  ];

  /// 书名 → 书架条目。`title` 省略时取阅读器当前这本。
  static ({ShelfItem? item, String? error}) _resolveBook(String? wanted) {
    if (wanted == null) {
      final st = ReaderBridge.instance.state;
      if (st != null) {
        for (final it in app.shelf) {
          if (it.book.id == st.bookId) return (item: it, error: null);
        }
      }
      return (item: null, error: '没有正在读的书。告诉我要读哪一本（书名即可）。');
    }
    final key = _norm(wanted);
    // 书名全是标点 / 空格时 key 是空串，而任何字符串都 `contains('')` ——
    // 会静默返回书架第一本，然后模型拿别的书的正文去答用户的问题。
    if (key.isEmpty) {
      return (item: null, error: '「$wanted」里没有可认的字，给个书名。');
    }
    for (final it in app.shelf) {
      if (_norm(it.book.name).contains(key)) return (item: it, error: null);
    }
    return (item: null, error: '书架里没有找到《$wanted》。可以先 shelf_search 看看书名。');
  }

  /// 同 [_resolveBook]，但返回**精确书名**（写操作要按真名走桥接）。
  static ({String? name, String? error}) _resolveBookForWrite(String? wanted) {
    final r = _resolveBook(wanted);
    return (name: r.item?.book.name, error: r.error);
  }

  /// 把 `萧炎 药老` 拆成 `[萧炎, 药老]`，去掉标点，转小写（正文也按小写比）。
  /// 正则静态化：search_book_text 每轮可能被调用多次，别每次现编。
  static final RegExp _kTermSplitRe = RegExp(r'[\s,，、;；]+');
  static final RegExp _kWsRunRe = RegExp(r'\s+');
  static final RegExp _kNormRe = RegExp(
    r'[\s《》〈〉·:：,，.。!！?？_\-—（）()\[\]【】]',
  );

  static List<String> queryTerms(String raw) {
    final parts = raw
        .split(_kTermSplitRe)
        .map((e) => _norm(e))
        .where((e) => e.isNotEmpty)
        .toList();
    // 同一个词写两遍没有意义，去重但保留顺序。
    final out = <String>[];
    for (final p in parts) {
      if (!out.contains(p)) out.add(p);
    }
    return out;
  }

  /// [at] 处命中词前后各取一段，并把换行压成空格——片段要能塞进一行给模型看。
  ///
  /// 中文没有词边界，[radius] 按**字符**算：前后各 40 字差不多是一句话。
  static String snippetAround(String text, int at, int len, {int radius = 40}) {
    var from = at - radius;
    var to = at + len + radius;
    if (from < 0) from = 0;
    if (to > text.length) to = text.length;
    // 前后文按码元截，边界可能正好落在 emoji / 扩展区汉字的代理对中间：
    // 起点遇到低代理就把高代理补回来，终点落在高代理就把低代理带上。
    if (from > 0 && from < text.length) {
      final c = text.codeUnitAt(from);
      if (c >= 0xDC00 && c <= 0xDFFF) from--;
    }
    if (to > 0 && to < text.length) {
      final c = text.codeUnitAt(to - 1);
      if (c >= 0xD800 && c <= 0xDBFF) to++;
    }
    return text.substring(from, to).replaceAll(_kWsRunRe, ' ').trim();
  }

  static int countOccurrences(String haystack, String needle) {
    if (needle.isEmpty) return 0;
    var n = 0;
    var from = 0;
    while (true) {
      final at = haystack.indexOf(needle, from);
      if (at < 0) break;
      n++;
      from = at + needle.length;
      if (n > 9999) break; // 防御：某些书会把整本塞进一章
    }
    return n;
  }

  static String _norm(String s) =>
      s.toLowerCase().replaceAll(_kNormRe, '');
}
