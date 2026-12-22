/// 正文里"裸 URL"的识别与切分（阅读器与 AI 回复渲染共用）。
///
/// 模型/来源常直接贴 `https://…` 而不写成 Markdown 链接；抓书时写进正文首页
/// 的来源地址也是裸 URL。要让它能点，先把一段文字按 URL 切成「普通文字 /
/// 链接」若干段，由各自的渲染层决定怎么画、怎么挂点击。
library;

/// 一段被 [splitUrlSegments] 切出来的文字：要么是普通文字，要么是一条链接。
class UrlSegment {
  final String text;
  final bool isLink;
  const UrlSegment(this.text, {required this.isLink});
}

/// 裸 URL 识别：http(s) 开头，直到空白 / 英引号 / 中文标点 / CJK 字符为止。
final RegExp _bareUrlRe = RegExp(
  r'''https?://[^\s<>"'）】〉」』，。；：！？、\u4e00-\u9fff]+''',
  caseSensitive: false,
);
final RegExp _trailingUrlPunctRe = RegExp(r'''[.,;:!?)\]}>]+$''');
final RegExp _hasHttpRe = RegExp('http', caseSensitive: false);
final RegExp _httpSchemeRe = RegExp('https?://', caseSensitive: false);

/// 把一段文本按"裸 URL"切成若干 [UrlSegment]。
///
/// 规则：URL 结尾的 `.,;:!?)]}` 这类标点不算进链接（中文句号已被字符类排除，
/// 英文句号靠这里剥掉）；结果短于 9 个字符（`http://x`）不当链接，避免误伤。
List<UrlSegment> splitUrlSegments(String text) {
  if (text.isEmpty || !_hasHttpRe.hasMatch(text)) {
    return [UrlSegment(text, isLink: false)];
  }
  final out = <UrlSegment>[];
  var last = 0;
  for (final m in _bareUrlRe.allMatches(text)) {
    var url = m.group(0)!;
    url = url.replaceFirst(_trailingUrlPunctRe, '');
    if (url.length < 9) continue;
    if (m.start > last) {
      out.add(UrlSegment(text.substring(last, m.start), isLink: false));
    }
    out.add(UrlSegment(url, isLink: true));
    last = m.start + url.length;
  }
  if (last < text.length) {
    out.add(UrlSegment(text.substring(last), isLink: false));
  }
  return out.isEmpty ? [UrlSegment(text, isLink: false)] : out;
}

/// 这段文字里有没有可点的 http(s) 链接（给渲染层做"要不要走富文本"的快速判断）。
bool containsUrl(String text) => _httpSchemeRe.hasMatch(text);
