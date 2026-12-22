/// 本地文件导入：TXT / EPUB 解析成书与章节
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:fast_gbk/fast_gbk.dart';
import 'package:html/parser.dart' as hp;

import '../core/codec_native.dart' as codec_native;
import '../core/native.dart';
import 'chapter_images.dart' show imageLine;
import 'file_kind.dart';
import 'epub_native.dart';
import 'txt_split.dart';
import 'txt_split_native.dart';
import 'txt_toc.dart';
import 'textdecode_native.dart' as tdn;
import 'zip_native.dart';

// ---- 静态正则缓存（导入热路径不重复编译）----

final _kBracketTitleRe = RegExp(r'《([^》]+)》');
final _kAuthorInlineRe = RegExp(r'作者[:：]\s*([^\s]+)');
final _kHeadAuthorRe = RegExp(r'作\s*者[:：]\s*([^\s，,。\.、|]{1,24})');
final _kBracketHeadTitleRe = RegExp(r'《([^》]{1,40})》');
final _kNumericEntityRe = RegExp(r'&#(x?)([0-9a-fA-F]+);');
final _kEpubContainerRe = RegExp(
  'full-path\\s*=\\s*["\u0027]([^"\u0027]+)["\u0027]',
  caseSensitive: false,
);
final _kEpubItemRe = RegExp('<item\\b[^>]*>', caseSensitive: false);
final _kEpubItemrefRe = RegExp('<itemref\\b[^>]*>', caseSensitive: false);
final _kEpubIdrefRe = RegExp(
  'idref\\s*=\\s*["\u0027]([^"\u0027]*)["\u0027]',
  caseSensitive: false,
);
final _kEpubCoverMetaRe = RegExp(
  '<meta[^>]+name\\s*=\\s*["\u0027]cover["\u0027][^>]+content\\s*=\\s*["\u0027]([^"\u0027]+)["\u0027]',
  caseSensitive: false,
);
final _kStripTagsRe = RegExp('<[^>]+>');
final _kSpacesRe = RegExp(r'\s+');
final _kEpubTagCache = <String, RegExp>{};
final _kEpubAttrCache = <String, RegExp>{};

RegExp _epubTagPattern(String t) => _kEpubTagCache.putIfAbsent(
  t,
  () => RegExp(
    '<(?:dc:)?$t\\b[^>]*>([\\s\\S]*?)</(?:dc:)?$t>',
    caseSensitive: false,
  ),
);

RegExp _epubAttrPattern(String n) => _kEpubAttrCache.putIfAbsent(
  n,
  () => RegExp(
    '$n\\s*=\\s*["\u0027]([^"\u0027]*)["\u0027]',
    caseSensitive: false,
  ),
);

/// 导入失败时给人看的一句话。
///
/// 用自定义异常是为了让 UI 那层 `catch (e) … '$e'` 打出来干净：直接用
/// `FormatException` 会带上前缀「FormatException: 」，用户看到的第一眼
/// 是一串类型名。
class ImportException implements Exception {
  final String message;
  const ImportException(this.message);

  @override
  String toString() => message;
}

class ImportedBook {
  final String title;
  final String author;
  final String intro;
  final List<String> chapterNames;
  final List<String> chapterBodies;

  /// 封面图片字节（可选）
  final Uint8List? cover;

  /// 每章正文插图（索引与 chapterNames 对齐；没有插图就是空列表）。
  final List<List<Uint8List>> chapterFigures;

  /// 目录识别结论（哪几条规则生效 / 为什么退化成按字数切块）。
  ///
  /// 只用于导入后的提示与 AI 诊断，不落库 —— 重切时会重新算。
  final String? tocNote;

  const ImportedBook({
    required this.title,
    required this.author,
    required this.intro,
    required this.chapterNames,
    required this.chapterBodies,
    this.cover,
    this.chapterFigures = const [],
    this.tocNote,
  });

  int get count => chapterBodies.length;
}

/// 文本解码：先认 BOM，再试 UTF-8，失败或有大量替换字符再回退 GBK，
/// 最后猜一次无 BOM 的 UTF-16。
///
/// 【v1.26.50】补 UTF-16。以前只有 UTF-8 → GBK 两条路，而 Windows 记事本
/// 「另存为 → Unicode」产出的是带 BOM 的 UTF-16LE：UTF-8 解码会得到一堆
/// NUL 与半边汉字，GBK 又会「成功」地再解一层乱码。BOM 是一字节都不用猜
/// 的硬证据，放在最前面最划算。
String decodeText(List<int> bytes) {
  // 原生优先：整条编码识别链（UTF-16/UTF-8/GBK）已在 Rust 里逐条对齐，
  // GBK 0.8MB 34.8ms vs 纯 Dart 78ms。失败回落下面的纯 Dart 实现。
  final fast = tdn.nativeDecodeText(bytes);
  if (fast != null) return fast;
  if (bytes.length >= 2) {
    if (bytes[0] == 0xFF && bytes[1] == 0xFE) {
      return decodeUtf16(bytes, little: true, start: 2);
    }
    if (bytes[0] == 0xFE && bytes[1] == 0xFF) {
      return decodeUtf16(bytes, little: false, start: 2);
    }
  }
  // 无 BOM 的 UTF-16 必须先于 UTF-8 判：UTF-16 的 ASCII 半区字节序列
  // （`p\0l\0a\0i\0n\0`）恰好也是**合法** UTF-8，严格解码不会报错，
  // 排在后面就永远轮不到。判据要求 NUL 全落在同一奇偶位且占比过半，
  // 正常文本（UTF-8 / GBK / BIG5）一个 NUL 都没有，不会误伤。
  final order = utf16ByteOrder(bytes);
  if (order == 1) return decodeUtf16(bytes, little: true);
  if (order == 2) return decodeUtf16(bytes, little: false);
  try {
    final s = utf8.decode(bytes);
    if (!s.contains('\uFFFD')) return s;
  } catch (_) {}
  try {
    final s = gbk.decode(bytes);
    if (s.isNotEmpty) return s;
  } catch (_) {}
  return utf8.decode(bytes, allowMalformed: true);
}

/// TXT 导入正文：解码 + 统一换行（`\r\n`/`\r` → `\n`）+ 删除 BOM。
///
/// 原生可用时一次 FFI 完成解码链与就地清洗（`han_decode_text_clean`），
/// 不再把整本正文在 Dart 里做三遍 `replaceAll`；旧 so / 非 Android 或失败
/// 时回落 [decodeText] + [cleanImportedText]。
String decodeImportText(List<int> bytes) {
  final fast = tdn.nativeDecodeCleanText(bytes);
  if (fast != null) return fast;
  return cleanImportedText(decodeText(bytes));
}

/// 纯 Dart 兜底清洗，口径与 Rust `clean_newlines_in_place` 完全一致。
String cleanImportedText(String text) => text
    .replaceAll('\r\n', '\n')
    .replaceAll('\r', '\n')
    .replaceAll('\uFEFF', '');

/// 单独一行能否被 [parseFile] 认成章节标题。
///
/// 抓取器拼 TXT 时要靠它判断「原样写」还是「补一个 第 N 章 前缀」：源站的
/// 章节名千奇百怪（`1~前世今生`、`☆、序` …），认不出来的话整本书会退化成一
/// 串 6000 字一块的「第 N 部分」，目录直接没了，而用户完全看不出哪里错了。
///
/// 判定已交给 `data/txt_toc.dart`（12 条规则，含日/韩/英/符号标题）。
/// 保留这个函数名是因为抓取器与测试都在用它。
bool looksLikeChapterTitle(String line) => looksLikeTocTitle(line);

Future<ImportedBook> parseFile(
  PickedFile pf, {
  Set<String>? tocDisabled,
}) async {
  final bytes = await File(pf.path).readAsBytes();
  final disabled = tocDisabled == null ? null : Set<String>.of(tocDisabled);
  // 【批 40】解析（TXT 目录识别 / EPUB 解包与 HTML 抽取）放后台 isolate：
  // 大书扫描动辄几百毫秒，留在 UI isolate 会直接卡住导入页的转圈和进度。
  return Isolate.run(() => _parseBook(pf, bytes, disabled));
}

/// 内存下载和本地文件共用解析流程，已拿到的字节不必再写入临时文件。
Future<ImportedBook> parseBytes(Uint8List bytes, String fileName) =>
    Isolate.run(() => _parseBook(PickedFile('', fileName), bytes, null));

ImportedBook _parseBook(
  PickedFile pf,
  Uint8List bytes,
  Set<String>? tocDisabled,
) {
  // 后缀和内容打架时听内容的：`.txt` 里装着 EPUB（站点过滤脚本改的后缀）
  // 与 `.epub` 里装着纯文本都常见。这里只判「要不要走 EPUB 解析器」，
  // 更细的分流（PDF/漫画/文献）在 importLocalFile 入口做。
  final kind = sniffKind(bytes, tail: tailOf(bytes));
  if (kind == FileKind.pdf) {
    throw const ImportException('这个文件其实是 PDF，不能当电子书切章节。');
  }
  final asEpub = pf.ext == 'epub'
      ? kind != FileKind.txt
      : kind == FileKind.epub;
  if (asEpub) return _parseEpub(pf, bytes);
  return _parseTxt(pf, bytes, tocDisabled ?? TxtTocRules.defaultDisabled);
}

// ---------------- TXT ----------------

ImportedBook _parseTxt(
  PickedFile pf,
  Uint8List bytes,
  Set<String> tocDisabled,
) {
  var text = decodeImportText(bytes);

  var title = _stripExt(pf.name);
  var author = '';
  // 文件名常见形式：《书名》作者：xxx
  final m = _kBracketTitleRe.firstMatch(title);
  if (m != null) {
    final rest = title.substring(m.end);
    title = m.group(1)!;
    final am = _kAuthorInlineRe.firstMatch(rest);
    if (am != null) author = am.group(1)!;
  }

  // 书名/作者也常写在正文开头（下载的 TXT 常见：第一行书名，第二行作者：xxx）
  final headText = text.substring(0, text.length.clamp(0, 600));
  if (author.isEmpty) {
    final am = _kHeadAuthorRe.firstMatch(headText);
    if (am != null) author = am.group(1)!.trim();
  }
  if (title == _stripExt(pf.name)) {
    final tm = _kBracketHeadTitleRe.firstMatch(headText);
    if (tm != null) title = tm.group(1)!;
  }

  // 【v1.26.90】目录识别交给规则引擎（12 条规则 / 强弱两轮 / 间隔去重）。
  //
  // 【批 90】整本切章（扫描/评分/卷章切分/元信息剥离）优先走 Rust
  // `han_txt_split`：一次 FFI 完成，不再在 Dart 里整本拆行 + 逐章
  // `sublist.join('\n').trim()`；旧 so / 非 Android / 失败回落
  // `splitTxtChaptersDart`（仍是原 Dart 实现）。
  final parts =
      splitTxtChaptersNative(text, disabledIds: tocDisabled) ??
      splitTxtChaptersDart(text, disabledIds: tocDisabled);
  // 章节名 60 字截断留在 Dart 做（与原生返回口径统一；Dart substring 按
  // UTF-16 码元，可能有代理项边界语义，Rust UTF-8 无法表示孤立代理项）。
  final names = <String>[
    for (final n in parts.names) n.length > 60 ? n.substring(0, 60) : n,
  ];
  final bodies = List<String>.of(parts.bodies);
  // 切章过程中被丢掉的分段数（空正文 / 卷标题被剥），用于核对。
  var dropped = parts.dropped;
  final likeCount = parts.likeCount;

  if (bodies.isEmpty) {
    // 没有章节标记：按 6000 字切块，避免一次性渲染超长章节
    final clean = text.trim();
    const size = 6000;
    for (var i = 0; i * size < clean.length; i++) {
      final seg = clean.substring(
        i * size,
        ((i + 1) * size).clamp(0, clean.length),
      );
      names.add('第 ${i + 1} 部分');
      bodies.add(seg);
    }
  }

  // 无论切章结果如何，超大章强制二次切块——分页 O(N) 也经不起
  // 「一整本书一个章」这种极端输入，3 万字是安全上限。
  const maxBody = 30000;
  if (bodies.any((b) => b.length > maxBody)) {
    final names2 = <String>[];
    final bodies2 = <String>[];
    for (var i = 0; i < bodies.length; i++) {
      final body = bodies[i];
      final name = names[i];
      if (body.length <= maxBody) {
        names2.add(name);
        bodies2.add(body);
        continue;
      }
      var offset = 0;
      var part = 1;
      while (offset < body.length) {
        var end = (offset + maxBody).clamp(0, body.length);
        // 尽量在段落边界（换行处）断开
        if (end < body.length) {
          final nl = body.lastIndexOf('\n', end);
          if (nl > offset + maxBody ~/ 2) end = nl + 1;
        }
        names2.add('$name（$part）');
        bodies2.add(body.substring(offset, end).trim());
        offset = end;
        part++;
      }
    }
    names
      ..clear()
      ..addAll(names2);
    bodies
      ..clear()
      ..addAll(bodies2);
  }

  final intro = bodies.isNotEmpty
      ? bodies.first
            .replaceAll('\n', ' ')
            .substring(0, bodies.first.length.clamp(0, 120))
      : '';

  // 给用户/AI 的目录结论：认出了多少、用了哪些规则、有没有走退路。
  final baseNote = parts.ok
      ? '目录：${parts.chapterCount} 章'
            '${parts.volumeCount > 0 ? ' / ${parts.volumeCount} 卷' : ''}'
            '（规则 ${parts.ruleIds.join(', ')}'
            '${parts.weakUsed ? '，弱规则' : ''}）'
      : (parts.note ?? '目录：未识别');

  // 【入库章数核对硬闸】不静默 —— 这是本任务的核心交付之一。
  //
  // 用户报的是「AI 扒了 700 多章，入库只剩第一卷」。目录一旦没认出来，
  // 落库就是「第 1 部分 / 第 2 部分」一串 6000 字碎块，书架上看着像一本
  // 正常书（有章、能翻），但目录彻底不是书的目录。这条警告必须跟着
  // `importLocalFile` 的 message 走到用户眼前。
  //
  // 三种要报的情况：
  //  1. 目录没认出来、退化成 6000 字切块（`names` 里是「第 N 部分」）；
  //  2. 认出来了，但切出的章数比「看着像章名的行数」少一半以上（被吞章）；
  //  3. 认出过程中有分段被丢（空正文 / 卷标题），且丢得不少。
  //
  // 一律**只警告不拦截**：用户要书能读，宁可带警告。
  final warns = <String>[];
  final degraded =
      bodies.isNotEmpty && names.isNotEmpty && names.first.contains('部分');
  if (!parts.ok || degraded) {
    warns.add(
      '⚠️ 目录没认出来，已按每 6000 字切成 ${bodies.length} 部分（不是真章节）'
      '—— 让 AI 用 audit_book_chapters 核对，或重新抓取',
    );
  } else if (likeCount >= 10 && names.length * 2 < likeCount) {
    // 少了一半以上：报两个数字让用户/AI 能定位。
    warns.add(
      '⚠️ 章数对不上：TXT 里有 $likeCount 行看着像章名，实际只切出 '
      '${names.length} 章（丢了 ${likeCount - names.length} 章）'
      '—— 让 AI 用 audit_book_chapters 核对，或重新抓取',
    );
  }
  if (parts.ok && dropped > 0 && dropped * 5 >= parts.headingsLength) {
    warns.add('⚠️ 有 $dropped 个标题行没切成章（空正文或被当成卷标题剥掉）');
  }

  final tocNote = warns.isEmpty ? baseNote : '$baseNote\n${warns.join('\n')}';

  return ImportedBook(
    title: title,
    author: author,
    intro: intro,
    chapterNames: names,
    chapterBodies: bodies,
    tocNote: tocNote,
  );
}

String _stripExt(String n) {
  final i = n.lastIndexOf('.');
  return i < 0 ? n : n.substring(0, i);
}

// ---------------- EPUB ----------------

/// HTML 实体反转义（`&amp;` `&lt;` `&#39;` `&nbsp;` 这些）。
///
/// 只用 dart:convert 没有现成的，这里手写一个够用的版本：EPUB 的
/// title / description / 正文里最常见的就是这几个。
String unescape(String s) {
  if (!s.contains('&')) return s;
  var t = s
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&#39;', "'")
      .replaceAll('&ldquo;', '\u201c')
      .replaceAll('&rdquo;', '\u201d')
      .replaceAll('&mdash;', '\u2014')
      .replaceAll('&hellip;', '\u2026')
      .replaceAll('&amp;', '&');
  // 十进制 / 十六进制数字实体
  t = t.replaceAllMapped(_kNumericEntityRe, (m) {
    final hex = m.group(1)!.isNotEmpty;
    final code = int.tryParse(m.group(2)!, radix: hex ? 16 : 10);
    // 0 / 超范围 / 裸代理项会让 String.fromCharCode 抛错或产出坏字符串，
    // 这类非法数字实体按原样保留，不把整章元数据带崩。
    if (code == null ||
        code <= 0 ||
        code > 0x10FFFF ||
        (code >= 0xD800 && code <= 0xDFFF)) {
      return m.group(0)!;
    }
    try {
      return String.fromCharCode(code);
    } catch (_) {
      return m.group(0)!;
    }
  });
  return t;
}

ImportedBook _parseEpub(PickedFile pf, Uint8List bytes) {
  final files = <String, Uint8List?>{};
  final nativeEntries = nativeZipExtract(bytes);
  if (nativeEntries != null) {
    for (final e in nativeEntries) {
      files[e.name.replaceAll('\\', '/')] = e.data;
    }
  } else {
    final archive = ZipDecoder().decodeBytes(bytes, verify: false);
    for (final f in archive.files) {
      if (!f.isFile) continue;
      // 统一成相对路径、反斜杠转正斜杠：Windows 上打的包会带 `\`，
      // 直接和 OPF 里的 href 拼就对不上了。
      final name = f.name.replaceAll('\\', '/');
      final c = f.content;
      files[name] = c is Uint8List
          ? c
          : (c is List<int> ? Uint8List.fromList(c) : null);
    }
  }

  Uint8List? read(String path) => files[path];

  // 只在精确路径都没找到时建一次索引。同名图片按压缩包内的顺序尝试。
  Map<String, List<String>> indexPaths() {
    final paths = <String, List<String>>{};
    for (final path in files.keys) {
      final key = path.substring(path.lastIndexOf('/') + 1).toLowerCase();
      (paths[key] ??= []).add(path);
    }
    return paths;
  }

  late final byName = indexPaths();
  Uint8List? readByName(String name) {
    for (final path in byName[name.toLowerCase()] ?? const <String>[]) {
      final bytes = read(path);
      if (bytes != null) return bytes;
    }
    return null;
  }

  // ---- 1) container.xml 找 OPF ----
  //
  // 有些 EPUB 的 container.xml 用了命名空间前缀、属性用单引号、或者干脆
  // 缺失。三路兜底：宽松正则 → 扫所有 .opf → 扫所有 xml 里含 <package。
  var opfPath = '';
  final container = read('META-INF/container.xml');
  if (container != null) {
    final s = utf8.decode(container, allowMalformed: true);
    opfPath = _kEpubContainerRe.firstMatch(s)?.group(1) ?? '';
  }
  if (opfPath.isEmpty || !files.containsKey(opfPath)) {
    opfPath = files.keys.firstWhere(
      (k) => k.toLowerCase().endsWith('.opf'),
      orElse: () => '',
    );
  }
  if (opfPath.isEmpty) {
    // 最后兜底：任何 xml 里出现 <package 的，就是 OPF
    opfPath = files.keys.firstWhere((k) {
      final l = k.toLowerCase();
      if (!l.endsWith('.xml') && !l.endsWith('.opf')) return false;
      final raw = read(k);
      if (raw == null) return false;
      return utf8
          .decode(raw, allowMalformed: true)
          .toLowerCase()
          .contains('<package');
    }, orElse: () => '');
  }
  if (opfPath.isEmpty) throw const FormatException('EPUB 结构异常：找不到 OPF');

  final opfRaw = read(opfPath);
  if (opfRaw == null) throw const FormatException('EPUB 结构异常：OPF 读取失败');
  final opf = utf8.decode(opfRaw, allowMalformed: true);
  final opfDir = opfPath.contains('/')
      ? opfPath.substring(0, opfPath.lastIndexOf('/') + 1)
      : '';

  String tag(String t) => unescape(
    _epubTagPattern(t).firstMatch(opf)?.group(1) ?? '',
  ).trim();

  var title = tag('title');
  if (title.isEmpty) title = _stripExt(pf.name);
  final author = tag('creator');
  final introRaw = tag('description');

  // ---- 2) manifest ----
  // 属性可能用单引号、可能顺序不定，逐个属性单独抓更稳。
  final manifest = <String, ({String href, String type, String props})>{};
  for (final m in _kEpubItemRe.allMatches(opf)) {
    final t = m.group(0)!;
    String attr(String n) => _epubAttrPattern(n).firstMatch(t)?.group(1) ?? '';
    final id = attr('id');
    final href = attr('href');
    final type = attr('media-type');
    final props = attr('properties');
    if (id.isNotEmpty) manifest[id] = (href: href, type: type, props: props);
  }

  // ---- 3) spine ----
  final spine = <String>[];
  for (final m in _kEpubItemrefRe.allMatches(opf)) {
    final t = m.group(0)!;
    final ref = _kEpubIdrefRe.firstMatch(t)?.group(1) ?? '';
    if (ref.isNotEmpty) spine.add(ref);
  }
  // 没有 spine（或全部 idref 都对不上）时，退化成「按 manifest 顺序读所有 html」
  var spineIds = spine.where(manifest.containsKey).toList();
  if (spineIds.isEmpty) {
    spineIds = [
      for (final e in manifest.entries)
        if (e.value.type.contains('html') ||
            e.value.href.toLowerCase().endsWith('.htm') ||
            e.value.href.toLowerCase().endsWith('.html') ||
            e.value.href.toLowerCase().endsWith('.xhtml'))
          e.key,
    ];
  }

  final names = <String>[];
  final bodies = <String>[];
  final figures = <List<Uint8List>>[];

  for (final ref in spineIds) {
    final item = manifest[ref];
    if (item == null) continue;
    final hrefLower = item.href.toLowerCase();
    final typeOk =
        item.type.contains('html') ||
        item.type.contains('xml') ||
        hrefLower.endsWith('.htm') ||
        hrefLower.endsWith('.html') ||
        hrefLower.endsWith('.xhtml');
    if (!typeOk) continue;
    final path = _join(opfDir, item.href);
    final raw = read(path) ?? read(Uri.decodeFull(path));
    if (raw == null) continue;
    final html = utf8.decode(raw, allowMalformed: true);
    final nativeChapter = nativeEpubChapter(html);
    if (nativeChapter != null) {
      final chapterFigures = <Uint8List>[];
      final buf = StringBuffer();
      var wroteImg = false;
      for (final ch in nativeChapter.chunks) {
        if (ch is EpubNativeText) {
          buf.write(ch.text);
        } else if (ch is EpubNativeImage) {
          final imgBytes =
              _readEpubImage(read, readByName, opfDir, path, ch.src);
          if (imgBytes != null && imgBytes.isNotEmpty) {
            chapterFigures.add(imgBytes);
            buf.write('\n${imageLine('epub:${chapterFigures.length - 1}')}\n');
            wroteImg = true;
          }
        }
      }
      final text = buf
          .toString()
          .split('\n')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .join('\n');
      if (text.length < 20 && !wroteImg) continue;
      var name = nativeChapter.title;
      if (name.isEmpty) name = '第 ${names.length + 1} 章';
      if (name.length > 60) name = name.substring(0, 60);
      names.add(name);
      bodies.add(text);
      figures.add(chapterFigures);
      continue;
    }
    final doc = hp.parse(html);

    for (final bad in doc.querySelectorAll('script,style')) {
      bad.remove();
    }
    final bodyEl = doc.body ?? doc.documentElement;
    if (bodyEl == null) continue;

    // ---- 正文：块级元素之间换行，`<img>` 换成占位行 ----
    //
    // 【v1.26.7】原来这里直接把 img 标签当普通标签剥掉，插图就永久丢了。
    // 现在按出现顺序给每个 img 生成一行 `image://epub:<序号>`，与本项目
    // 既有的「图片章」约定对齐（`lib/data/chapter_images.dart`），
    // 阅读页会把它当图片段渲染。图片字节同时按顺序收进 figures。
    final chapterFigures = <Uint8List>[];
    final buf = StringBuffer();
    var wroteImg = false;

    void walk(dynamic node) {
      for (final c in node.nodes) {
        final nt = c.nodeType;
        if (nt == 3) {
          final t = c.text?.trim() ?? '';
          if (t.isNotEmpty) buf.write(t);
          continue;
        }
        if (nt != 1) continue;
        final tagName = (c.localName ?? '').toString().toLowerCase();
        if (tagName == 'img') {
          // src 可能在 src / data-src / xlink:href 上（懒加载 / SVG 包装）
          final attrs = c.attributes as Map;
          String pick(List<String> keys) {
            for (final k in keys) {
              final v = attrs[k];
              if (v != null && v.toString().trim().isNotEmpty) {
                return v.toString().trim();
              }
            }
            return '';
          }

          final src = pick(['src', 'data-src', 'xlink:href', 'href']);
          final imgBytes = src.isEmpty
              ? null
              : _readEpubImage(read, readByName, opfDir, path, src);
          if (imgBytes != null && imgBytes.isNotEmpty) {
            chapterFigures.add(imgBytes);
            buf.write('\n${imageLine('epub:${chapterFigures.length - 1}')}\n');
            wroteImg = true;
          }
          continue;
        }
        const blockish = {
          'p',
          'div',
          'br',
          'h1',
          'h2',
          'h3',
          'h4',
          'h5',
          'h6',
          'li',
          'tr',
          'section',
          'article',
          'blockquote',
          'figcaption',
        };
        if (blockish.contains(tagName)) buf.write('\n');
        walk(c);
        if (blockish.contains(tagName) && tagName != 'br' && tagName != 'tr') {
          buf.write('\n');
        }
      }
    }

    walk(bodyEl);

    final text = buf
        .toString()
        .split('\n')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .join('\n');
    // 只有图的章也要留（纯插图页），所以判空要连图一起看
    if (text.length < 20 && !wroteImg) continue;

    var name =
        doc.querySelector('h1, h2, h3')?.text.trim() ??
        doc.querySelector('title')?.text.trim() ??
        '';
    if (name.isEmpty) name = '第 ${names.length + 1} 章';
    if (name.length > 60) name = name.substring(0, 60);

    names.add(name);
    bodies.add(text);
    figures.add(chapterFigures);
  }

  if (bodies.isEmpty) {
    throw const FormatException('EPUB 里没有解析出可读章节');
  }

  // ---- 4) 封面 ----
  Uint8List? cover;
  String coverHref = '';
  for (final e in manifest.values) {
    if (e.props.contains('cover-image')) {
      coverHref = e.href;
      break;
    }
  }
  if (coverHref.isEmpty) {
    // EPUB2 常见写法：<meta name="cover" content="cover-image-id"/>
    final metaCover = _kEpubCoverMetaRe.firstMatch(opf)?.group(1) ?? '';
    if (metaCover.isNotEmpty) {
      coverHref = manifest[metaCover]?.href ?? '';
    }
  }
  if (coverHref.isEmpty) {
    for (final e in manifest.entries) {
      if (e.key.toLowerCase().contains('cover') &&
          e.value.type.startsWith('image')) {
        coverHref = e.value.href;
        break;
      }
    }
  }
  if (coverHref.isNotEmpty) {
    final raw = read(_join(opfDir, coverHref));
    if (raw != null) cover = Uint8List.fromList(raw);
  }

  final intro = unescape(introRaw.replaceAll(_kStripTagsRe, ''))
      .replaceAll(_kSpacesRe, ' ')
      .trim();

  return ImportedBook(
    title: title,
    author: author,
    intro: intro,
    chapterNames: names,
    chapterBodies: bodies,
    cover: cover,
    chapterFigures: figures,
  );
}

/// 读 EPUB 里的插图字节。
///
/// `src` 可能是：
///  - 相对路径（`../Images/a.jpg`），相对**当前文档**所在目录；
///  - 绝对包内路径（`/OEBPS/Images/a.jpg`）；
///  - `data:image/...;base64,...` 内联；
///  - `#frag`（SVG 内引用）或外链 `http(s)://`（读不到，忽略）。
Uint8List? _readEpubImage(
  Uint8List? Function(String) read,
  Uint8List? Function(String) readByName,
  String opfDir,
  String docPath,
  String src,
) {
  var s = src.trim();
  if (s.isEmpty) return null;
  if (s.startsWith('#')) return null;
  if (s.startsWith('data:')) {
    final comma = s.indexOf(',');
    if (comma < 0) return null;
    try {
      final raw = s.substring(comma + 1);
      return codec_native.nativeBase64Decode(raw) ??
          Uint8List.fromList(base64Decode(raw));
    } catch (_) {
      return null;
    }
  }
  if (s.startsWith('http://') || s.startsWith('https://')) return null;

  // 去掉锚点与查询串（`a.jpg#svgView(...)` / `a.jpg?x=1`）
  s = s.split('#').first.split('?').first;
  try {
    s = Uri.decodeFull(s);
  } catch (_) {}

  if (s.startsWith('/')) return read(s.substring(1));

  final docDir = docPath.contains('/')
      ? docPath.substring(0, docPath.lastIndexOf('/') + 1)
      : '';
  for (final base in [docDir, opfDir]) {
    final got = read(_join(base, s));
    if (got != null) return got;
  }
  // 兜底：包内任意同名文件（有些书的 href 和实际路径大小写不一致）
  return readByName(s.substring(s.lastIndexOf('/') + 1));
}

/// 解析相对路径（只在 opf 目录内拼接，够用且不引入 path 包）
String _join(String dir, String href) {
  if (href.startsWith('/')) return href.substring(1);
  final parts = <String>[];
  if (dir.isNotEmpty) {
    parts.addAll(dir.split('/').where((e) => e.isNotEmpty));
  }
  for (final seg in href.split('/')) {
    if (seg == '..') {
      if (parts.isNotEmpty) parts.removeLast();
    } else if (seg != '.' && seg.isNotEmpty) {
      parts.add(seg);
    }
  }
  return parts.join('/');
}

// ---------------- CBZ / ZIP 漫画 ----------------

class ImportedComic {
  final String title;
  final List<String> chapterNames;
  final List<List<Uint8List>> chapterImages;
  const ImportedComic({
    required this.title,
    required this.chapterNames,
    required this.chapterImages,
  });

  int get pages => chapterImages.fold(0, (s, e) => s + e.length);
}

const _imgExts = {'jpg', 'jpeg', 'png', 'webp', 'bmp', 'gif'};

bool isComicArchive(PickedFile pf) => pf.ext == 'cbz' || pf.ext == 'zip';

bool _asciiDigit(int c) => c >= 0x30 && c <= 0x39;

int _asciiLower(int c) => c >= 0x41 && c <= 0x5A ? c + 0x20 : c;

/// 文件名自然排序：数字段按数值比，避免 `p10.jpg` 排到 `p2.jpg` 前面。
/// 自然比较相等时再用原始码元兜底，保证每次导入顺序稳定。
int _naturalCompare(String a, String b) {
  var i = 0;
  var j = 0;
  while (i < a.length && j < b.length) {
    final ca = a.codeUnitAt(i);
    final cb = b.codeUnitAt(j);
    if (_asciiDigit(ca) && _asciiDigit(cb)) {
      final sa = i;
      while (i < a.length && _asciiDigit(a.codeUnitAt(i))) {
        i++;
      }
      final sb = j;
      while (j < b.length && _asciiDigit(b.codeUnitAt(j))) {
        j++;
      }
      var ai = sa;
      var bj = sb;
      while (ai < i - 1 && a.codeUnitAt(ai) == 0x30) {
        ai++;
      }
      while (bj < j - 1 && b.codeUnitAt(bj) == 0x30) {
        bj++;
      }
      final la = i - ai;
      final lb = j - bj;
      if (la != lb) return la.compareTo(lb);
      for (var k = 0; k < la; k++) {
        final c = a.codeUnitAt(ai + k).compareTo(b.codeUnitAt(bj + k));
        if (c != 0) return c;
      }
      continue;
    }
    final la = _asciiLower(ca);
    final lb = _asciiLower(cb);
    if (la != lb) return la.compareTo(lb);
    i++;
    j++;
  }
  final rest = (a.length - i).compareTo(b.length - j);
  return rest != 0 ? rest : a.compareTo(b);
}

List<ZipExtractEntry> _extractComicArchiveDart(Uint8List bytes) {
  final archive = ZipDecoder().decodeBytes(bytes);
  final out = <ZipExtractEntry>[];
  for (final f in archive.files) {
    if (!f.isFile) continue;
    final c = f.content;
    final data = c is Uint8List ? c : Uint8List.fromList(c as List<int>);
    out.add(ZipExtractEntry(f.name, data));
  }
  return out;
}

ImportedComic parseComicArchive(PickedFile pf, Uint8List bytes) {
  final entries = nativeZipExtract(bytes) ?? _extractComicArchiveDart(bytes);
  // 按所在目录分组：多文件夹的压缩包视为分话，单层视为一话
  final groups = <String, List<({String name, Uint8List data})>>{};

  for (final f in entries) {
    final path = f.name.replaceAll('\\', '/');
    if (path == '__MACOSX' ||
        path.startsWith('__MACOSX/') ||
        path.contains('/._') ||
        path.startsWith('._')) {
      continue;
    }
    final dot = path.lastIndexOf('.');
    if (dot < 0) continue;
    final ext = path.substring(dot + 1).toLowerCase();
    if (!_imgExts.contains(ext)) continue;

    final slash = path.lastIndexOf('/');
    final dir = slash < 0 ? '' : path.substring(0, slash);
    final base = path.substring(slash + 1);

    groups.putIfAbsent(dir, () => []).add((name: base, data: f.data));
  }

  if (groups.isEmpty) {
    throw const ImportException(
      '压缩包里没有图片。文本合集请解压后逐个导入；'
      'CBR / RAR 先转成 CBZ（ZIP）再传。',
    );
  }

  final dirKeys = groups.keys.toList();
  final dirOrder = codec_native.nativeNaturalSort(dirKeys);
  final dirs = dirOrder != null
      ? [for (final i in dirOrder) dirKeys[i]]
      : (dirKeys..sort(_naturalCompare));
  // 单层且图片很多 → 一本一话；多层 → 每层一话
  final List<String> names;
  final List<List<Uint8List>> images;

  List<Uint8List> sortedImages(String dir) {
    final list = groups[dir]!;
    final nameOrder = codec_native.nativeNaturalSort([
      for (final e in list) e.name,
    ]);
    if (nameOrder != null) return [for (final i in nameOrder) list[i].data];
    list.sort((a, b) => _naturalCompare(a.name, b.name));
    return [for (final e in list) e.data];
  }

  if (dirs.length == 1) {
    names = ['全一话'];
    images = [sortedImages(dirs.first)];
  } else {
    names = [];
    images = [];
    for (final d in dirs) {
      final label = d.isEmpty ? '第 ${names.length + 1} 话' : d.split('/').last;
      names.add(label);
      images.add(sortedImages(d));
    }
  }

  return ImportedComic(
    title: _stripExt(pf.name),
    chapterNames: names,
    chapterImages: images,
  );
}
