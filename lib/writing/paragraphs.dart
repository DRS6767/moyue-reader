/// 写作模块 · 段落切分（纯函数，可单测）
///
/// 【为什么正文存整篇、段落只在展示层切】
/// deepwrite 的实证：正文（`Section.body`）指向**一个** .md 文件，整篇一个
/// 字符串。段落是编辑器的概念 —— 用户/AI 说「改第 3 段」，改的是一块文字，
/// 落库仍写回整篇。把正文存成段落数组会让「改一段」变成「重建数组」，
/// 每重建一次就有一次丢字节的机会（缩进、全角空格、多余空行）。
///
/// 【硬约束：切完再拼回去必须逐字节一致】
/// 所以分隔符**只能是**两个换行 `\n\n` —— 拼回时用 `join('\n\n')` 才能原样。
/// 如果允许「空行里带空格」（`a\n \nb`）当分隔符，拼回就会把那个空格吃掉。
/// 因此这里的规则是：
///   · 只有恰好两个换行、且后面不再紧跟换行的地方才切；
///   · 连续三个以上换行（`a\n\n\nb`）切成 `["a\n", "b"]` —— 多出来的那个
///     换行留在前一段的**末尾**，而不是被吞掉；
///   · 空行里带空格/制表符的（`a\n \nb`）**不切**，整段算一段。
///     代价是这种写法在编辑器里显示成一整块，换来的是「一个字节都不丢」。
/// 用户真正会遇到的连续空行、段首段尾空格都有测试钉住。
library;

/// 一段。
class Paragraph {
  const Paragraph({
    required this.index,
    required this.text,
    required this.start,
    required this.end,
  });

  /// 段序（0 起），也是 AI 工具里 `paragraph_index` 的取值。
  final int index;

  /// **原样**的段文本（含段首段尾空格、含多出来的那个换行）。
  final String text;

  /// 在整篇正文里的起点（含）。
  final int start;

  /// 在整篇正文里的终点（不含）。
  final int end;

  /// 去掉首尾空白的版本：给界面显示、给 AI 看清单时用。
  String get display => text.trim();

  /// 这一段是不是空的（只有空白）。
  bool get isBlank => text.trim().isEmpty;

  /// 首 [maxChars] 字（不截断到半个代理对）。
  String excerpt(int maxChars) {
    final s = display;
    if (s.length <= maxChars) return s;
    var cut = maxChars;
    // 别把 emoji 的代理对切成半个。
    if (cut > 0 && _isHighSurrogate(s.codeUnitAt(cut - 1))) cut -= 1;
    return '${s.substring(0, cut)}…';
  }

  static bool _isHighSurrogate(int c) => c >= 0xD800 && c <= 0xDBFF;

  @override
  String toString() => 'Paragraph($index, ${text.length}B)';
}

/// 分隔符：恰好两个换行。
const String kParagraphSeparator = '\n\n';

/// 把整篇正文切成段落块。
///
/// 不做任何修改直接 `map((p) => p.text).join('\n\n')` 必须与原文逐字节一致。
List<Paragraph> splitParagraphs(String body) {
  if (body.isEmpty) return <Paragraph>[];
  final out = <Paragraph>[];
  final n = body.length;
  var start = 0;
  var i = 0;
  while (i + 1 < n) {
    final isSep =
        body.codeUnitAt(i) == 0x0A &&
        body.codeUnitAt(i + 1) == 0x0A &&
        // 后面还跟着换行 = 连续空行，留给前一段的末尾，不在这里切。
        (i + 2 >= n || body.codeUnitAt(i + 2) != 0x0A);
    if (isSep) {
      out.add(
        Paragraph(
          index: out.length,
          text: body.substring(start, i),
          start: start,
          end: i,
        ),
      );
      i += 2;
      start = i;
      continue;
    }
    i++;
  }
  out.add(
    Paragraph(
      index: out.length,
      text: body.substring(start),
      start: start,
      end: n,
    ),
  );
  return out;
}

/// 只替换第 [index] 段，其余部分**逐字节不变**。
///
/// [index] 越界抛 [RangeError]：静默不动会让调用方以为改成功了。
String replaceParagraph(String body, int index, String newText) {
  final ps = splitParagraphs(body);
  if (index < 0 || index >= ps.length) {
    throw RangeError.range(
      index,
      0,
      ps.isEmpty ? 0 : ps.length - 1,
      'paragraph_index',
    );
  }
  final p = ps[index];
  return '${body.substring(0, p.start)}$newText${body.substring(p.end)}';
}

/// 删除第 [index] 段（连同它后面那个分隔符），其余逐字节不变。
String deleteParagraph(String body, int index) {
  final ps = splitParagraphs(body);
  if (index < 0 || index >= ps.length) {
    throw RangeError.range(
      index,
      0,
      ps.isEmpty ? 0 : ps.length - 1,
      'paragraph_index',
    );
  }
  final p = ps[index];
  if (ps.length == 1) return '';
  if (index == ps.length - 1) {
    // 最后一段：把前一段末尾的分隔符一起删掉。
    return body.substring(0, ps[index - 1].end);
  }
  return body.substring(0, p.start) + body.substring(ps[index + 1].start);
}

/// 在某段后面插入新段，其余逐字节不变。
String insertParagraphAfter(String body, int index, String newText) {
  final ps = splitParagraphs(body);
  if (ps.isEmpty) return newText;
  if (index < 0 || index >= ps.length) {
    throw RangeError.range(index, 0, ps.length - 1, 'paragraph_index');
  }
  final p = ps[index];
  return '${body.substring(0, p.end)}$kParagraphSeparator$newText${body.substring(p.end)}';
}

/// 给 AI 看的段落清单（带段序号，每条截断到 [maxChars] 字）。
///
/// 段序号是 [splitParagraphs] 的**原始下标**，空段跳过但编号不乱 ——
/// AI 拿到的编号能直接喂给 [replaceParagraph]。
String paragraphOutline(String body, {int maxChars = 80}) {
  final ps = splitParagraphs(body);
  if (ps.isEmpty) return '（空正文，还没有任何段落）';
  final b = StringBuffer();
  var shown = 0;
  for (final p in ps) {
    if (p.isBlank) continue;
    shown++;
    b.writeln('[${p.index}] ${p.excerpt(maxChars)}');
  }
  if (shown == 0) return '（正文只有空白，还没有实质段落）';
  return b.toString();
}

/// 段数（含空段，AI 的序号空间就是它）。
int paragraphCount(String body) => splitParagraphs(body).length;
