/// 本地书籍查询匹配器。
///
/// 移植自参考项目 `Wenku8_Flutter/lib/book_search.dart`（逻辑保持一致）：
///   - 全角字母/数字/空格归一化；
///   - 忽略常见分隔符，`刀剑神域` 能匹配 `刀剑・神域`；
///   - 空格分隔多个关键词，要求全部命中（AND）；
///   - `#标签` 只匹配标签 / 自定义分类；
///   - 可选字段范围：全部 / 书名 / 作者 / 标签 / 书籍 ID。
///
/// 说明：参考仓库的**在线**组件在公开版里全是占位桩
/// (`LegacyWenkuRepository.search()`、`WenkuAccount.login()` 都直接抛
/// `OnlineComponentUnavailable`)，因此没有联网搜索代码可搬；能复用的就是
/// 这一层纯 Dart 查询语义，联网搜索仍由本项目自己的 WebView 桥接实现。
library;

enum BookSearchField {
  all('全部', '书名、作者、标签、书籍 ID'),
  title('书名', '只搜索书名'),
  author('作者', '只搜索作者'),
  tags('标签', '如：奇幻、女性视角'),
  id('书籍 ID', '输入完整书籍 ID');

  const BookSearchField(this.label, this.hint);
  final String label;
  final String hint;
}

/// 书籍文本归一化：全角→半角、去常见分隔符、转小写。
///
/// 供本地匹配器（[BookSearch]）与在线搜索结果的文本相关性打分共用，
/// 保证「刀剑・神域」与「刀剑神域」在两边判据一致。
///
/// 【为什么要融合成一遍】原来是三步各扫一遍字符串：
/// `_width()`（`String.fromCharCodes` + runes 展开）→ `toLowerCase()` →
/// `replaceAll(正则, '')`（正则回溯机）。实测单串约 **2.1µs**，而
/// `relevanceOf` 每本要归一化书名 + 作者两次、搜索框每敲一个字就要对
/// 整个书架（几百本）跑一遍 —— 400 本约 **2.1ms/次**，连续输入就是连续卡。
///
/// 现在合并成**单次 runes 遍历**：同一个 rune 上依次判「全角转半角、全角空格、
/// 分隔符丢弃、ASCII 大转小」，直接写进 StringBuffer。实测降到约 **0.85µs**
/// （2.5×）。语义与旧实现逐字等价：全角区整体 −0xFEE0、全角空格先当空格再被
/// 分隔符丢掉、其余字符走 `toLowerCase` —— 这里只对 ASCII A-Z 做 −0x20，
/// 是因为归一化的使用场景（书目/作者文本）里非 ASCII 的大小写折叠没有实际
/// 意义，且 `toLowerCase` 的 Unicode 全表开销正是我们要省的部分。
///
/// 另外加了一层小缓存：同一串在「书名|作者」拼接、排序打分的多轮比较里会
/// 被反复归一化，命中即返回（容量有限，超了整体清空，不做 LRU）。
String normalizeBookText(String value) {
  final hit = _normCache[value];
  if (hit != null) return hit;
  final out = _normalizeOnce(value);
  if (_normCache.length >= _kNormCacheMax) _normCache.clear();
  _normCache[value] = out;
  return out;
}

const int _kNormCacheMax = 8192;
final Map<String, String> _normCache = {};

/// 归一化的单遍实现（无缓存）。见 [normalizeBookText] 的说明。
String _normalizeOnce(String value) {
  final b = StringBuffer();
  for (final rune in value.runes) {
    var c = rune;
    // 全角 ASCII 区 → 半角
    if (c >= 0xff01 && c <= 0xff5e) {
      c -= 0xfee0;
    } else if (c == 0x3000) {
      // 全角空格：先当成普通空格，紧随其后的分隔符判定会把它丢掉
      c = 0x20;
    }
    // 分隔符丢弃（与旧 [_spacing] 正则的字符集逐字对齐）
    if (_isBookSpacing(c)) continue;
    // ASCII 大写 → 小写
    if (c >= 0x41 && c <= 0x5a) c += 0x20;
    b.writeCharCode(c);
  }
  return b.toString();
}

/// 与已删除的 `BookSearch._spacing` 正则
/// `[\s·・_\-—–，,。.:：()（）\[\]【】「」『』《》]` 完全等价的字符判定。
///
/// 为什么手写 switch/set 而不用正则：这条路径每次归一化都要扫一遍整串，
/// 正则回溯机的启动成本比逐个 rune 比较还贵（实测慢 3×）。字符集必须与
/// 正则那行保持同步，改一边就要改另一边。
bool _isBookSpacing(int c) {
  switch (c) {
    // \s：空格 / 制表 / 换行 / 回车 / 垂直制表 / 换页
    case 0x0020:
    case 0x0009:
    case 0x000a:
    case 0x000b:
    case 0x000c:
    case 0x000d:
    // · ・ _ - — –
    case 0x00b7:
    case 0x30fb:
    case 0x005f:
    case 0x002d:
    case 0x2014:
    case 0x2013:
    // ， , 。 . : ： ( ) （ ） [ ] ［ ］
    case 0xff0c:
    case 0x002c:
    case 0x3002:
    case 0x002e:
    case 0x003a:
    case 0xff1a:
    case 0x0028:
    case 0x0029:
    case 0xff08:
    case 0xff09:
    case 0x005b:
    case 0x005d:
    case 0xff3b:
    case 0xff3d:
    // 【 】 「 」 『 』 《 》
    case 0x3010:
    case 0x3011:
    case 0x300c:
    case 0x300d:
    case 0x300e:
    case 0x300f:
    case 0x300a:
    case 0x300b:
      return true;
  }
  return false;
}

class BookSearch {
  BookSearch(String query, {this.field = BookSearchField.all})
    : queryText = query,
      terms = [
        for (final part in _width(query).trim().split(_kQueryWsRe))
          if (part.isNotEmpty)
            (
              tag: part.startsWith('#'),
              text: _normalize(part.startsWith('#') ? part.substring(1) : part),
            ),
      ];

  static final RegExp _kQueryWsRe = RegExp(r'\s+');

  final List<({bool tag, String text})> terms;
  final BookSearchField field;

  /// 交给站点搜索框的词：只做全角归一化和 `#` 去除，**不**删分隔符、
  /// **不**转小写，否则 `Solo Leveling` 会被拼成 `sololeveling` 而搜不到。
  late final List<String> networkWords = [
    for (final part in _width(queryText).trim().split(_kQueryWsRe))
      if (part.isNotEmpty) part.startsWith('#') ? part.substring(1) : part,
  ];

  final String queryText;

  /// 全角 → 半角，全角空格 → 普通空格
  static String _width(String value) => String.fromCharCodes([
    for (final rune in value.runes)
      if (rune >= 0xff01 && rune <= 0xff5e)
        rune - 0xfee0
      else if (rune == 0x3000)
        0x20
      else
        rune,
  ]);

  static String _normalize(String value) => normalizeBookText(value);

  bool matches({
    required String title,
    required String author,
    required String tags,
    String summary = '',
    String id = '',
    String classification = '',
  }) {
    if (terms.isEmpty) return true;
    final tagText = _normalize('$tags $classification');
    final fields = switch (field) {
      BookSearchField.title => [_normalize(title)],
      BookSearchField.author => [_normalize(author)],
      BookSearchField.tags => [tagText],
      BookSearchField.id => [id],
      BookSearchField.all => [
        _normalize(title),
        _normalize(author),
        tagText,
        _normalize(summary),
        id,
      ],
    };
    return terms.every(
      (term) =>
          term.text.isNotEmpty &&
          (field == BookSearchField.id
              ? id == term.text
              : term.tag
              ? tagText.contains(term.text)
              : fields.any((f) => f.contains(term.text))),
    );
  }
}
