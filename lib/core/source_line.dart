/// 抓来的书：正文首页那行「本书抓取自 …」。
///
/// 【用户的原话】「爬取的书籍，让AI在书本内容的第一页的前面写上来源的网址地址，
/// 可点进去的网址那个指向那个网站书籍详情页」。
///
/// 放在**第 1 章正文的最前面**，而不是书的元信息里：
///   · 它随书走 —— 导出成 EPUB / TXT、分享给别人、换设备，来源都还在；
///   · 阅读器本来就把正文里的裸 URL 画成可点链接，不用另做一套 UI；
///   · 书的元信息（`Book.sourceUrl2`）是给程序用的，用户翻到第一页也看不到。
///
/// 格式只两段：`本书抓取自 <来源名> <详情页地址>`。地址必须是**裸 URL 结尾**，
/// `splitUrlSegments` 才能把整条切出来（中文、标点都会被它当作 URL 的边界）。
library;

/// 来源行的开头。判断「这行是不是来源行」只看它 —— 换了来源名 / 地址也认得出。
const String kSourceLinePrefix = '本书抓取自';

/// 组一行来源说明。两段都可能缺：名字缺就只留地址，地址缺就什么都不写。
String sourceLineOf({required String sourceName, required String url}) {
  final u = url.trim();
  final n = sourceName.trim();
  if (u.isEmpty) return '';
  return n.isEmpty ? '$kSourceLinePrefix $u' : '$kSourceLinePrefix $n $u';
}

/// 这行是不是来源行（重抓 / 换源时用来剥离，避免叠成好几行）。
bool isSourceLine(String line) {
  final t = line.trim();
  return t.startsWith(kSourceLinePrefix) && t.length < 400;
}

/// 正文开头是不是已经有来源行了。
bool startsWithSourceLine(String body) {
  final t = body.trimLeft();
  if (!t.startsWith(kSourceLinePrefix)) return false;
  final nl = t.indexOf('\n');
  return isSourceLine(nl < 0 ? t : t.substring(0, nl));
}

/// 去掉正文里所有来源行（只在开头几行里找 —— 正文中间同名的一行算剧情）。
String stripSourceLines(String body) {
  if (!body.contains(kSourceLinePrefix)) return body;
  // 只扫描开头最多 3 行，不 split 整章正文（正文里恰好出现前缀时，以前
  // 会白拷贝整章再拼回去）。
  var cut = 0;
  var start = 0;
  final n = body.length;
  while (cut < 3 && start < n) {
    var end = body.indexOf('\n', start);
    if (end < 0) end = n;
    final line = body.substring(start, end);
    if (!isSourceLine(line)) break;
    cut++;
    start = end < n ? end + 1 : n;
  }
  if (cut == 0) return body;
  return body.substring(start).trimLeft();
}

/// 把来源行放到正文最前面。已有旧来源行会被**替换**，不会叠加。
String withSourceLine(String body, String line) {
  if (line.trim().isEmpty) return stripSourceLines(body);
  final bare = stripSourceLines(body);
  return bare.isEmpty ? line : '$line\n\n$bare';
}
