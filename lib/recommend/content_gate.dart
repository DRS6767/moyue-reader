/// 探索页内容的**准入闸**：只放正规平台的书，且不放出成人内容。
///
/// 【为什么需要这一层】
/// 探索页以前从「所有启用的书源」里随机取样，而这些源里绝大多数是盗版采集站
/// （`assets/sources_live.json` 62 条里 58 条是 biquge 镜像 / 纯 IP / `.info`
/// 野域名）。用户的原话是：「识别哪些的 18 禁的，不要出现在推荐页中……推荐
/// 抓到的就只能是番茄起点，或者盗版平台那些书，推荐你干脆只能推正规平台的书」。
///
/// 所以准入拆成两问：
///   1. **这个源是不是正规平台**（[isLegitPlatform]）——URL host 白名单，
///      未命中一律 false（宁可少推，也不拿采集站补位）；
///   2. **这本书是不是成人内容 / 根本不是书**（[looksAdultContent]）。
///
/// 两者都过，再要求有封面、有书名，才算 [recommendAllowed]。
///
/// 全是纯函数、不联网、不读 assets —— 单测可以直接钉死这些边界。
library;

import '../data/adult_gate.dart';
import '../data/models.dart';

/// 正规平台的 host 白名单（含子域）。
///
/// 判据是 **host 相等或以 `.条目` 结尾**，不是 `contains`：`contains('fanqie')`
/// 那种写法会把 `fanqie-pirate.xyz` 也放进来，等于没判。
const List<String> kLegitPlatformHosts = <String>[
  // ---- 第一梯队：番茄 / 七猫 / 起点 / QQ阅读 ----
  'fanqienovel.com',
  'qimao.com',
  'qidian.com',
  // QQ阅读（book.qq.com）与企鹅阅读（ubook.reader.qq.com）同为腾讯官方。
  'book.qq.com',
  'reader.qq.com',

  // ---- 第二梯队：其它正规/官方授权平台 ----
  '17k.com',
  'ciweimao.com', // 刺猬猫
  'faloo.com', // 飞卢
  'sfacg.com', // SF轻小说（m./s.sfacg.com）
  'linovel.net', // 轻小说
  'wenku8.net', // 轻小说文库
  'ltxswu.net', // 楼台书屋
  'ltxswu.me', // 楼台书屋镜像（kGoSiteBases 里用的是这个 host）
  '23qb.com', // 铅笔小说
  '8novel.com', // 八小说
  'ixdzs8.com', // 爱格式
  'aaatxt.com', // Amino 小说
  'ruochu.com', // 若初文学
  'ciyuanji.com', // 次元姬
  'esjzone.one', // ESJZone
  'lnovel.org', // LNovel
  'kadokado.com.tw', // Kadokado（中国台湾）
  'alphapolis.co.jp', // AlphaPolis（日本）
  'buguxs.com', // 不见不散
  'alicesw.com', // AliceSW
  'alicesw1.homes', // AliceSW 镜像
  // ---- 内置私有 REST 网关 ----
  // 人人书库：不是网页采集站，是自家签名接口（结构化 JSON），内容质量比
  // 任何 biquge 镜像都稳，探索页分类聚合必须有它。
  'v1.renrenapi.com',

  // ---- 其它官方平台（同样在 sources_live.json 里，是正规站） ----
  'readnovel.com', // 小说阅读网（阅文）
  'wenxue.iqiyi.com', // 爱奇艺文学
];

/// 名字兜底用的关键词。
///
/// 用户可能把源改名叫「我的番茄」，但 URL 改不了，所以名字**只作补充**，
/// 且必须有 URL（见 [isLegitPlatform]）——名字单独成立会把随便一个采集站
/// 改名绕过闸门。
const List<String> kLegitNameHints = <String>[
  '人人书库',
  '番茄',
  '七猫',
  '起点',
  'qq阅读',
  'qq 阅读',
  '刺猬猫',
  '飞卢',
  'sf',
  '轻小说',
  '17k',
  '文库',
];

/// 明显不是「一本书」而是 App / 资源页 / 站点导航的标记。
const List<String> kNonBookMarkers = <String>[
  '漫画',
  '图集',
  '写真',
  '福利',
  '资源',
  '下载',
  '客户端',
  '最新地址',
  '网址',
];

/// 高置信成人信号：命中即判成人（用户要的是「不要出现在推荐页」，宁严不松）。
const List<String> kAdultStrongMarkers = <String>[
  '18禁',
  '十八禁',
  '成人向',
  '色情',
  '情色',
  'h小说',
  'h文',
  '肉文',
  '调教',
  '囚禁',
  '乱伦',
  '迷奸',
  '轮奸',
  '群交',
  '性奴',
  '淫',
  '骚货',
  '强奸',
  '做爱',
];

/// 纯 IPv4 host，例如 `23.225.143.232`。
final RegExp _rawIp = RegExp(r'^\d{1,3}(?:\.\d{1,3}){3}$');

/// 单独的 `np`（多 P 的意思）：避开 `input` / `snpe` 这类英文单词里的子串。
final RegExp _np = RegExp(r'(^|[^a-z])np($|[^a-z])');

/// 单独的 `app`：避开 `happy` / `application`。
final RegExp _app = RegExp(r'(^|[^a-z])app($|[^a-z])');

/// 从 URL 里抠 host（`Uri` 解析失败时手工退一步）。
///
/// 带 `#fragment` / `?query` 的源地址（`http://www.rulianshi.org/#pb1101`、
/// `https://ubook.reader.qq.com/?g_f=4000001`）也要能拿到 host。
String _hostOf(String url) {
  final raw = url.trim();
  if (raw.isEmpty) return '';
  final uri = Uri.tryParse(raw);
  var host = uri?.host ?? '';
  if (host.isEmpty) {
    // 有的源写成 `www.xxx.com` 而不是完整 URL。
    host = raw.split('/').first;
    final at = host.lastIndexOf('@');
    if (at >= 0) host = host.substring(at + 1);
    final colon = host.indexOf(':');
    if (colon >= 0) host = host.substring(0, colon);
  }
  return host.toLowerCase();
}

/// 这个书源是不是「正规平台」（可进推荐池）。
///
/// 判据分层，任一层命中即可：
///   1. host 命中 [kLegitPlatformHosts]（含子域）；
///   2. 名字含 [kLegitNameHints] 之一 **且 URL 非空**（用户改了源名但 URL 在）。
///
/// 纯 IP host 一律 false；空 URL 一律 false（名字兜底也不能凭空成立）。
bool isLegitPlatform(String sourceUrl, {String sourceName = ''}) {
  final url = sourceUrl.trim();
  final host = _hostOf(url);
  if (host.isEmpty) return false;
  if (_rawIp.hasMatch(host)) return false;

  for (final h in kLegitPlatformHosts) {
    if (host == h || host.endsWith('.$h')) return true;
  }

  // 名字兜底：URL 必须在（上面已判非空），但 host 不要求命中白名单。
  if (url.isEmpty) return false;
  final name = sourceName.toLowerCase();
  for (final hint in kLegitNameHints) {
    if (name.contains(hint)) return true;
  }
  return false;
}

/// 书名 / 简介 / 标签 / 作者里有没有成人内容信号（不该出现在推荐页）。
///
/// [checkNonBook] 为 true 时，`漫画` / `图集` / `最新地址` / `APP下载` 这类
/// 「根本不是一本书」的标记也算命中。漫画栏目的标题天然可能带「漫画」二字，
/// 那边调用时传 false，只查成人信号。
bool looksAdultContent({
  String name = '',
  String intro = '',
  String kind = '',
  String author = '',
  bool checkNonBook = true,
}) {
  final text = '$name\n$intro\n$kind\n$author'.toLowerCase();
  if (text.trim().isEmpty) return false;

  for (final w in kAdultStrongMarkers) {
    if (text.contains(w)) return true;
  }
  if (_np.hasMatch(text)) return true;

  // ---- 组合模式：单个词都不算，凑在一起才是 ----
  // 1）处男 / 处女 + 调教
  if ((text.contains('处男') || text.contains('处女')) && text.contains('调教')) {
    return true;
  }
  // 2）总裁 + 强制
  if (text.contains('总裁') && text.contains('强制')) return true;
  // 3）父女 / 母子 / 兄妹 + 禁忌
  if ((text.contains('父女') || text.contains('母子') || text.contains('兄妹')) &&
      text.contains('禁忌')) {
    return true;
  }

  if (!checkNonBook) return false;

  for (final w in kNonBookMarkers) {
    if (text.contains(w)) return true;
  }
  if (_app.hasMatch(text)) return true;
  return false;
}

/// 封面 URL 是否像一张真封面（排除空串、非图片地址与站点占位图）。
///
/// 很多采集站搜不到封面时会塞一个站标 / `/images/nocover.png` / 空 data URI，
/// [Cover] 加载失败后只剩灰底首字 —— 用户说的「默认书源封面」就是这些。
/// 这是纯字符串判断（不联网）：可随搜索结果同步过滤，不拖慢探索页。
bool isUsableCoverUrl(String url) {
  final u = url.trim();
  if (u.isEmpty) return false;
  if (u.startsWith('data:image/')) return true;
  final low = u.toLowerCase();
  if (!(low.startsWith('http://') || low.startsWith('https://'))) return false;
  final noQuery = low.split('?').first;
  const bad = <String>[
    'no-image', 'noimage', 'no_image', 'no-cover', 'nocover', 'no_cover',
    'default-cover', 'default_cover', 'defaultcover', 'default.jpg',
    'placeholder', '/loading', 'blank.gif', 'nopic', 'notfound', 'site_logo',
  ];
  for (final b in bad) {
    if (noQuery.contains(b)) return false;
  }
  return true;
}

/// 推荐池的准入：正规平台 + 非成人内容 + 有封面 + 像本书。
///
/// [sourceUrl] / [sourceName] 是兜底：`Book` 自己带了这两个字段，但旧缓存里
/// 可能是空串，调用方可以把「当前书源」传进来。
bool recommendAllowed(Book b, {String sourceUrl = '', String sourceName = ''}) {
  final url = b.sourceUrl.trim().isNotEmpty ? b.sourceUrl : sourceUrl.trim();
  final name = b.sourceName.trim().isNotEmpty
      ? b.sourceName
      : sourceName.trim();
  final title = b.name.trim();

  if (title.isEmpty) return false;
  if (isAdultSourceFields(name: name, group: '', url: url)) return false;
  if (!isUsableCoverUrl(b.coverUrl)) return false;
  if (!isLegitPlatform(url, sourceName: name)) return false;
  if (looksAdultContent(
    name: title,
    intro: b.intro,
    kind: b.kind,
    author: b.author,
  )) {
    return false;
  }
  return true;
}
