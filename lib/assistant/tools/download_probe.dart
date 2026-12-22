/// AI 助手 · 「下载入口」探测（纯函数 + 一个工具）
///
/// 【用户的原话】
/// 「有些网站有下载按钮，AI 不会点，改进一下」。
///
/// 【为什么要单独一层】
/// 扒正文有两条路：`fetch_novel`（走书源规则取 `#content` 之类）和 `scrape_book`
/// （读目录页 + 逐章抓）。这两条路都**只看正文容器**：碰到「正文其实在一个
/// 『下载』按钮后面」的站（`<a href="/down/12345.html">下载</a>`、
/// `<a href="xxx.txt">TXT下载</a>`、`onclick="download(123)"`），
/// 规则取不到字，拿到的就是空章；而 `web_fetch` 那边也不好使 ——
/// `digestHtml` 会把 `javascript:` 链接整条丢掉、把 `onclick` 属性连同
/// `<script>` 一起剃掉（见 `page_reader.dart` 的 `digestHtml`），
/// 于是「页面上明明有个下载按钮」这件事，模型根本看不见。
///
/// 所以这里做两件事：
///  1. [findDownloadTargets]：**纯函数**，从原始 HTML 里把下载入口捞出来，
///     分类成 `txt / epub / page / js`。原始 HTML 只有网络层拿得到，纯函数
///     便于单测，也便于 `web_fetch` 顺手复用；
///  2. `probe_downloads` 工具：让模型在「没取到正文」时能主动问一句
///     「这个页面有没有下载入口」。
///
/// 【如实说明的限制】
/// `js` 型的入口（`javascript:download(...)` / `onclick` 触发的脚本）**不可能**
/// 在这里变成直链 —— 地址是页面脚本运行时算出来的，不跑 JS 就拿不到。
/// 这种情况只能如实告诉模型「拿不到直链」，让它改走 `scrape_book` 逐章扒。
library;

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

import '../../data/net.dart';
import '../search/page_reader.dart' show resolveUrl;
import 'download_probe_native.dart';
import 'tool.dart';

/// 一个「下载入口」。
class DownloadTarget {
  const DownloadTarget({
    required this.url,
    required this.label,
    required this.kind,
    this.note = '',
  });

  /// 绝对地址。`js` 型拿不到直链，这里是空串。
  final String url;

  /// 按钮上写的字（「下载」「TXT下载」「全本下载」…）。
  final String label;

  /// `txt` / `epub` / `page` / `js`
  ///  · `txt`：TXT 直链，抓下来就是全文；
  ///  · `epub`：EPUB 直链，能下不能读（二进制）；
  ///  · `page`：中间页 / 表单，还得再走一步才给文件；
  ///  · `js`：脚本触发，拿不到直链。
  final String kind;

  /// 给模型看的一句提示（这一型该怎么用）。
  final String note;

  bool get usable => kind != 'js' && url.isNotEmpty;

  Map<String, dynamic> toJson() => {
    'url': url,
    'label': label,
    'kind': kind,
    'note': note,
  };

  @override
  String toString() => '[$kind] $label — ${url.isEmpty ? note : url}';
}

/// 认得出的文件后缀。命中即视为「直链文件」，不要求按钮文字带「下载」。
const Set<String> _kFileExt = {'txt', 'epub', 'zip', 'rar', '7z', 'umd', 'pdf'};

/// 压缩包 / 电子书：能下，但 `web_fetch` 读不出正文。
const Set<String> _kBinaryExt = {'epub', 'zip', 'rar', '7z', 'umd', 'pdf'};

/// 安装包：一律不当成书籍下载（「下载APP」的最大来源）。
const Set<String> _kSkipExt = {
  'apk',
  'xapk',
  'exe',
  'msi',
  'ipa',
  'dmg',
  'crx',
  'deb',
};

/// 按钮文字里的下载语义。
///
/// 只认「下载 / 打包」这两个核心词：「全本」「全集」「离线」这类字眼在
/// 「全本阅读」「离线缓存」上到处都是，单靠它们会把读者入口误判成下载。
final RegExp _reDownloadWord = RegExp(r'下载|下載|打包下載|打包下载', caseSensitive: false);

/// 脚本 / 表单里的下载语义（只认 download，不认中文 —— 中文在 JSON 里常是站名）。
final RegExp _reDownloadJs = RegExp(r'download|dl\(', caseSensitive: false);

/// 链接文字只剩一个**格式名**。
///
/// 老站的下载栏常写成 `下载：( <a>TXT</a>, CHM, UMD )` —— 那个 `<a>` 的
/// 文字只剩「TXT」，既不含「下载」二字，地址也不带 `.txt` 后缀（是
/// `/modules/article/txtarticle.php?id=8` 这种接口）。只认「下载」字样或
/// `.txt` 后缀的判据会把它整个漏掉，用户就卡在「页面有按钮但它不按」。
/// 格式名当链接文字，几乎只会出现在下载栏里，所以单独认这一条是安全的。
final RegExp _reFormatLabel = RegExp(
  r'^\.?(txt|text|epub|umd|jar|chm|html?|pdf|zip|rar|7z)$',
  caseSensitive: false,
);

/// 地址本身就是「取 TXT 全文」的接口（`.../txtarticle.php?id=8` 这类）。
/// 命中即当 TXT 直链；万一它返回网页，下载环节的 HTML 校验会兜住并报清楚。
final RegExp _reTxtEndpoint = RegExp(
  r'txtarticle|txtdownload|downloadtxt|gettxt|/txt/',
  caseSensitive: false,
);

/// 广告 / 客户端类文字：这些「下载」不是书。
final RegExp _reAdWord = RegExp(
  r'app|客户端|客戶端|软件|軟體|安卓|android|ios|苹果|蘋果|手机版|手機版|'
  r'二维码|二維碼|扫码|掃碼|公众号|公眾號|微信|微博|浏览器|瀏覽器|'
  r'壁纸|壁紙|字体|字體|输入法|輸入法|插件|最新版|安装包|安裝包|装机|'
  r'播放器|听书|聽書|有声|有聲',
  caseSensitive: false,
);

/// 明显的「应用下载」路径（`/app/`、`/download/app.html` 这类）。
final RegExp _reAdPath = RegExp(
  r'(^|/)(app|apps|client|soft|software)(/|\.|$)',
  caseSensitive: false,
);

/// 后缀合法性 / `_squash` 空白折叠：提到顶层，避免每个链接都重新编译 RegExp。
final RegExp _reExtRe = RegExp(r'^[a-z0-9]{1,5}$');
final RegExp _reSquashRe = RegExp(r'\s+');

/// 一次页面扫描结果：`targets` 供 [findDownloadTargets] 使用，`title` 供
/// `probe_downloads` / `txt_fetch_tool` 复用，避免为了取标题再整页 parse 一次。
class DownloadProbePage {
  const DownloadProbePage({required this.targets, this.title = ''});

  final List<DownloadTarget> targets;
  final String title;
}

/// 从 HTML 里找出所有「下载入口」。
///
/// [baseUrl] 用来把相对地址补成绝对地址（传 `Net.get` 的 `finalUrl`）。
/// 结果按「能直接用 → 要走一步 → 拿不到」排序，去重后的顺序稳定。
List<DownloadTarget> findDownloadTargets(
  String html, {
  required String baseUrl,
}) => probeDownloadPage(html, baseUrl: baseUrl).targets;

/// 与 [findDownloadTargets] 同一次扫描，同时返回整页标题（已 squash）。
///
/// 原生可用时只建一次 Rust DOM 并直接拿到候选/表单/标题；降级时建一次
/// `package:html` DOM，所有判断共用，不再重复 parse。
DownloadProbePage probeDownloadPage(
  String html, {
  required String baseUrl,
}) {
  if (html.trim().isEmpty) {
    return const DownloadProbePage(targets: []);
  }

  final out = <DownloadTarget>[];
  final seen = <String>{};
  void add(DownloadTarget t) {
    final key = '${t.kind}|${t.url}|${t.label}';
    if (seen.add(key)) out.add(t);
  }

  List<DownloadTarget> finish() {
    // 排序：直链文件优先，其次中间页，最后脚本型；同档保持原始顺序。
    int rank(DownloadTarget t) => switch (t.kind) {
      'txt' => 0,
      'epub' => 1,
      'page' => 2,
      _ => 3,
    };
    final indexed = [for (var i = 0; i < out.length; i++) (i, out[i])];
    indexed.sort((a, b) {
      final d = rank(a.$2) - rank(b.$2);
      return d != 0 ? d : a.$1 - b.$1;
    });
    return [for (final e in indexed) e.$2];
  }

  final native = DownloadProbeNative.scan(html);
  if (native != null) {
    // ---- 1. <a> / <area> / <button> / <input> 上的「下载」 ----
    for (final e in native.elements) {
      final t = _fromElementData(
        e.tag,
        e.href,
        e.onclick,
        e.hasDownload,
        e.label,
        baseUrl,
      );
      if (t != null) add(t);
    }
    // ---- 2. 下载表单（POST 才给文件的那种） ----
    for (final f in native.forms) {
      final t = _fromFormData(f.action, f.method, f.said, baseUrl);
      if (t != null) add(t);
    }
    return DownloadProbePage(targets: finish(), title: native.title);
  }

  final root = html_parser.parse(html);
  final title = _squash(root.querySelector('title')?.text ?? '');
  for (final el in root.querySelectorAll('a, area, button, input')) {
    final t = _fromElement(el, baseUrl);
    if (t != null) add(t);
  }
  for (final f in root.querySelectorAll('form')) {
    final t = _fromForm(f, baseUrl);
    if (t != null) add(t);
  }
  return DownloadProbePage(targets: finish(), title: title);
}

/// 元素 → 下载入口（DOM 回落路径）。
DownloadTarget? _fromElement(dom.Element el, String baseUrl) {
  final tag = el.localName?.toLowerCase() ?? '';
  final href = (el.attributes['href'] ?? '').trim();
  final onclick = (el.attributes['onclick'] ?? '').trim();
  final hasDownloadAttr = el.attributes.containsKey('download');
  final label = _labelOf(el);
  return _fromElementData(
    tag,
    href,
    onclick,
    hasDownloadAttr,
    label,
    baseUrl,
  );
}

/// 元素 → 下载入口（原生预扫描与 DOM 回落共用）。
DownloadTarget? _fromElementData(
  String tag,
  String href,
  String onclick,
  bool hasDownloadAttr,
  String label,
  String baseUrl,
) {
  final path = _pathOf(href);
  final ext = _extOf(path);

  // 安装包：不管写什么都不是书。
  if (_kSkipExt.contains(ext)) return null;

  final jsHref = href.toLowerCase().startsWith('javascript:');
  final jsClick = onclick.isNotEmpty && _reDownloadJs.hasMatch(onclick);
  // 地址本身是「取 TXT 全文」的接口：直接按 TXT 直链处理。
  final isTxtEndpoint = _reTxtEndpoint.hasMatch(path) && href.isNotEmpty;
  final directFile = _kFileExt.contains(ext) || isTxtEndpoint;

  if (!directFile) {
    // 不是直链文件时，必须「看起来就是下载」，否则一律不算。
    // 三种理由之一即可：文字含「下载」/ 有 download 属性 / 文字只剩格式名
    // （`<a>TXT</a>` 这种下载栏）、或 onclick 里带 download。
    final saysDownload =
        _reDownloadWord.hasMatch(label) ||
        _reFormatLabel.hasMatch(label.trim());
    if (!saysDownload && !hasDownloadAttr && !jsClick) return null;
    // 广告 / 客户端：`下载APP`、`下载客户端`、`扫码下载`…
    if (_reAdWord.hasMatch(label)) return null;
    if (path.isNotEmpty && _reAdPath.hasMatch(path)) return null;
  }

  // 拿到不地址的空壳（`#` / `javascript:void(0)` 又没 onclick）没意义。
  if (!directFile && !jsClick && (href.isEmpty || href == '#')) return null;
  if (jsHref && !_reDownloadWord.hasMatch(label) && !jsClick) return null;

  final kind = _kindOf(
    directFile: directFile,
    ext: isTxtEndpoint ? 'txt' : ext,
    jsHref: jsHref,
    jsClick: jsClick,
    href: href,
  );
  final url = kind == 'js' ? '' : resolveUrl(baseUrl, href);

  return DownloadTarget(
    url: url,
    label: label.isEmpty ? _fallbackLabel(tag) : label,
    kind: kind,
    note: _noteOf(kind, ext),
  );
}

String _kindOf({
  required bool directFile,
  required String ext,
  required bool jsHref,
  required bool jsClick,
  required String href,
}) {
  if (jsHref) return 'js';
  if (jsClick && (href.isEmpty || href == '#')) return 'js';
  if (directFile)
    return ext == 'txt' ? 'txt' : (ext == 'epub' ? 'epub' : 'page');
  return 'page';
}

String _noteOf(String kind, String ext) {
  if (kind == 'txt') return 'TXT 直链：抓这个地址就是全文';
  if (kind == 'epub') return 'EPUB 直链：能下不能读（二进制），给用户下载用';
  if (kind == 'js') return '需要页面脚本生成地址，拿不到直链';
  if (_kBinaryExt.contains(ext)) {
    return '压缩包 / 电子书直链：web_fetch 读不出内容，把地址给用户下载';
  }
  return '中间页：先打开它，里面通常还有真正的下载直链';
}

/// 下载表单：`action` 或提交按钮文字带下载语义（DOM 回落路径）。
DownloadTarget? _fromForm(dom.Element form, String baseUrl) {
  final action = (form.attributes['action'] ?? '').trim();
  if (action.isEmpty) return null;
  final method = form.attributes['method'] ?? 'get';
  final said = StringBuffer();
  for (final el in form.querySelectorAll('input, button, a')) {
    final v = (el.attributes['value'] ?? '') + (el.attributes['onclick'] ?? '');
    said.write(v);
    if (el.text.isNotEmpty) said.write(el.text);
  }
  return _fromFormData(action, method, said.toString(), baseUrl);
}

/// 表单 → 下载入口（原生预扫描与 DOM 回落共用）；[method] 为未大写化的原始值。
DownloadTarget? _fromFormData(
  String action,
  String methodRaw,
  String said,
  String baseUrl,
) {
  if (action.isEmpty) return null;
  final method = methodRaw.toUpperCase();
  final hit =
      _reDownloadWord.hasMatch(action) ||
      _reDownloadJs.hasMatch(action) ||
      _reDownloadWord.hasMatch(said) ||
      _reDownloadJs.hasMatch(said);
  if (!hit) return null;

  final label = _squash(said);
  return DownloadTarget(
    url: resolveUrl(baseUrl, action),
    label: label.isEmpty
        ? '下载表单'
        : (label.length > 24 ? label.substring(0, 24) : label),
    kind: 'page',
    note: '$method 表单：web_fetch 只会 GET，提交不了，得把地址给用户手动下载',
  );
}

String _labelOf(dom.Element el) {
  final tag = el.localName?.toLowerCase() ?? '';
  final parts = <String>[];
  if (tag == 'input' || tag == 'area') {
    parts.add(el.attributes['value'] ?? '');
    parts.add(el.attributes['alt'] ?? '');
  } else {
    parts.add(el.text);
  }
  // 纯图标按钮：字在 img 的 alt 里。
  parts.add(el.querySelector('img')?.attributes['alt'] ?? '');
  parts.add(el.attributes['title'] ?? '');
  parts.add(el.attributes['aria-label'] ?? '');
  return _squash(parts.join(' '));
}

String _fallbackLabel(String tag) => switch (tag) {
  'button' => '下载按钮',
  'input' => '下载按钮',
  'form' => '下载表单',
  _ => '下载',
};

/// `https://a.com/down/1.html?x=1#top` → `/down/1.html`
String _pathOf(String href) {
  final h = href.trim();
  if (h.isEmpty || h.startsWith('javascript:')) return '';
  try {
    final u = Uri.parse(h);
    return u.path;
  } catch (_) {
    final q = h.indexOf('?');
    final f = h.indexOf('#');
    var cut = h.length;
    if (q >= 0 && q < cut) cut = q;
    if (f >= 0 && f < cut) cut = f;
    return h.substring(0, cut);
  }
}

String _extOf(String path) {
  final i = path.lastIndexOf('.');
  if (i < 0 || i == path.length - 1) return '';
  final ext = path.substring(i + 1).toLowerCase();
  return _reExtRe.hasMatch(ext) ? ext : '';
}

String _squash(String s) => s.replaceAll(_reSquashRe, ' ').trim();

/// 页面标题（给工具的话术用）。拿不到返回空串。
String probePageTitle(String html) {
  if (html.trim().isEmpty) return '';
  final native = DownloadProbeNative.scan(html);
  if (native != null) return native.title;
  try {
    return _squash(html_parser.parse(html).querySelector('title')?.text ?? '');
  } catch (_) {
    return '';
  }
}

// ---------------------------------------------------------------------------
// 工具
// ---------------------------------------------------------------------------

/// `probe_downloads` 挂在 [fetch] 这一组里（和 `web_fetch` 一起常驻，
/// 不受「联网搜索」开关管）—— 见 `ToolSet`/`AssistantAgent._baseTools`
/// 里 `...WebTools.fetch(fetchLog: _fetchLog)` 那一行。
class DownloadProbeTools {
  static List<Tool> all() => [_ProbeDownloadsTool()];
}

class _ProbeDownloadsTool extends Tool {
  @override
  String get name => 'probe_downloads';

  @override
  String get description =>
      '看看某个页面有没有「下载」入口（TXT下载 / EPUB / 全本下载 / 下载本章这一类的按钮）。\n'
      '**什么时候调**：`fetch_novel` 或 `web_fetch` 返回「没取到正文 / 正文为空 / 只有几百字」，'
      '而这个页面看起来像正文页或目录页时 —— 先探一下有没有下载入口，再决定要不要换源。\n'
      '返回每个入口的 `kind`：\n'
      '  · `txt` —— TXT 直链，用 `web_fetch` 抓这个 url 就是全文；\n'
      '  · `epub` —— 电子书直链，能下不能读，把地址给用户；\n'
      '  · `page` —— 中间页 / 表单，先 `web_fetch` 打开它，里面通常还有真直链；\n'
      '  · `js` —— 靠页面脚本生成地址，**拿不到直链**，别硬试，改走 `scrape_book` 逐章扒。\n'
      '没找到入口也照实说「这页没有下载入口」，别编。';

  @override
  Map<String, dynamic> get parametersSchema => objectSchema(
    {
      'url': {'type': 'string', 'description': '要探测的页面地址（http/https）'},
      'html': {'type': 'string', 'description': '可选：已经抓到手的 HTML 源码。传了就不再联网抓一次'},
      'max': {'type': 'integer', 'description': '最多返回几个入口，1~20，默认 8'},
    },
    required: ['url'],
  );

  @override
  bool get destructive => false;

  @override
  Future<OpResult> run(ToolArgs args) async {
    var url = (args.str('url') ?? '').trim();
    if (url.isEmpty) return OpResult.fail('要探测哪个地址？');
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      url = 'https://$url';
    }
    final max = (args.integer('max') ?? 8).clamp(1, 20);
    var html = args.str('html');

    if (html == null || html.isEmpty) {
      FetchResult res;
      try {
        res = await Net.get(
          url,
          timeout: const Duration(seconds: 25),
          headers: const {
            'Accept': 'text/html,application/xhtml+xml,application/xml,*/*',
          },
        );
      } catch (e) {
        return OpResult.fail('探测失败：$e（地址：$url）');
      }
      if (res.status >= 400) {
        return OpResult.fail('HTTP ${res.status}（$url）。这个地址可能已失效或被拦。');
      }
      html = res.body;
      if (res.finalUrl.isNotEmpty) url = res.finalUrl;
    }

    // 本身就是一个文件：没有「入口」可探，直接告诉模型抓它就对了。
    final head = html.trimLeft();
    if (!head.startsWith('<')) {
      final ext = _extOf(_pathOf(url));
      final isTxt = ext == 'txt' || ext.isEmpty;
      return OpResult.ok(
        isTxt
            ? '这个地址本身就是一个文本文件（${html.length} 字），不需要再找下载入口 —— '
                  '直接 `web_fetch` 它就有全文。'
            : '这个地址本身就是一个文件（.${ext.isEmpty ? '?' : ext}，${html.length} 字节），'
                  '里面没有网页结构。要读正文就用 `web_fetch` 抓 txt；'
                  'epub/zip 这类只能把地址给用户下载。',
        data: {'url': url, 'count': 0, 'file': true, 'ext': ext},
      );
    }

    final page = probeDownloadPage(html, baseUrl: url);
    final targets = page.targets;
    final title = page.title;
    if (targets.isEmpty) {
      return OpResult.ok(
        '「${title.isEmpty ? url : title}」这一页**没有**下载入口'
        '（只有正文和导航，或者那些「下载」都是下载 APP / 客户端）。\n'
        '不用再找按钮了：正文就按原方式取，取不到就换源。',
        data: {'url': url, 'title': title, 'count': 0, 'targets': const []},
      );
    }

    final shown = targets.take(max).toList();
    final buf = StringBuffer()
      ..writeln('「${title.isEmpty ? url : title}」发现 ${targets.length} 个下载入口：');
    var i = 1;
    for (final t in shown) {
      final where = t.url.isEmpty ? t.note : '${t.url}（${t.note}）';
      buf.writeln('$i. [${t.kind}] ${t.label} — $where');
      i++;
    }
    if (targets.length > shown.length) {
      buf.writeln('…还有 ${targets.length - shown.length} 个没列出');
    }
    final hasUsable = shown.any((t) => t.usable);
    buf.writeln(
      hasUsable
          ? '\n下一步：`txt` / `epub` 型直接 `web_fetch` 那个地址；`page` 型先打开它继续找直链。'
          : '\n下一步：这些入口都拿不到直链（脚本型），别硬试 —— '
                '改用 `scrape_book` 从目录页逐章扒，或者换一个源。',
    );

    return OpResult.ok(
      buf.toString().trim(),
      data: {
        'url': url,
        'title': title,
        'count': targets.length,
        'targets': [for (final t in shown) t.toJson()],
      },
    );
  }
}
