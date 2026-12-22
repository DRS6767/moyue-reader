/// 「打开详情页失败」的体检记录与分类。
///
/// 起因：详情页只有一句「加载失败」，把 `_error` 原样贴给用户。可底层
/// `Net.get` 在 4xx/5xx **不抛异常**（照常返回 body），解析器只是在风控页/
/// 404 页上抓不到东西 → 目录为空 → 用户看到「这个源可能已失效」。用户没法
/// 分清是站点死了、被风控挡了、书没了，还是目录选择器过期。
///
/// 本文件是纯 Dart、不联网、可单测：调用方 new 一个 [SourceLoadDiag] 传给源
/// 实现，源实现只负责填数据，判错与文案都在这里。
library;

import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

/// 一次「打开详情页」的体检记录。由调用方 new 一个传进去，源实现负责填。
class SourceLoadDiag {
  /// 'detail' | 'toc' | 'local' | 'wenku'，当前走到哪一步。
  String stage = '';

  /// 最后一次 HTTP 状态码。走内置适配器（GoSiteAdapters/番茄/七猫）时为 null。
  int? status;

  /// 最后一次请求的地址。
  String url = '';

  /// 是否走了内置站点适配器（这类通道拿不到 HTTP 状态码）。
  bool viaAdapter = false;

  /// 底层异常 toString（未发生时 null）。
  String? errorText;

  /// 目录规则在页面上抓到的原始条目数（0 = 选择器没匹配上）。
  int parsedItems = 0;
}

/// 「加载失败」的可区分类型。
enum SourceLoadKind {
  /// 书源被删/未启用。
  noSource,

  /// 连不上（DNS/连接被拒/TLS/超时）。
  unreachable,

  /// 超时。单独一类：建议不同（等一会儿重试）。
  timedOut,

  /// 站点回 401/403/412/429/451/503，风控/需要 Cookie。
  blocked,

  /// 404/410，这本书在这个站上没了。
  notFound,

  /// 5xx（除 503）。
  serverError,

  /// 页面 200 拿到了，但目录规则一条没抓到 → 规则失效/需 JS 渲染。
  tocEmpty,

  /// 本地书文件被清理。
  localMissing,

  /// 其它。
  unknown,
}

/// 分类后的结论：标题/实证/建议/两个开关。
class SourceLoadProblem {
  final SourceLoadKind kind;

  /// 卡片标题，一句话说人话。
  final String title;

  /// 具体一句：带上 URL/状态码等实证。
  final String hint;

  /// 该怎么办。
  final String advice;

  /// 是否值得点「重试」。
  final bool retryable;

  /// 是否该引导换源。
  final bool tryOtherSource;

  const SourceLoadProblem({
    required this.kind,
    required this.title,
    required this.hint,
    required this.advice,
    required this.retryable,
    required this.tryOtherSource,
  });
}

/// 把一次「打开详情页」的异常 + 体检记录，归到一类可解释的问题。
///
/// 判据顺序**不能乱**：
///   1. `stage == 'local'` → localMissing（本地通道没有「源」可言）
///   2. 文本含「书源已被删除」→ noSource
///   3. 有状态码：404/410 → notFound；401/403/412/429/451/503 → blocked；
///      其它 5xx → serverError；3xx → unknown（hint 里带状态码）
///   4. 状态码为空或 2xx，且文本含「目录为空」→ tocEmpty
///   5. 超时（必须排在 unreachable 之前，超时异常里也常带 socket 字样）
///   6. Socket/TLS/ClientException 或连接类文本 → unreachable
///   7. 其余 → unknown
SourceLoadProblem diagnoseSourceLoad(Object error, SourceLoadDiag diag) {
  final raw = error.toString();
  final text = raw.replaceFirst(RegExp(r'^Exception:\s*'), '');
  final s = diag.status;
  final where = _where(diag);

  // 1. 本地书：正文在本机，没有书源的概念。
  if (diag.stage == 'local') {
    return SourceLoadProblem(
      kind: SourceLoadKind.localMissing,
      title: '这本书的本地文件不见了',
      hint: '${text.isEmpty ? '本机找不到这本书的章节文件' : text}$where',
      advice: '重新导入，或换源重新下载',
      retryable: false,
      tryOtherSource: true,
    );
  }

  // 2. 书源本身没了（被删/停用）。
  if (raw.contains('书源已被删除')) {
    return SourceLoadProblem(
      kind: SourceLoadKind.noSource,
      title: '这个书源已经不在列表里了',
      hint: '书上记着源地址，但书源被停用或删掉了$where',
      advice: '换个源，或去书源管理里重新启用它',
      retryable: false,
      tryOtherSource: true,
    );
  }

  // 3. 有状态码：先按状态码判。
  if (s != null) {
    if (s == 404 || s == 410) {
      return SourceLoadProblem(
        kind: SourceLoadKind.notFound,
        title: '这本书在这个站上已经没了',
        hint: 'HTTP $s，书页被删或换地址了$where',
        advice: '换一个源',
        retryable: false,
        tryOtherSource: true,
      );
    }
    if (s == 401 || s == 403 || s == 412 || s == 429 || s == 451 || s == 503) {
      return SourceLoadProblem(
        kind: SourceLoadKind.blocked,
        title: '站点把请求挡回去了',
        hint:
            '能连通，但回的是 HTTP $s —— 这是${s == 429 ? '限流' : '风控'}页，'
            '不是完整书页，所以目录抓不到$where',
        advice: '这类站一般要登录 Cookie 或验证，换一个源最省事',
        retryable: false,
        tryOtherSource: true,
      );
    }
    if (s >= 500 && s < 600) {
      return SourceLoadProblem(
        kind: SourceLoadKind.serverError,
        title: '站点自己出错了',
        hint: '站点回 HTTP $s，服务端内部出错（不是这本书的问题）$where',
        advice: '等一会儿重试，或换源',
        retryable: true,
        tryOtherSource: true,
      );
    }
    if (s >= 300 && s < 400) {
      return SourceLoadProblem(
        kind: SourceLoadKind.unknown,
        title: '出了点没预料到的问题',
        hint: '站点回 HTTP $s，跳转没有跟随到底$where\n$text',
        advice: '重试一次；还不行就换源',
        retryable: true,
        tryOtherSource: true,
      );
    }
  }

  // 4. 页面拿到了，但目录一条没匹配上。
  final noStatusOr2xx = s == null || (s >= 200 && s < 300);
  if (noStatusOr2xx &&
      (text.contains('目录为空') ||
          (diag.stage == 'wenku' && text.contains('目录是空的')))) {
    final page = s == null ? '书页已拿到' : '书页返回 HTTP $s';
    return SourceLoadProblem(
      kind: SourceLoadKind.tocEmpty,
      title: '站点还在，但目录一条也没抓到',
      hint:
          '$page，目录规则匹配到 ${diag.parsedItems} 条 '
          '—— 这是目录规则失效（站点改了结构，或目录要走 JS 渲染），'
          '不是网络问题$where',
      advice: '换一个源最稳；也可以去书源体检里换一套目录规则',
      retryable: false,
      tryOtherSource: true,
    );
  }

  // 5. 超时：必须排在 unreachable 之前。
  if (error is TimeoutException ||
      text.contains('Timeout') ||
      text.contains('timed out')) {
    return SourceLoadProblem(
      kind: SourceLoadKind.timedOut,
      title: '这个站太久没回话',
      hint:
          '${_hostOrUrl(diag)} 等了好久没回应'
          '${text.isEmpty ? '' : '（$text）'}$where',
      advice: '网络不稳或站点很慢，过一会儿点重试；连续超时就换源',
      retryable: true,
      tryOtherSource: true,
    );
  }

  // 6. 连接层失败。
  if (error is SocketException ||
      error is HandshakeException ||
      error is TlsException ||
      error is http.ClientException ||
      text.contains('Connection refused') ||
      text.contains('Connection closed') ||
      text.contains('Failed host lookup') ||
      text.contains('CERTIFICATE')) {
    return SourceLoadProblem(
      kind: SourceLoadKind.unreachable,
      title: '连不上这个站',
      hint:
          '${_hostOrUrl(diag)} 连不上'
          '${text.isEmpty ? '' : '（$text）'}$where',
      advice: '站点可能已经关了；换一个源，或者过一会儿再试',
      retryable: true,
      tryOtherSource: true,
    );
  }

  // 7. 兜底。
  return SourceLoadProblem(
    kind: SourceLoadKind.unknown,
    title: '出了点没预料到的问题',
    hint: '${text.isEmpty ? '没有拿到具体的错误信息' : text}$where',
    advice: '重试一次；还不行就换源',
    retryable: true,
    tryOtherSource: true,
  );
}

/// 「地址：…」这一行实证，没有 URL 时返回空串。
String _where(SourceLoadDiag diag) {
  final u = diag.url.trim();
  return u.isEmpty ? '' : '\n地址：$u';
}

/// 优先给域名（用户看得懂），没有域名再退回整条 URL。
String _hostOrUrl(SourceLoadDiag diag) {
  final u = diag.url.trim();
  if (u.isEmpty) return diag.viaAdapter ? '内置站点通道' : '站点';
  final uri = Uri.tryParse(u);
  final host = uri?.host ?? '';
  return host.isNotEmpty ? host : u;
}

/// 「站内的栏目/检索类地址」——这些页面**有书名、有链接、状态码 200**，所以
/// 解析器不会抛异常，但上面根本没有目录，存进书架后再点进去必然「加载失败」。
///
/// 实测抓错过的例子：`/author/2818/`（作者页）、`/sort/4/1/`（分类页）。
/// 每条都要求是**完整路径段**（后面紧跟 `/`、`.`、`?` 或结尾），否则
/// `/topic/1`（可能是专题页）会被 `/top` 误伤、`/classic/` 会被 `/class` 误伤。
///
/// 【`[-_]?\d+` 这一段是后补的】实网体检逮到一个漏网：`znxdxs.com` 的搜索把
/// `/class_1/` 当成了书——那条地址后面跟的是下划线加序号，不是 `/`，于是旧的
/// 「必须紧跟 `/`」判据放行了它，64 个书目链接全被当成章节写进目录（体检表里
/// 显示「ok，64 章」，全是假的）。分类页写法的变体还有 `/class_1_2/`、
/// `/sort-3/`、`/tag_2/`，统一用「可选分隔符 + 数字」吃掉。
/// 仍然不误伤 `/classic/`：`class` 后面是 `i`，可选段吃不到，紧跟判据也过不去。
final RegExp _columnPath = RegExp(
  r'/(author|sort|category|class|tag|top|paihang|shuku|search)(?:[-_]?\d+)*(?:[/.:]|$)',
);

/// 「检索参数」——带这些 query 的地址是搜索结果页，不是某一本书。
final RegExp _searchQuery = RegExp(r'(?:^|&)(s|keyword|searchid)=');

/// 明确像书页的路径段。只是「更像是」，不是必要条件（见下面的数字判据）。
const List<String> _bookPathHints = [
  '/book/',
  '/info/',
  '/novel/',
  '/txt/',
  '/read/',
  '/books/',
];

/// 站内书页地址里几乎总带一个连续 ≥3 位的数字 ID（`/12/12345/`、`/12345.html`）。
final RegExp _idDigits = RegExp(r'\d{3,}');

/// 这个 URL 看起来是不是「一本书的书页」。
///
/// 背景：搜索把 `/author/2818/`、`/sort/4/1/`、别站首页当成书收了，书架里点进去
/// 时 `loadToc` 在栏目页上抓不到目录，用户看到的就是「加载失败」——详情页 62/62
/// 都能打开，坏的从来不是详情规则，而是**存进书架的那条地址**根本不是书页。
///
/// 保守：宁可放行不确定的，也不要误杀合法书页 —— 判错的代价是用户搜不到这本
/// 书（结果被排到后面），而对书页的误杀会让能用的源看起来像坏了。
///
/// [sourceHost] 是书源的主域名。**不用它判否**：站点跳转到别的域名（镜像、
/// CDN、`m.` 移动站）是常态，host 不同不代表不是书页；这里留作以后按站点做
/// 例外的入口，当前只影响调用方传参，不参与判定。
bool looksLikeBookPage(String url, {String? sourceHost}) {
  final raw = url.trim();
  // 1. 空串 / 根本解析不出 URI：没有路径可言，不可能是书页。
  if (raw.isEmpty) return false;
  final uri = Uri.tryParse(raw);
  if (uri == null) return false;

  final path = uri.path.toLowerCase();
  final query = uri.query.toLowerCase();

  // 2. 首页形态：没有路径的裸域名（`https://m.gdpsw.com/` —— 实测抓错过），
  //    以及站点的默认入口页。它们一定不是某一本书。
  const homePaths = {'', '/', '/m', '/m/', '/index.html', '/index.htm'};
  if (homePaths.contains(path)) return false;

  // 3. 明确坏形态：栏目页 / 作者页 / 分类页 / 标签页 / 排行榜 / 书库索引 / 搜索页。
  //    这些页面在浏览器里看着「像书」，状态码也 200，但目录规则一条都抓不到。
  if (_columnPath.hasMatch(path)) return false;
  // 检索参数：`?s=天`、`?keyword=天`、`?searchid=...` 是搜索结果页。
  if (query.isNotEmpty && _searchQuery.hasMatch(query)) return false;

  // 4. 明确好形态：带书页路径段，或路径里有 ≥3 位数字 ID。
  //    先判坏再判好，是因为 `/sort/4/1/` 这类地址**同时**含数字 ID
  //    （`4`、`1` 不够 3 位，但 `/sort/1234/` 就够）——坏判据必须优先。
  for (final hint in _bookPathHints) {
    if (path.contains(hint)) return true;
  }
  if (_idDigits.hasMatch(path)) return true;

  // 5. 其余一律放行：判据认不出 ≠ 不是书页（自定义路由 `/read.php?aid=1` 的站
  //    不少）。把不确定的当书页，最多是排序差一点；当坏页面就会把能用的源
  //    整批排到后面。
  return true;
}

/// 书名尾部的「状态词」——同一个站在搜索结果里会给书名加这些后缀，读者眼里的
/// 书名并没有变。`斗破苍穹 最新章节` 与 `斗破苍穹` 是同一本书。
final RegExp _titleTailNoise = RegExp(
  r'最新章节|全文阅读|无弹窗|免费阅读|完本|完结|全本|精校|txt下载|epub下载',
  caseSensitive: false,
);

/// 括号里的补充说明（`（完本）`、`(精校版)`、`[全本]`、`【连载中】`）。
final RegExp _titleBrackets = RegExp(r'[（(\[【][^）)\]】]*[）)\]】]');

/// 所有空白：半角空格 / 制表符 / 全角空格 U+3000 / NBSP。
final RegExp _titleSpaces = RegExp(r'[\s\u3000\u00A0]+');

/// 书名的**比较用**归一形式：用于跨源「这是不是同一本书」。
///
/// 为什么不直接 `==`：同一个站、不同站给同一本书起的名字五花八门 ——
/// 书名号（`《斗破苍穹》`）、括号状态（`斗破苍穹（完本）`）、尾巴
/// （`斗破苍穹 最新章节`）、全角空格、大小写（英文名 / `Ⅳ` 之类）。
/// 这些差异全是**包装**，不是书名本身。归一之后比较，命中率才是用户眼里的
/// 「同一本书」。
///
/// 只用于比较，绝不用于展示 —— 返回值和书名长得不一样是故意的。
/// 归一后可能是空串（输入全是状态词，或在 `similar` 之外）：调用方必须把
/// 空串当「不可比较」处理，否则两本乱七八糟的书会互相相等。
String normalizeBookTitle(String name) {
  var s = name.trim();
  if (s.isEmpty) return '';

  // 书名号是**包裹**符号：只剥两端的 `《》「」『』`，不能像括号那样连内容一起
  // 删 —— `《斗破苍穹》` 里面的字才是书名。
  while (s.isNotEmpty && '《「『'.contains(s[0])) {
    s = s.substring(1);
  }
  while (s.isNotEmpty && '》」』'.contains(s[s.length - 1])) {
    s = s.substring(0, s.length - 1);
  }

  // 括号及里面的说明整个去掉（`（完本）`、`(精校版)`）。
  s = s.replaceAll(_titleBrackets, '');
  // 尾巴上的状态词去掉（可能出现在中间，但那是别人的书名，宁可一起删）。
  s = s.replaceAll(_titleTailNoise, '');
  // 空白全去掉：`斗破 苍穹` 与 `斗破苍穹` 是同一个「视觉上的书名」。
  s = s.replaceAll(_titleSpaces, '');
  return s.toLowerCase();
}
