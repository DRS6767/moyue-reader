/// go-novel-dl 站点适配器（Dart 移植）。
///
/// 事实来源：/d/_ref/go-novel-dl/internal/site/*.go。
/// 每个站点的 URL / 选择器 / 请求头 / 登录策略都照原项目适配器逐条移植，
/// 不再用「dl h3 a / #list dd / #content」那一套通用猜测模板——那套模板
/// 只有笔趣阁系能对上，其余站点搜到也点不开、点开也取不到正文。
///
/// 与原项目一致的关键点：
///  1. Cookie 不是全局附加的；只有原项目里真正用 Cookie 的站点才在对应步骤带。
///     搜索页一律不带，避免登录态把搜索页变成风控页。
///  2. 详情页 / 目录页 / 正文页可能是三个不同域名（SF 尤其明显），不能把
///     搜索结果里的 href 直接拿来当正文页。
///  3. 搜索结果里的 ID 是原项目 ResolveURL 认识的那个 ID，不是整条 URL。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart' as crypto;
import 'package:fast_gbk/fast_gbk.dart';
import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;

import '../core/codec_native.dart' as codec_native;
import 'biquge345_native.dart';
import 'chapter_error.dart';
import 'chapter_images.dart';
import 'ciweimao_api.dart';
import 'css_matcher.dart';
import 'cwm_image.dart';
import 'go_clean_native.dart';
import 'go_extra_native.dart';
import 'go_html_native.dart';
import 'sf_app_api.dart';
import 'fanqie_crypto.dart';
import 'go_web_channel.dart';
import 'models.dart';
import 'net.dart';
import 'renren_api.dart';
import 'search_compat.dart';
import 'search_filter.dart';
import 'source_cookies.dart';

const String kGoDesktopUA =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/136.0.0.0 Safari/537.36';
const String kGoMobileUA =
    'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36';

// 预编译正则：目录/搜索结果/正文常常逐链接或逐行循环，不能在里面现编 RegExp。
final RegExp _goRe1 = RegExp(r'\s+');
final RegExp _goRe2 = RegExp(r'/(?:Novel|b|i)/(\d+)');
final RegExp _goRe3 = RegExp(r'/c/(\d+)');
final RegExp _goRe4 = RegExp(r'^sfapp://chap/(\d+)');
final RegExp _goRe5 = RegExp(r'^\d+$');
final RegExp _goRe6 = RegExp(r'/Novel/(\d+)');
final RegExp _goRe7 = RegExp(r'^综合信息：');
final RegExp _goRe8 = RegExp(r'^\[[^\]]*\]\s*');
final RegExp _goRe9 = RegExp(r'^//');
final RegExp _goRe10 = RegExp(r'/?$');
final RegExp _goRe11 = RegExp(r'index_(\d+)\.html');
final RegExp _goRe12 = RegExp(r'\.html$');
final RegExp _goRe13 = RegExp(r'/book/(\d+)');
final RegExp _goRe14 = RegExp(r'/chapter/(\d+)/(\d+)\.html');
final RegExp _goRe15 = RegExp(r'[（(]\s*第\s*\d+\s*/\s*\d+\s*页\s*[)）]');
final RegExp _goRe16 = RegExp(r'/shu/(\d+)\.html');
final RegExp _goRe17 = RegExp(r'^上传[:：]\s*');
final RegExp _goRe18 = RegExp(r'更新[:：].*$');
final RegExp _goRe19 = RegExp(r'/yuedu/(\d+_\d+)\.html');
final RegExp _goRe20 = RegExp(r'/book/\d+\.html');
final RegExp _goRe21 = RegExp(r'/book/(\d+)/(\d+)\.html');
final RegExp _goRe22 = RegExp(r'^/book/(\d+)/?$');
final RegExp _goRe23 = RegExp(r'^/book/\d+_\d+/$');
final RegExp _goRe24 = RegExp(r'^/book/(\d+)/([A-Za-z0-9]+)(?:_\d+)?\.html$');
final RegExp _goRe25 = RegExp(r'^/(\d+)\.html$');
final RegExp _goRe26 = RegExp(r'^/(\d+)_(\d+)\.html$');
final RegExp _goRe27 = RegExp(r'<p[^>]*>(.*?)</p>', caseSensitive: false, dotAll: true);
final RegExp _goRe28 = RegExp(r'<[^>]+>', caseSensitive: false, dotAll: true);
final RegExp _goRe29 = RegExp(r'VIP|充值|点券|立即抢充|手机客户端|飞卢小说网', caseSensitive: false);
final RegExp _goRe30 = RegExp(r'''(?:let|var|const)\s+token\s*=\s*["']([^"']+)["']''');
final RegExp _goRe31 = RegExp(r'^/read/(\d+)/?$');
final RegExp _goRe32 = RegExp(r'/read/(\d+)');
final RegExp _goRe33 = RegExp(r'^/book/(\d+)/(\d+)\.html$');
final RegExp _goRe34 = RegExp(r'/novelbooks/(\d+)');
final RegExp _goRe35 = RegExp(r'^作者[:：]\s*');
final RegExp _goRe36 = RegExp(r'\?(\d+)');
final RegExp _goRe37 = RegExp(r'\d+');
final RegExp _goRe38 = RegExp(r'/read/(\d+)/');
final RegExp _goRe39 = RegExp(r'''["']([^"']+)["']\s*\.split\s*\(\s*["']\s*,\s*["']\s*\)''');
final RegExp _goRe40 = RegExp(r'%2f(\d)%');
final RegExp _goRe41 = RegExp(r'^/novel/(\d+)\.html$');
final RegExp _goRe42 = RegExp(r'^\d+\.\s*');
final RegExp _goRe43 = RegExp(r'^/book/(\d+)/([^/.]+)\.html$');
final RegExp _goRe44 = RegExp(r'/novel/(\d+)\.html');
final RegExp _goRe45 = RegExp(r'[.。…]');
final RegExp _goRe46 = RegExp(r'^/book/(\d+)/(\d+)(?:/\d+)?/$');
final RegExp _goRe47 = RegExp(r"location\.href='([^']+)'");
final RegExp _goRe48 = RegExp(r'^/book/(\d+)/(\d+)/(\d+)/?$');
final RegExp _goRe49 = RegExp(r'^/book/(\d+)/(\d+)/(\d+)(?:_(\d+))?\.html$');
final RegExp _goRe50 = RegExp(r'^/book/(\d+)/(\d+)/(\d+)/$');
final RegExp _goRe51 = RegExp(r'(\d+)\.html$');
final RegExp _goRe52 = RegExp(r'_\d+\.html$');
final RegExp _goRe53 = RegExp(r'/(?:novel|title)/(\d+)');
final RegExp _goRe54 = RegExp(r'/(?:story|chapter|novel)/\d+');
final RegExp _goRe55 = RegExp(r'/chapter/(\d+)');
final RegExp _goRe56 = RegExp(r'^/detail/(\d+)\.html$');
final RegExp _goRe57 = RegExp(r'^/forum/(\d+)/(\d+)\.html$');
final RegExp _goRe58 = RegExp(r'^https?://[^/]+');
final RegExp _goRe59 = RegExp(r'/(\d+)(?:\.html|/|$)');
final RegExp _goRe60 = RegExp(r'/book/(\d+)\.html');
final RegExp _goRe61 = RegExp(r'^/chapter/(\d+)/(\d+)\.html$');
final RegExp _goRe62 = RegExp(r'/book-detail/(\d+)');
final RegExp _goRe63 = RegExp(r'/book-read/(\d+)/(\d+)');
final RegExp _goRe64 = RegExp(r'[,;；\r\n\t]');
final RegExp _goRe65 = RegExp(r'^/book/(\d+)/(\d+)/?$');
final RegExp _goRe66 = RegExp(r'/book/(\d+)/(\d+)');
final RegExp _goRe67 = RegExp(r'^[^(]+\((.*)\)\s*;?\s*$', multiLine: true);
final RegExp _goRe68 = RegExp(r'^/book/(\d+)\.htm$');
final RegExp _goRe69 = RegExp(r'^作者[:： ]+');
final RegExp _goRe70 = RegExp(r'[/：:]');
final RegExp _goRe71 = RegExp(r'^简介[:： ]+');
final RegExp _goRe72 = RegExp(r'/book/(\d+)\.htm');
final RegExp _goRe73 = RegExp(r'^\./');
final RegExp _goRe74 = RegExp(r'\.htm$');
final RegExp _goRe75 = RegExp(r'^/b_d_\d+\.html$');
final RegExp _goRe76 = RegExp(r'^/b_d_(\d+)\.html$');
final RegExp _goRe77 = RegExp(r'^最新：');
final RegExp _goRe78 = RegExp(r'bookId=(\d+)');
final RegExp _goRe79 = RegExp(r'^/book/(\d+)');
final RegExp _goRe80 = RegExp(r'^//m\.qidian\.com/chapter/(\d+)/0');
final RegExp _goRe81 = RegExp(r'^/chapter/(\d+)/0');
final RegExp _goRe82 = RegExp(r'^(\d+)$');
final RegExp _goRe83 = RegExp(r'^作者：');
final RegExp _goRe84 = RegExp(r'[^/]+/?$');
final RegExp _goRe85 = RegExp(r'/chapter/(\d+)/(\d+)');
final RegExp _goRe86 = RegExp(r'在线阅读$');
final RegExp _goReDollarSlash = RegExp(r'/$');

/// 抓一页。默认不带用户自己录的 Cookie —— 是否带由每个站点按原项目决定。
Future<FetchResult> goFetch(
  String url, {
  String? referer,
  Map<String, String>? headers,
  bool cookie = false,
  String ua = kGoDesktopUA,
  Duration timeout = const Duration(seconds: 16),
}) async {
  final h = <String, String>{
    'User-Agent': ua,
    'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8',
    'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
    'Cache-Control': 'no-cache',
  };
  if (headers != null) h.addAll(headers);
  return Net.get(
    url,
    headers: h,
    referer: referer,
    cookies: cookie,
    timeout: timeout,
  );
}

Document goDoc(String markup) =>
    html_parser.parse(markup.isEmpty ? '<html></html>' : markup);

/// 选 root 下所有匹配元素。走 [CssMatcher]（选择器解析结果缓存 + 直接遍历，
/// 不重复 parse selector、也不再把 querySelectorAll 的结果整份复制一遍）。
List<Element> goAll(Node root, String css) => CssMatcher.selectAll(root, css);

/// 只取第一个匹配元素（命中即停，不扫完整棵 DOM、不物化完整结果列表）。
Element? goFirst(Node root, String css) => CssMatcher.selectFirst(root, css);

/// 按 id 取第一个后代元素。直接深度优先找 `attributes['id']`：
/// 旧实现每次 `querySelectorAll('[id]')` 全树收集所有带 id 元素再逐个比对。
Element? goById(Node root, String id) {
  final stack = <Node>[root];
  while (stack.isNotEmpty) {
    final cur = stack.removeLast();
    if (!identical(cur, root) &&
        cur is Element &&
        cur.attributes['id'] == id) {
      return cur;
    }
    final nodes = cur.nodes;
    for (var i = nodes.length - 1; i >= 0; i--) {
      final c = nodes[i];
      if (c is Element) stack.add(c);
    }
  }
  return null;
}

bool goHasClass(Element e, String cls) => CssMatcher.hasClass(e, cls);

Iterable<Element> goWithClass(Node root, String cls) =>
    goAll(root, '[class]').where((e) => goHasClass(e, cls));

String goAttr(Element? e, String name) => (e?.attributes[name] ?? '').trim();

/// ECMAScript `\s`（Dart RegExp 实测：不含 U+0085），与 `_goRe1` 同口径。
bool _isJsSpaceUnit(int u) =>
    (u >= 0x09 && u <= 0x0D) ||
    u == 0x20 ||
    u == 0xA0 ||
    u == 0x1680 ||
    (u >= 0x2000 && u <= 0x200A) ||
    u == 0x2028 ||
    u == 0x2029 ||
    u == 0x202F ||
    u == 0x205F ||
    u == 0x3000 ||
    u == 0xFEFF;

/// Dart `String.trim` 的空白集（含 U+0085 / U+FEFF）。
bool _isDartTrimUnit(int u) => _isJsSpaceUnit(u) || u == 0x85;

/// 原项目 cleanText：nbsp→空格、去 \r、每行折叠空白、丢空行。
String goClean(String value) {
  if (value.isEmpty) return '';
  // 长文本（详情简介 / 正文提取结果）走 Rust 原生；短文本 / 非 Android / 失败走 Dart。
  final native = GoCleanNative.clean(value);
  if (native != null) return native;
  return _goCleanDart(value);
}

String _goCleanDart(String value) {
  // 语义与旧链式实现逐条一致：replaceAll('\u00a0',' ').replaceAll('\r','')
  // .split('\n') → 每行 trim().replaceAll(RegExp(r'\s+'), ' ') → 丢空行 join('\n')。
  // 改成单遍：只建一份规范化串，按行扫区间，不再对每行 substring + 再跑两次 replaceAll。
  String normalized;
  if (!value.contains('\r') && !value.contains('\u00a0')) {
    normalized = value;
  } else {
    final b = StringBuffer();
    for (var i = 0; i < value.length; i++) {
      final u = value.codeUnitAt(i);
      if (u == 0x0D) continue;
      b.writeCharCode(u == 0xA0 ? 0x20 : u);
    }
    normalized = b.toString();
  }
  final sb = StringBuffer();
  final n = normalized.length;
  var start = 0;
  while (true) {
    final nl = normalized.indexOf('\n', start);
    final end = nl < 0 ? n : nl;
    var a = start, e = end;
    while (a < e && _isDartTrimUnit(normalized.codeUnitAt(a))) {
      a++;
    }
    while (e > a && _isDartTrimUnit(normalized.codeUnitAt(e - 1))) {
      e--;
    }
    if (e > a) {
      if (sb.isNotEmpty) sb.write('\n');
      var inSpace = false;
      for (var i = a; i < e; i++) {
        final u = normalized.codeUnitAt(i);
        if (_isJsSpaceUnit(u)) {
          if (!inSpace) {
            sb.writeCharCode(0x20);
            inSpace = true;
          }
        } else {
          sb.writeCharCode(u);
          inSpace = false;
        }
      }
    }
    if (nl < 0) break;
    start = nl + 1;
  }
  return sb.toString();
}

void _goWalkText(Node n, bool br, StringBuffer sb) {
  if (n is Text) {
    sb.write(n.text);
    return;
  }
  if (n is Element) {
    if (n.localName == 'br') {
      if (br) sb.write('\n');
      return;
    }
    if (n.localName == 'script' || n.localName == 'style') return;
  }
  for (final child in n.nodes) {
    _goWalkText(child, br, sb);
  }
}

/// 原项目 nodeText / nodeTextPreserveLineBreaks。
String goText(Node? node, {bool br = false}) {
  if (node == null) return '';
  final sb = StringBuffer();
  _goWalkText(node, br, sb);
  return sb.toString();
}

String goTextClean(Node? node, {bool br = false}) =>
    goClean(goText(node, br: br));

/// 原项目 absolutizeURL。
String goAbs(String base, String raw) {
  final s = raw.trim();
  if (s.isEmpty) return '';
  if (s.startsWith('http://') || s.startsWith('https://')) return s;
  if (s.startsWith('//')) return 'https:$s';
  final b = Uri.tryParse(base);
  if (b == null) return s;
  if (s.startsWith('/')) {
    // 批 119 修 bug：旧代码 `replace(path: s, query: '', fragment: '')`
    // 会把空 query/fragment 保留成字面量 `?#`（得到 `/img/a.jpg?#`），
    // 统一切到标准 resolve，同时正确丢掉 base 自带的 query/fragment。
    return b.resolve(s).toString();
  }
  return b.resolve(s).toString();
}

String goMeta(Document doc, String property) {
  for (final m in goAll(doc, 'meta[property]')) {
    if ((m.attributes['property'] ?? '').toLowerCase() ==
        property.toLowerCase()) {
      final c = (m.attributes['content'] ?? '').trim();
      if (c.isNotEmpty) return c;
    }
  }
  return '';
}

String goMetaName(Document doc, String name) {
  for (final m in goAll(doc, 'meta[name]')) {
    if ((m.attributes['name'] ?? '').toLowerCase() == name.toLowerCase()) {
      return (m.attributes['content'] ?? '').trim();
    }
  }
  return '';
}

String goFirstOr(String a, String b) => a.trim().isEmpty ? b.trim() : a.trim();

String _goQ1(List<List<String>>? r, int i) =>
    (r != null && i < r.length && r[i].isNotEmpty) ? r[i].first : '';

List<String> _goQAll(List<List<String>>? r, int i) =>
    (r != null && i < r.length) ? r[i] : const <String>[];

Book goBook(
  BookSource src, {
  required String name,
  required String url,
  String author = '',
  String cover = '',
  String intro = '',
  String kind = '',
  String lastChapter = '',
}) => Book(
  name: name,
  author: author,
  coverUrl: cover,
  intro: intro,
  kind: kind,
  lastChapter: lastChapter,
  bookUrl: url,
  sourceUrl: src.url,
  sourceName: src.name,
  mediaType: src.type,
);

/// 把 go-novel-dl 的站点 key 映射到原项目的主域名。
const Map<String, String> kGoSiteBases = {
  'sfacg': 'https://m.sfacg.com',
  'jadxs': 'https://m.95kxs.net',
  'biquge5': 'https://www.biquge5.com',
  'biquge345': 'https://www.xbiquge345.com',
  'aaatxt': 'https://www.aaatxt.com',
  'alicesw': 'https://www.alicesw1.homes',
  'alphapolis': 'https://www.alphapolis.co.jp',
  'buguxs': 'https://www.buguxs.com',
  'ciweimao': 'https://www.ciweimao.com',
  'ciyuanji': 'https://m.ciyuanji.com',
  'esjzone': 'https://www.esjzone.one',
  'faloo': 'https://b.faloo.com',
  'ixdzs8': 'https://www.ixdzs8.com',
  'kadokado': 'https://api.kadokado.com.tw',
  'linovel': 'https://www.linovel.net',
  'lnovel': 'https://lnovel.org',
  'ltxswu': 'http://m.ltxswu.me',
  'n17k': 'https://www.17k.com',
  'n23qb': 'https://www.23qb.com',
  'n8novel': 'https://www.8novel.com',
  'qidian': 'https://m.qidian.com',
  'qqreader': 'https://book.qq.com',
  'ruochu': 'https://www.ruochu.com',
  'wenku8': 'https://www.wenku8.net',
  'haiwaishubao': 'https://www.haiwaishubao1.com',
  'yibige': 'https://www.yibige.org',
  'weread': 'https://weread.qq.com',
  // 人人书库：不是网页站，是带设备签名的私有 REST 接口，
  // 四条链路全部由 renren_api.dart 的 RenrenApi 接管。
  'renren': 'https://v1.renrenapi.com',
};

/// 按站点 key 分派。四个入口分别对应 SourceRepo 的 searchOne / loadBookInfo /
/// loadToc / loadContent，签名与那四处保持一致。
class GoSiteAdapters {
  GoSiteAdapters._();

  static bool supports(BookSource src) =>
      src.goSite.isNotEmpty && kGoSiteBases.containsKey(src.goSite);

  static Future<List<Book>> search(BookSource src, String keyword) async {
    final raw = await _searchRaw(src, keyword);
    // 所有 Go 原生适配器共用同一套收口：清高亮/实体、补别名、作者匹配标注、去重。
    return prepareSearchBooks(raw, keyword);
  }

  static Future<List<Book>> _searchRaw(BookSource src, String keyword) async {
    switch (src.goSite) {
      case 'sfacg':
        return _sfSearch(src, keyword);
      case 'jadxs':
        return _jadxsSearch(src, keyword);
      case 'biquge5':
        return _biqugePagedSearch(src, keyword);
      case 'biquge345':
        return _biquge345Search(src, keyword);
      case 'aaatxt':
        return _aaatxtSearch(src, keyword);
      case 'ciweimao':
        return _ciweimaoSearch(src, keyword);
      case 'ciyuanji':
        return _ciyuanjiSearch(src, keyword);
      case 'esjzone':
        return _esjSearch(src, keyword);
      case 'faloo':
        return _falooSearch(src, keyword);
      case 'ixdzs8':
        return _ixdzsSearch(src, keyword);
      case 'kadokado':
        return _kadokadoSearch(src, keyword);
      case 'linovel':
        return _linovelSearch(src, keyword);
      case 'ltxswu':
        return _ltxswuSearch(src, keyword);
      case 'n17k':
        return _n17kSearch(src, keyword);
      case 'n23qb':
        return _n23qbSearch(src, keyword);
      case 'n8novel':
        return _n8novelSearch(src, keyword);
      case 'qidian':
        return _qidianSearch(src, keyword);
      case 'qqreader':
        return _qqSearch(src, keyword);
      case 'ruochu':
        return _ruochuSearch(src, keyword);
      case 'wenku8':
        return _wenku8Search(src, keyword);
      case 'renren':
        return _renrenSearch(src, keyword);
      case 'alicesw':
        return _aliceswSearch(src, keyword);
      case 'buguxs':
        return _buguxsSearch(src, keyword);
      case 'alphapolis':
        return _alphapolisSearch(src, keyword);
      case 'haiwaishubao':
        return _haiwaishubaoSearch(src, keyword);
      case 'yibige':
        return _yibigeSearch(src, keyword);
      case 'weread':
        return _wereadSearch(src, keyword);
      default:
        return const [];
    }
  }

  static Future<Book> detail(BookSource src, Book book) async {
    switch (src.goSite) {
      case 'sfacg':
        return _sfDetail(src, book);
      case 'jadxs':
        return _jadxsDetail(src, book);
      case 'biquge5':
        return _biqugePagedDetail(src, book);
      case 'biquge345':
        return _biquge345Detail(src, book);
      case 'aaatxt':
        return _aaatxtDetail(src, book);
      case 'ciweimao':
        return _ciweimaoDetail(src, book);
      case 'ciyuanji':
        return _ciyuanjiDetail(src, book);
      case 'esjzone':
        return _esjDetail(src, book);
      case 'faloo':
        return _falooDetail(src, book);
      case 'ixdzs8':
        return _ixdzsDetail(src, book);
      case 'kadokado':
        return _kadokadoDetail(src, book);
      case 'linovel':
        return _linovelDetail(src, book);
      case 'lnovel':
        return _lnovelDetail(src, book);
      case 'ltxswu':
        return _ltxswuDetail(src, book);
      case 'n17k':
        return _n17kDetail(src, book);
      case 'n23qb':
        return _n23qbDetail(src, book);
      case 'n8novel':
        return _n8novelDetail(src, book);
      case 'qidian':
        return _qidianDetail(src, book);
      case 'qqreader':
        return _qqDetail(src, book);
      case 'ruochu':
        return _ruochuDetail(src, book);
      case 'wenku8':
        return _wenku8Detail(src, book);
      case 'renren':
        return _renrenDetail(src, book);
      case 'alicesw':
        return _aliceswDetail(src, book);
      case 'buguxs':
        return _buguxsDetail(src, book);
      case 'alphapolis':
        return _alphapolisDetail(src, book);
      case 'haiwaishubao':
        return _haiwaishubaoDetail(src, book);
      case 'yibige':
        return _yibigeDetail(src, book);
      case 'weread':
        return _wereadDetail(src, book);
      default:
        return book;
    }
  }

  static Future<List<Chapter>> toc(BookSource src, Book book) async {
    switch (src.goSite) {
      case 'sfacg':
        return _sfToc(src, book);
      case 'jadxs':
        return _jadxsToc(src, book);
      case 'biquge5':
        return _biqugePagedToc(src, book);
      case 'biquge345':
        return _biquge345Toc(src, book);
      case 'aaatxt':
        return _aaatxtToc(src, book);
      case 'ciweimao':
        return _ciweimaoToc(src, book);
      case 'ciyuanji':
        return _ciyuanjiToc(src, book);
      case 'esjzone':
        return _esjToc(src, book);
      case 'faloo':
        return _falooToc(src, book);
      case 'ixdzs8':
        return _ixdzsToc(src, book);
      case 'kadokado':
        return _kadokadoToc(src, book);
      case 'linovel':
        return _linovelToc(src, book);
      case 'lnovel':
        return _lnovelToc(src, book);
      case 'ltxswu':
        return _ltxswuToc(src, book);
      case 'n17k':
        return _n17kToc(src, book);
      case 'n23qb':
        return _n23qbToc(src, book);
      case 'n8novel':
        return _n8novelToc(src, book);
      case 'qidian':
        return _qidianToc(src, book);
      case 'qqreader':
        return _qqToc(src, book);
      case 'ruochu':
        return _ruochuToc(src, book);
      case 'wenku8':
        return _wenku8Toc(src, book);
      case 'renren':
        return _renrenToc(src, book);
      case 'alicesw':
        return _aliceswToc(src, book);
      case 'buguxs':
        return _buguxsToc(src, book);
      case 'alphapolis':
        return _alphapolisToc(src, book);
      case 'haiwaishubao':
        return _haiwaishubaoToc(src, book);
      case 'yibige':
        return _yibigeToc(src, book);
      case 'weread':
        return _wereadToc(src, book);
      default:
        return const [];
    }
  }

  static Future<List<String>> content(BookSource src, Chapter chapter) async {
    switch (src.goSite) {
      case 'sfacg':
        return _sfContent(src, chapter);
      case 'jadxs':
        return _jadxsContent(src, chapter);
      case 'biquge5':
        return _biqugePagedContent(src, chapter);
      case 'biquge345':
        return _biquge345Content(src, chapter);
      case 'aaatxt':
        return _aaatxtContent(src, chapter);
      case 'esjzone':
        return _esjContent(src, chapter);
      case 'faloo':
        return _falooContent(src, chapter);
      case 'ixdzs8':
        return _ixdzsContent(src, chapter);
      case 'linovel':
        return _linovelContent(src, chapter);
      case 'lnovel':
        return _lnovelContent(src, chapter);
      case 'ltxswu':
        return _ltxswuContent(src, chapter);
      case 'n17k':
        return _n17kContent(src, chapter);
      case 'n23qb':
        return _n23qbContent(src, chapter);
      case 'n8novel':
        return _n8novelContent(src, chapter);
      case 'qidian':
        return _qidianContent(src, chapter);
      case 'qqreader':
        return _qqContent(src, chapter);
      case 'ruochu':
        return _ruochuContent(src, chapter);
      case 'wenku8':
        return _wenku8Content(src, chapter);
      case 'renren':
        return _renrenContent(src, chapter);
      case 'ciweimao':
        return _ciweimaoContent(src, chapter);
      case 'ciyuanji':
        return _ciyuanjiContent(src, chapter);
      case 'kadokado':
        return _kadokadoContent(src, chapter);
      case 'alicesw':
        return _aliceswContent(src, chapter);
      case 'buguxs':
        return _buguxsContent(src, chapter);
      case 'alphapolis':
        return _alphapolisContent(src, chapter);
      case 'haiwaishubao':
        return _haiwaishubaoContent(src, chapter);
      case 'yibige':
        return _yibigeContent(src, chapter);
      case 'weread':
        return _wereadContent(src, chapter);
      default:
        return const ['（该站点暂不支持正文解析）'];
    }
  }
}

// ---------------------------------------------------------------------------
// SF 轻小说（sfacg.go）
// 原项目的四个环节分别在 s / book / m / m 四个 host 上：
//   Search  https://s.sfacg.com/?Key=<kw>&S=1&SS=0
//   Plan    https://m.sfacg.com/b/<id>/    （详情）
//           https://m.sfacg.com/i/<id>/    （目录）
//   Content https://m.sfacg.com/c/<cid>/
// 之前把搜索结果的 book.sfacg.com/Novel/<id> 重写成 m.sfacg.com/Novel/<id>，
// 这个地址原项目从不使用，所以「搜得到、点不开」。
// ---------------------------------------------------------------------------

String _sfId(String url) =>
    _goRe2.firstMatch(url)?.group(1) ?? '';

/// 从章节地址里取 chapId。三种写法都要认：
///   `https://m.sfacg.com/c/730611/`（网页目录）
///   `sfapp://chap/730611`（App 目录 —— 详情页新抓的目录就是这个）
///   裸数字（旧版本 toc 曾经只存 id）
///
/// 之前只认 `/c/(\d+)`，于是 App 目录产出的章节一个都取不到正文，
/// 整本下载逐章空返回、重试 3 次全部跳过 —— 表现就是「能读不能下」。
String _sfChapterId(String url) {
  final direct = _goRe3.firstMatch(url)?.group(1);
  if (direct != null) return direct;
  final app = _goRe4.firstMatch(url)?.group(1);
  if (app != null) return app;
  if (_goRe5.hasMatch(url.trim())) return url.trim();
  return '';
}

Future<List<Book>> _sfSearch(BookSource src, String keyword) async {
  final url =
      'https://s.sfacg.com/?Key=${Uri.encodeQueryComponent(keyword)}&S=1&SS=0';
  final r = await goFetch(url, referer: 'https://s.sfacg.com/');
  return sfParseSearch(src, r.body);
}

/// 公开纯解析（原生优先，null/失败回落 Dart DOM），供单测与对拍直接调用。
List<Book> sfParseSearch(BookSource src, String html) {
  final nat = GoHtmlNative.query(html, const [
    GoQuery.allAttr('ul', 'style'),
    GoQuery.allAttrJoin('ul', 'a[href]', 'href'),
    GoQuery.allTextJoin('ul', 'a[href]'),
    GoQuery.allTextJoin('ul', 'li:not(.Conjunction)'),
    GoQuery.allFirstAttr('ul', '[class*="Conjunction"] img', 'src'),
    GoQuery.allFirstAttr('ul', '[class*="Conjunction"] img', 'data-src'),
  ]);
  if (nat != null &&
      nat.length == 6 &&
      nat[0].length == nat[1].length &&
      nat[0].length == nat[2].length &&
      nat[0].length == nat[3].length &&
      nat[0].length == nat[4].length &&
      nat[0].length == nat[5].length) {
    final out = <Book>[];
    final seen = <String>{};
    for (var i = 0; i < nat[0].length; i++) {
      final style = nat[0][i].replaceAll(' ', '');
      if (!style.contains('width:100%')) continue;
      final hrefs = nat[1][i].isEmpty
          ? const <String>[]
          : nat[1][i].split('\u001f');
      final texts = nat[2][i].isEmpty
          ? const <String>[]
          : nat[2][i].split('\u001f');
      var id = '';
      var name = '';
      for (var j = 0; j < hrefs.length && j < texts.length; j++) {
        if (!_goRe6.hasMatch(hrefs[j])) continue;
        final candName = goClean(texts[j]);
        if (candName.isEmpty) continue;
        id = _sfId(hrefs[j]);
        name = candName;
        break;
      }
      if (id.isEmpty || name.isEmpty || !seen.add(id)) continue;
      var author = '';
      var intro = '';
      final liTexts = nat[3][i].isEmpty
          ? const <String>[]
          : nat[3][i].split('\u001f');
      for (final raw in liTexts) {
        final line = raw.trim();
        if (line.isEmpty) continue;
        final clean = line.replaceFirst(_goRe7, '');
        if (author.isEmpty && clean.contains('/')) {
          author = clean.split('/').first.trim();
          continue;
        }
        if (intro.isEmpty) intro = clean;
      }
      var coverRaw = nat[4][i].trim();
      if (coverRaw.isEmpty) coverRaw = nat[5][i].trim();
      out.add(
        goBook(
          src,
          name: name,
          url: 'https://book.sfacg.com/Novel/$id/',
          author: author,
          intro: intro,
          cover: coverRaw.isEmpty
              ? ''
              : goAbs('https://book.sfacg.com', coverRaw),
        ),
      );
    }
    return out;
  }
  final doc = goDoc(html);
  final out = <Book>[];
  final seen = <String>{};
  for (final ul in goAll(doc, 'ul')) {
    final style = (ul.attributes['style'] ?? '').replaceAll(' ', '');
    if (!style.contains('width:100%')) continue;
    Element? titleLink;
    var name = '';
    for (final a in goAll(ul, 'a')) {
      if (!_goRe6.hasMatch(goAttr(a, 'href'))) continue;
      final t = goTextClean(a);
      if (t.isEmpty) continue;
      titleLink = a;
      name = t;
      break;
    }
    if (titleLink == null || name.isEmpty) continue;
    final id = _sfId(goAttr(titleLink, 'href'));
    if (id.isEmpty || !seen.add(id)) continue;

    var author = '';
    var intro = '';
    for (final li in goAll(ul, 'li')) {
      if (goHasClass(li, 'Conjunction')) continue;
      final line = goTextClean(li);
      if (line.isEmpty) continue;
      final clean = line.replaceFirst(_goRe7, '');
      if (author.isEmpty && clean.contains('/')) {
        author = clean.split('/').first.trim();
        continue;
      }
      if (intro.isEmpty) intro = clean;
    }
    var cover = '';
    final img = goAll(ul, 'img').where((e) {
      Node? p = e.parent;
      while (p != null) {
        if (p is Element && goHasClass(p, 'Conjunction')) return true;
        p = p.parent;
      }
      return false;
    }).firstOrNull;
    if (img != null) {
      cover = goAbs(
        'https://book.sfacg.com',
        goFirstOr(goAttr(img, 'src'), goAttr(img, 'data-src')),
      );
    }
    out.add(
      goBook(
        src,
        name: name,
        url: 'https://book.sfacg.com/Novel/$id/',
        author: author,
        intro: intro,
        cover: cover,
      ),
    );
  }
  return out;
}

Future<Book> _sfDetail(BookSource src, Book book) async {
  final id = _sfId(book.bookUrl);
  if (id.isEmpty) return book;
  final url = 'https://m.sfacg.com/b/$id/';
  final body = (await goFetch(url, referer: 'https://m.sfacg.com/', cookie: true)).body;
  final nr = GoHtmlNative.query(body, const [
    GoQuery.firstText('.book_newtitle'),
    GoQuery.firstText('.book_info3'),
    GoQuery.firstText('.book_bk_qs1'),
    GoQuery.allAttr('.book_info img', 'src'),
  ]);
  if (nr != null) {
    final nInfo = _goQ1(nr, 1);
    final author = nInfo.isEmpty ? '' : nInfo.split('/').first.trim();
    var cover = '';
    for (final raw in _goQAll(nr, 3)) {
      cover = goAbs(url, raw);
      if (cover.isNotEmpty) break;
    }
    return goBook(
      src,
      name: goFirstOr(_goQ1(nr, 0), book.name),
      url: book.bookUrl,
      author: goFirstOr(author, book.author),
      intro: goFirstOr(_goQ1(nr, 2), book.intro),
      cover: goFirstOr(cover, book.coverUrl),
    );
  }
  final doc = goDoc(body);
  final name = goTextClean(
    goAll(
      doc,
      '[class]',
    ).where((e) => goHasClass(e, 'book_newtitle')).firstOrNull,
  );
  final info = goAll(
    doc,
    '[class]',
  ).where((e) => goHasClass(e, 'book_info3')).firstOrNull;
  final author = goTextClean(info).split('/').first.trim();
  final intro = goTextClean(
    goAll(
      doc,
      '[class]',
    ).where((e) => goHasClass(e, 'book_bk_qs1')).firstOrNull,
  );
  var cover = '';
  for (final img in goAll(doc, 'img')) {
    Node? p = img.parent;
    var inInfo = false;
    while (p != null) {
      if (p is Element && goHasClass(p, 'book_info')) {
        inInfo = true;
        break;
      }
      p = p.parent;
    }
    if (inInfo) {
      cover = goAbs(url, goAttr(img, 'src'));
      if (cover.isNotEmpty) break;
    }
  }
  return goBook(
    src,
    name: goFirstOr(name, book.name),
    url: book.bookUrl,
    author: goFirstOr(author, book.author),
    intro: goFirstOr(intro, book.intro),
    cover: goFirstOr(cover, book.coverUrl),
  );
}

Future<List<Chapter>> _sfToc(BookSource src, Book book) async {
  final id = _sfId(book.bookUrl);
  if (id.isEmpty) return const [];

  // 目录优先走 App API：网页版匿名只把前 68 章列成可点，
  // 后面的付费章虽然也在页面上，但结构（icon-lock2 + 内嵌 span）很容易解析漏。
  // App 接口一次就给出 5 卷 748 章，还带 needFireMoney，能直接标出付费章。
  try {
    final list = await SfApi.instance.catalog(id);
    if (list.isNotEmpty) {
      return [for (final c in list) c.toChapter()];
    }
  } catch (_) {
    // 接口挂了退回网页；目录解析不到最多是章节少，不该让整本书打不开
  }

  final url = 'https://m.sfacg.com/i/$id/';
  final r = await goFetch(url, referer: 'https://m.sfacg.com/', cookie: true);
  return sfParseWebToc(r.body);
}

/// SF 网页版目录页兜底解析（公开纯函数，原生优先，失败回落原 DOM 实现）。
List<Chapter> sfParseWebToc(String html) {
  final nat = GoExtraNative.sfacgWebToc(html);
  if (nat != null) {
    return [
      for (final e in nat)
        Chapter(
          name: e.name,
          url: 'https://m.sfacg.com/c/${e.cid}/',
          volume: e.volume,
        ),
    ];
  }
  final doc = goDoc(html);
  final out = <Chapter>[];
  final seen = <String>{};
  var volume = '正文';
  for (final e in goAll(doc, '[class]')) {
    if (!goHasClass(e, 'mulu')) continue;
    final label = goTextClean(e);
    if (label.isNotEmpty) volume = label;
    var box = e.nextElementSibling;
    if (box == null) continue;
    for (final a in goAll(box, 'a')) {
      Node? p = a.parent;
      var inList = false;
      while (p != null) {
        if (p is Element && goHasClass(p, 'mulu_list')) {
          inList = true;
          break;
        }
        p = p.parent;
      }
      if (!inList) continue;
      final cid = _sfChapterId(goAttr(a, 'href'));
      if (cid.isEmpty || !seen.add(cid)) continue;
      final name = goTextClean(a);
      if (name.isEmpty) continue;
      out.add(
        Chapter(name: name, url: 'https://m.sfacg.com/c/$cid/', volume: volume),
      );
    }
  }
  return out;
}

/// App API 取正文。成功返回 null 并把结果写进 [_sfLastAppLines]；
/// 失败返回异常，由调用方决定是「整本停」还是「退回网页再试」。
///
/// 【为什么用模块级变量存结果】
/// 想让签名保持 `Future<List<String>>`（和网页兜底同形），又需要
/// 「失败但可恢复」这个第三态，只能把成功值放到旁边的槽里。
/// 这个函数只在一个 isolate 的下载循环里被串行调用，不存在竞争。
List<String> _sfLastAppLines = const [];

Future<ChapterAccessException?> _sfContentViaApp(
  String cid,
  String title,
) async {
  _sfLastAppLines = const [];
  final id = int.tryParse(cid);
  if (id == null) {
    return const ChapterAccessException(
      '章节编号异常',
      blocker: ChapterBlocker.blocked,
    );
  }
  try {
    final lines = await SfApi.instance.chapter(id, title: title);
    _sfLastAppLines = lines;
    return null;
  } on ChapterAccessException catch (e) {
    // fatal = 登录/购买，退网页也一样读不到，直接把原因抛给用户
    return e;
  } catch (e) {
    // App 接口临时不可用（超时、限流、解析异常）：退回网页那条路
    return ChapterAccessException(
      'App 接口异常：$e',
      blocker: ChapterBlocker.blocked,
    );
  }
}

Future<List<String>> _sfContent(BookSource src, Chapter chapter) async {
  final cid = _sfChapterId(chapter.url);
  if (cid.isEmpty) return const [];

  // ① App API 优先：登录票据由 `POST /sessions` 直接下发在响应体里，
  //    不存在 HttpOnly 那道墙；付费章正文也在这里（网页只给一张订阅提示图）。
  //    未登录时这一条也能读免费章 —— 签名 + 设备登记就够，不需要账号。
  final appErr = await _sfContentViaApp(cid, chapter.name);
  if (appErr == null) return _sfLastAppLines;
  // 密码错了 / 没登录 / 没买：这三种不要再退回网页，
  // 网页对同样的情况只会返回一张提示图或一行「必须登录购买」，读出来更误导。
  if (appErr.fatal) throw appErr;

  final url = 'https://m.sfacg.com/c/$cid/';

  // ② 网页兜底：App 接口被限流/风控时还能拿到免费章。
  // 登录票据是 HttpOnly Cookie，Dart 的 HttpClient（以及
  // WebViewCookieManager.getCookie）都读不到，
  // 只有从「已登录的那个 WebView」里发 fetch，浏览器才会自己把它带上。
  // 通道没就绪（淡出到后台 / 冷启动首帧）时退回普通请求，至少免费章还能读。
  final viaBrowser = await GoWebChannel.instance.fetch(
    url,
    'https://m.sfacg.com/',
    referer: 'https://m.sfacg.com/',
  );
  final r = viaBrowser != null
      ? FetchResult(viaBrowser.text, viaBrowser.finalUrl, viaBrowser.status)
      : await goFetch(url, referer: 'https://m.sfacg.com/', cookie: true);
  final parsedPage = sfParseWebPage(r.body);
  final pageTitle = parsedPage.pageTitle;

  // 站点对匿名/无权限请求有三套拒绝形态，必须分开报，否则用户只看到一行废话：
  //
  //   ① 正文容器里写 `请支持作者的辛勤写作,VIP章节必须登录购买后才可阅读,点击登录`
  //      ——这是**锁章页**，200 OK、结构完整、Content_Frame 也在，只是里面只有这句话。
  //      旧代码只认 `本章为VIP章节`（那是另一个站点的文案）→ 这条提示被当正文收下，
  //      用户看到「下载成功但只有一行」，完全不知道是没登录还是没买。
  //   ② 「出错啦」/「章节内容当前不可用」——风控或该章对匿名会话不开放。
  //   ③ 标题变成「用户登录」——整页跳登录。
  const lockMarkers = ['VIP章节必须登录购买后才可阅读', '本章为VIP章节', '订阅后阅读', '购买本章'];
  final locked = lockMarkers.any(r.body.contains);
  final blocked =
      r.body.contains('您访问的页面暂时无法访问') ||
      r.body.contains('章节内容当前不可用') ||
      pageTitle == '出错啦' ||
      pageTitle == '出错了';

  // 登录态只在**真的被拒**时才去查：`/my/` 要发一次额外请求，
  // 书记 748 章全下载就是 748 次多余往返。免费章正常返回时不查。
  if (locked || blocked || pageTitle.contains('用户登录')) {
    final logged = viaBrowser != null
        ? await _sfBrowserLoggedIn()
        : SourceCookies.canUseSource(src.url);
    if (locked) {
      throw ChapterAccessException(
        logged
            ? '这一章需要购买：账号已登录，但菠萝包网页端不认这笔已购'
                  '（App 内用券/阅读券买的章有时不同步到网页端，可在网页里打开该章确认）'
            : '这一章是付费章：先在书源列表点「登录」，用买过这本书的账号登录后重试',
        blocker: ChapterBlocker.purchase,
      );
    }
    if (pageTitle.contains('用户登录')) {
      throw const ChapterAccessException(
        '站点要求登录才能打开这一章，先点书源列表里的「登录」录入账号',
        blocker: ChapterBlocker.login,
      );
    }
    throw ChapterAccessException(
      logged
          ? '菠萝包正文页返回「出错啦」：这一章不对当前会话开放，确认账号里已购买该章'
          : '菠萝包正文页返回「出错啦」：未登录时站点只放行部分免费章，'
                '点书源列表里的「登录」录入账号后重试',
      blocker: ChapterBlocker.blocked,
    );
  }

  if (!parsedPage.hasBox) return const [];
  return parsedPage.lines;
}

/// SF 网页版正文页 DOM 解析结果。
class SfacgWebPageParts {
  const SfacgWebPageParts({
    required this.pageTitle,
    required this.hasBox,
    required this.lines,
  });
  final String pageTitle;
  final bool hasBox;
  final List<String> lines;
}

/// SF 网页版正文页兜底解析（公开纯函数，原生优先，失败回落原 DOM 实现）。
SfacgWebPageParts sfParseWebPage(String html) {
  final nat = GoExtraNative.sfacgWebPage(html);
  if (nat != null) {
    return SfacgWebPageParts(
      pageTitle: nat.pageTitle,
      hasBox: nat.hasBox,
      lines: nat.lines,
    );
  }
  final doc = goDoc(html);
  final pageTitle = goTextClean(goFirst(doc, 'title')).trim();
  Element? box;
  for (final e in goAll(doc, '[class]')) {
    if (goHasClass(e, 'yuedu') && goHasClass(e, 'Content_Frame')) {
      box = e;
      break;
    }
  }
  if (box == null) {
    return SfacgWebPageParts(
      pageTitle: pageTitle,
      hasBox: false,
      lines: const [],
    );
  }
  return SfacgWebPageParts(
    pageTitle: pageTitle,
    hasBox: true,
    lines: _sfParagraphs(box),
  );
}

/// 浏览器通道里当前会话是否真的登录了。
///
/// 判据用 `/my/`：匿名会被 302 到 `/login`，`.finalUrl` 的 path 就会含 login。
/// 比只看 `SourceCookies` 准得多 —— 那里面的 Cookie 全是从 `document.cookie`
/// 读得到的那部分，真正的会话票据是 HttpOnly，压根不在里面。
Future<bool> _sfBrowserLoggedIn() async {
  final r = await GoWebChannel.instance.fetch(
    'https://m.sfacg.com/my/',
    'https://m.sfacg.com/',
  );
  if (r == null) return false;
  final path = (Uri.tryParse(r.finalUrl)?.path ?? '').toLowerCase();
  if (path.contains('login')) return false;
  return !r.text.contains('id="LoginName"') && !r.text.contains('用户登录');
}

/// 原项目 parseSfacgChapterParagraphs + collectSfacgTextLines：
/// 容器里既有裸文本节点，也有 `<div style="text-indent:2em">` 包着多个 `<p>`
/// 的写法。之前的实现在最外层 div 上直接取一次文本，把三段粘成一段，
/// 分页和朗读都按「一大段」处理，行高与跳句全乱。
///
/// 规则照抄原项目：坏节点整棵跳过（yuedu_menu / Tips / script / style），
/// `br` 与块级元素（p、div）都当成换行，碎文本累积到换行再落一段。
List<String> _sfParagraphs(Element container) {
  final out = <String>[];
  final buf = StringBuffer();

  void flush() {
    final line = goClean(buf.toString());
    buf.clear();
    if (line.isEmpty) return;
    if (const {'上一章', '目录', '下一章'}.contains(line)) return;
    if (line.contains('本章为VIP章节')) return;
    out.add(line);
  }

  void walk(Node n) {
    if (n is Text) {
      buf.write(n.text);
      return;
    }
    if (n is! Element) {
      for (final c in n.nodes) {
        walk(c);
      }
      return;
    }
    if (goHasClass(n, 'yuedu_menu') ||
        goHasClass(n, 'Tips') ||
        n.localName == 'script' ||
        n.localName == 'style') {
      return;
    }
    if (n.localName == 'br') {
      flush();
      return;
    }
    final isBlock = n.localName == 'p' || n.localName == 'div';
    if (isBlock) flush();
    for (final c in n.nodes) {
      walk(c);
    }
    if (isBlock) flush();
  }

  for (final node in container.nodes) {
    walk(node);
  }
  flush();
  return out;
}

// ---------------------------------------------------------------------------
// 笔趣阁分页系（biquge_common.go，biquge5）
// Search  /search.php?q=<key>&p=1
// Detail  /<bookId>/            meta og:novel:*
// Toc     /<bookId>/index_N.html，a 在 .book_list2 内
// Content /<bookId>/<cid>.html，正文是 <article>，同章 _N.html 拼接
// ---------------------------------------------------------------------------

String _bq5Id(String url) {
  final segs = (Uri.tryParse(url)?.path ?? '')
      .split('/')
      .where((s) => s.isNotEmpty)
      .toList();
  if (segs.isEmpty) return '';
  if (segs.first.endsWith('.html')) return segs.first.replaceAll('.html', '');
  return segs.first;
}

String _bq5Cid(String url) {
  final last =
      Uri.tryParse(url)?.pathSegments.where((s) => s.isNotEmpty).lastOrNull ??
      '';
  return last.split('_').first.replaceAll('.html', '');
}

Future<List<Book>> _biqugePagedSearch(BookSource src, String keyword) async {
  final base = kGoSiteBases['biquge5']!;
  final url = '$base/search.php?q=${Uri.encodeQueryComponent(keyword)}&p=1';
  final r = await goFetch(url, referer: '$base/');
  final nat = GoHtmlNative.query(r.body, const [
    GoQuery.allTextJoin('dl', 'dt'),
    GoQuery.allAttrJoin('dl', 'h3 a', 'href'),
    GoQuery.allTextJoin('dl', 'h3 a'),
    GoQuery.allTextJoin('dl', '[class*="book_other"]'),
    GoQuery.allFirstAttr('dl', 'img', 'src'),
  ]);
  if (nat != null &&
      nat.length == 5 &&
      nat[0].length == nat[1].length &&
      nat[0].length == nat[2].length &&
      nat[0].length == nat[3].length &&
      nat[0].length == nat[4].length) {
    final out = <Book>[];
    final seen = <String>{};
    for (var i = 0; i < nat[0].length; i++) {
      if (nat[0][i].trim().isEmpty) continue;
      final hrefs = nat[1][i].isEmpty
          ? const <String>[]
          : nat[1][i].split('\u001f');
      final texts = nat[2][i].isEmpty
          ? const <String>[]
          : nat[2][i].split('\u001f');
      var id = '';
      var name = '';
      for (var j = 0; j < hrefs.length && j < texts.length; j++) {
        final curId = _bq5Id(hrefs[j].trim());
        if (curId.isEmpty) continue;
        id = curId;
        name = goClean(texts[j]).replaceFirst(_goRe8, '');
        break;
      }
      if (id.isEmpty || !seen.add(id)) continue;
      if (name.isEmpty) continue;
      var author = '';
      var latest = '';
      final others = nat[3][i].isEmpty
          ? const <String>[]
          : nat[3][i].split('\u001f');
      for (final t in others) {
        if (t.startsWith('作者：')) author = t.substring(4).trim();
        if (t.startsWith('最新章节：')) latest = t.substring(5).trim();
      }
      out.add(
        goBook(
          src,
          name: name,
          url: '$base/$id/',
          author: author,
          lastChapter: latest,
          cover: goAbs(base, nat[4][i]),
        ),
      );
    }
    return out;
  }
  final doc = goDoc(r.body);
  final out = <Book>[];
  final seen = <String>{};
  for (final card in goAll(doc, 'dl')) {
    if (goFirst(card, 'dt') == null) continue;
    Element? titleLink;
    for (final a in goAll(card, 'a')) {
      Node? p = a.parent;
      var inH3 = false;
      while (p != null) {
        if (p is Element && p.localName == 'h3') {
          inH3 = true;
          break;
        }
        p = p.parent;
      }
      if (inH3 && _bq5Id(goAttr(a, 'href')).isNotEmpty) {
        titleLink = a;
        break;
      }
    }
    if (titleLink == null) continue;
    final id = _bq5Id(goAttr(titleLink, 'href'));
    if (id.isEmpty || !seen.add(id)) continue;
    final name = goTextClean(titleLink)
        .replaceFirst(_goRe8, '');
    if (name.isEmpty) continue;
    var author = '';
    var latest = '';
    for (final dd in goAll(
      card,
      '[class]',
    ).where((e) => goHasClass(e, 'book_other'))) {
      final t = goTextClean(dd);
      if (t.startsWith('作者：')) author = t.substring(4).trim();
      if (t.startsWith('最新章节：')) latest = t.substring(5).trim();
    }
    out.add(
      goBook(
        src,
        name: name,
        url: '$base/$id/',
        author: author,
        lastChapter: latest,
        cover: goAbs(base, goAttr(goFirst(card, 'img'), 'src')),
      ),
    );
  }
  return out;
}

Future<Book> _biqugePagedDetail(BookSource src, Book book) async {
  final base = kGoSiteBases['biquge5']!;
  final body = (await goFetch(book.bookUrl, referer: '$base/')).body;
  final nr = GoHtmlNative.query(body, const [
    GoQuery.meta('og:novel:book_name'),
    GoQuery.meta('og:novel:author'),
    GoQuery.meta('og:description'),
    GoQuery.firstText('#intro_pc'),
    GoQuery.meta('og:image'),
  ]);
  if (nr != null) {
    final intro = goFirstOr(_goQ1(nr, 2), _goQ1(nr, 3));
    return goBook(
      src,
      name: goFirstOr(_goQ1(nr, 0), book.name),
      url: book.bookUrl,
      author: goFirstOr(_goQ1(nr, 1), book.author),
      intro: goFirstOr(intro, book.intro),
      cover: goFirstOr(
        _goQ1(nr, 4).replaceFirst(_goRe9, 'https://'),
        book.coverUrl,
      ),
    );
  }
  final doc = goDoc(body);
  return goBook(
    src,
    name: goFirstOr(goMeta(doc, 'og:novel:book_name'), book.name),
    url: book.bookUrl,
    author: goFirstOr(goMeta(doc, 'og:novel:author'), book.author),
    intro: goFirstOr(
      goFirstOr(
        goMeta(doc, 'og:description'),
        goTextClean(goById(doc, 'intro_pc')),
      ),
      book.intro,
    ),
    cover: goFirstOr(
      goMeta(doc, 'og:image').replaceFirst(_goRe9, 'https://'),
      book.coverUrl,
    ),
  );
}

Future<List<Chapter>> _biqugePagedToc(BookSource src, Book book) async {
  final base = kGoSiteBases['biquge5']!;
  final pageUrl = book.bookUrl.replaceFirst(_goRe10, '/');
  final first = await goFetch(pageUrl, referer: base);
  var maxPage = 1;
  for (final m in _goRe11.allMatches(first.body)) {
    final n = int.tryParse(m.group(1) ?? '') ?? 1;
    if (n > maxPage) maxPage = n;
  }
  final urls = <String>[pageUrl];
  for (var pg = 2; pg <= maxPage && pg <= 8; pg++) {
    urls.add('${pageUrl.replaceFirst(_goReDollarSlash, '')}/index_$pg.html');
  }
  final pages = await Future.wait<String?>(
    urls.skip(1).map((u) async {
      try {
        return (await goFetch(
          u,
          referer: pageUrl,
          timeout: const Duration(seconds: 8),
        )).body;
      } catch (_) {
        return null;
      }
    }),
  );
  final out = <Chapter>[];
  final seen = <String>{};
  void addLink(String href, String name) {
    final cid = _bq5Cid(href);
    if (cid.isEmpty || name.isEmpty || !seen.add(cid)) return;
    out.add(Chapter(name: name, url: goAbs(base, href)));
  }

  for (var idx = 0; idx < urls.length; idx++) {
    final body = idx == 0 ? first.body : pages[idx - 1];
    if (body == null) continue;
    final nat = GoHtmlNative.links(
      body,
      requireAncestorClasses: const ['book_list2'],
    );
    if (nat != null) {
      for (final l in nat) {
        addLink(l.href, l.text);
      }
      continue;
    }
    final d = goDoc(body);
    for (final a in goAll(d, 'a')) {
      Node? p = a.parent;
      var inList = false;
      while (p != null) {
        if (p is Element && goHasClass(p, 'book_list2')) {
          inList = true;
          break;
        }
        p = p.parent;
      }
      if (!inList) continue;
      addLink(goAttr(a, 'href'), goTextClean(a));
    }
  }
  return out;
}

Future<List<String>> _biqugePagedContent(
  BookSource src,
  Chapter chapter,
) async {
  final out = <String>[];
  void addLines(Iterable<String> lines) {
    for (final line in lines) {
      final t = line.trim();
      if (t.isEmpty) continue;
      if (t.contains('笔趣阁') || t.contains('biquge') || t.contains('第('))
        continue;
      out.add(t);
    }
  }

  var url = chapter.url;
  for (var page = 1; page <= 30; page++) {
    final r = await goFetch(url, referer: 'https://www.biquge5.com/');
    final nat = GoHtmlNative.extract(
      r.body,
      mode: GoExtractMode.elementsLines,
      selector: 'article',
      br: true,
    );
    if (nat != null && nat.items.isNotEmpty) {
      addLines(nat.items);
    } else {
      final doc = goDoc(r.body);
      for (final article in goAll(doc, 'article')) {
        addLines(goTextClean(article, br: true).split('\n'));
      }
    }
    if (!r.body.contains('_${page + 1}.html')) break;
    url = url.replaceFirst(_goRe12, '_${page + 1}.html');
  }
  return out;
}

// ---------------------------------------------------------------------------
// 笔趣阁 345（biquge345.go）：搜索是 POST /s.php，按会话限流
// ---------------------------------------------------------------------------

Future<List<Book>> _biquge345Search(BookSource src, String keyword) async {
  final base = kGoSiteBases['biquge345']!;
  final r = await Net.postForm(
    '$base/s.php',
    {'type': 'articlename', 's': keyword, 'submit': ''},
    referer: '$base/',
    ua: kGoDesktopUA,
  );
  return biquge345ParseSearch(src, r.body);
}

/// 笔趣阁 345 搜索结果页解析（拆出纯函数便于原生/回落对拍测试）。
List<Book> biquge345ParseSearch(BookSource src, String html) {
  final base = kGoSiteBases['biquge345']!;
  final native = Biquge345Native.search(html);
  if (native != null) {
    return [
      for (final e in native)
        goBook(
          src,
          name: e.name,
          url: '$base/book/${e.id}/',
          author: e.author,
          lastChapter: e.latest,
        ),
    ];
  }
  final doc = goDoc(html);
  final out = <Book>[];
  final seen = <String>{};
  for (final ul in goAll(
    doc,
    '[class]',
  ).where((e) => goHasClass(e, 'search'))) {
    for (final li in ul.children.where(
      (e) => e.localName == 'li' && !goHasClass(e, 'fen'),
    )) {
      // 批 116 修复：`.name` 里首个链接是空文本（封面/图标）时，旧逻辑会产出
      // 空书名卡片并先把 id 塞进 seen，吞掉后面真正的书名链接；现在取首个非空书名。
      Element? a;
      var name = '';
      for (final x in goAll(li, 'a')) {
        Node? p = x.parent;
        var inName = false;
        while (p != null) {
          if (p is Element && goHasClass(p, 'name')) {
            inName = true;
            break;
          }
          p = p.parent;
        }
        if (!inName) continue;
        final t = goTextClean(x);
        if (t.isEmpty) continue;
        a = x;
        name = t;
        break;
      }
      if (a == null) continue;
      final m = _goRe13.firstMatch(goAttr(a, 'href'));
      if (m == null || !seen.add(m.group(1)!)) continue;
      var author = '';
      var latest = '';
      for (final x in goAll(li, 'a')) {
        Node? p = x.parent;
        while (p != null) {
          if (p is Element && goHasClass(p, 'zuo')) {
            author = goTextClean(x);
            break;
          }
          if (p is Element && goHasClass(p, 'jie')) {
            latest = goTextClean(x);
            break;
          }
          p = p.parent;
        }
      }
      out.add(
        goBook(
          src,
          name: name,
          url: '$base/book/${m.group(1)}/',
          author: author,
          lastChapter: latest,
        ),
      );
    }
  }
  return out;
}

Future<Book> _biquge345Detail(BookSource src, Book book) async {
  final body = (await goFetch(book.bookUrl)).body;
  final nr = GoHtmlNative.query(body, const [
    GoQuery.firstText('.right_border h1|h1'),
    GoQuery.firstText('.x1 a|a'),
    GoQuery.firstText('.x3'),
    GoQuery.firstAttr('.zhutu img', 'src'),
  ]);
  if (nr != null) {
    return goBook(
      src,
      name: goFirstOr(_goQ1(nr, 0), book.name),
      url: book.bookUrl,
      author: goFirstOr(_goQ1(nr, 1), book.author),
      intro: goFirstOr(_goQ1(nr, 2), book.intro),
      cover: goFirstOr(goAbs(book.bookUrl, _goQ1(nr, 3)), book.coverUrl),
    );
  }
  final doc = goDoc(body);
  Element? byClass(String cls) =>
      goAll(doc, '[class]').where((e) => goHasClass(e, cls)).firstOrNull;
  final name = goTextClean(goFirst(byClass('right_border') ?? doc, 'h1'));
  final author = goTextClean(goFirst(byClass('x1') ?? doc, 'a'));
  final intro = goTextClean(byClass('x3'));
  Element? coverImg;
  for (final e in goAll(doc, 'img')) {
    Node? par = e.parent;
    while (par != null) {
      if (par is Element && goHasClass(par, 'zhutu')) {
        coverImg = e;
        break;
      }
      par = par.parent;
    }
    if (coverImg != null) break;
  }
  return goBook(
    src,
    name: goFirstOr(name, book.name),
    url: book.bookUrl,
    author: goFirstOr(author, book.author),
    intro: goFirstOr(intro, book.intro),
    cover: goFirstOr(
      goAbs(book.bookUrl, goAttr(coverImg, 'src')),
      book.coverUrl,
    ),
  );
}

Future<List<Chapter>> _biquge345Toc(BookSource src, Book book) async {
  final base = kGoSiteBases['biquge345']!;
  final body = (await goFetch(book.bookUrl)).body;
  final out = <Chapter>[];
  final seen = <String>{};
  void addLink(String href, String name) {
    final m = _goRe14.firstMatch(href);
    if (m == null || !seen.add(m.group(2)!)) return;
    if (name.isEmpty) return;
    out.add(Chapter(name: name, url: goAbs(base, href)));
  }

  final nat = GoHtmlNative.links(
    body,
    requireAncestorClasses: const ['info'],
  );
  if (nat != null) {
    for (final l in nat) {
      addLink(l.href, l.text);
    }
    return out;
  }
  final doc = goDoc(body);
  for (final a in goAll(doc, 'a')) {
    Node? p = a.parent;
    var inInfo = false;
    while (p != null) {
      if (p is Element && goHasClass(p, 'info')) {
        inInfo = true;
        break;
      }
      p = p.parent;
    }
    if (!inInfo) continue;
    addLink(goAttr(a, 'href'), goTextClean(a));
  }
  return out;
}

Future<List<String>> _biquge345Content(BookSource src, Chapter chapter) async {
  final body = (await goFetch(chapter.url)).body;
  final out = <String>[];
  void process(Iterable<String> lines) {
    for (final line in lines) {
      var t = line.trim();
      if (t.isEmpty) continue;
      t = t.replaceAll(_goRe15, '');
      for (final noise in const [
        '（本章未完，请点击下一页继续阅读）',
        '(本章未完，请点击下一页继续阅读)',
        '本章未完，请点击下一页继续阅读',
      ]) {
        t = t.replaceAll(noise, '');
      }
      t = t.trim();
      if (t.isEmpty) continue;
      final low = t.toLowerCase();
      if (low.contains('xbiquge345.com') || low.contains('biquge345.com')) {
        continue;
      }
      if (t.startsWith('一秒记住') || (t.length <= 40 && t.contains('笔趣阁'))) {
        continue;
      }
      out.add(t);
    }
  }

  final nat = GoHtmlNative.extract(
    body,
    mode: GoExtractMode.containerLines,
    scopeSelector: '#txt|.txt',
    br: true,
  );
  if (nat != null && nat.items.isNotEmpty) {
    process(nat.items);
    return out;
  }
  final doc = goDoc(body);
  Element? box = goById(doc, 'txt');
  box ??= goAll(doc, '[class]').where((e) => goHasClass(e, 'txt')).firstOrNull;
  if (box == null) return const [];
  process(goTextClean(box, br: true).split('\n'));
  return out;
}

// ---------------------------------------------------------------------------
// 3A 电子书（aaatxt.go）：搜索 query 用 GBK + QueryEscape
// ---------------------------------------------------------------------------

String _gbkQuery(String value) {
  // 不能 String.fromCharCodes 再 encodeQueryComponent：GBK 字节被当 Unicode
  // 码点后会再 UTF-8 编一次，站点收到的是双重编码的乱码。
  final sb = StringBuffer();
  for (final b in gbk.encode(value)) {
    final hex = b.toRadixString(16).toUpperCase().padLeft(2, '0');
    if ((b >= 0x30 && b <= 0x39) ||
        (b >= 0x41 && b <= 0x5A) ||
        (b >= 0x61 && b <= 0x7A) ||
        const [0x2D, 0x5F, 0x2E, 0x7E].contains(b)) {
      sb.writeCharCode(b);
    } else {
      sb.write('%$hex');
    }
  }
  return sb.toString();
}

Future<List<Book>> _aaatxtSearch(BookSource src, String keyword) async {
  final base = kGoSiteBases['aaatxt']!;
  final url =
      '$base/search.php?keyword=${_gbkQuery(keyword)}&submit=${_gbkQuery('搜 索')}';
  final r = await goFetch(url, referer: '$base/');
  return aaatxtParseSearch(src, r.body);
}

/// 公开纯解析（原生优先，null/失败回落 Dart DOM），供单测与对拍直接调用。
List<Book> aaatxtParseSearch(BookSource src, String html) {
  final base = kGoSiteBases['aaatxt']!;
  final nat = GoExtraNative.aaatxtSearch(html);
  if (nat != null) {
    return [
      for (final e in nat)
        goBook(
          src,
          name: e.name,
          url: '$base/shu/${e.id}.html',
          author: e.author,
          intro: e.intro,
          cover: goAbs(base, e.cover),
        ),
    ];
  }
  final doc = goDoc(html);
  final out = <Book>[];
  final seen = <String>{};
  for (final table in goAll(doc, 'table')) {
    Node? p = table.parent;
    var inList = false;
    var inSort = false;
    while (p != null) {
      if (p is Element) {
        if (goHasClass(p, 'list')) inList = true;
        if (goHasClass(p, 'sort')) inSort = true;
      }
      p = p.parent;
    }
    if (!inList || !inSort) continue;
    Element? a;
    var name = '';
    for (final x in goAll(table, 'a')) {
      Node? q = x.parent;
      var inName = false;
      while (q != null) {
        if (q is Element && goHasClass(q, 'name')) {
          inName = true;
          break;
        }
        q = q.parent;
      }
      if (!inName) continue;
      final t = goTextClean(x);
      if (t.isEmpty) continue;
      a = x;
      name = t;
      break;
    }
    if (a == null || name.isEmpty) continue;
    final m = _goRe16.firstMatch(goAttr(a, 'href'));
    if (m == null || !seen.add(m.group(1)!)) continue;
    var author = '';
    var intro = '';
    for (final td in goAll(table, '[class]')) {
      final t = goTextClean(td);
      if (goHasClass(td, 'size') && author.isEmpty) {
        author = t.replaceFirst(_goRe17, '');
      }
      if (goHasClass(td, 'intro') && intro.isEmpty) {
        intro = t.replaceFirst(_goRe18, '').trim();
      }
    }
    Element? img;
    for (final x in goAll(table, 'img')) {
      Node? q = x.parent;
      while (q != null) {
        if (q is Element && goHasClass(q, 'cover')) {
          img = x;
          break;
        }
        q = q.parent;
      }
      if (img != null) break;
    }
    out.add(
      goBook(
        src,
        name: name,
        url: '$base/shu/${m.group(1)}.html',
        author: author,
        intro: intro,
        cover: goAbs(base, goAttr(img, 'src')),
      ),
    );
  }
  return out;
}

Future<Book> _aaatxtDetail(BookSource src, Book book) async {
  final body = (await goFetch(book.bookUrl)).body;
  final nr = GoHtmlNative.query(body, const [
    GoQuery.firstText('.xiazai h1|h1'),
    GoQuery.firstText('#author a|a'),
    GoQuery.firstText('#jj p|p'),
    GoQuery.firstAttr(
      '#txtbook .fm img|.fm #txtbook img|#txtbook.fm img',
      'src',
    ),
  ]);
  if (nr != null) {
    return goBook(
      src,
      name: goFirstOr(_goQ1(nr, 0), book.name),
      url: book.bookUrl,
      author: goFirstOr(_goQ1(nr, 1), book.author),
      intro: goFirstOr(_goQ1(nr, 2), book.intro),
      cover: goFirstOr(goAbs(book.bookUrl, _goQ1(nr, 3)), book.coverUrl),
    );
  }
  final doc = goDoc(body);
  final nameNode = goAll(
    doc,
    '[class]',
  ).where((e) => goHasClass(e, 'xiazai')).firstOrNull;
  final author = goTextClean(goFirst(goById(doc, 'author') ?? doc, 'a'));
  final intro = goTextClean(goFirst(goById(doc, 'jj') ?? doc, 'p'));
  Element? cover;
  for (final img in goAll(doc, 'img')) {
    Node? p = img.parent;
    var ok = false;
    var byId = false;
    while (p != null) {
      if (p is Element) {
        if ((p.attributes['id'] ?? '') == 'txtbook') byId = true;
        if (goHasClass(p, 'fm') && byId) ok = true;
      }
      p = p.parent;
    }
    if (ok) {
      cover = img;
      break;
    }
  }
  return goBook(
    src,
    name: goFirstOr(goTextClean(goFirst(nameNode ?? doc, 'h1')), book.name),
    url: book.bookUrl,
    author: goFirstOr(author, book.author),
    intro: goFirstOr(intro, book.intro),
    cover: goFirstOr(goAbs(book.bookUrl, goAttr(cover, 'src')), book.coverUrl),
  );
}

Future<List<Chapter>> _aaatxtToc(BookSource src, Book book) async {
  final base = kGoSiteBases['aaatxt']!;
  final body = (await goFetch(book.bookUrl)).body;
  final out = <Chapter>[];
  final seen = <String>{};
  void addLink(String href, String name) {
    final m = _goRe19.firstMatch(href);
    if (m == null || !seen.add(m.group(1)!)) return;
    if (name.isEmpty) return;
    out.add(Chapter(name: name, url: '$base/yuedu/${m.group(1)}.html'));
  }

  final nat = GoHtmlNative.links(body, scopeSelector: '#ml');
  if (nat != null) {
    for (final l in nat) {
      addLink(l.href, l.text);
    }
    return out;
  }
  final ml = goById(goDoc(body), 'ml');
  if (ml == null) return const [];
  for (final a in goAll(ml, 'a')) {
    addLink(goAttr(a, 'href'), goTextClean(a));
  }
  return out;
}

Future<List<String>> _aaatxtContent(BookSource src, Chapter chapter) async {
  final body = (await goFetch(chapter.url)).body;
  List<String>? lines;
  final nat = GoHtmlNative.extract(
    body,
    mode: GoExtractMode.containerLines,
    scopeSelector: '.chapter',
    br: true,
  );
  if (nat != null && nat.items.isNotEmpty) {
    lines = nat.items;
  } else {
    final doc = goDoc(body);
    Element? box;
    for (final e in goAll(doc, '[class]')) {
      if (goHasClass(e, 'chapter')) {
        box = e;
        break;
      }
    }
    if (box == null) return const [];
    lines = goTextClean(box, br: true).split('\n');
  }
  final ads = const [
    '按键盘上方向键',
    '未阅读完',
    '加入书签',
    '已便下次继续阅读',
    '更多原创手机电子书',
    '免费TXT小说下载',
  ];
  final out = <String>[];
  for (final line in lines) {
    final t = line.trim();
    if (t.isEmpty || ads.any(t.contains)) continue;
    out.add(t);
  }
  return out;
}

// ---------------------------------------------------------------------------
// 轻之文库 linovel（lightnovel_sites.go）
// ---------------------------------------------------------------------------

Future<List<Book>> _linovelSearch(BookSource src, String keyword) async {
  final base = kGoSiteBases['linovel']!;
  final url = '$base/search/?kw=${Uri.encodeQueryComponent(keyword)}';
  final body = (await goFetch(url, referer: base)).body;
  final nr = GoHtmlNative.query(body, const [
    GoQuery.allAttr('a.search-book', 'href'),
    GoQuery.allFirstText('a.search-book', '.book-name'),
    GoQuery.allFirstText('a.search-book', '.book-extra'),
    GoQuery.allFirstAttr('a.search-book', '.book-cover img', 'src'),
  ]);
  if (nr != null) {
    final hrefs = _goQAll(nr, 0);
    final names = _goQAll(nr, 1);
    final authors = _goQAll(nr, 2);
    final covers = _goQAll(nr, 3);
    final out = <Book>[];
    final seen = <String>{};
    final count = hrefs.length < names.length ? hrefs.length : names.length;
    for (var i = 0; i < count; i++) {
      final href = hrefs[i];
      if (!_goRe20.hasMatch(href)) continue;
      if (!seen.add(href)) continue;
      final name = names[i];
      if (name.isEmpty) continue;
      var author = i < authors.length ? authors[i] : '';
      final parts = author.split('丨');
      if (parts.length > 1) author = parts.first.trim();
      final cover = i < covers.length ? covers[i] : '';
      out.add(
        goBook(
          src,
          name: name,
          url: goAbs(base, href),
          author: author,
          cover: goAbs(base, cover),
        ),
      );
    }
    return out;
  }
  final doc = goDoc(body);
  final out = <Book>[];
  final seen = <String>{};
  for (final row in goAll(
    doc,
    '[class]',
  ).where((e) => goHasClass(e, 'search-book'))) {
    if (row.localName != 'a') continue;
    final href = goAttr(row, 'href');
    if (!_goRe20.hasMatch(href)) continue;
    if (!seen.add(href)) continue;
    final name = goTextClean(
      goAll(
        row,
        '[class]',
      ).where((e) => goHasClass(e, 'book-name')).firstOrNull,
    );
    if (name.isEmpty) continue;
    var author = goTextClean(
      goAll(
        row,
        '[class]',
      ).where((e) => goHasClass(e, 'book-extra')).firstOrNull,
    );
    final parts = author.split('丨');
    if (parts.length > 1) author = parts.first.trim();
    Element? img;
    for (final e in goAll(row, 'img')) {
      Node? p = e.parent;
      while (p != null) {
        if (p is Element && goHasClass(p, 'book-cover')) {
          img = e;
          break;
        }
        p = p.parent;
      }
      if (img != null) break;
    }
    out.add(
      goBook(
        src,
        name: name,
        url: goAbs(base, href),
        author: author,
        cover: goAbs(base, goAttr(img, 'src')),
      ),
    );
  }
  return out;
}

Future<Book> _linovelDetail(BookSource src, Book book) async {
  final body = (await goFetch(book.bookUrl)).body;
  final nr = GoHtmlNative.query(body, const [
    GoQuery.meta('og:title'),
    GoQuery.firstText('h1.book-title'),
    GoQuery.firstText('.novelist a'),
    GoQuery.firstText('.introduction .about-text'),
    GoQuery.meta('og:image'),
  ]);
  if (nr != null) {
    return goBook(
      src,
      name: goFirstOr(goFirstOr(_goQ1(nr, 0), _goQ1(nr, 1)), book.name),
      url: book.bookUrl,
      author: goFirstOr(_goQ1(nr, 2), book.author),
      intro: goFirstOr(_goQ1(nr, 3), book.intro),
      cover: goFirstOr(_goQ1(nr, 4), book.coverUrl),
    );
  }
  final doc = goDoc(body);
  var name = goFirstOr(
    goMeta(doc, 'og:title'),
    goTextClean(
      goAll(doc, '[class]')
          .where((e) => e.localName == 'h1' && goHasClass(e, 'book-title'))
          .firstOrNull,
    ),
  );
  Element? authorNode;
  for (final a in goAll(doc, 'a')) {
    Node? p = a.parent;
    while (p != null) {
      if (p is Element && goHasClass(p, 'novelist')) {
        authorNode = a;
        break;
      }
      p = p.parent;
    }
    if (authorNode != null) break;
  }
  Element? introNode;
  for (final e in goAll(doc, '[class]')) {
    if (goHasClass(e, 'about-text')) {
      Node? p = e.parent;
      while (p != null) {
        if (p is Element && goHasClass(p, 'introduction')) {
          introNode = e;
          break;
        }
        p = p.parent;
      }
    }
    if (introNode != null) break;
  }
  return goBook(
    src,
    name: goFirstOr(name, book.name),
    url: book.bookUrl,
    author: goFirstOr(goTextClean(authorNode), book.author),
    intro: goFirstOr(goTextClean(introNode), book.intro),
    cover: goFirstOr(goMeta(doc, 'og:image'), book.coverUrl),
  );
}

Future<List<Chapter>> _linovelToc(BookSource src, Book book) async {
  final base = kGoSiteBases['linovel']!;
  final body = (await goFetch(book.bookUrl)).body;
  final out = <Chapter>[];
  final seen = <String>{};
  final nat = GoHtmlNative.toc(
    body,
    spec: const GoTocSpec(
      containerSelector: 'div.section',
      containerRequiredAttr: 'data-index-name',
      volumeSelector: 'h2.volume-title',
      linkSelector: 'a',
      requireAncestorAnyClasses: ['chapter-list'],
    ),
  );
  if (nat != null) {
    var volume = '正文';
    for (final ev in nat) {
      if (ev.isVolume) {
        volume = ev.hasVolume ? ev.volume : '正文';
        continue;
      }
      final a = ev.link!;
      final m = _goRe21.firstMatch(a.href);
      if (m == null || !seen.add(m.group(2)!)) continue;
      final name = a.text;
      if (name.isEmpty) continue;
      out.add(
        Chapter(
          name: name,
          url: goAbs(base, a.href),
          volume: volume,
        ),
      );
    }
    return out;
  }
  final doc = goDoc(body);
  for (final sec in goAll(doc, '[class]').where(
    (e) =>
        e.localName == 'div' &&
        goHasClass(e, 'section') &&
        (e.attributes['data-index-name'] ?? '').trim().isNotEmpty,
  )) {
    var volume = '正文';
    final v = goAll(sec, '[class]')
        .where((e) => e.localName == 'h2' && goHasClass(e, 'volume-title'))
        .firstOrNull;
    if (v != null) volume = goTextClean(v);
    for (final a in goAll(sec, 'a')) {
      Node? p = a.parent;
      var inList = false;
      while (p != null) {
        if (p is Element && goHasClass(p, 'chapter-list')) {
          inList = true;
          break;
        }
        p = p.parent;
      }
      if (!inList) continue;
      final m = _goRe21
          .firstMatch(goAttr(a, 'href'));
      if (m == null || !seen.add(m.group(2)!)) continue;
      final name = goTextClean(a);
      if (name.isEmpty) continue;
      out.add(
        Chapter(
          name: name,
          url: goAbs(base, goAttr(a, 'href')),
          volume: volume,
        ),
      );
    }
  }
  return out;
}

Future<List<String>> _linovelContent(BookSource src, Chapter chapter) async {
  final body = (await goFetch(chapter.url)).body;
  final nat = GoHtmlNative.extract(
    body,
    mode: GoExtractMode.elementsBlocks,
    selector: 'p.l',
    br: true,
    excludeClasses: const ['l-image'],
    requireAncestorClasses: const ['article-text'],
  );
  if (nat != null && nat.items.isNotEmpty) return nat.items;
  final doc = goDoc(body);
  final out = <String>[];
  for (final p in goAll(doc, '[class]').where(
    (e) =>
        e.localName == 'p' && goHasClass(e, 'l') && !goHasClass(e, 'l-image'),
  )) {
    Node? parent = p.parent;
    var inText = false;
    while (parent != null) {
      if (parent is Element && goHasClass(parent, 'article-text')) {
        inText = true;
        break;
      }
      parent = parent.parent;
    }
    if (!inText) continue;
    final t = goTextClean(p, br: true);
    if (t.isNotEmpty) out.add(t);
  }
  return out;
}

// ---------------------------------------------------------------------------
// 轻小说百科 lnovel（lightnovel_sites.go）：原项目 Search 返回空，只能按 URL 详情
// ---------------------------------------------------------------------------

Future<Book> _lnovelDetail(BookSource src, Book book) async {
  final body = (await goFetch(book.bookUrl)).body;
  final nr = GoHtmlNative.query(body, const [
    GoQuery.firstText('main h1'),
    GoQuery.firstNextSiblingText('dt', '作者', 'dd'),
    GoQuery.metaName('description'),
    GoQuery.meta('og:image'),
  ]);
  if (nr != null) {
    return goBook(
      src,
      name: goFirstOr(_goQ1(nr, 0), book.name),
      url: book.bookUrl,
      author: goFirstOr(_goQ1(nr, 1), book.author),
      intro: goFirstOr(_goQ1(nr, 2), book.intro),
      cover: goFirstOr(_goQ1(nr, 3), book.coverUrl),
    );
  }
  final doc = goDoc(body);
  String definition(String marker) {
    for (final dt in goAll(doc, 'dt')) {
      if (!goTextClean(dt).contains(marker)) continue;
      var sib = dt.nextElementSibling;
      if (sib != null && sib.localName == 'dd') return goTextClean(sib);
    }
    return '';
  }

  return goBook(
    src,
    name: goFirstOr(
      goTextClean(
        goAll(doc, 'h1').where((e) {
          Node? p = e.parent;
          while (p != null) {
            if (p is Element && p.localName == 'main') return true;
            p = p.parent;
          }
          return false;
        }).firstOrNull,
      ),
      book.name,
    ),
    url: book.bookUrl,
    author: goFirstOr(definition('作者'), book.author),
    intro: goFirstOr(goMetaName(doc, 'description'), book.intro),
    cover: goFirstOr(goMeta(doc, 'og:image'), book.coverUrl),
  );
}

Future<List<Chapter>> _lnovelToc(BookSource src, Book book) async {
  final base = kGoSiteBases['lnovel']!;
  final body = (await goFetch(book.bookUrl)).body;
  final out = <Chapter>[];
  final seen = <String>{};
  final nat = GoHtmlNative.toc(
    body,
    spec: const GoTocSpec(
      containerSelector: 'div.accordion-item',
      containerParentId: 'volumes',
      volumeSelector: 'a.accordion-button',
      linkSelector: 'a',
      requireAncestorAnyClasses: ['list-group'],
    ),
  );
  if (nat != null) {
    var volume = '正文';
    for (final ev in nat) {
      if (ev.isVolume) {
        volume = ev.hasVolume ? ev.volume : '正文';
        continue;
      }
      final a = ev.link!;
      final href = a.href;
      final seg = href.split('/').last.replaceAll(_goRe10, '');
      if (!seg.startsWith('chapters-')) continue;
      if (!seen.add(seg)) continue;
      final name = a.text;
      if (name.isEmpty) continue;
      out.add(Chapter(name: name, url: goAbs(base, href), volume: volume));
    }
    return out;
  }
  final doc = goDoc(body);
  for (final item in goAll(doc, '[class]').where(
    (e) =>
        e.localName == 'div' &&
        goHasClass(e, 'accordion-item') &&
        e.parent != null &&
        (e.parent as Element).attributes['id'] == 'volumes',
  )) {
    var volume = '正文';
    final a0 = goAll(
      item,
      'a',
    ).where((e) => goHasClass(e, 'accordion-button')).firstOrNull;
    if (a0 != null) volume = goTextClean(a0);
    for (final a in goAll(item, 'a')) {
      Node? p = a.parent;
      var inList = false;
      while (p != null) {
        if (p is Element && goHasClass(p, 'list-group')) {
          inList = true;
          break;
        }
        p = p.parent;
      }
      if (!inList) continue;
      final href = goAttr(a, 'href');
      final seg = href.split('/').last.replaceAll(_goRe10, '');
      if (!seg.startsWith('chapters-')) continue;
      if (!seen.add(seg)) continue;
      final name = goTextClean(a);
      if (name.isEmpty) continue;
      out.add(Chapter(name: name, url: goAbs(base, href), volume: volume));
    }
  }
  return out;
}

Future<List<String>> _lnovelContent(BookSource src, Chapter chapter) async {
  final body = (await goFetch(chapter.url)).body;
  final nat = GoHtmlNative.extract(
    body,
    mode: GoExtractMode.elementsBlocks,
    scopeSelector: '#chaptersShowContent',
    scopeFallbackRoot: true,
    selector: 'p',
    br: true,
  );
  if (nat != null && nat.items.isNotEmpty) return nat.items;
  final doc = goDoc(body);
  final box = goById(doc, 'chaptersShowContent') ?? doc;
  final out = <String>[];
  for (final p in goAll(box, 'p')) {
    final t = goTextClean(p, br: true);
    if (t.isNotEmpty) out.add(t);
  }
  return out;
}

// ---------------------------------------------------------------------------
// 楼台书屋 ltxswu（mobile17.go）：POST /s.php，keyword 必须 GBK
// ---------------------------------------------------------------------------

Future<FetchResult> _mobile17Post(String url, String keyword) {
  final body = 's=${_gbkQuery(keyword)}&type=articlename&submit=';
  return Net.get(
    url,
    method: 'POST',
    body: body,
    headers: const {
      'User-Agent': kGoMobileUA,
      'Content-Type': 'application/x-www-form-urlencoded',
      'Origin': 'http://m.ltxswu.me',
      'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
    },
    referer: 'http://m.ltxswu.me/',
    cookies: false,
  );
}

Future<List<Book>> _ltxswuSearch(BookSource src, String keyword) async {
  final base = kGoSiteBases['ltxswu']!;
  final r = await _mobile17Post('$base/s.php', keyword);
  final nat = GoHtmlNative.query(r.body, const [
    GoQuery.allAttrJoin('p.line', 'a', 'href'),
    GoQuery.allTextJoin('p.line', 'a'),
  ]);
  if (nat != null &&
      nat.length == 2 &&
      nat[0].length == nat[1].length) {
    final out = <Book>[];
    final seen = <String>{};
    for (var i = 0; i < nat[0].length; i++) {
      final hrefs = nat[0][i].isEmpty
          ? const <String>[]
          : nat[0][i].split('\u001f');
      final texts = nat[1][i].isEmpty
          ? const <String>[]
          : nat[1][i].split('\u001f');
      var id = '';
      var name = '';
      var author = '';
      for (var j = 0; j < hrefs.length && j < texts.length; j++) {
        final href = hrefs[j].trim();
        if (id.isEmpty && _goRe22.hasMatch(href)) {
          id = _goRe22.firstMatch(href)!.group(1)!;
          name = goClean(texts[j]);
          continue;
        }
        if (author.isEmpty && href.startsWith('/author/')) {
          author = goClean(texts[j]);
        }
      }
      if (id.isEmpty || !seen.add(id) || name.isEmpty) continue;
      out.add(goBook(src, name: name, url: '$base/book/$id/', author: author));
    }
    return out;
  }
  final doc = goDoc(r.body);
  final out = <Book>[];
  final seen = <String>{};
  for (final row in goAll(
    doc,
    '[class]',
  ).where((e) => e.localName == 'p' && goHasClass(e, 'line'))) {
    var id = '';
    var name = '';
    var author = '';
    for (final a in goAll(row, 'a')) {
      final href = goAttr(a, 'href');
      if (id.isEmpty && _goRe22.hasMatch(href)) {
        id = _goRe22.firstMatch(href)!.group(1)!;
        name = goTextClean(a);
        continue;
      }
      if (author.isEmpty && href.startsWith('/author/')) {
        author = goTextClean(a);
      }
    }
    if (id.isEmpty || !seen.add(id) || name.isEmpty) continue;
    out.add(goBook(src, name: name, url: '$base/book/$id/', author: author));
  }
  return out;
}

Future<Book> _ltxswuDetail(BookSource src, Book book) async {
  final body = (await goFetch(book.bookUrl, ua: kGoMobileUA)).body;
  final nr = GoHtmlNative.query(body, const [
    GoQuery.meta('og:novel:book_name'),
    GoQuery.metaName('og:title'),
    GoQuery.firstText('h1'),
    GoQuery.meta('og:novel:author'),
    GoQuery.metaName(''),
    GoQuery.firstTextAttrPrefix('a', 'href', '/author/'),
    GoQuery.meta('og:description'),
    GoQuery.firstAttr('.block_img2 img', 'src'),
  ]);
  if (nr != null) {
    var name = goFirstOr(_goQ1(nr, 0), _goQ1(nr, 1));
    if (name.isEmpty) name = _goQ1(nr, 2);
    final author = goFirstOr(
      goFirstOr(_goQ1(nr, 3), _goQ1(nr, 4)),
      _goQ1(nr, 5),
    );
    return goBook(
      src,
      name: goFirstOr(name, book.name),
      url: book.bookUrl,
      author: goFirstOr(author, book.author),
      intro: goFirstOr(_goQ1(nr, 6), book.intro),
      cover: goFirstOr(
        goAbs(book.bookUrl, _goQ1(nr, 7)),
        book.coverUrl,
      ),
    );
  }
  final doc = goDoc(body);
  String pick(String p, String n) =>
      goFirstOr(goMeta(doc, p), goMetaName(doc, n));
  var name = pick('og:novel:book_name', 'og:title');
  if (name.isEmpty) name = goTextClean(goFirst(doc, 'h1'));
  final author = goFirstOr(
    pick('og:novel:author', ''),
    goTextClean(
      goAll(
        doc,
        'a',
      ).where((e) => goAttr(e, 'href').startsWith('/author/')).firstOrNull,
    ),
  );
  Element? cover;
  for (final img in goAll(doc, 'img')) {
    Node? p = img.parent;
    var ok = false;
    while (p != null) {
      if (p is Element && goHasClass(p, 'block_img2')) {
        ok = true;
        break;
      }
      p = p.parent;
    }
    if (ok) {
      cover = img;
      break;
    }
  }
  return goBook(
    src,
    name: goFirstOr(name, book.name),
    url: book.bookUrl,
    author: goFirstOr(author, book.author),
    intro: goFirstOr(goMeta(doc, 'og:description'), book.intro),
    cover: goFirstOr(goAbs(book.bookUrl, goAttr(cover, 'src')), book.coverUrl),
  );
}

Future<List<Chapter>> _ltxswuToc(BookSource src, Book book) async {
  final base = kGoSiteBases['ltxswu']!;
  final first = await goFetch(book.bookUrl, ua: kGoMobileUA);
  final urls = <String>{book.bookUrl};
  final nq = GoHtmlNative.query(first.body, const [
    GoQuery.allAttr('option', 'value'),
  ]);
  if (nq != null) {
    for (final v in nq.first) {
      if (_goRe23.hasMatch(v)) urls.add(goAbs(base, v));
    }
  } else {
    final doc0 = goDoc(first.body);
    for (final opt in goAll(doc0, 'option')) {
      final v = goAttr(opt, 'value');
      if (_goRe23.hasMatch(v)) urls.add(goAbs(base, v));
    }
  }
  final out = <Chapter>[];
  final seen = <String>{};
  const tocSpec = GoTocSpec(
    containerSelector: 'ul.chapter',
    containerSkipPrevClass: 'intro',
    containerSkipPrevText: '最新章节预览',
    linkSelector: 'a',
  );
  for (final u in urls) {
    final body = u == book.bookUrl
        ? first.body
        : (await goFetch(u, ua: kGoMobileUA)).body;
    final nat = GoHtmlNative.toc(body, spec: tocSpec);
    if (nat != null) {
      for (final ev in nat) {
        final a = ev.link;
        if (a == null) continue;
        final m = _goRe24.firstMatch(a.href);
        if (m == null || !seen.add(m.group(2)!)) continue;
        final name = a.text;
        if (name.isEmpty) continue;
        out.add(
          Chapter(
            name: name,
            url: '$base/book/${m.group(1)}/${m.group(2)}.html',
          ),
        );
      }
      continue;
    }
    final d = goDoc(body);
    for (final ul in goAll(
      d,
      '[class]',
    ).where((e) => e.localName == 'ul' && goHasClass(e, 'chapter'))) {
      if (ul.previousElementSibling case final prev?) {
        if (prev.localName == 'div' &&
            goHasClass(prev, 'intro') &&
            goTextClean(prev).contains('最新章节预览')) {
          continue;
        }
      }
      for (final a in goAll(ul, 'a')) {
        final m = _goRe24.firstMatch(goAttr(a, 'href'));
        if (m == null || !seen.add(m.group(2)!)) continue;
        final name = goTextClean(a);
        if (name.isEmpty) continue;
        out.add(
          Chapter(
            name: name,
            url: '$base/book/${m.group(1)}/${m.group(2)}.html',
          ),
        );
      }
    }
  }
  return out;
}

Future<List<String>> _ltxswuContent(BookSource src, Chapter chapter) async {
  var url = chapter.url;
  final out = <String>[];
  final seen = <String>{};
  for (var page = 1; page <= 50; page++) {
    if (!seen.add(url)) break;
    final body = (await goFetch(url, ua: kGoMobileUA)).body;
    final nat = GoHtmlNative.extract(
      body,
      mode: GoExtractMode.containerLines,
      scopeSelector: '#nr1',
      br: true,
      nextText: '下一页',
    );
    if (nat != null && (nat.items.isNotEmpty || nat.nextHref.isNotEmpty)) {
      for (final line in nat.items) {
        final t = goClean(line);
        if (t.isNotEmpty) out.add(t);
      }
      final u = nat.nextHref.isEmpty ? '' : goAbs(url, nat.nextHref);
      if (u.isEmpty || !u.contains('/book/') || u == url) break;
      url = u;
      continue;
    }
    final doc = goDoc(body);
    final box = goById(doc, 'nr1');
    if (box == null) break;
    final text = goText(box, br: true)
        .replaceAll('\u00a0', ' ')
        .split('\n')
        .map((l) => goClean(l))
        .where((l) => l.isNotEmpty);
    out.addAll(text);
    Element? next;
    for (final a in goAll(doc, 'a')) {
      if (goTextClean(a) == '下一页') {
        next = a;
        break;
      }
    }
    if (next == null) break;
    final u = goAbs(url, goAttr(next, 'href'));
    if (!u.contains('/book/') || u == url) break;
    url = u;
  }
  return out;
}

// ---------------------------------------------------------------------------
// 飞卢 faloo（faloo.go）：搜索关键词用自定义 %uXXXX 编码；正文最小 3s 间隔
// ---------------------------------------------------------------------------

String _falooKeyword(String keyword) {
  final sb = StringBuffer();
  for (final r in keyword.runes) {
    if ((r >= 65 && r <= 90) ||
        (r >= 97 && r <= 122) ||
        (r >= 48 && r <= 57) ||
        const [42, 43, 45, 46, 47, 64, 95].contains(r)) {
      sb.writeCharCode(r);
    } else if (r < 256) {
      sb.write('%${r.toRadixString(16).toUpperCase().padLeft(2, '0')}');
    } else {
      sb.write('%u${r.toRadixString(16).toUpperCase().padLeft(4, '0')}');
    }
  }
  return sb.toString();
}

Future<List<Book>> _falooSearch(BookSource src, String keyword) async {
  final base = kGoSiteBases['faloo']!;
  final url = '$base/l/0/1.html?t=1&k=${_falooKeyword(keyword)}';
  final body = (await goFetch(url, referer: base)).body;
  final nr = GoHtmlNative.query(body, const [
    GoQuery.allFirstAttr(
      '.TwoBox02_02',
      '.TwoBox02_08 a, .TwoBox02_03 a',
      'href',
    ),
    GoQuery.allFirstAttr(
      '.TwoBox02_02',
      '.TwoBox02_08 a, .TwoBox02_03 a',
      'title',
    ),
    GoQuery.allFirstText('.TwoBox02_02', '.TwoBox02_08 a, .TwoBox02_03 a'),
    GoQuery.allTextJoin('.TwoBox02_02', '.TwoBox02_09 a'),
    GoQuery.allTextJoin('.TwoBox02_02', '.TwoBox02_06 a'),
    GoQuery.allTextJoin('.TwoBox02_02', '.fontSize14andChen a'),
    GoQuery.allFirstAttr('.TwoBox02_02', '.TwoBox02_03 img', 'data-original'),
    GoQuery.allFirstAttr('.TwoBox02_02', '.TwoBox02_03 img', 'src'),
  ]);
  if (nr != null &&
      nr.length == 8 &&
      nr[0].length == nr[1].length &&
      nr[0].length == nr[2].length &&
      nr[0].length == nr[3].length &&
      nr[0].length == nr[4].length &&
      nr[0].length == nr[5].length &&
      nr[0].length == nr[6].length &&
      nr[0].length == nr[7].length) {
    String lastJoined(String s) =>
        s.isEmpty ? '' : s.split('\u001f').last;
    final out = <Book>[];
    final seen = <String>{};
    for (var i = 0; i < nr[0].length; i++) {
      final href = nr[0][i];
      final m = _goRe25.firstMatch(Uri.tryParse(href)?.path ?? '');
      if (m == null || !seen.add(m.group(1)!)) continue;
      out.add(
        goBook(
          src,
          name: goFirstOr(nr[1][i], nr[2][i]),
          url: '$base/${m.group(1)}.html',
          author: lastJoined(nr[3][i]),
          intro: lastJoined(nr[4][i]),
          lastChapter: lastJoined(nr[5][i]),
          cover: goFirstOr(nr[6][i], nr[7][i]),
        ),
      );
    }
    return out;
  }
  final doc = goDoc(body);
  final out = <Book>[];
  final seen = <String>{};
  for (final box in goAll(
    doc,
    '[class]',
  ).where((e) => goHasClass(e, 'TwoBox02_02'))) {
    Element? title;
    for (final a in goAll(box, 'a')) {
      Node? p = a.parent;
      while (p != null) {
        if (p is Element &&
            (goHasClass(p, 'TwoBox02_08') || goHasClass(p, 'TwoBox02_03'))) {
          title = a;
          break;
        }
        p = p.parent;
      }
      if (title != null) break;
    }
    if (title == null) continue;
    final m = _goRe25
        .firstMatch(Uri.tryParse(goAttr(title, 'href'))?.path ?? '');
    if (m == null || !seen.add(m.group(1)!)) continue;
    var author = '';
    var intro = '';
    var latest = '';
    for (final a in goAll(box, 'a')) {
      Node? p = a.parent;
      while (p != null) {
        if (p is Element) {
          if (goHasClass(p, 'TwoBox02_09')) author = goTextClean(a);
          if (goHasClass(p, 'TwoBox02_06')) intro = goTextClean(a);
          if (goHasClass(p, 'fontSize14andChen')) latest = goTextClean(a);
        }
        p = p.parent;
      }
    }
    Element? img;
    for (final e in goAll(box, 'img')) {
      Node? p = e.parent;
      while (p != null) {
        if (p is Element && goHasClass(p, 'TwoBox02_03')) {
          img = e;
          break;
        }
        p = p.parent;
      }
      if (img != null) break;
    }
    out.add(
      goBook(
        src,
        name: goFirstOr(goAttr(title, 'title'), goTextClean(title)),
        url: '$base/${m.group(1)}.html',
        author: author,
        intro: intro,
        lastChapter: latest,
        cover: goFirstOr(goAttr(img, 'data-original'), goAttr(img, 'src')),
      ),
    );
  }
  return out;
}

Future<Book> _falooDetail(BookSource src, Book book) async {
  final body = (await goFetch(book.bookUrl)).body;
  final nr = GoHtmlNative.query(body, const [
    GoQuery.meta('og:novel:book_name'),
    GoQuery.firstText('#novelName'),
    GoQuery.meta('og:novel:author'),
    GoQuery.firstText('a.colorQianHui'),
    GoQuery.firstText('.T-L-T-C-Box1'),
    GoQuery.meta('og:description'),
    GoQuery.meta('og:image'),
  ]);
  if (nr != null) {
    return goBook(
      src,
      name: goFirstOr(
        goFirstOr(_goQ1(nr, 0), _goQ1(nr, 1)),
        book.name,
      ),
      url: book.bookUrl,
      author: goFirstOr(
        goFirstOr(_goQ1(nr, 2), _goQ1(nr, 3)),
        book.author,
      ),
      intro: goFirstOr(
        goFirstOr(_goQ1(nr, 4), _goQ1(nr, 5)),
        book.intro,
      ),
      cover: goFirstOr(_goQ1(nr, 6), book.coverUrl),
    );
  }
  final doc = goDoc(body);
  return goBook(
    src,
    name: goFirstOr(
      goFirstOr(
        goMeta(doc, 'og:novel:book_name'),
        goTextClean(
          goById(doc, 'novelName'),
        ),
      ),
      book.name,
    ),
    url: book.bookUrl,
    author: goFirstOr(
      goFirstOr(
        goMeta(doc, 'og:novel:author'),
        goTextClean(
          goAll(doc, 'a').where((e) => goHasClass(e, 'colorQianHui')).firstOrNull,
        ),
      ),
      book.author,
    ),
    intro: goFirstOr(
      goFirstOr(
        goTextClean(
          goAll(
            doc,
            '[class]',
          ).where((e) => goHasClass(e, 'T-L-T-C-Box1')).firstOrNull,
        ),
        goMeta(doc, 'og:description'),
      ),
      book.intro,
    ),
    cover: goFirstOr(goMeta(doc, 'og:image'), book.coverUrl),
  );
}

Future<List<Chapter>> _falooToc(BookSource src, Book book) async {
  final base = kGoSiteBases['faloo']!;
  final body = (await goFetch(book.bookUrl)).body;
  final out = <Chapter>[];
  final seen = <String>{};
  final nat = GoHtmlNative.toc(
    body,
    spec: const GoTocSpec(
      containerSelector: '.C-Fo-Z-Zuoping|#mulu',
      containerPriority: true,
      linkSelector: 'a',
      linkNameAttr: 'title',
    ),
  );
  if (nat != null) {
    for (final ev in nat) {
      final a = ev.link;
      if (a == null) continue;
      final m = _goRe26.firstMatch(Uri.tryParse(a.href)?.path ?? '');
      if (m == null || !seen.add(m.group(2)!)) continue;
      final name = a.nameAttr.isNotEmpty ? a.nameAttr : a.text;
      if (name.isEmpty) continue;
      out.add(
        Chapter(name: name, url: '$base/${m.group(1)}_${m.group(2)}.html'),
      );
    }
    return out;
  }
  final doc = goDoc(body);
  final containers = <Element?>[
    goAll(
      doc,
      '[class]',
    ).where((e) => goHasClass(e, 'C-Fo-Z-Zuoping')).firstOrNull,
    goById(doc, 'mulu'),
  ];
  for (final box in containers) {
    if (box == null) continue;
    for (final a in goAll(box, 'a')) {
      final m = _goRe26
          .firstMatch(Uri.tryParse(goAttr(a, 'href'))?.path ?? '');
      if (m == null || !seen.add(m.group(2)!)) continue;
      final name = goFirstOr(goAttr(a, 'title'), goTextClean(a));
      if (name.isEmpty) continue;
      out.add(
        Chapter(name: name, url: '$base/${m.group(1)}_${m.group(2)}.html'),
      );
    }
  }
  return out;
}

Future<List<String>> _falooContent(BookSource src, Chapter chapter) async {
  final out = <String>[];
  for (var attempt = 0; attempt < 2; attempt++) {
    final body = (await goFetch(chapter.url)).body;
    final nat = GoHtmlNative.extract(
      body,
      mode: GoExtractMode.elementsBlocks,
      selector: 'p',
      requireAncestorClasses: const ['noveContent'],
    );
    if (nat != null && nat.items.isNotEmpty) {
      out.addAll(nat.items);
      break;
    }
    final doc = goDoc(body);
    for (final p in goAll(doc, 'p')) {
      Node? p2 = p.parent;
      var ok = false;
      while (p2 != null) {
        if (p2 is Element && goHasClass(p2, 'noveContent')) {
          ok = true;
          break;
        }
        p2 = p2.parent;
      }
      if (!ok) continue;
      final t = goTextClean(p);
      if (t.isNotEmpty) out.add(t);
    }
    if (out.isNotEmpty) break;
    // 第二次失败后不再空等 3 秒，直接走下面的正则兜底。
    if (attempt == 0) {
      await Future<void>.delayed(const Duration(seconds: 3));
    }
  }
  if (out.isEmpty) {
    final body = (await goFetch(chapter.url)).body;
    for (final m in _goRe27.allMatches(body)) {
      final raw = m.group(1) ?? '';
      final t = goClean(
        raw.replaceAll(
          _goRe28,
          '',
        ),
      );
      if (t.isEmpty) continue;
      if (_goRe29.hasMatch(t)) {
        continue;
      }
      out.add(t);
    }
  }
  return out;
}

// ---------------------------------------------------------------------------
// 爱格式 ixdzs8（ixdzs8.go）：访客 Cookie + token 挑战 + 目录 POST
// ---------------------------------------------------------------------------

const String _ixdzsVisitorCookie = '__cn_v=ix26_k7m9p3w8';

Future<FetchResult> _ixdzsGet(String url, {String? referer}) => goFetch(
  url,
  referer: referer,
  headers: const {'Cookie': _ixdzsVisitorCookie, 'X-Requested-With': ''},
);

Future<List<Book>> _ixdzsSearch(BookSource src, String keyword) async {
  final constBase = 'https://ixdzs8.com';
  final url =
      'https://www.ixdzs8.com/bsearch?q=${Uri.encodeQueryComponent(keyword)}';
  final r = await _ixdzsGet(url);
  var html = r.body;
  final tok = _goRe30
      .firstMatch(html);
  if (tok != null &&
      (html.contains('challenge=') || html.contains('正在进行安全验证'))) {
    html = (await _ixdzsGet(
      '$url&challenge=${tok.group(1)}',
      referer: url,
    )).body;
  }
  final nr = GoHtmlNative.query(html, const [
    GoQuery.allFirstAttr('li.burl', '.bname a', 'href'),
    GoQuery.allFirstText('li.burl', '.bname a'),
    GoQuery.allFirstText('li.burl', '.bauthor a'),
    GoQuery.allFirstText('li.burl', 'a.l-chapter'),
    GoQuery.allFirstText('li.burl', 'p.l-p2'),
    GoQuery.allFirstAttr('li.burl', 'img', 'data-src'),
    GoQuery.allFirstAttr('li.burl', 'img', 'src'),
  ]);
  if (nr != null) {
    final out = <Book>[];
    final seen = <String>{};
    final hrefs = _goQAll(nr, 0);
    final names = _goQAll(nr, 1);
    final authors = _goQAll(nr, 2);
    final latests = _goQAll(nr, 3);
    final intros = _goQAll(nr, 4);
    final dataSrcs = _goQAll(nr, 5);
    final srcs = _goQAll(nr, 6);
    final count = hrefs.length < names.length ? hrefs.length : names.length;
    for (var i = 0; i < count; i++) {
      final m = _goRe31.firstMatch(
        Uri.tryParse(hrefs[i])?.path ?? '',
      );
      if (m == null || !seen.add(m.group(1)!)) continue;
      final name = names[i];
      if (name.isEmpty) continue;
      final img = goFirstOr(
        i < dataSrcs.length ? dataSrcs[i] : '',
        i < srcs.length ? srcs[i] : '',
      );
      out.add(
        goBook(
          src,
          name: name,
          url: '$constBase/read/${m.group(1)}/',
          author: i < authors.length ? authors[i] : '',
          lastChapter: i < latests.length ? latests[i] : '',
          intro: i < intros.length ? intros[i] : '',
          cover: img,
        ),
      );
    }
    return out;
  }
  final doc = goDoc(html);
  final out = <Book>[];
  final seen = <String>{};
  for (final li in goAll(
    doc,
    '[class]',
  ).where((e) => e.localName == 'li' && goHasClass(e, 'burl'))) {
    Element? a;
    for (final x in goAll(li, 'a')) {
      Node? p = x.parent;
      while (p != null) {
        if (p is Element && goHasClass(p, 'bname')) {
          a = x;
          break;
        }
        p = p.parent;
      }
      if (a != null) break;
    }
    if (a == null) continue;
    final m = _goRe31
        .firstMatch(Uri.tryParse(goAttr(a, 'href'))?.path ?? '');
    if (m == null || !seen.add(m.group(1)!)) continue;
    final name = goTextClean(a);
    if (name.isEmpty) continue;
    var author = '';
    var latest = '';
    for (final x in goAll(li, 'a')) {
      Node? p = x.parent;
      while (p != null) {
        if (p is Element) {
          if (goHasClass(p, 'bauthor')) author = goTextClean(x);
          if (goHasClass(x, 'l-chapter')) latest = goTextClean(x);
        }
        p = p.parent;
      }
    }
    final img = goFirst(li, 'img');
    out.add(
      goBook(
        src,
        name: name,
        url: '$constBase/read/${m.group(1)}/',
        author: author,
        lastChapter: latest,
        intro: goTextClean(
          goAll(li, '[class]')
              .where((e) => e.localName == 'p' && goHasClass(e, 'l-p2'))
              .firstOrNull,
        ),
        cover: goFirstOr(goAttr(img, 'data-src'), goAttr(img, 'src')),
      ),
    );
  }
  return out;
}

Future<Book> _ixdzsDetail(BookSource src, Book book) async {
  final body = (await _ixdzsGet(book.bookUrl)).body;
  final nr = GoHtmlNative.query(body, const [
    GoQuery.meta('og:novel:book_name'),
    GoQuery.firstText('.n-text h1'),
    GoQuery.meta('og:novel:author'),
    GoQuery.firstText('a.bauthor'),
    GoQuery.meta('og:description'),
    GoQuery.meta('og:image'),
  ]);
  if (nr != null) {
    return goBook(
      src,
      name: goFirstOr(
        goFirstOr(_goQ1(nr, 0), _goQ1(nr, 1)),
        book.name,
      ),
      url: book.bookUrl,
      author: goFirstOr(
        goFirstOr(_goQ1(nr, 2), _goQ1(nr, 3)),
        book.author,
      ),
      intro: goFirstOr(_goQ1(nr, 4), book.intro),
      cover: goFirstOr(_goQ1(nr, 5), book.coverUrl),
    );
  }
  final doc = goDoc(body);
  return goBook(
    src,
    name: goFirstOr(
      goFirstOr(
        goMeta(doc, 'og:novel:book_name'),
        goTextClean(
          goAll(doc, 'h1').where((e) {
            Node? p = e.parent;
            while (p != null) {
              if (p is Element && goHasClass(p, 'n-text')) return true;
              p = p.parent;
            }
            return false;
          }).firstOrNull,
        ),
      ),
      book.name,
    ),
    url: book.bookUrl,
    author: goFirstOr(
      goFirstOr(
        goMeta(doc, 'og:novel:author'),
        goTextClean(
          goAll(doc, 'a').where((e) => goHasClass(e, 'bauthor')).firstOrNull,
        ),
      ),
      book.author,
    ),
    intro: goFirstOr(goMeta(doc, 'og:description'), book.intro),
    cover: goFirstOr(goMeta(doc, 'og:image'), book.coverUrl),
  );
}

Future<List<Chapter>> _ixdzsToc(BookSource src, Book book) async {
  final base = 'https://ixdzs8.com';
  final id = _goRe32.firstMatch(book.bookUrl)?.group(1) ?? '';
  if (id.isEmpty) return const [];
  final r = await Net.get(
    '$base/novel/html',
    method: 'POST',
    body: 'bid=$id',
    headers: const {
      'User-Agent': kGoDesktopUA,
      'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8',
      'Accept': '*/*',
      'Origin': 'https://ixdzs8.com',
      'X-Requested-With': 'XMLHttpRequest',
      'Sec-Fetch-Site': 'same-origin',
      'Sec-Fetch-Mode': 'cors',
      'Sec-Fetch-Dest': 'empty',
      'Cookie': _ixdzsVisitorCookie,
    },
    referer: book.bookUrl,
    cookies: false,
  );
  final out = <Chapter>[];
  final seen = <String>{};
  // 每一章都现编一次 RegExp 纯属白烧：目录几百章就是几百次正则编译。
  final cidRe = RegExp(r'/read/' + RegExp.escape(id) + r'/(p\d+)\.html');
  final nat = GoHtmlNative.toc(
    r.body,
    spec: const GoTocSpec(
      containerSelector: 'li',
      containerExcludeClasses: ['catalog-all'],
      linkSelector: 'a',
      linkFirstOnly: true,
      collectContainerText: true,
    ),
  );
  if (nat != null) {
    for (final ev in nat) {
      final a = ev.link;
      if (a == null) continue;
      final cid = cidRe.firstMatch(a.href)?.group(1);
      if (cid == null || !seen.add(cid)) continue;
      final name = a.text.isNotEmpty ? a.text : a.containerText;
      if (name.isEmpty) continue;
      out.add(Chapter(name: name, url: '$base/read/$id/$cid.html'));
    }
    return out;
  }
  final doc = goDoc(r.body);
  for (final li in goAll(
    doc,
    'li',
  ).where((e) => !goHasClass(e, 'catalog-all'))) {
    final a = goFirst(li, 'a');
    if (a == null) continue;
    final cid = cidRe.firstMatch(goAttr(a, 'href'))?.group(1);
    if (cid == null || !seen.add(cid)) continue;
    final name = goFirstOr(goTextClean(a), goTextClean(li));
    if (name.isEmpty) continue;
    out.add(Chapter(name: name, url: '$base/read/$id/$cid.html'));
  }
  return out;
}

Future<List<String>> _ixdzsContent(BookSource src, Chapter chapter) async {
  final body = (await _ixdzsGet(chapter.url)).body;
  final nat = GoHtmlNative.extract(
    body,
    mode: GoExtractMode.elementsBlocks,
    selector: 'p',
    excludeClassContains: const ['abg'],
    requireAncestorClasses: const ['page-content'],
    requireAncestorTags: const ['section'],
  );
  if (nat != null && nat.items.isNotEmpty) {
    final out = <String>[];
    for (final t in nat.items) {
      if (t.isEmpty || t.contains('ixdzs')) continue;
      out.add(t);
    }
    if (out.isNotEmpty) return out;
    final nat2 = GoHtmlNative.extract(
      body,
      mode: GoExtractMode.containerLines,
      scopeSelector: '.page-content',
      br: true,
    );
    if (nat2 != null && nat2.items.isNotEmpty) {
      final out2 = <String>[];
      for (final line in nat2.items) {
        final t = line.trim();
        if (t.isEmpty || t.contains('ixdzs')) continue;
        out2.add(t);
      }
      if (out2.isNotEmpty) return out2;
    }
  }
  final doc = goDoc(body);
  if ((doc.documentElement?.text ?? '').contains('og:novel:book_name') &&
      goAll(
        doc,
        '[class]',
      ).where((e) => goHasClass(e, 'page-content')).isEmpty) {
    return const [];
  }
  final out = <String>[];
  for (final p in goAll(doc, 'p')) {
    Node? sec = p.parent;
    var box = false;
    var inSection = false;
    while (sec != null) {
      if (sec is Element) {
        if (sec.localName == 'section') inSection = true;
        if (goHasClass(sec, 'page-content')) box = true;
      }
      sec = sec.parent;
    }
    if (!box || !inSection) continue;
    if ((p.attributes['class'] ?? '').contains('abg')) continue;
    final t = goClean(goText(p));
    if (t.isEmpty || t.contains('ixdzs')) continue;
    out.add(t);
  }
  if (out.isEmpty) {
    final box = goAll(
      doc,
      '[class]',
    ).where((e) => goHasClass(e, 'page-content')).firstOrNull;
    if (box != null) {
      for (final line in goTextClean(box, br: true).split('\n')) {
        final t = line.trim();
        if (t.isEmpty || t.contains('ixdzs')) continue;
        out.add(t);
      }
    }
  }
  return out;
}

// ---------------------------------------------------------------------------
// 23QB（n23qb.go）
// ---------------------------------------------------------------------------

Future<List<Book>> _n23qbSearch(BookSource src, String keyword) async {
  final base = kGoSiteBases['n23qb']!;
  final r = await goFetch(
    '$base/search.html?searchkey=${Uri.encodeQueryComponent(keyword)}',
  );
  if (r.status == 403) return const []; // 原项目此处走 sitemap 兜底，暂时保持空结果
  final nr = GoHtmlNative.query(r.body, const [
    GoQuery.allFirstAttr('.module-search-item', 'h3 a', 'href'),
    GoQuery.allFirstText('.module-search-item', 'h3 a'),
    GoQuery.allFirstText('.module-search-item', '.novel-info-item'),
    GoQuery.allFirstAttr(
      '.module-search-item',
      '.module-item-pic img',
      'data-src',
    ),
    GoQuery.allFirstAttr(
      '.module-search-item',
      '.module-item-pic img',
      'src',
    ),
  ]);
  if (nr != null) {
    final hrefs = _goQAll(nr, 0);
    final names = _goQAll(nr, 1);
    final intros = _goQAll(nr, 2);
    final dataSrcs = _goQAll(nr, 3);
    final srcs = _goQAll(nr, 4);
    final out = <Book>[];
    final seen = <String>{};
    final count = hrefs.length < names.length ? hrefs.length : names.length;
    for (var i = 0; i < count; i++) {
      final m = _goRe22.firstMatch(
        Uri.tryParse(hrefs[i])?.path ?? '',
      );
      if (m == null || !seen.add(m.group(1)!)) continue;
      final cover = goFirstOr(
        i < dataSrcs.length ? dataSrcs[i] : '',
        i < srcs.length ? srcs[i] : '',
      );
      out.add(
        goBook(
          src,
          name: names[i],
          url: '$base/book/${m.group(1)}/',
          intro: i < intros.length ? intros[i] : '',
          cover: cover,
        ),
      );
    }
    return out;
  }
  final doc = goDoc(r.body);
  final out = <Book>[];
  final seen = <String>{};
  for (final card in goAll(
    doc,
    '[class]',
  ).where((e) => goHasClass(e, 'module-search-item'))) {
    Element? a;
    for (final x in goAll(card, 'a')) {
      Node? p = x.parent;
      while (p != null) {
        if (p is Element && p.localName == 'h3') {
          a = x;
          break;
        }
        p = p.parent;
      }
      if (a != null) break;
    }
    if (a == null) continue;
    final m = _goRe22
        .firstMatch(Uri.tryParse(goAttr(a, 'href'))?.path ?? '');
    if (m == null || !seen.add(m.group(1)!)) continue;
    final img = goAll(card, 'img').where((e) {
      Node? p = e.parent;
      while (p != null) {
        if (p is Element && goHasClass(p, 'module-item-pic')) return true;
        p = p.parent;
      }
      return false;
    }).firstOrNull;
    out.add(
      goBook(
        src,
        name: goTextClean(a),
        url: '$base/book/${m.group(1)}/',
        intro: goTextClean(
          goAll(
            card,
            '[class]',
          ).where((e) => goHasClass(e, 'novel-info-item')).firstOrNull,
        ),
        cover: goFirstOr(goAttr(img, 'data-src'), goAttr(img, 'src')),
      ),
    );
  }
  return out;
}

Future<Book> _n23qbDetail(BookSource src, Book book) async {
  final body = (await goFetch(book.bookUrl)).body;
  final nr = GoHtmlNative.query(body, const [
    GoQuery.firstText('h1.page-title'),
    GoQuery.allAttr('a', 'href'),
    GoQuery.allAttr('a', 'title'),
    GoQuery.allText('a'),
    GoQuery.firstText('.novel-info-content span'),
    GoQuery.firstAttr('.novel-cover img', 'data-src'),
  ]);
  if (nr != null) {
    final hrefs = _goQAll(nr, 1);
    final titles = _goQAll(nr, 2);
    final texts = _goQAll(nr, 3);
    var authorTitle = '';
    var authorText = '';
    final n = hrefs.length < titles.length
        ? (hrefs.length < texts.length ? hrefs.length : texts.length)
        : (titles.length < texts.length ? titles.length : texts.length);
    for (var i = 0; i < n; i++) {
      if (hrefs[i].contains('/author/')) {
        authorTitle = titles[i];
        authorText = texts[i];
        break;
      }
    }
    return goBook(
      src,
      name: goFirstOr(_goQ1(nr, 0), book.name),
      url: book.bookUrl,
      author: goFirstOr(goFirstOr(authorTitle, authorText), book.author),
      intro: goFirstOr(_goQ1(nr, 4), book.intro),
      cover: goFirstOr(
        goAbs(book.bookUrl, _goQ1(nr, 5)),
        book.coverUrl,
      ),
    );
  }
  final doc = goDoc(body);
  final author = goTextClean(
    goAll(
      doc,
      'a',
    ).where((e) => goAttr(e, 'href').contains('/author/')).firstOrNull,
  );
  return goBook(
    src,
    name: goFirstOr(
      goTextClean(
        goAll(doc, 'h1').where((e) => goHasClass(e, 'page-title')).firstOrNull,
      ),
      book.name,
    ),
    url: book.bookUrl,
    author: goFirstOr(
      goFirstOr(
        goAttr(
          goAll(
            doc,
            'a',
          ).where((e) => goAttr(e, 'href').contains('/author/')).firstOrNull,
          'title',
        ),
        author,
      ),
      book.author,
    ),
    intro: goFirstOr(
      goTextClean(
        goAll(doc, 'span').where((e) {
          Node? p = e.parent;
          while (p != null) {
            if (p is Element && goHasClass(p, 'novel-info-content'))
              return true;
            p = p.parent;
          }
          return false;
        }).firstOrNull,
      ),
      book.intro,
    ),
    cover: goFirstOr(
      goAbs(
        book.bookUrl,
        goAttr(
          goAll(doc, 'img').where((e) {
            Node? p = e.parent;
            while (p != null) {
              if (p is Element && goHasClass(p, 'novel-cover')) return true;
              p = p.parent;
            }
            return false;
          }).firstOrNull,
          'data-src',
        ),
      ),
      book.coverUrl,
    ),
  );
}

Future<List<Chapter>> _n23qbToc(BookSource src, Book book) async {
  final base = kGoSiteBases['n23qb']!;
  final url = book.bookUrl.replaceFirst(_goRe10, '/catalog');
  final body = (await goFetch(url, referer: book.bookUrl)).body;
  final out = <Chapter>[];
  final seen = <String>{};
  final nat = GoHtmlNative.toc(
    body,
    spec: const GoTocSpec(
      events: true,
      headingSelector: 'h2.module-title',
      linkSelector: 'div.module-row-info a.module-row-text',
      linkTextSelector: 'span',
    ),
  );
  if (nat != null) {
    var volume = '正文';
    for (final ev in nat) {
      if (ev.isVolume) {
        volume = ev.volume;
        continue;
      }
      final a = ev.link!;
      final href = a.href;
      if (href == 'javascript:cid(0)') continue;
      final m = _goRe33.firstMatch(Uri.tryParse(href)?.path ?? '');
      if (m == null || !seen.add(m.group(2)!)) continue;
      final name = a.firstInner.isNotEmpty ? a.firstInner : a.text;
      if (name.isEmpty) continue;
      out.add(Chapter(name: name, url: goAbs(base, href), volume: volume));
    }
    return out;
  }
  final doc = goDoc(body);
  var volume = '正文';
  for (final node in goAll(doc, '[class]')) {
    if (node.localName == 'h2' && goHasClass(node, 'module-title')) {
      volume = goTextClean(node);
    }
    if (node.localName != 'div' || !goHasClass(node, 'module-row-info'))
      continue;
    final a = goAll(
      node,
      'a',
    ).where((e) => goHasClass(e, 'module-row-text')).firstOrNull;
    if (a == null) continue;
    final href = goAttr(a, 'href');
    if (href == 'javascript:cid(0)') continue;
    final m = _goRe33
        .firstMatch(Uri.tryParse(href)?.path ?? '');
    if (m == null || !seen.add(m.group(2)!)) continue;
    final firstSpan = goFirst(a, 'span');
    final name = goFirstOr(goTextClean(firstSpan), goTextClean(a));
    if (name.isEmpty) continue;
    out.add(Chapter(name: name, url: goAbs(base, href), volume: volume));
  }
  return out;
}

Future<List<String>> _n23qbContent(BookSource src, Chapter chapter) async {
  final body = (await goFetch(chapter.url)).body;
  final nat = GoHtmlNative.extract(
    body,
    mode: GoExtractMode.elementsBlocks,
    selector: 'p',
    br: true,
    requireAncestorClasses: const ['article-content'],
  );
  if (nat != null && nat.items.isNotEmpty) return nat.items;
  final doc = goDoc(body);
  final out = <String>[];
  for (final p in goAll(doc, 'p')) {
    var ok = false;
    Node? n = p.parent;
    while (n != null) {
      if (n is Element && goHasClass(n, 'article-content')) {
        ok = true;
        break;
      }
      n = n.parent;
    }
    if (!ok) continue;
    final t = goTextClean(p, br: true);
    if (t.isNotEmpty) out.add(t);
  }
  return out;
}

// ---------------------------------------------------------------------------
// 八 novels（n8novel.go）：正文地址由 JS seed + (cid*3)%100 拼出
// ---------------------------------------------------------------------------

Future<List<Book>> _n8novelSearch(BookSource src, String keyword) async {
  final base = kGoSiteBases['n8novel']!;
  final body = (await goFetch(
    '$base/search/?key=${Uri.encodeQueryComponent(keyword)}',
  )).body;
  final nr = GoHtmlNative.query(body, const [
    GoQuery.allAttr('.picsize a', 'href'),
    GoQuery.allAttr('.picsize a', 'title'),
    GoQuery.allText('.picsize a'),
    GoQuery.allFirstAttr('.picsize a', 'img', 'src'),
  ]);
  if (nr != null) {
    final hrefs = _goQAll(nr, 0);
    final titles = _goQAll(nr, 1);
    final texts = _goQAll(nr, 2);
    final imgs = _goQAll(nr, 3);
    final out = <Book>[];
    final seen = <String>{};
    for (var i = 0; i < hrefs.length; i++) {
      final href = hrefs[i];
      final m = _goRe34.firstMatch(Uri.tryParse(href)?.path ?? '');
      if (m == null || !seen.add(m.group(1)!)) continue;
      final name = goFirstOr(
        i < titles.length ? titles[i] : '',
        i < texts.length ? texts[i] : '',
      );
      if (name.isEmpty) continue;
      out.add(
        goBook(
          src,
          name: name,
          url: '$base/novelbooks/${m.group(1)}/',
          cover: goAbs(base, i < imgs.length ? imgs[i] : ''),
        ),
      );
    }
    return out;
  }
  final doc = goDoc(body);
  final out = <Book>[];
  final seen = <String>{};
  for (final a in goAll(doc, 'a')) {
    Node? p = a.parent;
    var ok = false;
    while (p != null) {
      if (p is Element && goHasClass(p, 'picsize')) {
        ok = true;
        break;
      }
      p = p.parent;
    }
    if (!ok) continue;
    final href = goAttr(a, 'href');
    final m = _goRe34
        .firstMatch(Uri.tryParse(href)?.path ?? '');
    if (m == null || !seen.add(m.group(1)!)) continue;
    final name = goFirstOr(goAttr(a, 'title'), goTextClean(a));
    if (name.isEmpty) continue;
    out.add(
      goBook(
        src,
        name: name,
        url: '$base/novelbooks/${m.group(1)}/',
        cover: goAbs(base, goAttr(goFirst(a, 'img'), 'src')),
      ),
    );
  }
  return out;
}

Future<Book> _n8novelDetail(BookSource src, Book book) async {
  final body = (await goFetch(book.bookUrl)).body;
  final nr = GoHtmlNative.query(body, const [
    GoQuery.firstText('.h2'),
    GoQuery.firstText('.item-info-author'),
    GoQuery.firstText('.full_text.mt-2'),
    GoQuery.firstAttr('.item-cover img', 'src'),
  ]);
  if (nr != null) {
    return goBook(
      src,
      name: goFirstOr(_goQ1(nr, 0), book.name),
      url: book.bookUrl,
      author: goFirstOr(
        _goQ1(nr, 1).replaceFirst(_goRe35, ''),
        book.author,
      ),
      intro: goFirstOr(_goQ1(nr, 2), book.intro),
      cover: goFirstOr(
        goAbs(book.bookUrl, _goQ1(nr, 3)),
        book.coverUrl,
      ),
    );
  }
  final doc = goDoc(body);
  Element? byClass(String cls) =>
      goAll(doc, '[class]').where((e) => goHasClass(e, cls)).firstOrNull;
  final name = goTextClean(byClass('h2'));
  var author = goTextClean(byClass('item-info-author'))
      .replaceFirst(_goRe35, '');
  final intro = goTextClean(
    goAll(doc, '[class]')
        .where((e) => goHasClass(e, 'full_text') && goHasClass(e, 'mt-2'))
        .firstOrNull,
  );
  Element? cover;
  for (final img in goAll(doc, 'img')) {
    Node? p = img.parent;
    while (p != null) {
      if (p is Element && goHasClass(p, 'item-cover')) {
        cover = img;
        break;
      }
      p = p.parent;
    }
    if (cover != null) break;
  }
  return goBook(
    src,
    name: goFirstOr(name, book.name),
    url: book.bookUrl,
    author: goFirstOr(author, book.author),
    intro: goFirstOr(intro, book.intro),
    cover: goFirstOr(goAbs(book.bookUrl, goAttr(cover, 'src')), book.coverUrl),
  );
}

Future<List<Chapter>> _n8novelToc(BookSource src, Book book) async {
  final base = kGoSiteBases['n8novel']!;
  final body = (await goFetch(book.bookUrl)).body;
  final out = <Chapter>[];
  final seen = <String>{};
  final nat = GoHtmlNative.toc(
    body,
    spec: const GoTocSpec(
      containerSelector: 'div.folder',
      containerRequiredAttr: 'pid',
      volumeSelector: 'h3.vol-title',
      linkSelector: 'a.episode_li.d-block',
    ),
  );
  if (nat != null) {
    var volume = '正文';
    for (final ev in nat) {
      if (ev.isVolume) {
        volume = ev.hasVolume ? ev.volume.split('/').first.trim() : '正文';
        continue;
      }
      final a = ev.link!;
      final href = a.href;
      final m = _goRe36.firstMatch(href);
      if (m == null || !seen.add(m.group(1)!)) continue;
      final name = a.text;
      if (name.isEmpty) continue;
      out.add(Chapter(name: name, url: goAbs(base, href), volume: volume));
    }
    return out;
  }
  final doc = goDoc(body);
  for (final folder in goAll(doc, '[class]').where(
    (e) =>
        e.localName == 'div' &&
        goHasClass(e, 'folder') &&
        (e.attributes['pid'] ?? '').isNotEmpty,
  )) {
    var volume = '正文';
    final h3 = goAll(folder, '[class]')
        .where((e) => e.localName == 'h3' && goHasClass(e, 'vol-title'))
        .firstOrNull;
    if (h3 != null) volume = goTextClean(h3).split('/').first.trim();
    for (final a in goAll(folder, 'a')) {
      if (!goHasClass(a, 'episode_li') || !goHasClass(a, 'd-block')) continue;
      final href = goAttr(a, 'href');
      final m = _goRe36.firstMatch(href);
      if (m == null || !seen.add(m.group(1)!)) continue;
      final name = goTextClean(a);
      if (name.isEmpty) continue;
      out.add(Chapter(name: name, url: goAbs(base, href), volume: volume));
    }
  }
  return out;
}

/// n8novel 章节页计划（公开纯函数，原生优先，失败回落原 Dart 正则）。
({String seed, String txtDir}) n8NovelParsePlan(String html) {
  final nat = GoExtraNative.n8Plan(html);
  if (nat != null) return (seed: nat.seed, txtDir: nat.txtDir);
  final lists =
      _goRe39
          .allMatches(html)
          .map((m) => m.group(1) ?? '')
          .where((s) => s.isNotEmpty)
          .toList();
  var seed = '';
  for (final list in lists) {
    final parts = list.split(',');
    if (parts.length > 2) seed = parts.last.trim();
  }
  final txtDirM = _goRe40.firstMatch(html);
  final txtDir = txtDirM?.group(1) ?? '0';
  return (seed: seed, txtDir: txtDir);
}

/// n8novel 正文页解析（公开纯函数，原生优先，失败回落原 DOM 实现）。
/// 批 119：修正直接子节点就是 `<img>` 时旧实现 `goAll(node, 'img')` 不含自身
/// 导致丢图的问题（原生与回落两条路径同步修）。
List<String> n8NovelParseContentHtml(String body) {
  final nat = GoExtraNative.n8Content(body);
  if (nat != null) {
    final out = <String>[];
    for (final item in nat) {
      if (item.isImage) {
        final url = goAbs('https://www.8novel.com', item.text);
        if (url.isNotEmpty) out.add('[图片] $url');
      } else {
        final line = item.text.trim();
        if (line.isNotEmpty) out.add(line);
      }
    }
    return out;
  }
  final wrapped = '<div>$body</div>';
  final doc = goDoc(wrapped);
  final box = goFirst(doc, 'div');
  if (box == null) return const [];
  final out = <String>[];
  for (final node in box.nodes) {
    if (node is Text) {
      for (final line in goTextClean(node).split('\n')) {
        if (line.trim().isNotEmpty) out.add(line.trim());
      }
    } else if (node is Element) {
      if (node.localName == 'br') continue;
      if (node.localName == 'img' || goHasClass(node, 'content-pics')) {
        final imgs = node.localName == 'img' ? [node] : goAll(node, 'img');
        for (final img in imgs) {
          final src = goFirstOr(goAttr(img, 'src'), goAttr(img, 'data-src'));
          if (src.isNotEmpty) {
            out.add('[图片] ${goAbs("https://www.8novel.com", src)}');
          }
        }
        continue;
      }
      for (final line in goTextClean(node, br: true).split('\n')) {
        if (line.trim().isNotEmpty) out.add(line.trim());
      }
    }
  }
  return out;
}

Future<List<String>> _n8novelContent(BookSource src, Chapter chapter) async {
  final cid =
      _goRe37.firstMatch(chapter.url.split('?').last)?.group(0) ?? '';
  if (cid.isEmpty) return const [];
  final bookId =
      _goRe38.firstMatch(chapter.url)?.group(1) ?? '';
  final r = await goFetch(chapter.url, referer: 'https://www.8novel.com/');
  final plan = n8NovelParsePlan(r.body);
  final seed = plan.seed;
  final start = (int.tryParse(cid) ?? 0) * 3 % 100;
  var segment = '';
  if (seed.isNotEmpty && start >= 0 && start < seed.length) {
    segment = seed.substring(start, (start + 5).clamp(0, seed.length));
  }
  final txtDir = plan.txtDir;
  final url =
      'https://article.8novel.com/txt/$txtDir/$bookId/$cid$segment.html';
  final body = (await goFetch(url, referer: 'https://www.8novel.com/')).body;
  return n8NovelParseContentHtml(body);
}

// ---------------------------------------------------------------------------
// AliceSW（alicesw.go）：搜索 /search.html?q=...&f=_all&sort=relevance
// ---------------------------------------------------------------------------

Future<List<Book>> _aliceswSearch(BookSource src, String keyword) async {
  final base = 'https://www.alicesw1.homes';
  final q = Uri(
    queryParameters: {'q': keyword, 'f': '_all', 'sort': 'relevance', 'p': '1'},
  ).query;
  final body = (await goFetch('$base/search.html?$q', referer: '$base/')).body;
  final nr = GoHtmlNative.query(body, const [
    GoQuery.allAttrJoin('.list-group-item', 'h5 a', 'href'),
    GoQuery.allFirstText('.list-group-item', 'h5 a'),
    GoQuery.allTextJoin('.list-group-item', '.text-muted a'),
    GoQuery.allFirstText('.list-group-item', 'p.content-txt'),
  ]);
  if (nr != null &&
      nr.length == 4 &&
      nr[0].length == nr[1].length &&
      nr[0].length == nr[2].length &&
      nr[0].length == nr[3].length) {
    final out = <Book>[];
    final seen = <String>{};
    for (var i = 0; i < nr[0].length; i++) {
      final href = nr[0][i].isEmpty ? '' : nr[0][i].split('\u001f').first;
      final m = _goRe41.firstMatch(Uri.tryParse(href)?.path ?? '');
      if (m == null || !seen.add(m.group(1)!)) continue;
      var author = '';
      if (nr[2][i].isNotEmpty) {
        for (final t in nr[2][i].split('\u001f')) {
          if (t.isNotEmpty) {
            author = t;
            break;
          }
        }
      }
      out.add(
        goBook(
          src,
          name: nr[1][i].replaceFirst(_goRe42, ''),
          url: '$base/novel/${m.group(1)}.html',
          author: author,
          intro: nr[3][i],
        ),
      );
    }
    return out;
  }
  final doc = goDoc(body);
  final out = <Book>[];
  final seen = <String>{};
  for (final row in goAll(
    doc,
    '[class]',
  ).where((e) => goHasClass(e, 'list-group-item'))) {
    Element? a;
    for (final x in goAll(row, 'a')) {
      Node? p = x.parent;
      while (p != null) {
        if (p is Element && p.localName == 'h5') {
          a = x;
          break;
        }
        p = p.parent;
      }
      if (a != null) break;
    }
    if (a == null) continue;
    final m = _goRe41
        .firstMatch(Uri.tryParse(goAttr(a, 'href'))?.path ?? '');
    if (m == null || !seen.add(m.group(1)!)) continue;
    var author = '';
    for (final x in goAll(row, 'a')) {
      Node? p = x.parent;
      while (p != null) {
        if (p is Element && goHasClass(p, 'text-muted')) {
          author = goTextClean(x);
          break;
        }
        p = p.parent;
      }
      if (author.isNotEmpty) break;
    }
    out.add(
      goBook(
        src,
        name: goTextClean(a).replaceFirst(_goRe42, ''),
        url: '$base/novel/${m.group(1)}.html',
        author: author,
        intro: goTextClean(
          goAll(row, '[class]')
              .where((e) => e.localName == 'p' && goHasClass(e, 'content-txt'))
              .firstOrNull,
        ),
      ),
    );
  }
  return out;
}

Future<Book> _aliceswDetail(BookSource src, Book book) async {
  final body = (await goFetch(book.bookUrl)).body;
  final nr = GoHtmlNative.query(body, const [
    GoQuery.allText('.novel_title'),
    GoQuery.allFirstText('.jianjie', 'p'),
    GoQuery.firstText('p'),
    GoQuery.allAttr('.fengmian2', 'src'),
  ]);
  if (nr != null) {
    final titles = _goQAll(nr, 0);
    final intros = _goQAll(nr, 1);
    final covers = _goQAll(nr, 3);
    final title = titles.isEmpty ? '' : titles.last;
    final intro = intros.isNotEmpty ? intros.last : _goQ1(nr, 2);
    final cover = covers.isEmpty ? '' : covers.last;
    return goBook(
      src,
      name: goFirstOr(title, book.name),
      url: book.bookUrl,
      author: book.author,
      intro: goFirstOr(intro, book.intro),
      cover: goFirstOr(goAbs(book.bookUrl, cover), book.coverUrl),
    );
  }
  final doc = goDoc(body);
  Element? title;
  Element? intro;
  Element? cover;
  for (final e in goAll(doc, '[class]')) {
    if (goHasClass(e, 'novel_title')) title = e;
    if (goHasClass(e, 'jianjie')) intro = e;
    if (goHasClass(e, 'fengmian2')) cover = e;
  }
  return goBook(
    src,
    name: goFirstOr(goTextClean(title), book.name),
    url: book.bookUrl,
    author: book.author,
    intro: goFirstOr(goTextClean(goFirst(intro ?? doc, 'p')), book.intro),
    cover: goFirstOr(goAbs(book.bookUrl, goAttr(cover, 'src')), book.coverUrl),
  );
}

Future<List<Chapter>> _aliceswToc(BookSource src, Book book) async {
  final base = 'https://www.alicesw1.homes';
  List<Chapter> parseBody(String body) {
    final out = <Chapter>[];
    final seen = <String>{};
    void addLink(String href, String name) {
      final m = _goRe43.firstMatch(Uri.tryParse(href)?.path ?? '');
      if (m == null || !seen.add('${m.group(1)}-${m.group(2)}')) return;
      if (name.isEmpty) return;
      out.add(Chapter(name: name, url: goAbs(base, href)));
    }

    final nat = GoHtmlNative.links(
      body,
      requireAncestorClasses: const ['mulu_list'],
    );
    if (nat != null) {
      for (final l in nat) {
        addLink(l.href, l.text);
      }
      return out;
    }
    final d = goDoc(body);
    for (final a in goAll(d, 'a')) {
      Node? p = a.parent;
      var ok = false;
      while (p != null) {
        if (p is Element && goHasClass(p, 'mulu_list')) {
          ok = true;
          break;
        }
        p = p.parent;
      }
      if (!ok) continue;
      addLink(goAttr(a, 'href'), goTextClean(a));
    }
    return out;
  }

  var out = parseBody((await goFetch(book.bookUrl)).body);
  if (out.isEmpty) {
    final m = _goRe44.firstMatch(book.bookUrl);
    if (m != null) {
      out = parseBody(
        (await goFetch('$base/other/chapters/id/${m.group(1)}.html')).body,
      );
    }
  }
  return out;
}

Future<List<String>> _aliceswContent(BookSource src, Chapter chapter) async {
  final body =
      (await goFetch(chapter.url, referer: 'https://www.alicesw1.homes/')).body;
  final nat = GoHtmlNative.extract(
    body,
    mode: GoExtractMode.elementsBlocks,
    selector: 'p',
    br: true,
    requireAncestorClasses: const ['read-content'],
  );
  if (nat != null && nat.items.isNotEmpty) {
    final out = <String>[];
    for (final t in nat.items) {
      if (t.isEmpty) continue;
      if (t.replaceAll(_goRe45, '') == '章节加载中') continue;
      out.add(t);
    }
    return out;
  }
  final doc = goDoc(body);
  final out = <String>[];
  for (final p in goAll(doc, 'p')) {
    var ok = false;
    Node? n = p.parent;
    while (n != null) {
      if (n is Element && goHasClass(n, 'read-content')) {
        ok = true;
        break;
      }
      n = n.parent;
    }
    if (!ok) continue;
    final t = goTextClean(p, br: true);
    if (t.isEmpty) continue;
    if (t.replaceAll(_goRe45, '') == '章节加载中') continue;
    out.add(t);
  }
  return out;
}

// ---------------------------------------------------------------------------
// 布谷小说（buguxs.go）：全站移动 UA，目录与正文都分页
// ---------------------------------------------------------------------------

Future<List<Book>> _buguxsSearch(BookSource src, String keyword) async {
  final base = kGoSiteBases['buguxs']!;
  final url =
      '$base/search/?${Uri(queryParameters: {'searchkey': keyword}).query}';
  final body = (await goFetch(url, ua: kGoMobileUA)).body;
  final nr = GoHtmlNative.query(body, const [
    GoQuery.allAttrJoin('.book-coverlist', 'a.cover, .name > a', 'href'),
    GoQuery.allFirstText('.book-coverlist', 'a.cover, .name > a'),
    GoQuery.allFirstText('.book-coverlist', '.author'),
    GoQuery.allFirstTextBr('.book-coverlist', '.intro'),
    GoQuery.allFirstAttr('.book-coverlist', 'img', 'data-src'),
    GoQuery.allFirstAttr('.book-coverlist', 'img', 'src'),
  ]);
  if (nr != null &&
      nr.length == 6 &&
      nr[0].length == nr[1].length &&
      nr[0].length == nr[2].length &&
      nr[0].length == nr[3].length &&
      nr[0].length == nr[4].length &&
      nr[0].length == nr[5].length) {
    final out = <Book>[];
    final seen = <String>{};
    for (var i = 0; i < nr[0].length; i++) {
      final href = nr[0][i].isEmpty ? '' : nr[0][i].split('\u001f').first;
      final m = _goRe46.firstMatch(Uri.tryParse(href)?.path ?? '');
      if (m == null || !seen.add('${m.group(1)}/${m.group(2)}')) continue;
      out.add(
        goBook(
          src,
          name: nr[1][i],
          url: '$base/book/${m.group(1)}/${m.group(2)}/',
          author: nr[2][i],
          intro: nr[3][i],
          cover: goFirstOr(nr[4][i], nr[5][i]),
        ),
      );
    }
    return out;
  }
  final doc = goDoc(body);
  final out = <Book>[];
  final seen = <String>{};
  for (final box in goAll(
    doc,
    '[class]',
  ).where((e) => goHasClass(e, 'book-coverlist'))) {
    Element? a;
    for (final x in goAll(box, 'a')) {
      if (goHasClass(x, 'cover') || goHasClass(x.parent ?? x, 'name')) {
        a = x;
        break;
      }
    }
    if (a == null) continue;
    final m = _goRe46
        .firstMatch(Uri.tryParse(goAttr(a, 'href'))?.path ?? '');
    if (m == null || !seen.add('${m.group(1)}/${m.group(2)}')) continue;
    final img = goFirst(box, 'img');
    out.add(
      goBook(
        src,
        name: goTextClean(a),
        url: '$base/book/${m.group(1)}/${m.group(2)}/',
        author: goTextClean(
          goAll(
            box,
            '[class]',
          ).where((e) => goHasClass(e, 'author')).firstOrNull,
        ),
        intro: goTextClean(
          goAll(
            box,
            '[class]',
          ).where((e) => goHasClass(e, 'intro')).firstOrNull,
          br: true,
        ),
        cover: goFirstOr(goAttr(img, 'data-src'), goAttr(img, 'src')),
      ),
    );
  }
  return out;
}

Future<Book> _buguxsDetail(BookSource src, Book book) async {
  final body = (await goFetch(book.bookUrl, ua: kGoMobileUA)).body;
  final nr = GoHtmlNative.query(body, const [
    GoQuery.meta('og:novel:book_name'),
    GoQuery.meta('og:title'),
    GoQuery.meta('og:novel:author'),
    GoQuery.firstText('p.author'),
    GoQuery.meta('og:description'),
    GoQuery.firstTextBr('#bookIntro'),
    GoQuery.meta('og:image'),
  ]);
  if (nr != null) {
    return goBook(
      src,
      name: goFirstOr(
        goFirstOr(_goQ1(nr, 0), _goQ1(nr, 1)),
        book.name,
      ),
      url: book.bookUrl,
      author: goFirstOr(
        goFirstOr(_goQ1(nr, 2), _goQ1(nr, 3)),
        book.author,
      ),
      intro: goFirstOr(
        goFirstOr(_goQ1(nr, 4), _goQ1(nr, 5)),
        book.intro,
      ),
      cover: goFirstOr(_goQ1(nr, 6), book.coverUrl),
    );
  }
  final doc = goDoc(body);
  return goBook(
    src,
    name: goFirstOr(
      goFirstOr(goMeta(doc, 'og:novel:book_name'), goMeta(doc, 'og:title')),
      book.name,
    ),
    url: book.bookUrl,
    author: goFirstOr(
      goFirstOr(
        goMeta(doc, 'og:novel:author'),
        goTextClean(
          goAll(doc, 'p').where((e) => goHasClass(e, 'author')).firstOrNull,
        ),
      ),
      book.author,
    ),
    intro: goFirstOr(
      goFirstOr(
        goMeta(doc, 'og:description'),
        goTextClean(goById(doc, 'bookIntro'), br: true),
      ),
      book.intro,
    ),
    cover: goFirstOr(goMeta(doc, 'og:image'), book.coverUrl),
  );
}

Future<List<Chapter>> _buguxsToc(BookSource src, Book book) async {
  final base = kGoSiteBases['buguxs']!;
  final seg =
      Uri.tryParse(book.bookUrl)?.pathSegments
          .where((s) => s.isNotEmpty)
          .toList() ??
      [];
  if (seg.length < 2) return const [];
  final cat = seg[seg.length - 2];
  final bid = seg[seg.length - 1];
  final queue = <String>['$base/book/$cat/$bid/'];
  final visited = <String>{};
  final out = <Chapter>[];
  final seen = <String>{};
  var guard = 0;
  void consumeLink(String rawHref, String onclick, String name) {
    var href = rawHref;
    if (href.startsWith('javascript:')) {
      final m = _goRe47.firstMatch(onclick);
      if (m != null) href = m.group(1)!;
    }
    final path = Uri.tryParse(href)?.path ?? href;
    final m = _goRe48.firstMatch(path);
    if (m != null) {
      final pu = goAbs(base, path);
      if (m.group(1) == cat && m.group(2) == bid && !visited.contains(pu)) {
        queue.add(pu);
      }
      return;
    }
    final c = _goRe49.firstMatch(path);
    if (c == null || c.group(1) != cat || c.group(2) != bid) return;
    if (!seen.add(c.group(3)!)) return;
    if (name.isEmpty || name == '下一章' || name == '上一章') return;
    out.add(
      Chapter(name: name, url: '$base/book/$cat/$bid/${c.group(3)}.html'),
    );
  }

  while (queue.isNotEmpty && guard++ < 40) {
    final url = queue.removeAt(0);
    if (!visited.add(url)) continue;
    final body = (await goFetch(url, ua: kGoMobileUA)).body;
    final links = GoHtmlNative.links(body);
    final opts = links == null
        ? null
        : GoHtmlNative.query(body, const [
            GoQuery.allAttr('option', 'value'),
          ]);
    if (links != null && opts != null) {
      for (final a in links) {
        consumeLink(a.href, a.onclick, a.text);
      }
      for (final v in _goQAll(opts, 0)) {
        final m = _goRe50.firstMatch(v);
        if (m != null && m.group(1) == cat && m.group(2) == bid) {
          final pu = goAbs(base, v);
          if (!visited.contains(pu)) queue.add(pu);
        }
      }
      continue;
    }
    final doc = goDoc(body);
    for (final a in goAll(doc, 'a')) {
      consumeLink(goAttr(a, 'href'), goAttr(a, 'onclick'), goTextClean(a));
    }
    for (final opt in goAll(doc, 'option')) {
      final v = goAttr(opt, 'value');
      final m = _goRe50.firstMatch(v);
      if (m != null && m.group(1) == cat && m.group(2) == bid) {
        final pu = goAbs(base, v);
        if (!visited.contains(pu)) queue.add(pu);
      }
    }
  }
  out.sort((a, b) {
    final ai =
        int.tryParse(
          _goRe51.firstMatch(a.url)?.group(1) ?? '0',
        ) ??
        0;
    final bi =
        int.tryParse(
          _goRe51.firstMatch(b.url)?.group(1) ?? '0',
        ) ??
        0;
    return ai.compareTo(bi);
  });
  return out;
}

Future<List<String>> _buguxsContent(BookSource src, Chapter chapter) async {
  final out = <String>[];
  var url = chapter.url;
  final seen = <String>{};
  for (var page = 1; page <= 30; page++) {
    if (!seen.add(url)) break;
    final body = (await goFetch(url, ua: kGoMobileUA)).body;
    final parsed = buguxsParsePageHtml(body);
    if (!parsed.hasBox) break;
    out.addAll(parsed.lines);
    final raw = parsed.nextRaw;
    if (raw == null) break;
    final u = goAbs(url, raw);
    if (!_goRe52.hasMatch(u) || u == url) break;
    url = u;
  }
  return out;
}

/// 公开纯解析：单页正文与下一页原始 href（原生优先，null/失败回落 Dart DOM）。
({bool hasBox, List<String> lines, String? nextRaw}) buguxsParsePageHtml(
  String html,
) {
  final nat = GoExtraNative.buguxsPage(html);
  if (nat != null) {
    return (hasBox: nat.hasBox, lines: nat.lines, nextRaw: nat.nextRaw);
  }
  final doc = goDoc(html);
  final box = goById(doc, 'chaptercontent');
  if (box == null) {
    return (hasBox: false, lines: const <String>[], nextRaw: null);
  }
  final lines = <String>[];
  for (final node in box.nodes) {
    if (node is Text) {
      final t = goClean(node.text);
      if (t.isNotEmpty) lines.add(t);
    } else if (node is Element) {
      if (node.localName == 'div' &&
          (node.attributes['id'] ?? '') == 'morecontent') {
        continue;
      }
      if (node.localName != 'p' && node.localName != 'div') continue;
      final t = goTextClean(node, br: true);
      if (t.isEmpty) continue;
      if (t.startsWith('布谷小说网') && t.contains('第一时间更新')) continue;
      if (const [
        '章节内容加载失败',
        '更多内容加载中',
        '关闭浏览器的阅读模式',
        '先注册个会员',
        '此章节正在努力更新',
        '最新章节遇到防盗章节',
        '手机访问的帅哥美女读者',
      ].any(t.contains)) {
        continue;
      }
      lines.add(t);
    }
  }
  String? nextRaw;
  final nextId = goById(doc, 'next_url');
  if (nextId != null) {
    final m = _goRe47.firstMatch(goAttr(nextId, 'onclick'));
    if (m != null) nextRaw = m.group(1);
  }
  return (hasBox: true, lines: lines, nextRaw: nextRaw);
}

// ---------------------------------------------------------------------------
// AlphaPolis（alphapolis.go）
// ---------------------------------------------------------------------------

Future<List<Book>> _alphapolisSearch(BookSource src, String keyword) async {
  final base = kGoSiteBases['alphapolis']!;
  final url = '$base/search?keyword=${Uri.encodeQueryComponent(keyword)}';
  final body = (await goFetch(url)).body;
  final nr = GoHtmlNative.query(body, const [
    GoQuery.allAttr('a', 'href'),
    GoQuery.allAttr('a', 'title'),
    GoQuery.allText('a'),
    GoQuery.allFirstAttr('a', 'img', 'src'),
  ]);
  if (nr != null) {
    final hrefs = _goQAll(nr, 0);
    final titles = _goQAll(nr, 1);
    final texts = _goQAll(nr, 2);
    final imgs = _goQAll(nr, 3);
    final out = <Book>[];
    final seen = <String>{};
    for (var i = 0; i < hrefs.length; i++) {
      final href = hrefs[i];
      final m = _goRe53.firstMatch(href);
      if (m == null || !seen.add(m.group(1)!)) continue;
      final name = goFirstOr(
        i < titles.length ? titles[i] : '',
        i < texts.length ? texts[i] : '',
      );
      if (name.isEmpty) continue;
      out.add(
        goBook(
          src,
          name: name,
          url: goAbs(base, href),
          cover: goAbs(base, i < imgs.length ? imgs[i] : ''),
        ),
      );
      if (out.length >= 30) break;
    }
    return out;
  }
  final doc = goDoc(body);
  final out = <Book>[];
  final seen = <String>{};
  for (final a in goAll(doc, 'a')) {
    final m = _goRe53.firstMatch(goAttr(a, 'href'));
    if (m == null || !seen.add(m.group(1)!)) continue;
    final name = goFirstOr(goAttr(a, 'title'), goTextClean(a));
    if (name.isEmpty) continue;
    out.add(
      goBook(
        src,
        name: name,
        url: goAbs(base, goAttr(a, 'href')),
        cover: goAbs(base, goAttr(goFirst(a, 'img'), 'src')),
      ),
    );
    if (out.length >= 30) break;
  }
  return out;
}

Future<Book> _alphapolisDetail(BookSource src, Book book) async {
  final body = (await goFetch(book.bookUrl)).body;
  final nr = GoHtmlNative.query(body, const [
    GoQuery.meta('og:title'),
    GoQuery.meta('og:description'),
    GoQuery.meta('og:image'),
  ]);
  if (nr != null) {
    return goBook(
      src,
      name: goFirstOr(_goQ1(nr, 0), book.name),
      url: book.bookUrl,
      intro: goFirstOr(_goQ1(nr, 1), book.intro),
      cover: goFirstOr(_goQ1(nr, 2), book.coverUrl),
    );
  }
  final doc = goDoc(body);
  return goBook(
    src,
    name: goFirstOr(goMeta(doc, 'og:title'), book.name),
    url: book.bookUrl,
    intro: goFirstOr(goMeta(doc, 'og:description'), book.intro),
    cover: goFirstOr(goMeta(doc, 'og:image'), book.coverUrl),
  );
}

Future<List<Chapter>> _alphapolisToc(BookSource src, Book book) async {
  final body = (await goFetch(book.bookUrl)).body;
  final out = <Chapter>[];
  final seen = <String>{};
  final nat = GoHtmlNative.links(body);
  if (nat != null) {
    for (final a in nat) {
      final href = a.href;
      if (!_goRe54.hasMatch(href)) continue;
      if (!seen.add(href)) continue;
      final name = a.text;
      if (name.isEmpty) continue;
      out.add(Chapter(name: name, url: goAbs(book.bookUrl, href)));
    }
    return out;
  }
  final doc = goDoc(body);
  for (final a in goAll(doc, 'a')) {
    final href = goAttr(a, 'href');
    if (!_goRe54.hasMatch(href)) continue;
    if (!seen.add(href)) continue;
    final name = goTextClean(a);
    if (name.isEmpty) continue;
    out.add(Chapter(name: name, url: goAbs(book.bookUrl, href)));
  }
  return out;
}

Future<List<String>> _alphapolisContent(BookSource src, Chapter chapter) async {
  final body = (await goFetch(chapter.url)).body;
  final nat = GoHtmlNative.extract(
    body,
    mode: GoExtractMode.elementsBlocks,
    selector: 'p',
    br: true,
  );
  if (nat != null && nat.items.isNotEmpty) return nat.items;
  final doc = goDoc(body);
  final out = <String>[];
  for (final p in goAll(doc, 'p')) {
    final t = goTextClean(p, br: true);
    if (t.isNotEmpty) out.add(t);
  }
  return out;
}

// ---------------------------------------------------------------------------
// 刺猬猫（ciweimao.go）：搜索路径关键词 PathEscape，Cookie 只用于 AJAX
// ---------------------------------------------------------------------------

/// 取图片化章节的整页 PNG。
///
/// 【两条通道，先易后难】
/// 1. `SourceCookies` 里的网页登录态 → 纯 Dart 请求（最快，无 WebView 开销）；
/// 2. 拿不到就让浏览器发（`GoWebChannel`）：站点会话常是 HttpOnly Cookie，
///    `CookieManager.getCookie()` 只读得到 JS 能看见的那一层，
///    这时只有「从已登录的 WebView 里发请求」才带得上票。
///
/// 【为什么第 1 条几乎必然失败，仍然留着】
/// 刺猬猫的 `ci_session` 是 HttpOnly，登录成功后它只活在 WebView 的
/// Cookie 罐里，`SourceCookies` 里通常一条都没有。Dart 通道因此**绝大多数
/// 时候**会返回「没有 Cookie」；留着它是因为用户手动粘贴 Cookie 头时它能
/// 直接生效，不必等 WebView 起来。真正干活的是第 2 条。
///
/// 【失败原因要原样顶到界面】
/// 没登录、没购买、网络抖动，用户要做的事完全不同。全都塌缩成
/// 「取不到正文」的话，界面只能给一句废话。
///
/// 【为什么 Dart 通道**永远**不能短路】
/// 站点在匿名访问时也会下发 `ci_session` 与 `reader_id=0`，所以
/// `SourceCookies` 里有 Cookie 完全不等于「登录了」。Dart 通道带着这份匿名票
/// 去取图，站点照样回一张「请登录」提示条 —— 那结论看起来很像
/// `notPurchased`/`notLoggedIn`，但如果据此短路，浏览器通道（唯一持有真正
/// 登录态的通道）就永远轮不到，用户看到的就是「网页登录成功、付费章还是
/// 取不到」。所以这里**只把 Dart 通道当加速器**：成功就用，失败一律继续走
/// 浏览器，以浏览器的结论为准。
Future<CwmImageResult> _ciweimaoImage(String chapterId) async {
  final cookie = SourceCookies.headerFor('https://www.ciweimao.com/');
  CwmImageResult? viaDart;
  if (cookie.isNotEmpty) {
    viaDart = await cwmImageViaDart(chapterId, cookie: cookie);
    if (viaDart.ok) return viaDart;
  }
  final viaBrowser = await cwmImageViaBrowser(GoWebChannel.instance, chapterId);
  if (viaBrowser.ok) return viaBrowser;
  // 浏览器通道给不出结论（WebView 未就绪 / 超时）时，退回 Dart 那句。
  if (viaBrowser.failure == CwmImageFailure.network && viaDart != null) {
    return viaDart;
  }
  return viaBrowser;
}

/// 原项目 ciweimao.go：正文接口是 POST + JSON，且依赖章节页 Set-Cookie。
Future<Map<String, dynamic>?> _ciweimaoPostJson(
  String path,
  Map<String, String> form,
  String referer,
) async {
  final r = await Net.postForm(
    'https://www.ciweimao.com$path',
    form,
    referer: referer,
    ua: kGoDesktopUA,
    headers: const {
      'X-Requested-With': 'XMLHttpRequest',
      'Accept': 'application/json, text/javascript, */*; q=0.01',
    },
    cookies: true,
  );
  try {
    return jsonDecode(r.body) as Map<String, dynamic>;
  } catch (_) {
    return null;
  }
}

/// 原项目 decryptCiweimao：accessKey 首尾字符各选一把 base64 AES key，
/// 两轮 CBC 解密，每轮的 IV 是密文前 16 字节。
String _ciweimaoDecrypt(String content, dynamic keys, String accessKey) {
  if (keys is! List || keys.isEmpty || accessKey.isEmpty) return content;
  var current = content;
  final picks = <int>[
    accessKey.codeUnitAt(accessKey.length - 1) % keys.length,
    accessKey.codeUnitAt(0) % keys.length,
  ];
  for (final idx in picks) {
    try {
      final raw =
          (current.length >= 256
              ? codec_native.nativeBase64Decode(current)
              : null) ??
          base64Decode(current);
      final key = base64Decode('${keys[idx]}');
      if (raw.length <= 16 || key.isEmpty) return '';
      final plain = FqBytes.aesCbcDecrypt(
        raw.sublist(16),
        key,
        raw.sublist(0, 16),
      );
      current = utf8.decode(plain, allowMalformed: true);
    } catch (_) {
      return '';
    }
  }
  return current;
}

Future<List<Book>> _ciweimaoSearch(BookSource src, String keyword) async {
  final url =
      'https://www.ciweimao.com/get-search-book-list/0-0-0-0-0-0/'
      '${Uri.encodeQueryComponent('全部')}/${Uri.encodeQueryComponent(keyword)}/1';
  final body = (await goFetch(url, referer: 'https://www.ciweimao.com/')).body;
  final nat = GoHtmlNative.query(body, const [
    GoQuery.allAttr('li[data-book-id]', 'data-book-id'),
    GoQuery.allAttrJoin('li[data-book-id]', '.tit a', 'href'),
    GoQuery.allFirstAttr('li[data-book-id]', '.tit a', 'title'),
    GoQuery.allFirstText('li[data-book-id]', '.tit a'),
    GoQuery.allTextJoin('li[data-book-id]', 'p'),
    GoQuery.allFirstAttr('li[data-book-id]', '.cover img', 'src'),
    GoQuery.allFirstTextBr('li[data-book-id]', 'div.desc'),
  ]);
  if (nat != null &&
      nat.length == 7 &&
      nat[0].length == nat[1].length &&
      nat[0].length == nat[2].length &&
      nat[0].length == nat[3].length &&
      nat[0].length == nat[4].length &&
      nat[0].length == nat[5].length &&
      nat[0].length == nat[6].length) {
    final out = <Book>[];
    final seen = <String>{};
    for (var i = 0; i < nat[0].length; i++) {
      final id = goClean(nat[0][i]);
      if (id.isEmpty || !seen.add(id)) continue;
      final title = goClean(nat[2][i]);
      final text = goClean(nat[3][i]);
      if (nat[1][i].isEmpty && title.isEmpty && text.isEmpty) continue;
      var author = '';
      var latest = '';
      final ps = nat[4][i].isEmpty
          ? const <String>[]
          : nat[4][i].split('\u001f');
      for (final t in ps) {
        if (t.startsWith('小说作者：')) author = t.substring(5).trim();
        if (t.startsWith('最近更新：')) {
          latest = t.substring(5).trim().split('/').last.trim();
        }
      }
      final coverRaw = nat[5][i].trim();
      out.add(
        goBook(
          src,
          name: goFirstOr(title, text),
          url: 'https://www.ciweimao.com/book/$id',
          author: author,
          lastChapter: latest,
          intro: nat[6][i],
          cover: coverRaw.isEmpty
              ? ''
              : goAbs('https://www.ciweimao.com', coverRaw),
        ),
      );
    }
    return out;
  }
  final doc = goDoc(body);
  final out = <Book>[];
  final seen = <String>{};
  for (final li in goAll(doc, 'li')) {
    final id = goAttr(li, 'data-book-id');
    if (id.isEmpty || !seen.add(id)) continue;
    Element? a;
    for (final x in goAll(li, 'a')) {
      if (goHasClass(x, 'cover')) {
        a = x;
        continue;
      }
      Node? p = x.parent;
      while (p != null) {
        if (p is Element && goHasClass(p, 'tit')) {
          a = x;
          break;
        }
        p = p.parent;
      }
      if (a != null && goHasClass(a, 'cover') == false) break;
    }
    if (a == null) continue;
    var author = '';
    var latest = '';
    for (final p in goAll(li, 'p')) {
      final t = goTextClean(p);
      if (t.startsWith('小说作者：')) author = t.substring(5).trim();
      if (t.startsWith('最近更新：')) {
        latest = t.substring(5).trim().split('/').last.trim();
      }
    }
    final img = goAll(li, 'img').where((e) {
      Node? p = e.parent;
      while (p != null) {
        if (p is Element && goHasClass(p, 'cover')) return true;
        p = p.parent;
      }
      return false;
    }).firstOrNull;
    out.add(
      goBook(
        src,
        name: goFirstOr(goAttr(a, 'title'), goTextClean(a)),
        url: 'https://www.ciweimao.com/book/$id',
        author: author,
        lastChapter: latest,
        intro: goTextClean(
          goAll(li, '[class]')
              .where((e) => e.localName == 'div' && goHasClass(e, 'desc'))
              .firstOrNull,
          br: true,
        ),
        cover: goAbs('https://www.ciweimao.com', goAttr(img, 'src')),
      ),
    );
  }
  return out;
}

Future<Book> _ciweimaoDetail(BookSource src, Book book) async {
  final body = (await goFetch(book.bookUrl, cookie: true)).body;
  final nr = GoHtmlNative.query(body, const [
    GoQuery.meta('og:novel:book_name'),
    GoQuery.firstText('h1.title'),
    GoQuery.meta('og:novel:author'),
    GoQuery.meta('og:description'),
    GoQuery.firstText('div.book-desc'),
    GoQuery.meta('og:image'),
  ]);
  if (nr != null) {
    return goBook(
      src,
      name: goFirstOr(goFirstOr(_goQ1(nr, 0), _goQ1(nr, 1)), book.name),
      url: book.bookUrl,
      author: goFirstOr(_goQ1(nr, 2), book.author),
      intro: goFirstOr(
        goFirstOr(_goQ1(nr, 3), _goQ1(nr, 4)),
        book.intro,
      ),
      cover: goFirstOr(_goQ1(nr, 5), book.coverUrl),
    );
  }
  final doc = goDoc(body);
  return goBook(
    src,
    name: goFirstOr(
      goFirstOr(
        goMeta(doc, 'og:novel:book_name'),
        goTextClean(
          goAll(doc, 'h1').where((e) => goHasClass(e, 'title')).firstOrNull,
        ),
      ),
      book.name,
    ),
    url: book.bookUrl,
    author: goFirstOr(goMeta(doc, 'og:novel:author'), book.author),
    intro: goFirstOr(
      goFirstOr(
        goMeta(doc, 'og:description'),
        goTextClean(
          goAll(doc, '[class]')
              .where((e) => e.localName == 'div' && goHasClass(e, 'book-desc'))
              .firstOrNull,
        ),
      ),
      book.intro,
    ),
    cover: goFirstOr(goMeta(doc, 'og:image'), book.coverUrl),
  );
}

List<Chapter> _ciweimaoParseTocHtml(String body, {required bool mobile}) {
  final nat = GoHtmlNative.toc(
    body,
    spec: GoTocSpec(
      events: true,
      headingSelector: mobile ? 'h2,h3' : 'h4.sub-tit',
      linkSelector: 'a',
      requireAncestorAnyClasses: mobile
          ? const <String>[]
          : const <String>['book-chapter-list', 'book-chapter-box'],
    ),
  );
  if (nat != null) {
    final out = <Chapter>[];
    final seen = <String>{};
    var volume = '正文';
    for (final ev in nat) {
      if (ev.isVolume) {
        if (ev.volume.isNotEmpty) volume = ev.volume;
        continue;
      }
      final a = ev.link!;
      final href = a.href;
      if (href.isEmpty || href.startsWith('javascript:')) continue;
      final m = _goRe55.firstMatch(Uri.tryParse(href)?.path ?? href);
      if (m == null || !seen.add(m.group(1)!)) continue;
      final name = a.text;
      if (name.isEmpty) continue;
      out.add(
        Chapter(
          name: name,
          url: 'https://www.ciweimao.com/chapter/${m.group(1)}',
          volume: volume,
        ),
      );
    }
    return out;
  }
  return _ciweimaoParseToc(goDoc(body), mobile: mobile);
}

List<Chapter> _ciweimaoParseToc(Node root, {required bool mobile}) {
  final out = <Chapter>[];
  final seen = <String>{};
  var volume = '正文';
  for (final e in goAll(root, '*')) {
    if (mobile) {
      if (e.localName == 'h2' || e.localName == 'h3') {
        final t = goTextClean(e);
        if (t.isNotEmpty) volume = t;
      }
    } else if (e.localName == 'h4' && goHasClass(e, 'sub-tit')) {
      final t = goTextClean(e);
      if (t.isNotEmpty) volume = t;
    }
    if (e.localName != 'a') continue;
    if (!mobile) {
      Node? p = e.parent;
      var inList = false;
      while (p != null) {
        if (p is Element &&
            (goHasClass(p, 'book-chapter-list') ||
                goHasClass(p, 'book-chapter-box'))) {
          inList = true;
          break;
        }
        p = p.parent;
      }
      if (!inList) continue;
    }
    final href = goAttr(e, 'href');
    if (href.isEmpty || href.startsWith('javascript:')) continue;
    final m = _goRe55
        .firstMatch(Uri.tryParse(href)?.path ?? href);
    if (m == null || !seen.add(m.group(1)!)) continue;
    final name = goTextClean(e);
    if (name.isEmpty) continue;
    out.add(
      Chapter(
        name: name,
        url: 'https://www.ciweimao.com/chapter/${m.group(1)}',
        volume: volume,
      ),
    );
  }
  return out;
}

Future<List<Chapter>> _ciweimaoToc(BookSource src, Book book) async {
  final id = _goRe13.firstMatch(book.bookUrl)?.group(1) ?? '';
  if (id.isEmpty) return const [];

  // App API 一次拿全部分卷 + 章节（网页接口要逐页拼），且章号格式与
  // 网页目录一致，旧 toc 不用迁移。没登录时接口会返回 200001，退回网页。
  if (CwmApi.instance.session != null) {
    try {
      final list = await CwmApi.instance.catalog(id);
      if (list.isNotEmpty) return [for (final c in list) c.toChapter()];
    } catch (_) {
      // 接口抽风时退回网页，别让一个请求失败挡住整本书
    }
  }

  // 原项目目录不是详情页里的静态列表，而是这个 POST 接口返回 HTML 片段。
  final r = await Net.postForm(
    'https://www.ciweimao.com/chapter/get_chapter_list_in_chapter_detail',
    {'book_id': id, 'chapter_id': '0', 'orderby': '0'},
    referer: book.bookUrl,
    ua: kGoDesktopUA,
    headers: const {'X-Requested-With': 'XMLHttpRequest'},
    cookies: true,
  );
  var out = _ciweimaoParseTocHtml(r.body, mobile: false);
  if (out.isEmpty) {
    final wap = await goFetch(
      'https://wap.ciweimao.com/book/$id',
      referer: book.bookUrl,
      cookie: true,
    );
    out = _ciweimaoParseTocHtml(wap.body, mobile: true);
  }
  return out;
}

Future<List<String>> _ciweimaoContent(BookSource src, Chapter chapter) async {
  final cid =
      _goRe55
          .firstMatch(Uri.tryParse(chapter.url)?.path ?? chapter.url)
          ?.group(1) ??
      '';
  if (cid.isEmpty) return const [];

  // App API 优先：登录后 VIP 章在这里是纯文本，网页端只会给图片。
  //
  // 【不要一见 fatal 就 rethrow】
  // App 票据打 `app.hbooker.com`，网页票据打 `www.ciweimao.com`，两套互不
  // 通用。用户只登了网页（图片章的必经之路）时，App 接口必然回
  // 「未购买或需要登录」，但那不代表网页那条路也走不通 —— 网页图片链路
  // 恰好是唯一能出图的路。把 App 的 fatal 直接上抛，等于把可用的通道
  // 掐死在能用之前，用户看到的就是「明明买了/登了，付费章还是取不到」。
  // 所以这里记下 App 的结论，失败后继续走网页；只有网页也拿不到，
  // 才把更具体的那个原因报出去。
  ChapterAccessException? appErr;
  if (CwmApi.instance.session != null) {
    try {
      return await CwmApi.instance.chapter(cid, title: chapter.name);
    } on ChapterAccessException catch (e) {
      appErr = e;
    } catch (_) {
      // 网络/解析失败退回网页通道
    }
  }

  Map<String, dynamic>? info;
  var accessKey = '';
  for (var attempt = 0; attempt < 3; attempt++) {
    if (attempt > 0) {
      await Future<void>.delayed(Duration(milliseconds: 180 * (attempt + 1)));
    }
    // 先取章节页，让网络层接住站点会话 Cookie；后续两个 POST 依赖它。
    await goFetch(
      chapter.url,
      referer: 'https://www.ciweimao.com/',
      cookie: true,
    );
    final session = await _ciweimaoPostJson('/chapter/ajax_get_session_code', {
      'chapter_id': cid,
    }, chapter.url);
    accessKey = '${session?['chapter_access_key'] ?? ''}';
    if (accessKey.isEmpty) continue;
    final candidate = await _ciweimaoPostJson(
      '/chapter/get_book_chapter_detail_info',
      {'chapter_id': cid, 'chapter_access_key': accessKey},
      chapter.url,
    );
    if (candidate == null || '${candidate['code'] ?? ''}' != '100000') {
      // 400002 = 此章节需图片化：网页不再给文本，只能走图片链路。
      if ('${candidate?['code'] ?? ''}' == kCwmNeedImageCode) {
        final img = await _ciweimaoImage(cid);
        if (img.ok) {
          PendingChapterImages.put(cid, [img.bytes!]);
          return [imageLine(cid)];
        }
        // 取不到图就直接抛，别 continue 到下一轮重试：
        // 同一个账号对同一章的结果不会因为重试而变，而图片链路本身
        // 已经试过两条通道，再跑两轮只是白白多等十几秒。
        throw ChapterAccessException(
          img.hint,
          blocker: switch (img.failure) {
            CwmImageFailure.notLoggedIn => ChapterBlocker.login,
            CwmImageFailure.notPurchased => ChapterBlocker.purchase,
            _ => ChapterBlocker.blocked,
          },
        );
      }
      continue;
    }
    final d = candidate['data'];
    final payload = d is Map ? d : candidate;
    if (payload['chapter_content'] is String || payload['content'] is String) {
      info = candidate;
      break;
    }
  }
  if (info == null) {
    // 网页这条也空了。App 那边若有明确结论（未登录/未购买），它比
    // 「取不到正文」有用得多：用户能据此去登录或去订阅。
    if (appErr != null) throw appErr;
    return const [];
  }
  // 线上接口的字段直接顶在 envelope 上；原项目结构体也按顶层字段解码。
  final rawData = info['data'];
  final data = rawData is Map ? rawData : info;
  final keys = data['encryt_keys'] ?? data['encrypt_keys'];
  final plain = _ciweimaoDecrypt(
    '${data['chapter_content'] ?? data['content'] ?? ''}',
    keys,
    accessKey,
  );
  if (plain.isEmpty) return const [];
  return ciweimaoParseContentHtml(plain);
}

/// 公开纯解析：解密后的正文 HTML（原生优先，null/失败回落 Dart DOM）。
List<String> ciweimaoParseContentHtml(String html) {
  if (html.isEmpty) return const [];
  final nat = GoExtraNative.ciweimaoContent(html);
  if (nat != null) return nat;
  final doc = goDoc(html);
  for (final s in goAll(doc, 'span')) {
    s.remove();
  }
  final out = <String>[];
  for (final p in goAll(doc, 'p')) {
    final t = goTextClean(p, br: true);
    if (t.isNotEmpty) out.add(t);
  }
  if (out.isEmpty) {
    for (final line in goTextClean(doc.body, br: true).split('\n')) {
      final t = line.trim();
      if (t.isNotEmpty) out.add(t);
    }
  }
  return out;
}

// ---------------------------------------------------------------------------
// ESJZone（esjzone.go）：搜索/详情/正文全部多镜像竞速，章节可能要登录
// ---------------------------------------------------------------------------

Future<List<Book>> _esjSearch(BookSource src, String keyword) async {
  final hosts = <String>['https://www.esjzone.one', ...src.mirrorUrls];
  for (final host in hosts) {
    try {
      final url = '$host/tags/${Uri.encodeQueryComponent(keyword)}/';
      final body = (await goFetch(url, referer: '$host/')).body;
      final nat = GoHtmlNative.query(body, const [
        GoQuery.allAttrJoin('.card-body', '.card-title a', 'href'),
        GoQuery.allFirstText('.card-body', '.card-title a'),
        GoQuery.allFirstNearAttr('.card-body', '.lazyload', 'data-src'),
        GoQuery.allFirstText('.card-body', '.card-ep'),
      ]);
      final out = <Book>[];
      final seen = <String>{};
      if (nat != null &&
          nat.length == 4 &&
          nat[0].length == nat[1].length &&
          nat[0].length == nat[2].length &&
          nat[0].length == nat[3].length) {
        for (var i = 0; i < nat[0].length; i++) {
          final href = nat[0][i].isEmpty
              ? ''
              : nat[0][i].split('\u001f').first;
          final m = _goRe56.firstMatch(Uri.tryParse(href)?.path ?? '');
          if (m == null || !seen.add(m.group(1)!)) continue;
          final coverRaw = nat[2][i].trim();
          out.add(
            goBook(
              src,
              name: nat[1][i],
              url: 'https://www.esjzone.one/detail/${m.group(1)}.html',
              cover: coverRaw.isEmpty ? '' : goAbs(host, coverRaw),
              lastChapter: nat[3][i],
            ),
          );
        }
        if (out.isNotEmpty) return out;
        continue;
      }
      final doc = goDoc(body);
      for (final card in goAll(
        doc,
        '[class]',
      ).where((e) => goHasClass(e, 'card-body'))) {
        Element? a;
        for (final x in goAll(card, 'a')) {
          Node? p = x.parent;
          while (p != null) {
            if (p is Element && goHasClass(p, 'card-title')) {
              a = x;
              break;
            }
            p = p.parent;
          }
          if (a != null) break;
        }
        if (a == null) continue;
        final m = _goRe56
            .firstMatch(Uri.tryParse(goAttr(a, 'href'))?.path ?? '');
        if (m == null || !seen.add(m.group(1)!)) continue;
        Element? img;
        for (final e in goAll(card.parent ?? card, '[class]')) {
          if (goHasClass(e, 'lazyload')) {
            img = e;
            break;
          }
        }
        out.add(
          goBook(
            src,
            name: goTextClean(a),
            url: 'https://www.esjzone.one/detail/${m.group(1)}.html',
            cover: goAbs(host, goAttr(img, 'data-src')),
            lastChapter: goTextClean(
              goAll(
                card,
                '[class]',
              ).where((e) => goHasClass(e, 'card-ep')).firstOrNull,
            ),
          ),
        );
      }
      if (out.isNotEmpty) return out;
    } catch (_) {}
  }
  return const [];
}

Future<Book> _esjDetail(BookSource src, Book book) async {
  for (final host in <String>['https://www.esjzone.one', ...src.mirrorUrls]) {
    try {
      final r = await goFetch('$host/detail/${_idOf(book.bookUrl)}.html');
      if (!r.body.contains('chapterList')) continue;
      final nr = GoHtmlNative.query(r.body, const [
        GoQuery.firstText('h2.text-normal'),
        GoQuery.firstText('.description'),
        GoQuery.firstAttr('.product-gallery img', 'src'),
      ]);
      if (nr != null) {
        return goBook(
          src,
          name: goFirstOr(_goQ1(nr, 0), book.name),
          url: book.bookUrl,
          intro: goFirstOr(_goQ1(nr, 1), book.intro),
          cover: goFirstOr(
            goAbs(host, _goQ1(nr, 2)),
            book.coverUrl,
          ),
        );
      }
      final doc = goDoc(r.body);
      return goBook(
        src,
        name: goFirstOr(
          goTextClean(
            goAll(doc, '[class]')
                .where(
                  (e) => e.localName == 'h2' && goHasClass(e, 'text-normal'),
                )
                .firstOrNull,
          ),
          book.name,
        ),
        url: book.bookUrl,
        intro: goFirstOr(
          goTextClean(
            goAll(
              doc,
              '[class]',
            ).where((e) => goHasClass(e, 'description')).firstOrNull,
          ),
          book.intro,
        ),
        cover: goFirstOr(
          goAbs(
            host,
            goAttr(
              goAll(doc, 'img').where((e) {
                Node? p = e.parent;
                while (p != null) {
                  if (p is Element && goHasClass(p, 'product-gallery'))
                    return true;
                  p = p.parent;
                }
                return false;
              }).firstOrNull,
              'src',
            ),
          ),
          book.coverUrl,
        ),
      );
    } catch (_) {}
  }
  return book;
}

Future<List<Chapter>> _esjToc(BookSource src, Book book) async {
  final host = 'https://www.esjzone.one';
  final body = (await goFetch(book.bookUrl)).body;
  final out = <Chapter>[];
  final seen = <String>{};
  final nat = GoHtmlNative.toc(
    body,
    spec: const GoTocSpec(
      events: true,
      scopeSelector: '#chapterList',
      scopeFallbackRoot: true,
      headingSelector: 'summary',
      linkSelector: 'a',
      linkNameAttr: 'data-title',
    ),
  );
  if (nat != null) {
    var volume = '正文';
    for (final ev in nat) {
      if (ev.isVolume) {
        volume = ev.volume;
        continue;
      }
      final a = ev.link!;
      final m = _goRe57.firstMatch(Uri.tryParse(a.href)?.path ?? '');
      if (m == null || !seen.add(m.group(2)!)) continue;
      final name = a.nameAttr.isNotEmpty ? a.nameAttr : a.text;
      if (name.isEmpty) continue;
      out.add(
        Chapter(
          name: name,
          url: '$host/forum/${m.group(1)}/${m.group(2)}.html',
          volume: volume,
        ),
      );
    }
    return out;
  }
  final doc = goDoc(body);
  final list = goById(doc, 'chapterList') ?? doc;
  var volume = '正文';
  for (final e in goAll(list, '*')) {
    if (e.localName == 'details') {
      final s = goFirst(e, 'summary');
      if (s != null) volume = goTextClean(s);
    }
    if (e.localName != 'a') continue;
    final m = _goRe57
        .firstMatch(Uri.tryParse(goAttr(e, 'href'))?.path ?? '');
    if (m == null || !seen.add(m.group(2)!)) continue;
    final name = goFirstOr(goAttr(e, 'data-title'), goTextClean(e));
    if (name.isEmpty) continue;
    out.add(
      Chapter(
        name: name,
        url: '$host/forum/${m.group(1)}/${m.group(2)}.html',
        volume: volume,
      ),
    );
  }
  return out;
}

Future<List<String>> _esjContent(BookSource src, Chapter chapter) async {
  for (final host in <String>['https://www.esjzone.one', ...src.mirrorUrls]) {
    final url = chapter.url.replaceFirst(_goRe58, host);
    try {
      final body = (await goFetch(url, cookie: true, referer: host)).body;
      final nat = GoHtmlNative.extract(
        body,
        mode: GoExtractMode.containerLines,
        scopeSelector: '.forum-content',
        br: true,
        precheckOuterContains: 'mem_login|會員登入',
      );
      if (nat != null) {
        if (nat.precheckHit) continue;
        if (nat.items.isNotEmpty) {
          final out = <String>[];
          for (final line in nat.items) {
            final t = line.trim();
            if (t.isNotEmpty) out.add(t);
          }
          if (out.isNotEmpty) return out;
        }
      }
      final doc = goDoc(body);
      if (doc.outerHtml.contains('mem_login') || doc.outerHtml.contains('會員登入'))
        continue;
      Element? box;
      for (final e in goAll(doc, '[class]')) {
        if (goHasClass(e, 'forum-content')) {
          box = e;
          break;
        }
      }
      if (box == null) continue;
      final out = <String>[];
      for (final line in goTextClean(box, br: true).split('\n')) {
        final t = line.trim();
        if (t.isNotEmpty) out.add(t);
      }
      if (out.isNotEmpty) return out;
    } catch (_) {}
  }
  return const [];
}

String _idOf(String url) =>
    _goRe59.allMatches(url).last.group(1) ?? '';

// ---------------------------------------------------------------------------
// KadoKado（kadokado.go）：全 JSON API
// ---------------------------------------------------------------------------

Future<Map<String, dynamic>?> _kadokadoJson(
  String path, [
  Map<String, String>? query,
]) async {
  final uri = Uri.parse('https://api.kadokado.com.tw$path')
      .replace(queryParameters: query);
  final r = await goFetch(
    uri.toString(),
    headers: const {
      'Accept': 'application/json, text/plain, */*',
      'Accept-Language': 'zh-TW,zh;q=0.9,en;q=0.8',
    },
    referer: 'https://www.kadokado.com.tw/',
  );
  try {
    return jsonDecode(r.body) as Map<String, dynamic>;
  } catch (_) {
    return null;
  }
}

Future<List<Book>> _kadokadoSearch(BookSource src, String keyword) async {
  final j = await _kadokadoJson('/v3/search', {
    'order': 'Relevance',
    'typeFilter': 'All',
    'statusFilter': 'All',
    'rRatedFilter': 'All',
    'paidContentFilter': 'All',
    'wordCountFilter': 'All',
    'keyword': keyword,
    'current': '1',
    'limit': '96',
  });
  final data = j?['data'];
  if (data is! List) return const [];
  final out = <Book>[];
  for (final e in data) {
    if (e is! Map) continue;
    final id = '${e['id'] ?? ''}';
    if (id == '0' || id.isEmpty) continue;
    final covers = e['coverUrls'];
    out.add(
      goBook(
        src,
        name: '${e['displayName'] ?? ''}'.trim(),
        url: 'https://www.kadokado.com.tw/book/$id',
        author: '${e['ownerDisplayName'] ?? ''}'.trim(),
        intro: goFirstOr(
          '${e['logline'] ?? ''}'.trim(),
          '${e['oneLineIntro'] ?? ''}'.trim(),
        ),
        cover: covers is List && covers.isNotEmpty ? '${covers.first}' : '',
      ),
    );
  }
  return out;
}

Future<Book> _kadokadoDetail(BookSource src, Book book) async {
  final id = _idOf(book.bookUrl);
  final j = await _kadokadoJson('/v2/titles/${Uri.encodeQueryComponent(id)}');
  final info = j?['data'];
  if (info is! Map) return book;
  final covers = info['coverUrls'];
  return goBook(
    src,
    name: goFirstOr('${info['displayName'] ?? ''}'.trim(), book.name),
    url: book.bookUrl,
    intro: goFirstOr(
      '${info['logline'] ?? ''}'.trim(),
      '${info['oneLineIntro'] ?? ''}'.trim(),
    ),
    cover: covers is List && covers.isNotEmpty
        ? '${covers.first}'.replaceFirst(_goRe9, 'https://')
        : book.coverUrl,
  );
}

Future<List<Chapter>> _kadokadoToc(BookSource src, Book book) async {
  final id = _idOf(book.bookUrl);
  final j = await _kadokadoJson(
    '/v3/title/${Uri.encodeQueryComponent(id)}/collection',
  );
  final data = j?['data'];
  if (data is! List) return const [];
  final out = <Chapter>[];
  for (final vol in data) {
    if (vol is! Map) continue;
    final items = vol['chapters'];
    if (items is! List) continue;
    for (final item in items) {
      if (item is! Map) continue;
      final cid = '${item['chapterId'] ?? ''}';
      if (cid == '0' || cid.isEmpty) continue;
      out.add(
        Chapter(
          name: '${item['chapterDisplayName'] ?? ''}'.trim(),
          url: 'https://www.kadokado.com.tw/chapter/$cid?titleId=$id',
          volume: '${vol['collectionDisplayName'] ?? '正文'}',
        ),
      );
    }
  }
  return out;
}

Future<List<String>> _kadokadoContent(BookSource src, Chapter chapter) async {
  final cid = _goRe55.firstMatch(chapter.url)?.group(1) ?? '';
  if (cid.isEmpty) return const [];
  final j = await _kadokadoJson(
    '/v3/chapter/${Uri.encodeQueryComponent(cid)}/content',
  );
  final content = j?['data']?['content'] ?? j?['content'];
  if (content is! String || content.isEmpty) return const [];
  final nat = GoHtmlNative.extract(
    content,
    mode: GoExtractMode.elementsBlocks,
    selector: 'p',
    wrapFragment: true,
  );
  if (nat != null && nat.items.isNotEmpty) return nat.items;
  final doc = goDoc(content);
  final out = <String>[];
  for (final p in goAll(doc, 'p')) {
    final t = goTextClean(p);
    if (t.isNotEmpty) out.add(t);
  }
  return out;
}

// ---------------------------------------------------------------------------
// 17K（n17k.go / n17k_search.go）：搜索走 h5 JSON API
// ---------------------------------------------------------------------------

Future<List<Book>> _n17kSearch(BookSource src, String keyword) async {
  final url =
      'https://h5.17k.com/ck/search/list?appKey=1351550300'
      '&fuzzySearchType=1&keyword=${Uri.encodeQueryComponent(keyword)}&page=1';
  final r = await goFetch(
    url,
    headers: const {'Accept': 'application/json, text/plain, */*'},
    referer: 'https://h5.17k.com/',
  );
  final out = <Book>[];
  try {
    final j = jsonDecode(r.body) as Map<String, dynamic>;
    final list = (j['data']?['lists']) as List?;
    if (list == null) return const [];
    for (final e in list) {
      if (e is! Map) continue;
      final rawId = e['id'];
      String id = '';
      if (rawId is String) {
        id = rawId;
      } else if (rawId is num) {
        id = rawId.toInt().toString();
      }
      if (id.isEmpty || id == 'null') continue;
      final name = goClean('${e['bookName'] ?? ''}');
      if (name.isEmpty) continue;
      out.add(
        goBook(
          src,
          name: name,
          url: 'https://www.17k.com/book/$id.html',
          author: goClean('${e['authorPenName'] ?? ''}'),
          intro: goClean('${e['introduction'] ?? ''}'),
          lastChapter: goClean('${e['lastUpdateChapterName'] ?? ''}'),
          cover: goAbs('https://www.17k.com', '${e['coverImg'] ?? ''}'),
        ),
      );
    }
  } catch (_) {}
  return out;
}

Future<Book> _n17kDetail(BookSource src, Book book) async {
  final body = (await goFetch(book.bookUrl)).body;
  return n17kParseDetail(src, book, body);
}

/// 公开纯解析（原生优先，null/失败回落 Dart DOM），供单测与对拍直接调用。
Book n17kParseDetail(BookSource src, Book book, String html) {
  final nat = GoExtraNative.n17kDetail(html);
  if (nat != null) {
    return goBook(
      src,
      name: goFirstOr(nat.name, book.name),
      url: book.bookUrl,
      intro: goFirstOr(nat.intro, book.intro),
      cover: goFirstOr(nat.cover, book.coverUrl),
    );
  }
  final doc = goDoc(html);
  var name = '';
  for (final e in goAll(doc, 'a')) {
    Node? p = e.parent;
    var info = false;
    var sign = false;
    while (p != null) {
      if (p is Element) {
        if (goHasClass(p, 'Info')) info = true;
        if (goHasClass(p, 'Sign')) sign = true;
      }
      p = p.parent;
    }
    if (!info || !sign) continue;
    if (e.parent?.localName != 'h1' && goAll(e, 'h1').isEmpty) continue;
    final t = goTextClean(e);
    if (t.isEmpty) continue;
    name = t;
    break;
  }
  return goBook(
    src,
    name: goFirstOr(name, book.name),
    url: book.bookUrl,
    intro: goFirstOr(
      goTextClean(
        goAll(doc, 'p').where((e) => goHasClass(e, 'intro')).firstOrNull,
      ),
      book.intro,
    ),
    cover: goFirstOr(goAttr(goById(doc, 'bookCover'), 'src'), book.coverUrl),
  );
}

Future<List<Chapter>> _n17kToc(BookSource src, Book book) async {
  final id =
      _goRe60.firstMatch(book.bookUrl)?.group(1) ?? '';
  if (id.isEmpty) return const [];
  final body = (await goFetch('https://www.17k.com/list/$id.html')).body;
  return n17kParseTocHtml(body);
}

/// 公开纯解析（原生优先，null/失败回落 Dart DOM），供单测与对拍直接调用。
List<Chapter> n17kParseTocHtml(String html) {
  final nat = GoExtraNative.n17kToc(html);
  if (nat != null) {
    final out = <Chapter>[];
    final seen = <String>{};
    for (final l in nat) {
      final m = _goRe61.firstMatch(Uri.tryParse(l.href)?.path ?? '');
      if (m == null || l.name.isEmpty || !seen.add(m.group(2)!)) continue;
      out.add(
        Chapter(
          name: l.name,
          url: 'https://www.17k.com/chapter/${m.group(1)}/${m.group(2)}.html',
          volume: l.volume.isEmpty ? '正文' : l.volume,
        ),
      );
    }
    return out;
  }
  final doc = goDoc(html);
  final out = <Chapter>[];
  final seen = <String>{};
  for (final vol in goAll(
    doc,
    '[class]',
  ).where((e) => e.localName == 'dl' && goHasClass(e, 'Volume'))) {
    final volume = goTextClean(
      goAll(
        vol,
        '[class]',
      ).where((e) => e.localName == 'span' && goHasClass(e, 'tit')).firstOrNull,
    );
    for (final a in goAll(vol, 'a')) {
      if (a.parent?.localName != 'dd') continue;
      final m = _goRe61
          .firstMatch(Uri.tryParse(goAttr(a, 'href'))?.path ?? '');
      if (m == null) continue;
      final lock = goFirst(a, 'span');
      if (lock != null && (lock.attributes['class'] ?? '').contains('vip'))
        continue;
      final name = goFirstOr(goTextClean(lock), goTextClean(a));
      if (name.isEmpty || !seen.add(m.group(2)!)) continue;
      out.add(
        Chapter(
          name: name,
          url: 'https://www.17k.com/chapter/${m.group(1)}/${m.group(2)}.html',
          volume: volume.isEmpty ? '正文' : volume,
        ),
      );
    }
  }
  return out;
}

Future<List<String>> _n17kContent(BookSource src, Chapter chapter) async {
  final body = (await goFetch(chapter.url)).body;
  final nat = GoHtmlNative.extract(
    body,
    mode: GoExtractMode.elementsBlocks,
    scopeSelector: '#readArea',
    scopeFallbackRoot: true,
    selector: 'p',
    excludeClasses: const ['copy'],
    precheckOuterContains: 'VIP章节, 余下还有',
  );
  if (nat != null) {
    if (nat.precheckHit) return const [];
    if (nat.items.isNotEmpty) return nat.items;
  }
  final doc = goDoc(body);
  if (doc.outerHtml.contains('VIP章节, 余下还有')) return const [];
  final area = goById(doc, 'readArea') ?? doc;
  final out = <String>[];
  for (final p in goAll(area, 'p')) {
    if (goHasClass(p, 'copy')) continue;
    final t = goTextClean(p);
    if (t.isNotEmpty) out.add(t);
  }
  return out;
}

// ---------------------------------------------------------------------------
// QQ阅读（qqreader.go）：全 JSON API，已购章节靠用户 Cookie
// ---------------------------------------------------------------------------

Future<Map<String, dynamic>?> _qqJson(
  String path, [
  Map<String, String>? query,
]) => _apiJson('https://book.qq.com$path', query, true);

Future<Map<String, dynamic>?> _apiJson(
  String url, [
  Map<String, String>? query,
  bool cookie = false,
]) async {
  final uri = Uri.parse(url).replace(queryParameters: query);
  final r = await goFetch(
    uri.toString(),
    headers: const {'Accept': 'application/json, text/plain, */*'},
    referer: 'https://book.qq.com/',
    cookie: cookie,
  );
  try {
    return jsonDecode(r.body) as Map<String, dynamic>;
  } catch (_) {
    return null;
  }
}

Future<List<Book>> _qqSearch(BookSource src, String keyword) async {
  final j = await _qqJson('/api/booksearch/query', {
    'keyWord': keyword,
    'pageNo': '1',
    'pageSize': '20',
    'isSo': '1',
  });
  final list = j?['data']?['bookList'];
  if (list is! List) return const [];
  final out = <Book>[];
  for (final e in list) {
    if (e is! Map) continue;
    final id = '${e['bid'] ?? ''}';
    if (id == '0' || id.isEmpty) continue;
    final digits = id
        .padLeft(3, '0')
        .substring(id.length < 3 ? 0 : id.length - 3);
    out.add(
      goBook(
        src,
        name: goClean('${e['title'] ?? ''}'),
        url: 'https://book.qq.com/book-detail/$id',
        author: goClean('${e['author'] ?? ''}'),
        intro: goClean('${e['intro'] ?? ''}'),
        cover:
            'https://wfqqreader-1252317822.image.myqcloud.com/cover/$digits/$id/t5_$id.jpg',
      ),
    );
  }
  return out;
}

Future<Book> _qqDetail(BookSource src, Book book) async {
  final id =
      _goRe62.firstMatch(book.bookUrl)?.group(1) ?? '';
  final j = await _qqJson('/api/book/detail', {'bid': id});
  final d = j?['data'];
  if (d is! Map) return book;
  final digits = id
      .padLeft(3, '0')
      .substring(id.length < 3 ? 0 : id.length - 3);
  return goBook(
    src,
    name: goFirstOr(goClean('${d['title'] ?? ''}'), book.name),
    url: book.bookUrl,
    author: goFirstOr(goClean('${d['author'] ?? ''}'), book.author),
    intro: goFirstOr(goClean('${d['intro'] ?? ''}'), book.intro),
    cover: goFirstOr(
      goClean('${d['cover'] ?? ''}'),
      'https://wfqqreader-1252317822.image.myqcloud.com/cover/$digits/$id/t5_$id.jpg',
    ),
  );
}

Future<List<Chapter>> _qqToc(BookSource src, Book book) async {
  final id =
      _goRe62.firstMatch(book.bookUrl)?.group(1) ?? '';
  final j = await _qqJson('/api/book/detail/chapters', {'bid': id});
  final data = j?['data'];
  // 原项目 qqReaderCatalogEnvelope.Data 是数组；线上偶发包成 {chapterList:[]}。
  final list = data is List
      ? data
      : (data is Map ? (data['chapterList'] ?? data['chapters']) : null);
  if (list is! List) return const [];
  final out = <Chapter>[];
  for (final e in list) {
    if (e is! Map) continue;
    final cid = '${e['cid'] ?? e['chapterId'] ?? ''}';
    if (cid == '0' || cid.isEmpty) continue;
    final name = goClean('${e['chapterName'] ?? e['title'] ?? ''}');
    if (name.isEmpty) continue;
    out.add(Chapter(name: name, url: 'https://book.qq.com/book-read/$id/$cid'));
  }
  return out;
}

Future<List<String>> _qqContent(BookSource src, Chapter chapter) async {
  final m = _goRe63.firstMatch(chapter.url);
  if (m == null) return const [];
  final j = await _qqJson('/api/book/read', {
    'bid': m.group(1)!,
    'cid': m.group(2)!,
  });
  final d = j?['data'];
  if (d is! Map) return const [];
  if (d['encrypt'] == true || d['fontEncrypt'] == true) return const [];
  final auth = d['authStatus'];
  if (auth is num && auth == 0) return const [];
  final raw = '${d['content'] ?? ''}';
  if (raw.isEmpty) return const [];

  // 原项目 qqReaderParagraphs：优先 p/h 标签，没有就按正文里的换行拆段。
  final title = goClean('${d['chapterTitle'] ?? ''}');
  final titleKey = title.replaceAll(_goRe1, '');
  final out = <String>[];
  void add(String t) {
    if (t.isEmpty || t.replaceAll(_goRe1, '') == titleKey) return;
    out.add(t);
  }

  final nr = GoHtmlNative.query(raw, const [
    GoQuery.allTextBr('p'),
    GoQuery.allTextBr('h2'),
    GoQuery.allTextBr('h3'),
    GoQuery.allTextBr('h4'),
    GoQuery.allTextBr('h5'),
    GoQuery.allTextBr('h6'),
  ]);
  if (nr != null && nr.length == 6) {
    final nativeNodes = <String>[for (final list in nr) ...list];
    if (nativeNodes.isNotEmpty) {
      for (final t in nativeNodes) add(t);
      return out;
    }
    for (final line in goClean(raw).split('\n')) add(line.trim());
    return out;
  }
  final doc = goDoc(raw);
  final nodes = <Element>[
    for (final tag in const ['p', 'h2', 'h3', 'h4', 'h5', 'h6'])
      ...goAll(doc, tag),
  ];
  if (nodes.isNotEmpty) {
    for (final e in nodes) {
      add(goTextClean(e, br: true));
    }
  } else {
    for (final line in goClean(raw).split('\n')) {
      add(line.trim());
    }
  }
  return out;
}

// ---------------------------------------------------------------------------
// 若初文学（ruochu.go）：搜索 JSON + 正文 JSONP
// ---------------------------------------------------------------------------

Future<List<Book>> _ruochuSearch(BookSource src, String keyword) async {
  final url =
      'https://search.ruochu.com/web/search?queryString='
      '${Uri.encodeQueryComponent(keyword)}&highlight=false&page=1&f=f&objectType=2';
  final r = await goFetch(
    url,
    headers: const {'Accept': 'application/json, text/javascript, */*; q=0.01'},
    referer:
        'https://www.ruochu.com/search?keyword=${Uri.encodeQueryComponent(keyword)}',
  );
  final out = <Book>[];
  try {
    final j = jsonDecode(r.body) as Map<String, dynamic>;
    final list = j['data']?['content'];
    if (list is! List) return const [];
    for (final e in list) {
      if (e is! Map) continue;
      final id = '${e['id'] ?? ''}';
      if (id == '0' || id.isEmpty) continue;
      var cover = '${e['iconUrlSmall'] ?? ''}';
      if (cover.startsWith('//')) cover = 'https:$cover';
      if (cover.startsWith('/book/'))
        cover = 'https://b-new.heiyanimg.com$cover';
      out.add(
        goBook(
          src,
          name: goClean('${e['name'] ?? ''}'),
          url: 'https://www.ruochu.com/book/$id',
          author: goClean('${e['authorname'] ?? ''}'),
          intro: goClean('${e['introduce'] ?? ''}'),
          lastChapter: goClean('${e['lastchaptername'] ?? ''}'),
          cover: cover,
        ),
      );
    }
  } catch (_) {}
  return out;
}

Future<Book> _ruochuDetail(BookSource src, Book book) async {
  final id = _goRe13.firstMatch(book.bookUrl)?.group(1) ?? '';
  final body = (await goFetch('https://www.ruochu.com/chapter/$id')).body;
  final nr = GoHtmlNative.query(body, const [
    GoQuery.firstText('h1.page-title'),
    GoQuery.metaName('keywords'),
  ]);
  final title = nr != null
      ? _goQ1(nr, 0)
      : goTextClean(
          goAll(goDoc(body), 'h1')
              .where((e) => goHasClass(e, 'page-title'))
              .firstOrNull,
        );
  final metaRaw = nr != null
      ? _goQ1(nr, 1)
      : goMetaName(goDoc(body), 'keywords');
  final meta = metaRaw
      .replaceAll(_goRe64, ',')
      .split(',')
      .firstWhere(
        (s) =>
            s.isNotEmpty &&
            !const ['章节', '目录', '小说', '全文阅读', '文学网'].any(s.contains) &&
            s != title,
        orElse: () => '',
      );
  return goBook(
    src,
    name: goFirstOr(title, book.name),
    url: book.bookUrl,
    author: goFirstOr(meta, book.author),
  );
}

Future<List<Chapter>> _ruochuToc(BookSource src, Book book) async {
  final id = _goRe13.firstMatch(book.bookUrl)?.group(1) ?? '';
  final body = (await goFetch('https://www.ruochu.com/chapter/$id')).body;
  final out = <Chapter>[];
  final seen = <String>{};
  void addLink(String href, String name, String klass) {
    final m = _goRe65.firstMatch(Uri.tryParse(href)?.path ?? '');
    if (m == null || !seen.add(m.group(2)!)) return;
    if (klass.contains('isvip')) return;
    if (name.isEmpty) return;
    out.add(
      Chapter(
        name: name,
        url: 'https://www.ruochu.com/book/${m.group(1)}/${m.group(2)}/',
      ),
    );
  }

  final nat = GoHtmlNative.links(
    body,
    requireAncestorClasses: const ['chapter-list'],
  );
  if (nat != null) {
    for (final l in nat) {
      addLink(l.href, l.text, l.klass);
    }
    return out;
  }
  final doc = goDoc(body);
  for (final a in goAll(doc, 'a')) {
    Node? p = a.parent;
    var ok = false;
    while (p != null) {
      if (p is Element && goHasClass(p, 'chapter-list')) {
        ok = true;
        break;
      }
      p = p.parent;
    }
    if (!ok) continue;
    addLink(
      goAttr(a, 'href'),
      goTextClean(a),
      a.attributes['class'] ?? '',
    );
  }
  return out;
}

Future<List<String>> _ruochuContent(BookSource src, Chapter chapter) async {
  final cid = _goRe66.firstMatch(chapter.url);
  if (cid == null) return const [];
  final url =
      'https://a.ruochu.com/ajax/chapter/content/${cid.group(2)}?'
      'callback=jQuery18304592019622509267_1761948608126&_='
      '${DateTime.now().millisecondsSinceEpoch}';
  final r = await goFetch(
    url,
    headers: const {
      'User-Agent':
          'go-novel-dl/0.1 (+https://github.com/guohuiyuan/go-novel-dl)',
      'Accept': '*/*',
    },
    referer: 'https://www.ruochu.com/book/${cid.group(1)}/${cid.group(2)}',
  );
  final m = _goRe67.firstMatch(r.body.trim());
  if (m == null) return const [];
  try {
    final j = jsonDecode(m.group(1)!) as Map<String, dynamic>;
    final html = '${j['chapter']?['htmlContent'] ?? ''}';
    if (html.isEmpty) return const [];
    final nat = GoHtmlNative.extract(
      html,
      mode: GoExtractMode.elementsBlocks,
      selector: 'p',
      br: true,
      wrapFragment: true,
    );
    if (nat != null && nat.items.isNotEmpty) return nat.items;
    final doc = goDoc(html);
    final out = <String>[];
    for (final p in goAll(doc, 'p')) {
      final t = goTextClean(p, br: true);
      if (t.isNotEmpty) out.add(t);
    }
    return out;
  } catch (_) {
    return const [];
  }
}

// ---------------------------------------------------------------------------
// 轻小说文库 wenku8（wenku8.go）：GBK POST + 登录 Cookie + 3s 限速
// ---------------------------------------------------------------------------

String _wenku8Prefix(String id) {
  final n = int.tryParse(id);
  if (n == null || n < 0) return '0';
  return (n ~/ 1000).toString();
}

Future<List<Book>> _wenku8Search(BookSource src, String keyword) async {
  final body =
      'searchkey=${_gbkQuery(keyword)}&searchtype=articlename'
      '&charset=gbk&Submit=x';
  final r = await Net.get(
    'https://www.wenku8.net/so.php',
    method: 'POST',
    body: body,
    headers: const {
      'User-Agent': kGoDesktopUA,
      'Content-Type': 'application/x-www-form-urlencoded',
      'Origin': 'http://www.wenku8.net',
    },
    referer: 'https://www.wenku8.net/',
    cookies: true,
  );
  final nat = GoHtmlNative.query(r.body, const [
    GoQuery.allAttrJoin('table.grid td', 'a', 'href'),
    GoQuery.allTextJoin('table.grid td', 'a'),
    GoQuery.allTextJoin('table.grid td', 'p'),
    GoQuery.allFirstNearAttr('table.grid td', 'img', 'src'),
  ]);
  if (nat != null &&
      nat.length == 4 &&
      nat[0].length == nat[1].length &&
      nat[0].length == nat[2].length &&
      nat[0].length == nat[3].length &&
      nat[0].isNotEmpty) {
    final out = <Book>[];
    final seen = <String>{};
    for (var i = 0; i < nat[0].length; i++) {
      final hrefs = nat[0][i].isEmpty
          ? const <String>[]
          : nat[0][i].split('\u001f');
      final texts = nat[1][i].isEmpty
          ? const <String>[]
          : nat[1][i].split('\u001f');
      var id = '';
      var name = '';
      for (var j = 0; j < hrefs.length && j < texts.length; j++) {
        final m = _goRe68.firstMatch(
          Uri.tryParse(hrefs[j].trim())?.path ?? '',
        );
        if (m == null) continue;
        final n = goClean(texts[j]);
        if (n.isEmpty || n == '我要阅读') continue;
        id = m.group(1)!;
        name = n;
        break;
      }
      if (id.isEmpty || name.isEmpty || !seen.add(id)) continue;
      var author = '';
      var intro = '';
      final ps = nat[2][i].isEmpty
          ? const <String>[]
          : nat[2][i].split('\u001f');
      for (final t in ps) {
        if (t.startsWith('作者')) {
          author = t
              .replaceFirst(_goRe69, '')
              .split(_goRe70)
              .first
              .trim();
        }
        if (t.startsWith('简介')) {
          intro = t.replaceFirst(_goRe71, '').trim();
        }
      }
      final coverRaw = nat[3][i].trim();
      out.add(
        goBook(
          src,
          name: name,
          url: 'https://www.wenku8.net/book/$id.htm',
          author: author,
          intro: intro,
          cover: coverRaw.isEmpty
              ? ''
              : goAbs('https://www.wenku8.net', coverRaw),
        ),
      );
    }
    return out;
  }
  final doc = goDoc(r.body);
  final out = <Book>[];
  final seen = <String>{};
  for (final table in goAll(
    doc,
    '[class]',
  ).where((e) => e.localName == 'table' && goHasClass(e, 'grid'))) {
    for (final a in goAll(table, 'a')) {
      final m = _goRe68
          .firstMatch(Uri.tryParse(goAttr(a, 'href'))?.path ?? '');
      if (m == null || !seen.add(m.group(1)!)) continue;
      final name = goTextClean(a);
      if (name.isEmpty || name == '我要阅读') continue;
      Node? info = a.parent;
      while (info != null && info is! Element) {
        info = info.parent;
      }
      while (info != null && (info is! Element || info.localName != 'div')) {
        info = info.parent;
      }
      var author = '';
      var intro = '';
      if (info != null) {
        for (final p in goAll(info, 'p')) {
          final t = goTextClean(p);
          if (t.startsWith('作者'))
            author = t
                .replaceFirst(_goRe69, '')
                .split(_goRe70)
                .first
                .trim();
          if (t.startsWith('简介'))
            intro = t.replaceFirst(_goRe71, '').trim();
        }
      }
      final img = goFirst(info?.parent ?? doc, 'img');
      out.add(
        goBook(
          src,
          name: name,
          url: 'https://www.wenku8.net/book/${m.group(1)}.htm',
          author: author,
          intro: intro,
          cover: goAbs('https://www.wenku8.net', goAttr(img, 'src')),
        ),
      );
    }
  }
  return out;
}

Future<Book> _wenku8Detail(BookSource src, Book book) async {
  final body = (await goFetch(book.bookUrl, cookie: true)).body;
  final nr = GoHtmlNative.query(body, const [
    GoQuery.firstText('table b'),
    GoQuery.allText('td'),
    GoQuery.allAttr('img', 'src'),
  ]);
  if (nr != null) {
    var author = '';
    for (final t in _goQAll(nr, 1)) {
      if (t.startsWith('小说作者：')) {
        author = t.substring('小说作者：'.length).trim();
        break;
      }
    }
    var cover = '';
    for (final src in _goQAll(nr, 2)) {
      if (src.contains('/image/')) {
        cover = src;
        break;
      }
    }
    return goBook(
      src,
      name: goFirstOr(_goQ1(nr, 0), book.name),
      url: book.bookUrl,
      author: goFirstOr(author, book.author),
      intro: goFirstOr(book.intro, ''),
      cover: goFirstOr(goAbs(book.bookUrl, cover), book.coverUrl),
    );
  }
  final doc = goDoc(body);
  final name = goTextClean(
    goAll(doc, 'b').where((e) {
      Node? p = e.parent;
      while (p != null) {
        if (p is Element && p.localName == 'table') return true;
        p = p.parent;
      }
      return false;
    }).firstOrNull,
  );
  String tdValue(String label) {
    for (final td in goAll(doc, 'td')) {
      final t = goTextClean(td);
      if (t.startsWith(label)) return t.substring(label.length).trim();
    }
    return '';
  }

  Element? cover;
  for (final img in goAll(doc, 'img')) {
    if ((img.attributes['src'] ?? '').contains('/image/')) {
      cover = img;
      break;
    }
  }
  return goBook(
    src,
    name: goFirstOr(name, book.name),
    url: book.bookUrl,
    author: goFirstOr(tdValue('小说作者：'), book.author),
    intro: goFirstOr(book.intro, ''),
    cover: goFirstOr(goAbs(book.bookUrl, goAttr(cover, 'src')), book.coverUrl),
  );
}

Future<List<Chapter>> _wenku8Toc(BookSource src, Book book) async {
  final id =
      _goRe72.firstMatch(book.bookUrl)?.group(1) ?? '';
  if (id.isEmpty) return const [];
  final prefix = _wenku8Prefix(id);
  final url = 'https://www.wenku8.net/novel/$prefix/$id/index.htm';
  final body = (await goFetch(url, referer: book.bookUrl, cookie: true)).body;
  final out = <Chapter>[];
  final seen = <String>{};
  final nat = GoHtmlNative.toc(
    body,
    spec: const GoTocSpec(
      containerSelector: 'tr',
      volumeSelector: 'td.vcss',
      linkSelector: 'a',
      requireAncestorAnyClasses: ['ccss'],
    ),
  );
  if (nat != null) {
    var volume = '正文';
    for (final ev in nat) {
      if (ev.isVolume) {
        if (ev.hasVolume && ev.volume.isNotEmpty) volume = ev.volume;
        continue;
      }
      final a = ev.link!;
      final cid = a.href.replaceFirst(_goRe73, '').replaceFirst(_goRe74, '');
      if (cid.isEmpty || !seen.add(cid)) continue;
      final name = a.text;
      if (name.isEmpty) continue;
      out.add(
        Chapter(
          name: name,
          url: 'https://www.wenku8.net/novel/$prefix/$id/$cid.htm',
          volume: volume,
        ),
      );
    }
    return out;
  }
  final doc = goDoc(body);
  var volume = '正文';
  for (final tr in goAll(doc, 'tr')) {
    final td = goFirst(tr, 'td');
    if (td != null && goHasClass(td, 'vcss')) {
      final v = goTextClean(td);
      if (v.isNotEmpty) volume = v;
    }
    for (final a in goAll(tr, 'a')) {
      Node? p = a.parent;
      var ok = false;
      while (p != null) {
        if (p is Element && goHasClass(p, 'ccss')) {
          ok = true;
          break;
        }
        p = p.parent;
      }
      if (!ok) continue;
      final cid = goAttr(
        a,
        'href',
      ).replaceFirst(_goRe73, '').replaceFirst(_goRe74, '');
      if (cid.isEmpty || !seen.add(cid)) continue;
      final name = goTextClean(a);
      if (name.isEmpty) continue;
      out.add(
        Chapter(
          name: name,
          url: 'https://www.wenku8.net/novel/$prefix/$id/$cid.htm',
          volume: volume,
        ),
      );
    }
  }
  return out;
}

Future<List<String>> _wenku8Content(BookSource src, Chapter chapter) async {
  final body = (await goFetch(chapter.url, cookie: true)).body;
  return wenku8ParseContentHtml(body, baseUrl: chapter.url);
}

/// 公开纯解析（原生优先，null/失败回落 Dart DOM）；图片行在 Dart 侧按章节地址绝对化。
List<String> wenku8ParseContentHtml(String html, {required String baseUrl}) {
  final nat = GoExtraNative.wenku8Content(html);
  if (nat != null) {
    return [
      for (final it in nat)
        if (it.isImage)
          '[图片] ${goAbs(baseUrl, it.text)}'
        else
          it.text,
    ];
  }
  final doc = goDoc(html);
  final box = goById(doc, 'content');
  if (box == null) return const [];
  final out = <String>[];
  for (final node in box.nodes) {
    if (node is Element && (node.attributes['id'] ?? '') == 'contentdp') {
      continue;
    }
    if (node is Element && node.localName == 'img') {
      final src = goFirstOr(goAttr(node, 'data-src'), goAttr(node, 'src'));
      if (src.isNotEmpty) out.add('[图片] ${goAbs(baseUrl, src)}');
      continue;
    }
    final t = goTextClean(node, br: true);
    if (t.isNotEmpty) out.add(t);
  }
  return out;
}

// ---------------------------------------------------------------------------
// 次元姬（ciyuanji.go）：移动 API 要 DES 签名，走原项目的 HTML 回退路径
// ---------------------------------------------------------------------------

Future<List<Book>> _ciyuanjiSearch(BookSource src, String keyword) async {
  final url =
      'https://m.ciyuanji.com/search/list?keyword=${Uri.encodeQueryComponent(keyword)}';
  final body = (await goFetch(url, referer: 'https://m.ciyuanji.com/')).body;
  final out = <Book>[];
  final seen = <String>{};
  // 移动搜索页把结果放在 __NEXT_DATA__.pageProps.esBookList 里，
  // 字段名与原项目移动 API 的 ESBookList 完全一致。
  final nd = _nextDataFromBody(body);
  final es = nd.data?['props']?['pageProps']?['esBookList'];
  if (es is List) {
    for (final e in es) {
      if (e is! Map) continue;
      final id = '${e['bookId'] ?? ''}';
      if (id.isEmpty || id == '0' || !seen.add(id)) continue;
      final name = goClean('${e['bookName'] ?? ''}');
      if (name.isEmpty) continue;
      out.add(
        goBook(
          src,
          name: name,
          url: 'https://m.ciyuanji.com/bookDetails?bookId=$id',
          author: goClean('${e['authorName'] ?? ''}'),
          intro: goClean('${e['notes'] ?? ''}'),
          lastChapter: goClean('${e['latestChapterName'] ?? ''}'),
          cover: '${e['imgUrl'] ?? ''}',
        ),
      );
    }
    return out;
  }
  final doc = nd.doc ?? goDoc(body);
  for (final li in goAll(doc, 'li')) {
    if (!(li.attributes['class'] ?? '').contains('card_item__')) continue;
    Element? a;
    for (final x in goAll(li, 'a')) {
      if (_goRe75
          .hasMatch(Uri.tryParse(goAttr(x, 'href'))?.path ?? '')) {
        a = x;
        break;
      }
    }
    if (a == null) continue;
    final m = _goRe76
        .firstMatch(Uri.tryParse(goAttr(a, 'href'))?.path ?? '');
    if (m == null || !seen.add(m.group(1)!)) continue;
    Element? byClass(String cls) => goAll(
      li,
      '[class]',
    ).where((e) => (e.attributes['class'] ?? '').contains(cls)).firstOrNull;
    final img = goFirst(li, 'img');
    out.add(
      goBook(
        src,
        name: goTextClean(byClass('BookCard_title__')),
        url: 'https://m.ciyuanji.com/bookDetails?bookId=${m.group(1)}',
        author: goTextClean(goFirst(byClass('BookCard_author__') ?? li, 'a')),
        intro: goTextClean(byClass('BookCard_desc__'), br: true),
        lastChapter: goTextClean(
          goFirst(byClass('BookCard_chapter__') ?? li, 'a'),
        ).replaceFirst(_goRe77, ''),
        cover: goAbs(
          'https://m.ciyuanji.com',
          goFirstOr(goAttr(img, 'data-src'), goAttr(img, 'src')),
        ),
      ),
    );
  }
  return out;
}

Map<String, dynamic>? _nextData(Document doc) {
  for (final s in goAll(doc, 'script')) {
    if ((s.attributes['id'] ?? '') != '__NEXT_DATA__') continue;
    try {
      return jsonDecode(s.text) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }
  return null;
}

/// 优先用 Rust `first_raw_text` 直接读取 `script#__NEXT_DATA__` 的原始 JSON，
/// 免掉整页 `package:html` 建 DOM；原生不可用/旧 so 时回落 [_nextData]，
/// 并把回落的 DOM 一并返回，供搜索页判空后继续复用同一棵树。
({Map<String, dynamic>? data, Document? doc}) _nextDataFromBody(String body) {
  final nr = GoHtmlNative.query(body, const [
    GoQuery.firstRawText('script#__NEXT_DATA__'),
  ]);
  if (nr != null) {
    final raw = _goQ1(nr, 0);
    if (raw.isNotEmpty) {
      try {
        return (data: jsonDecode(raw) as Map<String, dynamic>, doc: null);
      } catch (_) {
        return (data: null, doc: null);
      }
    }
    return (data: null, doc: null);
  }
  final doc = goDoc(body);
  return (data: _nextData(doc), doc: doc);
}

Future<Book> _ciyuanjiDetail(BookSource src, Book book) async {
  final body = (await goFetch(book.bookUrl, referer: 'https://m.ciyuanji.com/')).body;
  final b = _nextDataFromBody(body).data?['props']?['pageProps']?['book'];
  if (b is! Map) return book;
  final tags = b['tagList'];
  return goBook(
    src,
    name: goFirstOr(goClean('${b['bookName'] ?? ''}'), book.name),
    url: book.bookUrl,
    author: goClean('${b['authorName'] ?? ''}'),
    intro: goFirstOr(goClean('${b['notes'] ?? ''}'), book.intro),
    cover: goAbs('https://m.ciyuanji.com', '${b['imgUrl'] ?? ''}'),
    kind: tags is List && tags.isNotEmpty
        ? '${tags.first['tagName'] ?? ''}'
        : '',
  );
}

Future<List<Chapter>> _ciyuanjiToc(BookSource src, Book book) async {
  final id = _goRe78.firstMatch(book.bookUrl)?.group(1) ?? '';
  if (id.isEmpty) return const [];
  final body = (await goFetch(
    'https://m.ciyuanji.com/bookDetails/catalog?bookId=$id',
    referer: book.bookUrl,
  )).body;
  final chapters = _nextDataFromBody(
    body,
  ).data?['props']?['pageProps']?['bookChapter']?['chapterList'];
  if (chapters is! List) return const [];
  final out = <Chapter>[];
  for (final e in chapters) {
    if (e is! Map) continue;
    final cid = '${e['chapterId'] ?? ''}';
    if (cid.isEmpty) continue;
    final name = goClean('${e['chapterName'] ?? ''}');
    if (name.isEmpty) continue;
    out.add(
      Chapter(
        name: name,
        url: 'https://m.ciyuanji.com/chapter?bookId=$id&chapterId=$cid',
        volume: goClean('${e['title'] ?? '正文'}'),
      ),
    );
  }
  return out;
}

Future<List<String>> _ciyuanjiContent(BookSource src, Chapter chapter) async {
  final body = (await goFetch(chapter.url, referer: 'https://m.ciyuanji.com/')).body;
  final nat = GoHtmlNative.extract(
    body,
    mode: GoExtractMode.elementsBlocks,
    scopeSelector: 'article[class*="chapter_article"]',
    selector: 'p',
    br: true,
  );
  if (nat != null) return nat.items;
  final doc = goDoc(body);
  final article = goAll(doc, '[class]')
      .where(
        (e) =>
            e.localName == 'article' &&
            (e.attributes['class'] ?? '').contains('chapter_article'),
      )
      .firstOrNull;
  if (article == null) return const [];
  final out = <String>[];
  for (final p in goAll(article, 'p')) {
    final t = goTextClean(p, br: true);
    if (t.isNotEmpty) out.add(t);
  }
  return out;
}

// ---------------------------------------------------------------------------
// 起点（qidian.go）：三路回退，搜索优先移动端
// ---------------------------------------------------------------------------

const String _qidianMobileUA =
    'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 '
    '(KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1';

Future<List<Book>> _qidianSearch(BookSource src, String keyword) async {
  final q = Uri.encodeQueryComponent(keyword);
  final pathKey = Uri.encodeComponent(keyword.trim());
  final urls = <(String, bool)>[
    // 原项目走 m.qidian.com/search?kw=，服务端 301 到 /soushu/<kw>.html。
    // Dart 的 http.Client 直连 search 端点会被起点 WAF 403；直接请求重定向
    // 目标页就是原项目最终解析的同一份 HTML，不改解析规则。
    ('https://m.qidian.com/soushu/$pathKey.html', true),
    ('https://m.qidian.com/search?kw=$q', true),
    ('https://www.qidian.com/so/$pathKey.html', false),
    ('https://www.qidian.com/search?kw=$q', false),
  ];
  for (final (url, mobile) in urls) {
    try {
      final body = (await goFetch(
        url,
        ua: mobile ? _qidianMobileUA : kGoDesktopUA,
        referer: mobile ? 'https://m.qidian.com/' : 'https://www.qidian.com/',
      )).body;
      final nr = GoHtmlNative.query(body, const [GoQuery.qidianSearch()]);
      if (nr != null && nr.length == 1) {
        final out = <Book>[];
        final seen = <String>{};
        for (final row in nr[0]) {
          final f = row.split('\u001f');
          if (f.length != 5) continue;
          final id = f[0];
          if (id.isEmpty || !seen.add(id)) continue;
          out.add(
            goBook(
              src,
              name: f[1],
              url: 'https://www.qidian.com/book/$id/',
              author: f[2],
              intro: f[3],
              cover: goAbs('https://www.qidian.com', f[4]),
            ),
          );
        }
        if (out.isNotEmpty) return out;
        continue;
      }
      final doc = goDoc(body);
      final out = <Book>[];
      final seen = <String>{};
      for (final a in goAll(doc, 'a')) {
        // 原项目 qidianSearchBookID 也认 /chapter/<bid>/0/ 这种「首章入口」，
        // 移动搜索页现在只给这种链接，没有 /book/<id>/。
        final path = Uri.tryParse(goAttr(a, 'href'))?.path ?? '';
        var m = _goRe79.firstMatch(path);
        m ??= _goRe80
            .firstMatch(goAttr(a, 'href'));
        m ??= _goRe81.firstMatch(path);
        m ??= _goRe82.firstMatch(goAttr(a, 'data-bid'));
        if (m == null || !seen.add(m.group(1)!)) continue;
        Element card = a;
        Node? par = a.parent;
        while (par != null) {
          if (par is Element) {
            final cls = par.attributes['class'] ?? '';
            if (cls.contains('y-list__item') ||
                cls.contains('res-book-item') ||
                cls.contains('book-img-text') ||
                cls.contains('book-mid-info') ||
                cls.contains('list__item')) {
              card = par;
              break;
            }
          }
          par = par.parent;
        }
        String byClassPart(String part) {
          for (final e in goAll(card, '[class]')) {
            if (!(e.attributes['class'] ?? '').contains(part)) continue;
            final t = goTextClean(e);
            if (t.isNotEmpty) return t;
          }
          return '';
        }

        var name = goFirstOr(
          byClassPart('searchBookName'),
          byClassPart('bookName'),
        );
        name = goFirstOr(name, byClassPart('book-title'));
        if (name.isEmpty) name = goTextClean(a);
        if (name.isEmpty) continue;
        var author = byClassPart('searchBookAuthor');
        if (author.isEmpty) {
          for (final x in goAll(card, 'a')) {
            final href = goAttr(x, 'href');
            if (!href.contains('/author/')) continue;
            author = goTextClean(x).replaceFirst(_goRe83, '');
            if (author.isNotEmpty) break;
          }
        }
        final intro = goFirstOr(
          byClassPart('searchBookDesc'),
          byClassPart('bookDesc'),
        );
        final img = goFirst(card, 'img');
        out.add(
          goBook(
            src,
            name: name,
            url: 'https://www.qidian.com/book/${m.group(1)}/',
            author: author,
            intro: intro,
            cover: goAbs(
              'https://www.qidian.com',
              goFirstOr(goAttr(img, 'data-src'), goAttr(img, 'src')),
            ),
          ),
        );
      }
      if (out.isNotEmpty) return out;
    } catch (_) {}
  }
  return const [];
}

Future<Book> _qidianDetail(BookSource src, Book book) async {
  final id = _goRe13.firstMatch(book.bookUrl)?.group(1) ?? '';
  if (id.isEmpty) return book;
  for (final url in [
    'https://m.qidian.com/book/$id/',
    'https://www.qidian.com/book/$id/',
    'https://book.qidian.com/info/$id/',
  ]) {
    try {
      final body = (await goFetch(
        url,
        ua: url.contains('m.qidian') ? _qidianMobileUA : kGoDesktopUA,
        referer: url.replaceFirst(_goRe84, ''),
      )).body;
      final nr = GoHtmlNative.query(body, const [
        GoQuery.meta('og:novel:book_name'),
        GoQuery.meta('og:title'),
        GoQuery.meta('og:novel:author'),
        GoQuery.meta('og:description'),
        GoQuery.meta('og:image'),
      ]);
      String name;
      String author;
      String intro;
      String cover;
      if (nr != null) {
        name = goFirstOr(_goQ1(nr, 0), _goQ1(nr, 1));
        if (name.isEmpty) continue;
        author = _goQ1(nr, 2);
        intro = _goQ1(nr, 3);
        cover = _goQ1(nr, 4);
      } else {
        final doc = goDoc(body);
        name = goFirstOr(
          goMeta(doc, 'og:novel:book_name'),
          goMeta(doc, 'og:title'),
        );
        if (name.isEmpty) continue;
        author = goMeta(doc, 'og:novel:author');
        intro = goMeta(doc, 'og:description');
        cover = goMeta(doc, 'og:image');
      }
      return goBook(
        src,
        name: name,
        url: book.bookUrl,
        author: goFirstOr(author, book.author),
        intro: goFirstOr(intro, book.intro),
        cover: goFirstOr(cover, book.coverUrl),
      );
    } catch (_) {}
  }
  return book;
}

Future<List<Chapter>> _qidianToc(BookSource src, Book book) async {
  final id = _goRe13.firstMatch(book.bookUrl)?.group(1) ?? '';
  if (id.isEmpty) return const [];
  final out = <Chapter>[];
  final seen = <String>{};
  // 原项目优先 API 目录，失败退移动目录。
  try {
    final j = await _apiJson('https://book.qidian.com/ajax/book/category', {
      'bookId': id,
    }, true);
    final vs = j?['data']?['vs'];
    if (vs is List) {
      for (final vol in vs) {
        if (vol is! Map) continue;
        final cs = vol['cs'];
        if (cs is! List) continue;
        for (final c in cs) {
          if (c is! Map) continue;
          final cid =
              '${c['id'] ?? c['chapterId'] ?? c['cId'] ?? c['uuid'] ?? ''}';
          if (cid.isEmpty || cid == '0' || !seen.add(cid)) continue;
          out.add(
            Chapter(
              name: goClean('${c['cN'] ?? ''}'),
              url: 'https://m.qidian.com/chapter/$id/$cid/',
              volume: goClean('${vol['vN'] ?? '正文'}'),
            ),
          );
        }
      }
    }
  } catch (_) {}
  if (out.isEmpty) {
    final body = (await goFetch(
      'https://m.qidian.com/book/$id/catalog/',
      ua: _qidianMobileUA,
      referer: 'https://m.qidian.com/',
    )).body;
    final nat = GoHtmlNative.toc(
      body,
      spec: const GoTocSpec(
        events: true,
        headingSelector: 'div.chapterBar',
        linkSelector: 'a.chapterItem',
        linkTextSelector: 'h2,h3',
        linkNameAttr: 'title',
      ),
    );
    if (nat != null) {
      var volume = '正文';
      for (final ev in nat) {
        if (ev.isVolume) {
          volume = ev.volume;
          continue;
        }
        final a = ev.link!;
        final href = a.href;
        final m = _goRe85.firstMatch(href);
        if (m == null || !seen.add(m.group(2)!)) continue;
        var name = a.firstInner;
        if (name.isEmpty) name = a.nameAttr.replaceFirst(_goRe86, '');
        if (name.isEmpty) continue;
        out.add(
          Chapter(
            name: name,
            url: goAbs('https://m.qidian.com', href),
            volume: volume,
          ),
        );
      }
      return out;
    }
    final doc = goDoc(body);
    var volume = '正文';
    for (final e in goAll(doc, '[class]')) {
      final cls = e.attributes['class'] ?? '';
      if (e.localName == 'div' && cls.contains('chapterBar')) {
        volume = goTextClean(e);
        continue;
      }
      if (e.localName != 'a' || !cls.contains('chapterItem')) continue;
      final href = goAttr(e, 'href');
      final m = _goRe85.firstMatch(href);
      if (m == null || !seen.add(m.group(2)!)) continue;
      var name = goTextClean(goFirst(e, 'h2') ?? goFirst(e, 'h3'));
      if (name.isEmpty)
        name = goAttr(e, 'title').replaceFirst(_goRe86, '');
      if (name.isEmpty) continue;
      out.add(
        Chapter(
          name: name,
          url: goAbs('https://m.qidian.com', href),
          volume: volume,
        ),
      );
    }
  }
  return out;
}

Future<List<String>> _qidianContent(BookSource src, Chapter chapter) async {
  final ua = chapter.url.contains('m.qidian.com')
      ? _qidianMobileUA
      : kGoDesktopUA;
  final body = (await goFetch(chapter.url, ua: ua)).body;
  final nat = GoHtmlNative.extract(
    body,
    mode: GoExtractMode.elementsBlocks,
    scopeSelector: '.content-text,.read-content,.chapter-content|main',
    scopeFallbackRoot: true,
    selector: 'p',
    br: true,
    excludeAncestorClasses: const ['review', 'author-say'],
  );
  List<String> rawItems;
  if (nat != null && nat.items.isNotEmpty) {
    rawItems = nat.items;
  } else {
    final doc = goDoc(body);
    Element? box;
    for (final e in goAll(doc, '[class]')) {
      if (goHasClass(e, 'content-text') ||
          goHasClass(e, 'read-content') ||
          goHasClass(e, 'chapter-content')) {
        box = e;
        break;
      }
    }
    box ??= goFirst(doc, 'main');
    final root = box ?? doc;
    rawItems = <String>[];
    for (final p in goAll(root, 'p')) {
      Node? n = p.parent;
      var bad = false;
      while (n != null) {
        if (n is Element &&
            (goHasClass(n, 'review') || goHasClass(n, 'author-say'))) {
          bad = true;
          break;
        }
        n = n.parent;
      }
      if (bad) continue;
      final t = goTextClean(p, br: true);
      if (t.isEmpty) continue;
      rawItems.add(t);
    }
  }
  final out = <String>[];
  const qidianAds = ['起点中文网', 'www.qidian.com', '手机用户请到', '推荐票', '月票'];
  for (final t in rawItems) {
    if (qidianAds.any(t.contains)) continue;
    out.add(t);
  }
  return out;
}

// ---------------------------------------------------------------------------
// 人人书库（renren）—— 私有 REST 接口，不是网页站
//
// 四个环节全在 renren_api.dart 的 RenrenApi 里：搜索 /v1/search、
// 详情 /v1/book/{id}、目录 /v1/book/{id}/chapters（一页 500，自动翻页）、
// 正文 /v1/book/{id}/chapter/{cid}。设备 did/devToken 由客户端持久化。
// 书页与章节地址里直接带 id（`.../v1/book/74233/chapter/1449`），
// 所以 toc 落盘、换设备、重启都不依赖内存态。
// ---------------------------------------------------------------------------

Future<List<Book>> _renrenSearch(BookSource src, String keyword) async {
  final key = keyword.trim();
  // 服务端规则：少于 2 个字直接回 0 条，不是源坏了。
  if (key.length < 2) return const [];
  final type = renrenSearchType(renrenSearchFilter.value);
  final list = await RenrenApi.instance.search(key, type: type);
  final out = <Book>[];
  final seen = <int>{};
  for (final j in list) {
    final id = (j['book_id'] as num?)?.toInt() ?? 0;
    final name = '${j['title'] ?? ''}'.trim();
    if (id == 0 || name.isEmpty || !seen.add(id)) continue;
    out.add(
      goBook(
        src,
        name: name,
        url: RenrenApi.bookUrl(id),
        author: '${j['author'] ?? ''}'.trim(),
        cover: '${j['cover'] ?? ''}'.trim(),
        intro: _renrenIntro(j['intro']),
        lastChapter: '${j['last_chapter'] ?? ''}'.trim(),
      ).copyWith(
        wordCount: '${j['word_count_text'] ?? ''}'.trim(),
        status: j['is_finished'] == true ? '完结' : '连载中',
      ),
    );
  }
  return out;
}

Future<Book> _renrenDetail(BookSource src, Book book) async {
  final id = RenrenApi.bookIdOf(book.bookUrl);
  if (id == 0) return book;
  final j = await RenrenApi.instance.bookDetail(id);
  if (j.isEmpty) return book;
  final tags = j['tags'];
  final tagText = tags is List
      ? tags.map((e) => '$e'.trim()).where((e) => e.isNotEmpty).join(',')
      : '';
  final readers = (j['readers'] as num?)?.toInt() ?? 0;
  final intro = _renrenIntro(j['intro']);
  return goBook(
    src,
    name: goFirstOr('${j['title'] ?? ''}', book.name),
    url: book.bookUrl,
    author: goFirstOr('${j['author'] ?? ''}', book.author),
    cover: goFirstOr('${j['cover'] ?? ''}', book.coverUrl),
    intro: intro.isEmpty ? book.intro : intro,
    lastChapter: goFirstOr('${j['last_chapter'] ?? ''}', book.lastChapter),
  ).copyWith(
    wordCount: '${j['word_count_text'] ?? ''}'.trim(),
    status: j['is_finished'] == true ? '完结' : '连载中',
    heat: readers > 0 ? '$readers人在读' : '',
    tags: tagText,
  );
}

Future<List<Chapter>> _renrenToc(BookSource src, Book book) async {
  final id = RenrenApi.bookIdOf(book.bookUrl);
  if (id == 0) return const [];
  final list = await RenrenApi.instance.chaptersAll(id);
  final out = <Chapter>[];
  final seen = <int>{};
  for (final j in list) {
    final cid = (j['chapter_id'] as num?)?.toInt() ?? 0;
    final title = '${j['title'] ?? ''}'.trim();
    if (cid == 0 || !seen.add(cid)) continue;
    out.add(
      Chapter(
        name: title.isEmpty ? '第${out.length + 1}章' : title,
        url: RenrenApi.chapterUrl(id, cid),
      ),
    );
  }
  return out;
}

Future<List<String>> _renrenContent(BookSource src, Chapter chapter) async {
  final bookId = RenrenApi.bookIdOf(chapter.url);
  final cid = RenrenApi.chapterIdOf(chapter.url);
  if (bookId == 0 || cid == 0) {
    throw const ChapterAccessException('人人书库：章节地址异常');
  }
  try {
    final raw = await RenrenApi.instance.chapterText(bookId, cid);
    final lines = RenrenApi.splitContent(raw);
    if (lines.isEmpty) {
      throw const ChapterAccessException('人人书库：这一章没有正文');
    }
    return lines;
  } on ChapterAccessException {
    rethrow;
  } catch (e) {
    throw RenrenApi.toChapterError(e);
  }
}

/// 简介：源站用 `\r\n` 分段，段首带四个空格缩进，压成一段用空行分隔。
String _renrenIntro(Object? raw) {
  final text = '${raw ?? ''}';
  if (text.trim().isEmpty) return '';
  final parts = text
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .split('\n')
      .map((l) => l.replaceAll('\u3000', '').trim())
      .where((l) => l.isNotEmpty);
  return parts.join('\n');
}

// ---------------------------------------------------------------------------
// 就爱读移动版（jadxs 站群：m.95kxs.net 等）
//
// 搜索结果与详情、正文都可直接读 HTML；详情页只渲染前 10 章，完整目录必须走
// 同源的 /ajaxService?action=chapterlist（JSON）。因此这里做源专属适配，
// 让 15 个移动镜像也能拿到完整目录与正文，而不是只有 10 章。
// ---------------------------------------------------------------------------
String _jadxsOrigin(BookSource src) {
  final uri = Uri.tryParse(src.effectiveUrl.trim());
  if (uri == null || uri.host.isEmpty) return kGoSiteBases['jadxs']!;
  return '${uri.scheme}://${uri.authority}';
}

String _jadxsAuthor(Element? node) {
  final raw = goTextClean(node);
  return raw.replaceFirst(RegExp(r'^作者[:：]\s*'), '').trim();
}

Future<List<Book>> _jadxsSearch(BookSource src, String keyword) async {
  final base = _jadxsOrigin(src);
  final key = keyword.trim();
  if (key.isEmpty) return const [];
  final r = await goFetch(
    '$base/search/${Uri.encodeComponent(key)}.html',
    referer: '$base/',
    ua: kGoMobileUA,
  );
  final doc = goDoc(r.body);
  final out = <Book>[];
  final seen = <String>{};
  for (final row in goAll(doc, 'div.waps_one')) {
    final link = goFirst(row, 'span.waps_name a');
    final href = goAttr(link, 'href');
    if (href.isEmpty) continue;
    final name = goTextClean(link);
    if (name.isEmpty) continue;
    final url = goAbs(r.finalUrl.isEmpty ? base : r.finalUrl, href);
    if (!seen.add(url)) continue;
    out.add(
      goBook(
        src,
        name: name,
        url: url,
        author: _jadxsAuthor(goFirst(row, 'div.author')),
      ),
    );
  }
  return out;
}

Future<Book> _jadxsDetail(BookSource src, Book book) async {
  try {
    final base = _jadxsOrigin(src);
    final r = await goFetch(book.bookUrl, referer: '$base/', ua: kGoMobileUA);
    final doc = goDoc(r.body);
    final name = goTextClean(goFirst(doc, 'span.waps_name a'));
    final author = _jadxsAuthor(goFirst(doc, 'div.author'));
    return goBook(
      src,
      name: goFirstOr(name, book.name),
      url: book.bookUrl,
      author: goFirstOr(author, book.author),
      cover: book.coverUrl,
      intro: book.intro,
      kind: book.kind,
      lastChapter: book.lastChapter,
    );
  } catch (_) {
    return book;
  }
}

Future<List<Chapter>> _jadxsToc(BookSource src, Book book) async {
  final uri = Uri.tryParse(book.bookUrl);
  if (uri == null) return const [];
  final m =
      RegExp(r'/info/\d+/(\d+)\.html').firstMatch(uri.path) ??
      RegExp(r'/(\d+)\.html$').firstMatch(uri.path);
  if (m == null) return const [];
  final id = m.group(1)!;
  final origin = '${uri.scheme}://${uri.authority}';
  final r = await goFetch(
    '$origin/ajaxService?action=chapterlist&articleno=$id&index=0&size=2000&sort=1',
    referer: '$origin/',
    ua: kGoMobileUA,
    headers: const {'Accept': 'application/json, text/javascript, */*; q=0.01'},
  );
  final data = jsonDecode(r.body);
  final rawItems = data is Map ? data['items'] : null;
  if (rawItems is! List) return const [];
  final out = <Chapter>[];
  final seen = <String>{};
  for (final it in rawItems) {
    if (it is! Map) continue;
    final href = '${it['url'] ?? ''}'.trim();
    if (href.isEmpty) continue;
    final url = goAbs('$origin/', href);
    if (!seen.add(url)) continue;
    final name = '${it['chaptername'] ?? ''}'.trim();
    out.add(
      Chapter(name: name.isEmpty ? '第${out.length + 1}章' : name, url: url),
    );
  }
  return out;
}

Future<List<String>> _jadxsContent(BookSource src, Chapter chapter) async {
  final base = _jadxsOrigin(src);
  final r = await goFetch(chapter.url, referer: '$base/', ua: kGoMobileUA);
  final doc = goDoc(r.body);
  final box = goById(doc.documentElement!, 'nr1');
  if (box == null) {
    throw const ChapterAccessException('就爱读移动版：没有找到正文');
  }
  final lines = <String>[];
  final ps = goAll(box, 'p');
  if (ps.isNotEmpty) {
    for (final p in ps) {
      final t = goTextClean(p);
      if (t.isNotEmpty) lines.add(t);
    }
  }
  if (lines.isEmpty) {
    final parts = box.innerHtml.split(
      RegExp(r'<br\s*/?>|</p>', caseSensitive: false),
    );
    for (final part in parts) {
      final t = goClean(goDoc(part).body?.text ?? '');
      if (t.isNotEmpty) lines.add(t);
    }
  }
  if (lines.isEmpty) {
    throw const ChapterAccessException('就爱读移动版：这一章没有正文');
  }
  return lines;
}

// ---------------------------------------------------------------------------
// 海外书包（haiwaishubao.go）
// 搜索走反代域名 haiwaishubao1.com 的 POST /search/；详情与目录在
// haiwaishubao.com，目录 / 正文都有多页分页。
// ---------------------------------------------------------------------------
final RegExp _hwBookRe = RegExp(r'^/book/(\d+)/?$');
final RegExp _hwChapterRe = RegExp(r'^/book/(\d+)/(\d+)(?:_\d+)?\.html$');

String _hwBookId(String url) {
  final path = Uri.tryParse(url)?.path ?? url;
  return _hwBookRe.firstMatch(path)?.group(1) ??
      RegExp(r'/book/(\d+)').firstMatch(path)?.group(1) ??
      '';
}

Future<List<Book>> _haiwaishubaoSearch(BookSource src, String keyword) async {
  final base = kGoSiteBases['haiwaishubao']!;
  const searchBase = 'https://www.haiwaishubao1.com';
  final r = await Net.postForm(
    '$searchBase/search/',
    {'searchkey': keyword, 'searchtype': 'all', 'submit': ''},
    referer: '$searchBase/',
    ua: kGoDesktopUA,
  );
  final doc = goDoc(r.body);
  final out = <Book>[];
  final seen = <String>{};
  for (final row in goAll(doc, '.SHsectionThree-middle p')) {
    Element? link;
    for (final a in goAll(row, 'a')) {
      final m = _hwBookRe.firstMatch(goAttr(a, 'href'));
      if (m != null) {
        link = a;
        break;
      }
    }
    if (link == null) continue;
    final id = _hwBookRe.firstMatch(goAttr(link, 'href'))!.group(1)!;
    if (!seen.add(id)) continue;
    var author = '';
    for (final a in goAll(row, 'a')) {
      if (goAttr(a, 'href').contains('/author/')) {
        author = goTextClean(a);
        break;
      }
    }
    final name = goTextClean(link);
    if (name.isEmpty) continue;
    out.add(
      goBook(
        src,
        name: name,
        url: '$base/book/$id/',
        author: author,
      ),
    );
  }
  return out;
}

Future<Book> _haiwaishubaoDetail(BookSource src, Book book) async {
  final base = kGoSiteBases['haiwaishubao']!;
  final id = _hwBookId(book.bookUrl);
  if (id.isEmpty) return book;
  final r = await goFetch('$base/book/$id/', referer: '$base/');
  final doc = goDoc(r.body);
  final title = goFirstOr(
    goMeta(doc, 'og:title'),
    goTextClean(goFirst(doc, 'p.title')),
  );
  final author = goFirstOr(
    goMeta(doc, 'og:novel:author'),
    goTextClean(goFirst(doc, 'p.author')),
  );
  var cover = goMeta(doc, 'og:image');
  if (cover.isEmpty) {
    final img = goFirst(doc, '.BGsectionOne-top-left img');
    cover = goAttr(img, 'src');
  }
  final intro = goMeta(
    doc,
    'og:description',
  ).replaceAll('&emsp;', '').trim();
  return goBook(
    src,
    name: goFirstOr(title, book.name),
    url: '$base/book/$id/',
    author: goFirstOr(author, book.author),
    cover: goFirstOr(goAbs('$base/', cover), book.coverUrl),
    intro: goFirstOr(intro, book.intro),
  );
}

Future<List<Chapter>> _haiwaishubaoToc(BookSource src, Book book) async {
  final base = kGoSiteBases['haiwaishubao']!;
  final id = _hwBookId(book.bookUrl);
  if (id.isEmpty) return const [];
  final out = <Chapter>[];
  final seen = <String>{};
  for (var page = 1; page <= 50; page++) {
    final url = page <= 1
        ? '$base/index/$id/'
        : '$base/index/$id/$page/';
    FetchResult r;
    try {
      r = await goFetch(url, referer: '$base/book/$id/');
    } catch (_) {
      if (page == 1) rethrow;
      break;
    }
    if (r.status >= 400 && page == 1) continue;
    var added = 0;
    for (final a in goAll(goDoc(r.body), '.BCsectionTwo-top a')) {
      final m = _hwChapterRe.firstMatch(goAttr(a, 'href'));
      if (m == null || m.group(1) != id) continue;
      final cid = m.group(2)!;
      final name = goTextClean(a);
      if (name.isEmpty || !seen.add(cid)) continue;
      out.add(
        Chapter(
          name: name,
          url: '$base/book/$id/$cid.html',
          volume: '正文',
        ),
      );
      added++;
    }
    final hasNext =
        r.body.contains('下一页') || r.body.contains('下一頁');
    if (added == 0 || !hasNext) break;
  }
  return out;
}

Future<List<String>> _haiwaishubaoContent(
  BookSource src,
  Chapter chapter,
) async {
  final base = kGoSiteBases['haiwaishubao']!;
  final path = Uri.tryParse(chapter.url)?.path ?? '';
  final m = _hwChapterRe.firstMatch(path);
  if (m == null) {
    throw const ChapterAccessException('海外书包：章节地址异常');
  }
  final bookId = m.group(1)!;
  final chapterId = m.group(2)!;
  final pages = <String>[];
  for (var page = 1; page <= 50; page++) {
    final url = page <= 1
        ? '$base/book/$bookId/$chapterId.html'
        : '$base/book/$bookId/${chapterId}_$page.html';
    FetchResult r;
    try {
      r = await goFetch(url, referer: '$base/book/$bookId/');
    } catch (_) {
      if (page == 1) rethrow;
      break;
    }
    pages.add(r.body);
    if (!r.body.contains('/${chapterId}_${page + 1}.html')) break;
  }
  final out = <String>[];
  for (final body in pages) {
    final box = goById(goDoc(body), 'content');
    if (box == null) continue;
    for (final p in goAll(box, 'p')) {
      final text = goClean(
        goText(p)
            .replaceAll('&emsp;', '')
            .replaceAll('&esp;', '')
            .replaceAll('\u2003', ' '),
      );
      if (text.isNotEmpty) out.add(text);
    }
  }
  if (out.isEmpty) {
    throw const ChapterAccessException('海外书包：这一章没有正文');
  }
  return out;
}

// ---------------------------------------------------------------------------
// Yibige（yibige.go）
// 搜索入口有 JS Cookie 验证：先解析 encryptedCookieValue，写入
// is_human Cookie 后重试；详情/目录/正文按主域 + tw/sg/hk 镜像顺序回退。
// ---------------------------------------------------------------------------
final RegExp _yibigeBookRe = RegExp(r'^/(\d+)/$');
final RegExp _yibigeChapterRe = RegExp(r'^/(\d+)/(\d+)\.html$');
final RegExp _yibigeSovoteRe = RegExp(
  r"""javascript:sovote\((\d+),'([^']+)'\)""",
);
final RegExp _yibigeEncryptedRe = RegExp(
  r'encryptedCookieValue\s*=\s*"([^"]+)"',
);
const List<String> _yibigeMirrors = [
  'https://www.yibige.org',
  'https://tw.yibige.org',
  'https://sg.yibige.org',
  'https://hk.yibige.org',
];
final Map<String, String> _yibigeHumanCookies = <String, String>{};

String _yibigeUnescapeJs(String value) {
  final sb = StringBuffer();
  for (var i = 0; i < value.length; i++) {
    final c = value[i];
    if (c == '\\' && i + 1 < value.length) {
      i++;
      final n = value[i];
      if (n == 'u' && i + 4 < value.length) {
        final hex = value.substring(i + 1, i + 5);
        final code = int.tryParse(hex, radix: 16);
        if (code != null) {
          sb.writeCharCode(code);
          i += 4;
          continue;
        }
      }
      switch (n) {
        case '\\':
          sb.write('\\');
        case '"':
          sb.write('"');
        case '/':
          sb.write('/');
        case 'n':
          sb.write('\n');
        case 'r':
          sb.write('\r');
        case 't':
          sb.write('\t');
        case 'b':
          sb.write('\b');
        case 'f':
          sb.write('\f');
        default:
          sb.write(n);
      }
      continue;
    }
    sb.write(c);
  }
  return sb.toString();
}

bool _yibigeIsChallenge(String body) =>
    body.contains('encryptedCookieValue') ||
    body.contains('id="verifyBtn"') ||
    body.contains('访问验证');

Future<({String host, String body})> _yibigeGet(
  String path, {
  String? referer,
}) async {
  Object? lastError;
  for (final host in _yibigeMirrors) {
    final url = '$host$path';
    var cookie = _yibigeHumanCookies[host] ?? '';
    var triedChallenge = false;
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final r = await goFetch(
          url,
          referer: referer ?? '$host/',
          headers: {
            if (cookie.isNotEmpty) 'Cookie': 'is_human=$cookie',
          },
        );
        final body = r.body;
        if (body.contains('Just a moment...') ||
            body.contains('cf-browser-verification')) {
          lastError = StateError('Yibige 被 Cloudflare 拦截');
          break;
        }
        if (_yibigeIsChallenge(body)) {
          if (!triedChallenge) {
            final m = _yibigeEncryptedRe.firstMatch(body);
            if (m != null) {
              triedChallenge = true;
              final raw = _yibigeUnescapeJs(m.group(1)!);
              cookie = Uri.encodeQueryComponent(raw);
              _yibigeHumanCookies[host] = cookie;
              continue;
            }
          }
          lastError = StateError('Yibige 搜索验证未通过');
          break;
        }
        return (host: host, body: body);
      } catch (e) {
        lastError = e;
        break;
      }
    }
  }
  throw lastError ?? StateError('Yibige 请求失败');
}

Future<List<Book>> _yibigeSearch(BookSource src, String keyword) async {
  final base = kGoSiteBases['yibige']!;
  final path =
      '/modules/article/search.php?searchkey=${Uri.encodeQueryComponent(keyword)}'
      '&searchtype=articlename';
  final page = await _yibigeGet(path);
  final doc = goDoc(page.body);
  final out = <Book>[];
  final seen = <String>{};
  for (final row in goAll(doc, 'tr')) {
    if (goAttr(row, 'id') != 'nr') continue;
    final link = goFirst(row, 'a');
    if (link == null) continue;
    final m = _yibigeSovoteRe.firstMatch(goAttr(link, 'href'));
    if (m == null) continue;
    final id = m.group(1)!;
    final title = goTextClean(link);
    if (title.isEmpty || !seen.add(id)) continue;
    final cells = goAll(row, 'td');
    final author = cells.length >= 2 ? goTextClean(cells[1]) : '';
    out.add(
      goBook(
        src,
        name: title,
        url: '$base/$id/',
        author: author,
      ),
    );
  }
  return out;
}

String _yibigeBookId(String url) {
  final path = Uri.tryParse(url)?.path ?? url;
  return _yibigeBookRe.firstMatch(path)?.group(1) ??
      RegExp(r'/(\d+)(?:/|$)').firstMatch(path)?.group(1) ??
      '';
}

Future<Book> _yibigeDetail(BookSource src, Book book) async {
  final base = kGoSiteBases['yibige']!;
  final id = _yibigeBookId(book.bookUrl);
  if (id.isEmpty) return book;
  final info = await _yibigeGet('/$id/', referer: '$base/');
  final catalog = await _yibigeGet('/$id/index.html', referer: '$base/$id/');
  final infoDoc = goDoc(info.body);
  final catalogDoc = goDoc(catalog.body);
  var title = goMeta(infoDoc, 'og:novel:book_name');
  if (title.isEmpty) title = goTextClean(goById(infoDoc, 'info'));
  var author = goMeta(infoDoc, 'og:novel:author');
  if (author.isEmpty) {
    final infoBox = goById(infoDoc, 'info');
    if (infoBox != null) author = goTextClean(goFirst(infoBox, 'a'));
  }
  final intro = goTextClean(goById(infoDoc, 'intro'));
  var cover = goMeta(infoDoc, 'og:image');
  if (cover.isEmpty) {
    final img = goFirst(infoDoc, '#fmimg img');
    cover = goAttr(img, 'src');
  }
  // 目录页在详情时顺手校验一次，避免“详情能开、目录空白”的源混进来。
  if (catalogDoc.documentElement == null && book.name.isEmpty) return book;
  return goBook(
    src,
    name: goFirstOr(title, book.name),
    url: '$base/$id/',
    author: goFirstOr(author, book.author),
    cover: goFirstOr(goAbs('$base/', cover), book.coverUrl),
    intro: goFirstOr(intro, book.intro),
  );
}

Future<List<Chapter>> _yibigeToc(BookSource src, Book book) async {
  final base = kGoSiteBases['yibige']!;
  final id = _yibigeBookId(book.bookUrl);
  if (id.isEmpty) return const [];
  final catalog = await _yibigeGet('/$id/index.html', referer: '$base/$id/');
  final list = goById(goDoc(catalog.body), 'list');
  if (list == null) return const [];
  final out = <Chapter>[];
  final seen = <String>{};
  for (final a in goAll(list, 'dd a')) {
    final m = _yibigeChapterRe.firstMatch(goAttr(a, 'href'));
    if (m == null || m.group(1) != id) continue;
    final cid = m.group(2)!;
    final name = goTextClean(a);
    if (name.isEmpty || !seen.add(cid)) continue;
    out.add(Chapter(name: name, url: '$base/$id/$cid.html'));
  }
  return out;
}

bool _yibigeIsAd(String text) {
  const markers = [
    '首发无广告',
    '请分享',
    '读之阁',
    '小说网',
    '首发地址',
    '手机阅读',
    '一笔阁',
    'site_con_ad',
    'chapter_content',
  ];
  final compact = text.replaceAll(' ', '');
  return markers.any((m) => text.contains(m) || compact.contains(m));
}

Future<List<String>> _yibigeContent(BookSource src, Chapter chapter) async {
  final base = kGoSiteBases['yibige']!;
  final path = Uri.tryParse(chapter.url)?.path ?? '';
  final m = _yibigeChapterRe.firstMatch(path);
  if (m == null) {
    throw const ChapterAccessException('Yibige：章节地址异常');
  }
  final id = m.group(1)!;
  final cid = m.group(2)!;
  final page = await _yibigeGet('/$id/$cid.html', referer: '$base/$id/');
  final box = goById(goDoc(page.body), 'content');
  if (box == null) {
    throw const ChapterAccessException('Yibige：这一章没有正文');
  }
  final out = <String>[];
  for (final p in goAll(box, 'p')) {
    final text = goTextClean(p, br: true);
    if (text.isEmpty || _yibigeIsAd(text)) continue;
    out.add(text);
  }
  if (out.isEmpty) {
    throw const ChapterAccessException('Yibige：这一章没有正文');
  }
  return out;
}

// ---------------------------------------------------------------------------
// 微信读书（weread.go + weread_content.go）
// 搜索是公开 JSON 接口；目录从阅读页 __INITIAL_STATE__ 取；正文请求需要
// e() 编码、签名与响应解置换，逐条照原项目移植。
// ---------------------------------------------------------------------------
const String _wereadBase = 'https://weread.qq.com';
final RegExp _wereadDigitsOnlyRe = RegExp(r'^\d*$');
final RegExp _wereadReaderIdRe = RegExp(r'^[0-9a-z]{20,40}$');
final Map<String, Map<String, dynamic>> _wereadStateCache = {};
final Map<String, DateTime> _wereadStateAt = {};
const _wereadStateTTL = Duration(minutes: 10);

String _wereadMd5(String value) =>
    crypto.md5.convert(utf8.encode(value)).toString();

String _wereadEncodeId(String value) {
  final text = value.trim();
  if (text.isEmpty) return '';
  final digest = _wereadMd5(text);
  var out = digest.substring(0, 3);
  final tag = _wereadDigitsOnlyRe.hasMatch(text) ? '3' : '4';
  final chunks = <String>[];
  if (tag == '3') {
    for (var i = 0; i < text.length; i += 9) {
      final end = math.min(i + 9, text.length);
      final n = int.tryParse(text.substring(i, end));
      if (n == null) return '';
      chunks.add(n.toRadixString(16));
    }
  } else {
    final sb = StringBuffer();
    for (final r in text.runes) {
      sb.write(r.toRadixString(16));
    }
    chunks.add(sb.toString());
  }
  out += '$tag' '2${digest.substring(digest.length - 2)}';
  for (var i = 0; i < chunks.length; i++) {
    var len = chunks[i].length.toRadixString(16);
    if (len.length == 1) len = '0$len';
    out += '$len${chunks[i]}';
    if (i < chunks.length - 1) out += 'g';
  }
  if (out.length < 0x14) {
    out += digest.substring(0, 0x14 - out.length);
  }
  return out + _wereadMd5(out).substring(0, 3);
}

String _wereadEscapeComponent(String value) {
  const hexDigits = '0123456789ABCDEF';
  final sb = StringBuffer();
  for (final c in utf8.encode(value)) {
    if ((c >= 0x41 && c <= 0x5A) ||
        (c >= 0x61 && c <= 0x7A) ||
        (c >= 0x30 && c <= 0x39) ||
        c == 0x2D ||
        c == 0x5F ||
        c == 0x2E ||
        c == 0x21 ||
        c == 0x7E ||
        c == 0x2A ||
        c == 0x27 ||
        c == 0x28 ||
        c == 0x29) {
      sb.writeCharCode(c);
    } else {
      sb.write('%');
      sb.write(hexDigits[c >> 4]);
      sb.write(hexDigits[c & 0x0F]);
    }
  }
  return sb.toString();
}

String _wereadSignHash(String query) {
  final n = query.length;
  if (n == 0) return '';
  var h1 = 0x15051505;
  var h2 = 0x15051505;
  for (var i = n - 1; i > 0; i -= 2) {
    final c1 = query.codeUnitAt(i);
    final c2 = query.codeUnitAt(i - 1);
    h1 = (h1 ^ ((c1 << ((n - i) % 0x1e)) & 0xffffffff)) & 0x7fffffff;
    h2 = (h2 ^ ((c2 << (i % 0x1e)) & 0xffffffff)) & 0x7fffffff;
  }
  return (h1 + h2).toRadixString(16);
}

String _wereadSignQuery(Map<String, String> params) {
  final keys = params.keys.toList()..sort();
  final parts = <String>[
    for (final key in keys) '$key=${_wereadEscapeComponent(params[key]!)}',
  ];
  return _wereadSignHash(parts.join('&'));
}

int _wereadParseSliceInt(String text, int start, int length) {
  if (start < 0 || start + length > text.length) return 0;
  return int.tryParse(text.substring(start, start + length)) ?? 0;
}

List<int> _wereadShuffleKeys(String payload) {
  final n = payload.length;
  if (n < 4) return const [];
  if (n < 11) return const [0, 2];
  var count = (n + 9) ~/ 10;
  if (count > 4) count = 4;
  final acc = StringBuffer();
  for (var i = n - 1; i > n - 1 - count; i--) {
    final bits = payload.codeUnitAt(i).toRadixString(2);
    var value = 0;
    for (var j = 0; j < bits.length; j++) {
      final digit = bits.codeUnitAt(j) - 0x30;
      if (digit >= 4) break;
      value = value * 4 + digit;
    }
    acc.write(value.toString());
  }
  final base = n - count - 2;
  if (base <= 0) return const [];
  final text = acc.toString();
  final digitLen = base.toString().length;
  final keys = <int>[];
  for (var i = 0; keys.length < 10 && i + digitLen < text.length; i += digitLen) {
    keys.add(_wereadParseSliceInt(text, i, digitLen) % base);
    keys.add(_wereadParseSliceInt(text, i + 1, digitLen) % base);
  }
  return keys;
}

String _wereadUnshuffle(String payload) {
  final keys = _wereadShuffleKeys(payload);
  if (keys.length < 2) return payload;
  final chars = payload.codeUnits.toList();
  for (var k = keys.length - 1; k >= 1; k -= 2) {
    for (var j = 1; j >= 0; j--) {
      final a = keys[k] + j;
      final b = keys[k - 1] + j;
      if (a < 0 || b < 0 || a >= chars.length || b >= chars.length) {
        continue;
      }
      final t = chars[a];
      chars[a] = chars[b];
      chars[b] = t;
    }
  }
  return String.fromCharCodes(chars);
}

String _wereadDecodeChapterPayload(String payload) {
  final trimmed = payload.trim();
  if (trimmed.isEmpty) {
    throw const FormatException('微信读书返回空响应');
  }
  if (trimmed == '{}') {
    throw const FormatException('微信读书返回空壳响应：psvts 可能已过期，需重新加载阅读页');
  }
  if (trimmed.length <= 0x20) return trimmed;
  final signature = trimmed.substring(0, 0x20);
  final body = trimmed.substring(0x20);
  final checksum = _wereadMd5(body).toUpperCase();
  if (checksum != signature) {
    throw FormatException('微信读书正文校验失败（期望 $checksum，实际 $signature）');
  }
  var inner = _wereadUnshuffle(body.substring(1));
  final pad = (4 - inner.length % 4) % 4;
  if (pad > 0) inner += '=' * pad;
  return utf8.decode(base64Decode(inner), allowMalformed: true);
}

const Set<String> _wereadBlockTags = {
  'address', 'article', 'aside', 'blockquote', 'body', 'dd', 'div', 'dl',
  'dt', 'figcaption', 'figure', 'footer', 'h1', 'h2', 'h3', 'h4', 'h5',
  'h6', 'header', 'hr', 'html', 'li', 'main', 'nav', 'ol', 'p', 'pre',
  'section', 'table', 'td', 'th', 'tr', 'ul',
};

String _wereadHtmlToText(String markup) {
  var text = markup.trim();
  if (text.isEmpty) return '';
  text = text.replaceAll(
    RegExp(r'<\?xml.*?\?>', caseSensitive: false, dotAll: true),
    '',
  );
  text = text.replaceAll(
    RegExp(r'<head\b[^>]*>.*?</head>', caseSensitive: false, dotAll: true),
    '',
  );
  text = text.replaceAll(
    RegExp(r'<title\b[^>]*/>', caseSensitive: false, dotAll: true),
    '',
  );
  text = text.replaceAll(
    RegExp(r'<title\b[^>]*>.*?</title>', caseSensitive: false, dotAll: true),
    '',
  );
  if (text.trim().isEmpty) return '';
  final doc = html_parser.parse(text);
  final sb = StringBuffer();
  void walk(Node node) {
    if (node is Text) {
      final fields = node.text.trim().split(RegExp(r'\s+'));
      final joined = fields.where((s) => s.isNotEmpty).join(' ');
      if (joined.isNotEmpty) sb.write(joined);
      return;
    }
    if (node is Element) {
      final tag = node.localName ?? '';
      if (const ['script', 'style', 'head', 'title', 'meta', 'link', 'img']
          .contains(tag)) {
        return;
      }
      if (tag == 'br') {
        sb.write('\n');
        return;
      }
      final block = _wereadBlockTags.contains(tag);
      if (block) sb.write('\n');
      for (final child in node.nodes) {
        walk(child);
      }
      if (block) sb.write('\n');
      return;
    }
    for (final child in node.nodes) {
      walk(child);
    }
  }
  walk(doc);
  final lines = sb.toString().split('\n');
  final paragraphs = <String>[
    for (final line in lines)
      if (line.trim().isNotEmpty) line.trim(),
  ];
  return paragraphs.join('\n\n').replaceAll(RegExp(r'\n{3,}'), '\n\n');
}

String? _wereadStateJson(String page) {
  const anchor = 'window.__INITIAL_STATE__=';
  final idx = page.indexOf(anchor);
  if (idx < 0) return null;
  var i = idx + anchor.length;
  while (i < page.length && page[i].trim().isEmpty) {
    i++;
  }
  if (i >= page.length || page[i] != '{') return null;
  final start = i;
  var depth = 0;
  var inString = false;
  var escaped = false;
  for (; i < page.length; i++) {
    final c = page[i];
    if (inString) {
      if (escaped) {
        escaped = false;
      } else if (c == '\\') {
        escaped = true;
      } else if (c == '"') {
        inString = false;
      }
      continue;
    }
    if (c == '"') {
      inString = true;
    } else if (c == '{') {
      depth++;
    } else if (c == '}') {
      depth--;
      if (depth == 0) {
        return page.substring(start, i + 1);
      }
    }
  }
  return null;
}

Future<Map<String, dynamic>> _wereadFetchState(String readerId) async {
  final cachedAt = _wereadStateAt[readerId];
  final cached = _wereadStateCache[readerId];
  if (cached != null &&
      cachedAt != null &&
      DateTime.now().difference(cachedAt) < _wereadStateTTL) {
    return cached;
  }
  final cookie = SourceCookies.headerFor('$_wereadBase/');
  final r = await goFetch(
    '$_wereadBase/web/reader/$readerId',
    referer: '$_wereadBase/',
    timeout: const Duration(seconds: 24),
    headers: {if (cookie.isNotEmpty) 'Cookie': cookie},
  );
  if (r.status >= 400) {
    throw ChapterAccessException('微信读书：阅读页返回 HTTP ${r.status}');
  }
  final raw = _wereadStateJson(r.body);
  if (raw == null) {
    throw const ChapterAccessException(
      '微信读书：阅读页缺少 __INITIAL_STATE__，可能需要登录或页面已改版',
    );
  }
  final data = jsonDecode(raw) as Map<String, dynamic>;
  final reader = data['reader'];
  if (reader is! Map) {
    throw const ChapterAccessException('微信读书：阅读页状态缺少 reader');
  }
  final state = reader.cast<String, dynamic>();
  if ('${state['psvts'] ?? ''}'.trim().isEmpty) {
    throw const ChapterAccessException('微信读书：阅读页没有下发 psvts，无法请求正文（可能需要先登录）');
  }
  _wereadStateCache[readerId] = state;
  _wereadStateAt[readerId] = DateTime.now();
  return state;
}

String _wereadReaderIdFromUrl(String raw) {
  final path = Uri.tryParse(raw.trim())?.path ?? raw.trim();
  final m = RegExp(r'/web/reader/([0-9a-z]{20,40})').firstMatch(path);
  if (m != null) return m.group(1)!;
  final trimmed = raw.trim().replaceFirst('weread:', '');
  if (_wereadDigitsOnlyRe.hasMatch(trimmed) && trimmed.isNotEmpty) {
    return _wereadEncodeId(trimmed);
  }
  if (_wereadReaderIdRe.hasMatch(trimmed)) return trimmed;
  return '';
}

Map<String, String> _wereadChapterBody(
  String bookId,
  int chapterUid,
  String psvts,
) {
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  final noise = math.Random().nextInt(10000);
  final params = <String, String>{
    'b': _wereadEncodeId(bookId),
    'c': _wereadEncodeId(chapterUid.toString()),
    'ct': '$now',
    'pc': _wereadEncodeId('${now - 1}'),
    'ps': psvts,
    'r': '${noise * noise}',
    'sc': '0',
    'st': '0',
  };
  params['s'] = _wereadSignQuery(params);
  return params;
}

Future<List<Book>> _wereadSearch(BookSource src, String keyword) async {
  const limit = 20;
  final results = <Book>[];
  final seen = <String>{};
  var maxIdx = 0;
  var sid = '';
  final cookie = SourceCookies.headerFor('$_wereadBase/');
  while (results.length < limit) {
    final count = math.min(20, limit - results.length);
    final params = <String, String>{
      'keyword': keyword,
      'maxIdx': '$maxIdx',
      'fragmentSize': '120',
      'count': '$count',
      if (sid.isNotEmpty) 'sid': sid,
    };
    final query = params.entries
        .map(
          (e) =>
              '${e.key}=${Uri.encodeQueryComponent(e.value)}',
        )
        .join('&');
    final r = await goFetch(
      '$_wereadBase/web/search/global?$query',
      referer: '$_wereadBase/',
      headers: {
        'Accept': 'application/json, text/plain, */*',
        if (cookie.isNotEmpty) 'Cookie': cookie,
      },
    );
    if (r.status >= 400) {
      throw ChapterAccessException('微信读书搜索返回 HTTP ${r.status}');
    }
    final data = jsonDecode(r.body) as Map<String, dynamic>;
    final books = (data['books'] as List?) ?? const [];
    if (books.isEmpty) break;
    var added = 0;
    for (final item in books) {
      final info = (item is Map ? item['bookInfo'] : null);
      if (info is! Map) continue;
      final bookId = '${info['bookId'] ?? ''}'.trim();
      final title = goClean('${info['title'] ?? ''}');
      if (bookId.isEmpty || title.isEmpty || !seen.add(bookId)) continue;
      var link = '${info['readerLink'] ?? ''}'.trim();
      if (link.isEmpty) link = '${info['deepLink'] ?? ''}'.trim();
      if (link.isEmpty) {
        final rid = _wereadEncodeId(bookId);
        if (rid.isNotEmpty) link = '$_wereadBase/web/reader/$rid';
      }
      results.add(
        goBook(
          src,
          name: title,
          url: link,
          author: goClean('${info['author'] ?? ''}'),
          intro: goClean('${info['intro'] ?? ''}'),
          cover: '${info['cover'] ?? ''}'.trim(),
          kind: goClean('${info['category'] ?? ''}'),
        ),
      );
      added++;
      if (results.length >= limit) break;
    }
    final hasMore = (data['hasMore'] as num?)?.toInt() ?? 0;
    if (hasMore == 0 || added == 0) break;
    maxIdx += books.length;
    final nextSid = '${data['sid'] ?? ''}'.trim();
    if (nextSid.isNotEmpty) sid = nextSid;
  }
  return results;
}

Future<Book> _wereadDetail(BookSource src, Book book) async {
  final readerId = _wereadReaderIdFromUrl(book.bookUrl);
  if (readerId.isEmpty) return book;
  final state = await _wereadFetchState(readerId);
  final info = (state['bookInfo'] as Map?)?.cast<String, dynamic>() ??
      const <String, dynamic>{};
  final infos = (state['chapterInfos'] as List?) ?? const [];
  var lastChapter = '';
  if (infos.isNotEmpty) {
    lastChapter = goClean('${(infos.last as Map?)?['title'] ?? ''}');
  }
  return goBook(
    src,
    name: goFirstOr(goClean('${info['title'] ?? ''}'), book.name),
    url: '$_wereadBase/web/reader/$readerId',
    author: goFirstOr(goClean('${info['author'] ?? ''}'), book.author),
    intro: goFirstOr(goClean('${info['intro'] ?? ''}'), book.intro),
    cover: goFirstOr('${info['cover'] ?? ''}'.trim(), book.coverUrl),
    kind: goFirstOr(goClean('${info['category'] ?? ''}'), book.kind),
    lastChapter: lastChapter,
  );
}

Future<List<Chapter>> _wereadToc(BookSource src, Book book) async {
  final readerId = _wereadReaderIdFromUrl(book.bookUrl);
  if (readerId.isEmpty) return const [];
  final state = await _wereadFetchState(readerId);
  final infos = (state['chapterInfos'] as List?) ?? const [];
  final out = <Chapter>[];
  final seen = <int>{};
  for (final entry in infos) {
    if (entry is! Map) continue;
    final uid = (entry['chapterUid'] as num?)?.toInt() ?? 0;
    final title = goClean('${entry['title'] ?? ''}');
    if (uid == 0 || title.isEmpty || !seen.add(uid)) continue;
    final level = (entry['level'] as num?)?.toInt() ?? 0;
    out.add(
      Chapter(
        name: title,
        url: '$_wereadBase/web/reader/$readerId?chapterUid=$uid',
        volume: level > 1 ? '第 $level 级目录' : '',
      ),
    );
  }
  return out;
}

Future<String> _wereadPostChapter(
  Map<String, dynamic> state,
  int chapterUid,
  String readerId,
) async {
  final info = (state['bookInfo'] as Map?)?.cast<String, dynamic>() ??
      const <String, dynamic>{};
  var bookId = '${info['bookId'] ?? ''}'.trim();
  if (bookId.isEmpty) bookId = '${state['bookId'] ?? ''}'.trim();
  final body = _wereadChapterBody(
    bookId,
    chapterUid,
    '${state['psvts'] ?? ''}',
  );
  final cookie = SourceCookies.headerFor('$_wereadBase/');
  final r = await Net.get(
    '$_wereadBase/web/book/chapter/e_2',
    method: 'POST',
    body: jsonEncode(body),
    referer: '$_wereadBase/web/reader/$readerId',
    cookies: false,
    timeout: const Duration(seconds: 24),
    headers: {
      'User-Agent': kGoDesktopUA,
      'Accept': 'application/json, text/plain, */*',
      'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
      'Content-Type': 'application/json;charset=UTF-8',
      if (cookie.isNotEmpty) 'Cookie': cookie,
    },
  );
  if (r.status < 200 || r.status >= 300) {
    throw ChapterAccessException('微信读书正文返回 HTTP ${r.status}');
  }
  return r.body;
}

Future<List<String>> _wereadContent(BookSource src, Chapter chapter) async {
  final uri = Uri.tryParse(chapter.url);
  final readerId = _wereadReaderIdFromUrl(chapter.url);
  final uid = int.tryParse('${uri?.queryParameters['chapterUid'] ?? ''}');
  if (readerId.isEmpty || uid == null || uid <= 0) {
    throw const ChapterAccessException('微信读书：章节地址异常');
  }
  var state = await _wereadFetchState(readerId);
  var payload = await _wereadPostChapter(state, uid, readerId);
  if (payload.trim() == '{}') {
    _wereadStateCache.remove(readerId);
    _wereadStateAt.remove(readerId);
    state = await _wereadFetchState(readerId);
    payload = await _wereadPostChapter(state, uid, readerId);
  }
  String markup;
  try {
    markup = _wereadDecodeChapterPayload(payload);
  } on FormatException catch (e) {
    if (e.message.startsWith('微信读书返回空壳响应')) {
      throw const ChapterAccessException(
        '微信读书：会话已失效，重新打开详情页后再试',
        blocker: ChapterBlocker.blocked,
      );
    }
    throw ChapterAccessException('微信读书：${e.message}');
  }
  final content = _wereadHtmlToText(markup);
  if (content.isEmpty) {
    throw const ChapterAccessException('微信读书：这一章解码后没有正文');
  }
  if (!markup.toLowerCase().contains('</html>')) {
    throw const ChapterAccessException(
      '微信读书：这一章未购买，只返回试读片段；先在微信读书购买后登录再试',
      blocker: ChapterBlocker.purchase,
    );
  }
  return content
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList();
}
