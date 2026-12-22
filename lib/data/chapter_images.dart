/// 正文里「这一章是图片」的表示约定。
///
/// 少数书源的部分章节不给文本，只给一整页排好版的服务端图片 ——
/// 刺猬猫的 VIP 章就是这样：文本接口直接回 `400002 此章节需图片化`，
/// 正文只能在浏览器里拼出来（实测一页 871×1874、115 KB）。
///
/// 阅读器、缓存、听书都按「一行一段的纯文本」处理正文，为此**不新建章节类型**，
/// 而是沿用同一份 `List<String>`：图片章就是**唯一一行** `image://<标记>`。
///
/// 【标记里为什么不是 base64】
/// 早期版本把整页 PNG base64 后塞进这一行。后果是正文缓存被撑到几百兆、
/// 导出/分享/朗读三条链路都按纯文本处理，115 KB 的 base64 会被当成正文念出来。
/// 现在 PNG 由 [AppState.writeCached] 在落盘时分离到
/// `files/chapters/img/<bookKey>_<index>/`，正文里只留一行极短的引用。
///
/// 标记的内容 **不做语义约定**：可以是章号，也可以是页号，
/// 阅读器一律按「本章的图在 img 目录里，按文件名数字顺序取」来渲染。
library;

import 'dart:convert';

import '../core/codec_native.dart' as codec_native;

/// 图片章正文行的前缀。
const String kImageLinePrefix = 'image://';

/// 造一行图片标记。[tag] 只用于人读日志，渲染不依赖它。
String imageLine([String tag = '']) => '$kImageLinePrefix$tag';

/// 这一段是不是图片章。
bool isImageLine(String line) => line.startsWith(kImageLinePrefix);

/// 正文里有没有图片段。
bool hasImageLine(List<String> lines) => lines.any(isImageLine);

/// 加载正文时判一次。繁简转换不改图片标记，只有替换原文才需要重算。
enum ChapterImageLayout {
  text,
  mixed,
  imageOnly;

  static ChapterImageLayout of(List<String> lines) {
    if (!hasImageLine(lines)) return text;
    return lines.length == 1 ? imageOnly : mixed;
  }
}

/// 取出标记后面的内容（可能是章号，也可能是旧缓存里遗留的 base64）。
String imageLineTag(String line) =>
    isImageLine(line) ? line.substring(kImageLinePrefix.length) : '';

/// 标记的「章」部分：同一章的多张图共用一个前缀。
///
/// 两种标记形态并存：
/// - 纯图片章 `image://107297359`（刺猬猫图片化章节，一章一页）——没有冒号，
///   整串就是章键；
/// - 混排章 `image://wk1234_567:3`（轻小说文库 / EPUB 正文中间夹的插图）——
///   冒号后是该图在章内的序号，冒号前是章键。
///
/// 章键的作用是给 [PendingChapterImages] 当索引：那里的表是全局的，
/// 用章内序号当键会让不同章节的 `:0` 互相顶掉，下载并发时必错。
String imageGroupKey(String tag) {
  final i = tag.lastIndexOf(':');
  return i > 0 ? tag.substring(0, i) : tag;
}

/// 标记里的图序号；解析不出返回 null。
///
/// 阅读页按这个序号去 `app.readChapterImages` 的结果里取第几张
/// （那个列表按文件名数字排序，与落盘时的下标一一对应）。
int? imageLineIndex(String line) {
  if (!isImageLine(line)) return null;
  final tag = imageLineTag(line);
  final i = tag.lastIndexOf(':');
  return int.tryParse(i >= 0 ? tag.substring(i + 1) : tag.trim());
}

/// 把正文里的 `image://<旧序号>` 按 [remap] 换成 `image://<key>:<新序号>`。
///
/// 取图可能失败（链接失效 / 站点限流），失败的图不能留一个永远空白的占位，
/// 因此没出现在 [remap] 里的标记行整行删掉；位置顺序保持不变。
List<String> remarkImageLines(
  List<String> lines,
  Map<int, int> remap,
  String key,
) {
  final out = <String>[];
  for (final line in lines) {
    if (!isImageLine(line)) {
      out.add(line);
      continue;
    }
    final idx = imageLineIndex(line);
    final to = idx == null ? null : remap[idx];
    if (to == null) continue;
    out.add(imageLine('$key:$to'));
  }
  return out;
}

/// 标记后面是不是**整页 base64**（旧缓存里遗留的形态）。
///
/// 判据是长度：章号是数字串（几位到十几位），base64 的 PNG 至少几十 KB。
/// 不按「是否合法 base64」判，因为章号本身也是合法 base64 字符集，
/// 只有长度能可靠区分。
bool imageLineHoldsBase64(String line) =>
    isImageLine(line) && imageLineTag(line).length > 4096;

/// 把旧缓存里的 base64 图片段解出来；不是这种形态返回空。
List<int> imageLineBytes(String line) {
  if (!imageLineHoldsBase64(line)) return const [];
  final tag = imageLineTag(line);
  final native = codec_native.nativeBase64Decode(tag);
  if (native != null) return native;
  try {
    return base64Decode(tag);
  } catch (_) {
    return const [];
  }
}

/// 书源适配器取到图、正文还没落盘之间的**中转站**。
///
/// 【为什么需要】
/// 取正文的函数签名是 `Future<List<String>> loadContent(Chapter, BookSource)`，
/// 它只认「一行一段的文本」，拿不到 `ShelfItem` / 章节下标，因此没法自己
/// 把 PNG 存进 `files/chapters/img/<bookKey>_<index>/`。
/// 又不能把 115 KB 图片塞进返回的字符串（那正是要避免的）。
///
/// 所以适配器把图放在这里，返回一行 [imageLine]，键用章节 id；
/// `AppState.writeCached()` 落盘时按这一行的标记取回来，写到对应目录。
///
/// 只存最近几章的图：下载是并发跑多章的，但这个量级（单页几百 KB）
/// 不会撑爆内存；超出上限按先进先出丢掉最旧的，反正那种情况本来就
/// 说明没人来取（进程被杀 / 换源重试）。
class PendingChapterImages {
  PendingChapterImages._();

  static const int _maxEntries = 8;

  static final Map<String, List<List<int>>> _store = {};

  /// 存入一章的图（一页一张）。
  static void put(String tag, List<List<int>> pages) {
    if (tag.isEmpty || pages.isEmpty) return;
    _store.remove(tag);
    _store[tag] = pages;
    while (_store.length > _maxEntries) {
      _store.remove(_store.keys.first);
    }
  }

  /// 取走一章的图（取完即删，避免同一张图重复落盘）。
  static List<List<int>>? take(String tag) {
    if (tag.isEmpty) return null;
    return _store.remove(tag);
  }

  static void clear() => _store.clear();

  /// 当前暂存了多少章（测试用）。
  static int get pendingCount => _store.length;
}
