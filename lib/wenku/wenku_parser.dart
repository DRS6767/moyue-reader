/// 轻小说文库的 HTML 解析。
///
/// **全部是纯函数**：输入 HTML 字符串，输出模型。不发网络请求、不读写文件，
/// 因此可以直接用离线 HTML 样本做单元测试（站点不可达时这是唯一可靠的验证手段）。
///
/// 规则常量见 [WenkuRules]；此处只有解析流程。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:fast_gbk/fast_gbk.dart';

import '../data/textdecode_native.dart' as textdecode_native;
import 'wenku_models.dart';
import 'wenku_native.dart';
import 'wenku_rules.dart';

class WenkuParser {
  WenkuParser._();

  // ------------------------------------------------------------------ //
  // 解码
  // ------------------------------------------------------------------ //

  /// 站点以 GBK 为主，少数接口是 UTF-8。
  ///
  /// 先按 UTF-8 严格解码：能解通就是 UTF-8；抛异常或出现替换字符则回退 GBK。
  /// 反过来先试 GBK 会把 UTF-8 中文解成乱码且不报错，很难发现。
  static String decode(List<int> bytes) {
    if (bytes.isEmpty) return '';
    try {
      final s = utf8.decode(bytes);
      if (!s.contains('\uFFFD')) return s;
    } catch (_) {}
    // 站点以 GBK 为主：Rust 严格 GBK 解码（失败再回落 Dart latin1）。
    final nativeGbk = textdecode_native.nativeDecodeWebText(bytes, 1);
    if (nativeGbk != null) return nativeGbk;
    try {
      return gbk.decode(Uint8List.fromList(bytes));
    } catch (_) {
      return latin1.decode(bytes, allowInvalid: true);
    }
  }

  // ------------------------------------------------------------------ //
  // 通用小工具
  // ------------------------------------------------------------------ //

  static const _entities = <String, String>{
    '&nbsp;': ' ',
    '&lt;': '<',
    '&gt;': '>',
    '&quot;': '"',
    '&#39;': "'",
    '&apos;': "'",
    '&amp;': '&',
  };

  static String unescape(String s) {
    var out = s;
    _entities.forEach((k, v) => out = out.replaceAll(k, v));
    // 数字实体：只接受合法 Unicode 标量值。越界值 String.fromCharCode 会抛
    // RangeError，代理区会产出孤立代理；这两类都保留原实体文本（与 Rust 一致）。
    out = out.replaceAllMapped(WenkuRules.numericEntityRe, (m) {
      final code = int.tryParse(m.group(1) ?? '');
      if (code == null ||
          code < 0 ||
          code > 0x10FFFF ||
          (code >= 0xD800 && code <= 0xDFFF)) {
        return m.group(0)!;
      }
      return String.fromCharCode(code);
    });
    return out;
  }

  static String stripTags(String s) => s.replaceAll(WenkuRules.anyTag, '');

  /// 去标签 + 反转义 + 折叠空白
  static String clean(String s) =>
      unescape(stripTags(s)).replaceAll(WenkuRules.jsWsRe, ' ').trim();

  // ------------------------------------------------------------------ //
  // 搜索结果
  // ------------------------------------------------------------------ //

  /// 解析 `so.php` 的搜索结果。
  ///
  /// 站点把结果放在 `<caption>…结果…</caption>` 之后的同一张表里；
  /// 先裁出该区间再匹配，可以避免把侧边栏的推荐位也算成结果。
  static List<WenkuBookBrief> parseSearchResults(String html) {
    // 原生优先：整页 searchScope 裁区间 + 封面前置索引 + 链接清洗。
    final native = WenkuNative.parseSearchResults(html);
    if (native != null) {
      return [
        for (final b in native) WenkuBookBrief(id: b.id, name: b.name, cover: b.cover),
      ];
    }
    final out = <WenkuBookBrief>[];
    final scopeMatch = WenkuRules.searchScope.firstMatch(html);
    if (scopeMatch == null) {
      // 没有「结果」表时，可能是精确命中直接跳到了详情页，
      // 此时退化为从整页提取书籍链接。
      return parseBookList(html);
    }
    final scope = scopeMatch.group(1) ?? '';

    // 封面按 bookId 建索引，与下方链接对齐
    final covers = <int, String>{};
    for (final m in WenkuRules.coverInResult.allMatches(scope)) {
      final id = int.tryParse(m.group(2) ?? '');
      if (id == null) continue;
      covers[id] = WenkuRules.normalizeImage(m.group(1) ?? '');
    }

    final seen = <int>{};
    for (final m in WenkuRules.searchBookLink.allMatches(scope)) {
      final id = int.tryParse(m.group(1) ?? '');
      if (id == null) continue;
      final name = clean(m.group(2) ?? '');
      if (name.isEmpty || name == '我要阅读') continue;
      if (!seen.add(id)) continue;
      out.add(WenkuBookBrief(id: id, name: name, cover: covers[id]));
    }
    return out;
  }

  // ------------------------------------------------------------------ //
  // 列表页（首页栏目 / 标签 / 排行）
  // ------------------------------------------------------------------ //

  /// 从任意页面提取书籍链接，按 id 去重。
  static List<WenkuBookBrief> parseBookList(String html) {
    // 原生优先：首页/栏目页整页 6 条正则 + 每本书多次 clean。
    final native = WenkuNative.parseBookList(html);
    if (native != null) {
      return [
        for (final b in native) WenkuBookBrief(id: b.id, name: b.name, cover: b.cover),
      ];
    }
    final map = <int, WenkuBookBrief>{};
    for (final m in WenkuRules.homeBookLink.allMatches(html)) {
      final id = int.tryParse(m.group(1) ?? '');
      if (id == null) continue;
      final whole = m.group(0) ?? '';
      // 书名优先取 <a title="…">，站点该属性是完整书名，链接文本可能被截断
      final titleAttr = WenkuRules.linkTitleAttr.firstMatch(whole)?.group(1);
      final name = titleAttr != null
          ? clean(titleAttr)
          : clean(m.group(2) ?? '');
      if (name.isEmpty) continue;
      final img = WenkuRules.imgSrcAttr.firstMatch(whole)?.group(1);
      final cover = img == null ? null : WenkuRules.normalizeImage(img);
      final old = map[id];
      if (old == null) {
        map[id] = WenkuBookBrief(id: id, name: name, cover: cover);
      } else if (old.cover == null && cover != null) {
        map[id] = WenkuBookBrief(id: id, name: name, cover: cover);
      }
    }
    return map.values.toList();
  }

  /// 解析首页：按 `<div class="block">` 切开，每块取标题与书目。
  static List<({String title, List<WenkuBookBrief> books})> parseHomepage(
    String html,
  ) {
    final out = <({String title, List<WenkuBookBrief> books})>[];
    for (final part in html.split(WenkuRules.homeBlockSplit)) {
      final tm = WenkuRules.homeBlockTitle.firstMatch(part);
      if (tm == null) continue;
      var title = clean(tm.group(1) ?? '');
      // 站点在标题后带条目数，形如「热门轻小说(1234)」
      for (final sep in ['(', '（']) {
        final i = title.indexOf(sep);
        if (i > 0) title = title.substring(0, i);
      }
      title = title.trim();
      if (title.isEmpty) continue;
      final books = parseBookList(part);
      if (books.isEmpty) continue;
      out.add((title: title, books: books));
    }
    return out;
  }

  // ------------------------------------------------------------------ //
  // 详情页
  // ------------------------------------------------------------------ //

  static WenkuBook parseBookInfo(String html, int id) {
    // 原生优先：标题/信息表格/简介/Tags/封面/groupId 一次扫描，保留 Dart 回落。
    final native = WenkuNative.parseBookInfo(html, id);
    if (native != null) {
      return WenkuBook(
        id: id,
        name: native.name,
        author: native.author,
        category: native.category,
        status: native.status,
        lastUpdate: native.lastUpdate,
        wordCount: native.wordCount,
        intro: native.intro,
        cover: native.cover,
        groupId: native.groupId,
        tags: native.tags,
      );
    }
    // 标题形如「书名 - 轻小说文库」，取第一段
    var name = '';
    final tm = WenkuRules.pageTitle.firstMatch(html);
    if (tm != null) {
      final parts = clean(tm.group(1) ?? '').split(' - ');
      if (parts.isNotEmpty) name = parts.first.trim();
    }

    // 信息表格。站点有两种写法，都要支持：
    //   A. 标签与值在同一个单元格：<td>小说作者：川原砾</td>
    //   B. 标签和值分属两个单元格：<td>小说作者：</td><td>川原砾</td>
    var author = '';
    var category = '';
    var status = '';
    var lastUpdate = '';
    var wordCount = '';

    void assign(String key, String value) {
      if (value.isEmpty) return;
      switch (key) {
        case 'author':
          if (author.isEmpty) author = value;
        case 'category':
          if (category.isEmpty) category = value;
        case 'status':
          if (status.isEmpty) status = value;
        case 'lastUpdate':
          if (lastUpdate.isEmpty) lastUpdate = value;
        case 'wordCount':
          if (wordCount.isEmpty) wordCount = value;
      }
    }

    for (final row in WenkuRules.tableRow.allMatches(html)) {
      final cells = [
        for (final cell in WenkuRules.tableCell.allMatches(row.group(1) ?? ''))
          clean(cell.group(1) ?? ''),
      ];
      for (var i = 0; i < cells.length; i++) {
        final text = cells[i];
        if (text.isEmpty) continue;
        for (final label in WenkuRules.bookInfoLabels.keys) {
          if (!text.startsWith(label)) continue;
          final key = WenkuRules.bookInfoLabels[label]!;
          final inline = text.contains('：')
              ? text.substring(text.indexOf('：') + 1).trim()
              : text.replaceFirst(label, '').trim();
          if (inline.isNotEmpty) {
            assign(key, inline);
          } else if (i + 1 < cells.length) {
            // 写法 B：值在下一个单元格
            assign(key, cells[i + 1]);
          }
        }
      }
    }

    // 简介：<br> 分段
    var intro = '';
    final dm = WenkuRules.bookDesc.firstMatch(html);
    if (dm != null) {
      final paras = (dm.group(1) ?? '')
          .split(WenkuRules.descSplit)
          .map((p) => clean(p))
          .where((p) => p.isNotEmpty)
          .toList();
      intro = paras.join('\n');
    }

    String? cover;
    final cm = WenkuRules.bookCover.firstMatch(html);
    if (cm != null) cover = WenkuRules.normalizeImage(cm.group(1) ?? '');

    // Tags：捕获组里可能含 <a> 等标签，先剥再按空白切
    final tags = <String>[];
    final gm2 = WenkuRules.bookTags.firstMatch(html);
    if (gm2 != null) {
      final raw = (gm2.group(1) ?? '').replaceAll(WenkuRules.anyTag, ' ');
      for (final t in raw.split(WenkuRules.jsWsRe)) {
        final v = t.trim();
        if (v.isNotEmpty) tags.add(v);
      }
    }

    // 反推目录分组 id。
    //
    // 必须按 bid 精确匹配（`/novel/{gid}/{本书id}/`）：详情页的侧栏「最近更新」
    // 和底部推荐位里全是**别的书**的 `/novel/{gid}/{bid}/` 链接，取整页第一个
    // 会把 gid 认成别人家的，进而把目录、正文全串到另一本书上——表现就是
    // 「点进去没有这本书」。拿不到就留空，由 [WenkuRepository.groupIdOf]
    // 按站点规则 `bookId ~/ 1000` 兜底。
    int? groupId;
    final g1 = WenkuRules.groupIdForBook(id).firstMatch(html);
    if (g1 != null) groupId = int.tryParse(g1.group(1) ?? '');

    return WenkuBook(
      id: id,
      name: name,
      author: author,
      category: category,
      status: status,
      lastUpdate: lastUpdate,
      wordCount: wordCount,
      intro: intro,
      cover: cover,
      groupId: groupId,
      tags: tags,
    );
  }

  /// 页面里出现过的 book id（来自 `/novel/{gid}/{bid}/` 链接）。
  ///
  /// 用来校验「拿回来的这一页到底是不是这本书」：详情页、目录页都该含有
  /// 本书 id 的链接。既没有本书也没有任何书链接时才放过（可能是登录页）。
  static Set<int> bookIdsIn(String html) {
    final native = WenkuNative.bookIds(html);
    if (native != null) return {...native};
    final out = <int>{};
    for (final m in WenkuRules.novelLinkInPage.allMatches(html)) {
      final id = int.tryParse(m.group(2) ?? '');
      if (id != null) out.add(id);
    }
    return out;
  }

  // ------------------------------------------------------------------ //
  // 目录
  // ------------------------------------------------------------------ //

  /// 解析目录页：`vcss` 是卷标题，`ccss` 是章节。
  static List<WenkuVolume> parseToc(String html) {
    final native = WenkuNative.parseToc(html);
    if (native != null) {
      return [
        for (final v in native)
          WenkuVolume(
            name: v.name,
            chapters: [
              for (final c in v.chapters)
                WenkuChapter(id: c.id, name: c.name, volume: v.name),
            ],
          ),
      ];
    }
    return _parseTocDart(html);
  }

  static List<WenkuVolume> _parseTocDart(String html) {
    final volumes = <WenkuVolume>[];
    var currentVolume = '';
    var current = <WenkuChapter>[];
    var hasVolume = false;

    void flush() {
      if (hasVolume || current.isNotEmpty) {
        volumes.add(WenkuVolume(name: currentVolume, chapters: current));
        current = <WenkuChapter>[];
        hasVolume = false;
      }
    }

    for (final m in WenkuRules.tocVolumeOrChapter.allMatches(html)) {
      final cls = m.group(1) ?? '';
      final content = m.group(2) ?? '';
      if (cls == 'vcss') {
        flush();
        currentVolume = clean(content);
        hasVolume = true;
        continue;
      }
      final am = WenkuRules.tocChapterLink.firstMatch(content);
      if (am == null) continue;
      final href = am.group(1) ?? '';
      final cid = WenkuRules.chapterIdInHref.firstMatch(href)?.group(1);
      final id = int.tryParse(cid ?? '');
      if (id == null) continue;
      final name = clean(am.group(2) ?? '');
      if (name.isEmpty) continue;
      current.add(WenkuChapter(id: id, name: name, volume: currentVolume));
    }
    flush();

    // 有些书没有分卷标记，章节会全部落在卷名为空的一组里
    return volumes;
  }

  /// 把分卷目录摊平成线性章节列表
  static List<WenkuChapter> flattenToc(List<WenkuVolume> volumes) => [
    for (final v in volumes) ...v.chapters,
  ];

  // ------------------------------------------------------------------ //
  // 章节正文
  // ------------------------------------------------------------------ //

  static WenkuChapterContent parseChapter(String html) {
    final native = WenkuNative.parseChapter(html);
    if (native != null) {
      return WenkuChapterContent(
        title: native.title,
        text: native.text,
        images: native.images,
      );
    }
    return _parseChapterDart(html);
  }

  static WenkuChapterContent _parseChapterDart(String html) {
    var title = '';
    final tm = WenkuRules.chapterTitle.firstMatch(html);
    if (tm != null) title = clean(tm.group(1) ?? '');

    // 用 indexOf 定位正文区间：正文里可能有嵌套 div（插图容器），
    // 用非贪婪正则会在第一个 </div> 处截断。
    final start = html.indexOf(WenkuRules.contentStartMarker);
    if (start < 0) {
      return WenkuChapterContent(title: title, text: '');
    }
    final bodyStart = start + WenkuRules.contentStartMarker.length;
    final foot = html.indexOf(WenkuRules.contentEndMarker);
    final raw = foot > bodyStart
        ? html.substring(bodyStart, foot)
        : html.substring(bodyStart);

    var body = raw.replaceAll(WenkuRules.contentWatermark, '');

    // 【插图必须留在原位】以前这里只是把 `<img src>` 收集进 `images`，
    // 然后 `anyTag` 把标签连同插图一起剥掉 —— 结果正文只剩文字，
    // 图在哪一段之后完全丢失（章节中间夹插图的轻小说就是这种排版）。
    // 现在先就地把每个 <img> 换成一个**不会和正文冲突**的哨兵行，
    // 等文字清洗完了再翻译成 `image://img:<序号>`（序号指向 `images`）。
    final images = <String>[];
    final marks = <String, int>{};
    body = body.replaceAllMapped(WenkuRules.chapterImg, (m) {
      final src = WenkuRules.normalizeImage((m.group(1) ?? m.group(2)) ?? '');
      if (src.isEmpty || src.startsWith('data:')) return '';
      final idx = images.length;
      images.add(src);
      final mark = '\u0002img$idx\u0002';
      marks[mark] = idx;
      return '\n$mark\n';
    });

    body = body.replaceAll(WenkuRules.lineBreak, '\n');
    body = body.replaceAll(WenkuRules.paragraphEnd, '\n');
    var text = body.replaceAll(WenkuRules.anyTag, '');
    text = unescape(text).replaceAll('\u3000', '  ');
    // 哨兵 → 图片行。放在 unescape 之后做：实体解码不会碰到 \u0002。
    for (final e in marks.entries) {
      text = text.replaceAll(e.key, 'image://img:${e.value}');
    }
    final lines = text.split('\n').map((l) => l.trim());
    text = lines.join('\n').replaceAll(WenkuRules.multiNewline, '\n\n').trim();
    // 图片行两侧的连续空行收干净：图片组件自带下边距，再叠空行会挖出大洞
    text = text
        .replaceAllMapped(WenkuRules.imageLineGap, (m) => '\n${m.group(2)}\n')
        .trim();

    return WenkuChapterContent(title: title, text: text, images: images);
  }

  // ------------------------------------------------------------------ //
  // 在线书架
  // ------------------------------------------------------------------ //

  static List<WenkuShelfItem> parseShelf(String html) {
    // 原生优先：整页书架链接/实体反转义/参数合并一次性完成，保留 Dart 回落。
    final native = WenkuNative.parseShelf(html);
    if (native != null) {
      return [
        for (final e in native)
          WenkuShelfItem(
            aid: e.aid,
            bid: e.bid,
            name: e.name,
            latestChapter: e.latestChapter,
            latestChapterId: e.latestChapterId,
          ),
      ];
    }
    // bid -> 记录；同一本书会出现「书名链接」和「最新章节链接」两行，
    // 用 bid 合并，否则书架会出现大量重复条目。
    final map =
        <
          String,
          ({int aid, int bid, String name, String? latest, String? latestCid})
        >{};
    for (final m in WenkuRules.shelfLink.allMatches(html)) {
      final href = unescape(m.group(1) ?? '');
      final text = clean(m.group(2) ?? '');
      final qs = href.contains('?')
          ? href.substring(href.indexOf('?') + 1)
          : '';
      final params = <String, String>{};
      for (final kv in qs.split('&')) {
        final i = kv.indexOf('=');
        if (i <= 0) continue;
        params[kv.substring(0, i)] = kv.substring(i + 1);
      }
      final bidRaw = params['bid'];
      if (bidRaw == null) continue;
      final aid = int.tryParse(params['aid'] ?? '') ?? 0;
      final bid = int.tryParse(bidRaw) ?? 0;
      final old = map[bidRaw];
      if (old == null) {
        map[bidRaw] = (
          aid: aid,
          bid: bid,
          name: params.containsKey('cid') ? '' : text,
          latest: params.containsKey('cid') ? text : null,
          latestCid: params['cid'],
        );
      } else {
        if (params.containsKey('cid') && old.latest == null) {
          map[bidRaw] = (
            aid: old.aid,
            bid: old.bid,
            name: old.name,
            latest: text,
            latestCid: params['cid'],
          );
        } else if (!params.containsKey('cid') && old.name.isEmpty) {
          map[bidRaw] = (
            aid: old.aid,
            bid: old.bid,
            name: text,
            latest: old.latest,
            latestCid: old.latestCid,
          );
        }
      }
    }
    return [
      for (final e in map.values)
        if (e.name.isNotEmpty || e.latest != null)
          WenkuShelfItem(
            aid: e.aid,
            bid: e.bid,
            // 极端情况下（页面只给了最新章节链接）用章节名兜底，
            // 否则这本书会从书架里静默消失
            name: e.name.isNotEmpty ? e.name : (e.latest ?? ''),
            latestChapter: e.latest,
            latestChapterId: e.latestCid,
          ),
    ];
  }

  // ------------------------------------------------------------------ //
  // 会话判定
  // ------------------------------------------------------------------ //

  /// 返回的是登录页说明会话已失效
  static bool looksLikeLoginPage(String html) {
    for (final m in WenkuRules.loginMarkers) {
      if (html.contains(m)) return true;
    }
    return false;
  }

  /// 站点限流
  static bool looksThrottled(String html) {
    for (final m in WenkuRules.throttleMarkers) {
      if (html.contains(m)) return true;
    }
    return false;
  }
}
