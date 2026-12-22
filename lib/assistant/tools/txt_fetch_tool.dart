/// AI 助手 · 「自动识别网页下载按钮 → 下载 TXT → 直接入库」
///
/// 【用户的原话】
/// 「添加自动识别网页按钮，比如网页有个 TXT下载 的按钮他不会按，下载和导入到本软件」。
///
/// 也就是说：用户给一个书籍**详情页**地址，AI 要自己发现页面上那个「TXT下载 /
/// 全本下载 / 下载」按钮，点它（拿到它指向的真实下载地址），把 TXT 下下来，
/// 直接解析成章节并导入书架 —— 一步到位，而不是让用户手动去浏览器点、再手动
/// 传文件进来。
///
/// 和 `probe_downloads` 的分工：
///   · `probe_downloads` —— 只**报告**页面上有哪些下载入口，不下载；
///   · `fetch_txt_book` —— 真的下、真的解析、真的入库（只认 TXT/EPUB）。
///
/// 【复用而非重写】
/// 「从 HTML 里认出下载入口」这件事直接复用 `download_probe.dart` 的纯函数
/// [findDownloadTargets]（同一套正则、同一套误报防护），这里只在其上补「下载 +
/// 校验 + 解析 + 入库」这条链路。
///
/// 【如实说明的限制】
/// `js` 型入口（`onclick="download(8)"` / `javascript:` 触发的脚本）地址是页面
/// 运行时算出来的，不跑 JS 就拿不到直链 —— 这种情况只能如实告诉模型/用户
/// 「按钮是脚本生成的，得你在浏览器里点一下把文件传进来」。
library;

import 'dart:convert';
import 'dart:typed_data';

import '../../data/importer.dart';
import '../../data/net.dart';
import '../../main.dart' show app;
import 'download_probe.dart';
import 'tool.dart';

/// 一组「网页下载 TXT 并入库」的工具。
class TxtFetchTools {
  static List<Tool> all() => [_FetchTxtBookTool()];

  /// 界面直调：给一个详情页/直链，走完整条「探测→下载→校验→解析→入库」。
  static Future<OpResult> fetchFromPage(
    String url, {
    String? title,
    String? sourceName,
  }) => _FetchTxtBookTool.runWith(
    ToolArgs({
      'url': url,
      if (title != null && title.isNotEmpty) 'book_title': title,
      if (sourceName != null && sourceName.isNotEmpty)
        'source_name': sourceName,
    }),
  );
}

/// 下载校验阈值：小于这么多字节基本是错误页 / 半截文件，不是一本书。
const int _kMinBytes = 2000;

/// 最少章节数：少于这个数说明根本没切成章（大概率不是分章 TXT）。
const int _kMinChapters = 3;

class _FetchTxtBookTool extends Tool {
  @override
  String get name => 'fetch_txt_book';

  @override
  String get description =>
      '给一个书籍详情页地址或 TXT 直链，**自动**在页面上找到「TXT下载 / 全本下载 / 下载」按钮，'
      '把 TXT 下下来、解析成章节、直接导入书架 —— 一步到位。\n'
      '**什么时候调**：用户甩来一个「书页 / 详情页 / 下载页」的网址，说「帮我下这本书 / 入库 / 加进书架」。\n'
      '返回：书名、章数、总字数、来源站。\n'
      '只处理 TXT / EPUB。若下载按钮是脚本生成的（onclick / javascript:），'
      '拿不到直链，会如实告诉你「需要你在浏览器里点一下，把下载到的文件用导入传进来」。';

  @override
  Map<String, dynamic> get parametersSchema => objectSchema(
    {
      'url': {
        'type': 'string',
        'description': '书籍详情页地址（http/https），或 TXT/EPUB 直链',
      },
      'book_title': {'type': 'string', 'description': '可选：已知书名，覆盖解析出来的书名'},
      'source_name': {'type': 'string', 'description': '可选：来源站名，默认「网页下载」'},
    },
    required: ['url'],
  );

  @override
  bool get destructive => false;

  @override
  Future<OpResult> run(ToolArgs args) => runWith(args);

  /// 不经过模型的直调入口（v1.30.1）。
  ///
  /// 设置页「网页下载 TXT」那个输入框用它 —— 用户在浏览器里看到一本书，
  /// 把地址粘进来就能下，不需要先开 AI 对话。走的是和 `fetch_txt_book`
  /// **同一条**探测 / 下载 / 校验 / 解析 / 入库链，所以行为一字不差。
  static Future<OpResult> runWith(ToolArgs args) async {
    var url = (args.str('url') ?? '').trim();
    if (url.isEmpty) return OpResult.fail('要下载哪本书？给我一个详情页或 TXT 直链。');
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      url = 'https://$url';
    }
    final bookTitle = args.str('book_title');
    final sourceName = args.str('source_name') ?? '网页下载';

    // ---- 1. 先 GET 一次 url，判断它是「直链」还是「详情页」 ----
    FetchProbe first;
    try {
      first = await _probeUrl(url);
    } catch (e) {
      return OpResult.fail(
        '打开这个地址失败：$e\n'
        '建议：① 确认地址能复制到浏览器打开；② 站点可能需要登录，先登录再来；'
        '③ 换一个镜像/备用站点。',
      );
    }

    String downloadUrl;
    String referer;
    String pageTitle = '';

    if (first.isDirectEpub) {
      // EPUB 直链：能下但本工具定位是 TXT 入库，明确告知。
      return OpResult.fail(
        '这个地址是 EPUB 直链，`fetch_txt_book` 目前只入库 TXT。\n'
        '建议：改用「导入」把 EPUB 传进来（应用内能把 EPUB 切成章节）。',
        data: {'url': url, 'kind': 'epub'},
      );
    } else if (first.isDirectTxt) {
      // 1 步就是直链，直接进下载。
      downloadUrl = first.finalUrl.isNotEmpty ? first.finalUrl : url;
      referer = url;
    } else {
      // ---- 2. 当详情页：从 HTML 里找下载入口 ----
      // 否则（有 HTML 特征）：详情页。
      final html = first.body;
      final probe = probeDownloadPage(
        html,
        baseUrl: first.finalUrl.isNotEmpty ? first.finalUrl : url,
      );
      pageTitle = probe.title;
      final targets = probe.targets;

      // 优先 txt，其次 epub；都没有就看 page（中间页/按钮，需用户点）和 js（脚本）。
      final txt = targets
          .where((t) => t.kind == 'txt' && t.url.isNotEmpty)
          .toList();
      final epub = targets
          .where((t) => t.kind == 'epub' && t.url.isNotEmpty)
          .toList();
      final page = targets
          .where(
            (t) =>
                t.kind == 'page' &&
                t.url.isNotEmpty &&
                t.url != (first.finalUrl.isNotEmpty ? first.finalUrl : url),
          )
          .toList();
      final jsOnly = targets.where((t) => t.kind == 'js').toList();

      if (txt.isEmpty && epub.isEmpty) {
        if (page.isNotEmpty || jsOnly.isNotEmpty) {
          // 有「下载」按钮，但它是中间页或脚本型 —— 本工具拿不到 TXT 直链。
          final labels = [
            ...page.map((t) => '「${t.label}」'),
            ...jsOnly.map((t) => '「${t.label}」'),
          ].join('、');
          final extra = page.isNotEmpty
              ? '（其中 ${page.first.url} 是中间页/脚本页，抓下来仍是网页而不是 TXT）'
              : '';
          return OpResult.fail(
            '这一页有下载按钮 $labels，但它不是 TXT 直链 —— '
            '地址要页面脚本生成，或点进去还是网页/需登录$extra。\n'
            '下一步：请在手机/电脑浏览器里打开这个页面，点那个「下载」按钮，'
            '把下载到本机的 .txt 文件用应用的「导入」传进来即可。',
            data: {
              'url': url,
              'title': pageTitle,
              'kind': page.isNotEmpty ? 'page' : 'js',
              'candidates': [
                for (final t in [...page, ...jsOnly])
                  t.url.isEmpty ? t.label : t.url,
              ],
            },
          );
        }
        return OpResult.fail(
          '这一页没找到 TXT/EPUB 下载入口（可能只有正文，或者「下载」都是下载 APP）。\n'
          '下一步：① 如果这是目录页，可用 `scrape_book` 逐章扒；'
          '② 如果页面确实有下载按钮但这里没认出，请你在浏览器里点一下，把文件用「导入」传进来。',
          data: {'url': url, 'title': pageTitle, 'kind': 'none'},
        );
      }

      if (txt.isNotEmpty) {
        downloadUrl = txt.first.url;
      } else {
        // 只找到 EPUB：本工具只入库 TXT，如实拒绝并给下一步。
        return OpResult.fail(
          '这一页只有 EPUB 下载入口（`${epub.first.label}`：${epub.first.url}），'
          '`fetch_txt_book` 只入库 TXT。\n'
          '下一步：把该 EPUB 地址下载下来，用「导入」传进来（应用内能切 EPUB 章节）。',
          data: {
            'url': url,
            'title': pageTitle,
            'kind': 'epub',
            'epubUrl': epub.first.url,
          },
        );
      }
      referer = first.finalUrl.isNotEmpty ? first.finalUrl : url;
    }

    // ---- 3. 下载直链 ----
    Uint8List? bytes;
    try {
      bytes = await _download(downloadUrl, referer: referer);
    } catch (e) {
      return OpResult.fail(
        '下载失败：$e（地址：$downloadUrl）\n'
        '建议：① 该站可能有防盗链，重试一次；② 换个镜像站；'
        '③ 或者你在浏览器里手动下载后用「导入」传进来。',
        data: {'url': downloadUrl},
      );
    }
    if (bytes == null) {
      return OpResult.fail(
        '下载地址返回了错误状态（地址：$downloadUrl）。\n'
        '建议：该直链可能已失效 / 需要登录 / 防盗链。换一个源，或手动下载后导入。',
        data: {'url': downloadUrl},
      );
    }

    // 校验字节数
    if (bytes.length < _kMinBytes) {
      return OpResult.fail(
        '下载到的文件只有 ${bytes.length} 字节，太小，像是错误页而不是一本 TXT。\n'
        '建议：该直链可能返回的是提示页 / 需要登录。换一个源，或手动下载后导入。',
        data: {'url': downloadUrl, 'bytes': bytes.length},
      );
    }

    // 校验是不是拿到了 HTML（登录页 / 错误页）
    if (_looksLikeHtml(bytes)) {
      return OpResult.fail(
        '下载地址返回的是**网页**而不是 TXT（开头是 HTML），可能需要登录或该站防盗链。\n'
        '建议：① 在浏览器里打开该地址看是否需要登录；② 登录后重试；'
        '③ 或手动下载后用「导入」传进来。',
        data: {'url': downloadUrl, 'bytes': bytes.length},
      );
    }

    // ---- 4. 解析成章节 ----
    ImportedBook parsed;
    try {
      parsed = await parseBytes(bytes, 'book.txt');
    } catch (e) {
      return OpResult.fail(
        '下载成功（${bytes.length} 字节），但解析失败：$e\n'
        '建议：这个 TXT 可能编码异常或结构特殊，先用「导入」手动试试。',
        data: {'url': downloadUrl, 'bytes': bytes.length},
      );
    }

    if (parsed.chapterNames.length < _kMinChapters) {
      return OpResult.fail(
        '下载成功（${bytes.length} 字节），但解析出来只有 ${parsed.chapterNames.length} 章，'
        '这个 TXT 可能不是分章文本（或目录规则不适用）。\n'
        '建议：如果它确实是整本连续文本，可先用「导入」再在应用里手动分章；或换一个分章的源。',
        data: {
          'url': downloadUrl,
          'bytes': bytes.length,
          'chapters': parsed.chapterNames.length,
        },
      );
    }

    // ---- 5. 入库 ----
    final title = (bookTitle != null && bookTitle.isNotEmpty)
        ? bookTitle
        : (parsed.title.isNotEmpty
              ? parsed.title
              : (pageTitle.isNotEmpty ? pageTitle : '网页下载的书'));
    final totalChars = parsed.chapterBodies.fold<int>(
      0,
      (s, b) => s + b.length,
    );

    try {
      final book = await app.importParsed(
        title: title,
        author: parsed.author,
        intro: parsed.intro,
        chapterNames: parsed.chapterNames,
        chapterBodies: parsed.chapterBodies,
        cover: parsed.cover,
        sourceUrl: 'web',
        sourceName: sourceName,
      );
      return _okMessage(
        book: book,
        title: title,
        chapters: parsed.chapterNames.length,
        chars: totalChars,
        downloadUrl: downloadUrl,
        sourceName: sourceName,
      );
    } catch (e) {
      return OpResult.fail(
        '解析成功（${parsed.chapterNames.length} 章），但入库失败：$e\n'
        '建议：重试一次；若仍失败，把 TXT 用「导入」手动传进来。',
        data: {'url': downloadUrl, 'chapters': parsed.chapterNames.length},
      );
    }
  }

  /// 成功返回。收尾口径见方法体里的注释（去书架校对 → 问封面）。
  static OpResult _okMessage({
    required dynamic book,
    required String title,
    required int chapters,
    required int chars,
    required String downloadUrl,
    required String sourceName,
  }) {
    // 【v1.30.3 收尾口径（用户原话）】「下载完了或者扒完了马上进书架让用户点进去
    // 对内容，不要管书架里面有没有重复的书，提示用户直接进应用内的书架校对，
    // 提示校对完后要不要选封面，用户说要再内置书源里面搜封面用」
    //
    // 所以这里不再罗列「页面上的其它下载入口」那种没用的备选 —— 用户要的是
    // 「去书架看」这一句。封面不在这里自动搜（那会白烧一轮接口），而是明说
    // 「等你说要，我再去内置书源里搜」。
    final buf = StringBuffer()
      ..writeln('已下载并入库：《$title》')
      ..writeln('章节：$chapters 章 · 约 $chars 字')
      ..writeln('来源：$sourceName')
      ..writeln()
      ..writeln('**下一步（重要）**：')
      ..writeln('1. 去「书架」点开这本书，翻几章看看正文对不对（首章、中间一章、末章）。')
      ..writeln(
        '2. 校对没问题后，**问我要不要配封面** —— 我会去内置书源里搜同名书，'
        '拿它的封面。别自己乱试接口。',
      )
      ..writeln(
        '3. 如果有章节读不出正文，告诉我章号，我用 `audit_book_chapters` '
        '定位 + `scrape_book` 的 `only` 只补那几章。',
      );

    return OpResult.ok(
      buf.toString().trim(),
      data: {
        'title': title,
        'chapters': chapters,
        'chars': chars,
        'sourceUrl': downloadUrl,
        'bookUrl': book.bookUrl,
        'inShelf': true,
      },
    );
  }
}

/// 「这个地址能不能直接下」的一次预判结果（给设置页的输入框用）。
///
/// 为什么要单独一个预判：用户粘完地址到点「下载」之间隔着一两秒，设置页
/// 需要在这段空白里告诉他「这页有 TXT 下载入口 / 这页只有正文 / 这页根本
/// 打不开」，而不是让他盯着转圈。
class TxtFetchProbe {
  const TxtFetchProbe({
    required this.url,
    required this.pageTitle,
    required this.targets,
    this.error = '',
  });

  final String url;
  final String pageTitle;
  final List<DownloadTarget> targets;
  final String error;

  bool get failed => error.isNotEmpty;

  /// 可直接下载的 TXT 直链（优先第一条）。
  String? get txtUrl {
    for (final t in targets) {
      if (t.kind == 'txt' && t.url.isNotEmpty) return t.url;
    }
    return null;
  }

  bool get hasTxt => txtUrl != null;

  /// 有「下载」字样但拿不到直链（中间页 / 脚本）。
  bool get blocked {
    if (hasTxt) return false;
    return targets.any((t) => t.kind == 'page' || t.kind == 'js');
  }
}

/// 只探测、不下载 —— 给设置页「网页下载 TXT」输入框做实时预判。
///
/// 复用 [findDownloadTargets]，所以「什么算下载入口」和 AI 那条链是同一套判据。
Future<TxtFetchProbe> probeTxtPage(String rawUrl) async {
  var url = rawUrl.trim();
  if (url.isEmpty) {
    return const TxtFetchProbe(
      url: '',
      pageTitle: '',
      targets: [],
      error: '地址是空的',
    );
  }
  if (!url.startsWith('http://') && !url.startsWith('https://')) {
    url = 'https://$url';
  }
  FetchProbe first;
  try {
    first = await _probeUrl(url);
  } catch (e) {
    return TxtFetchProbe(
      url: url,
      pageTitle: '',
      targets: const [],
      error: '$e',
    );
  }
  if (first.isDirectTxt) {
    return TxtFetchProbe(
      url: first.finalUrl.isNotEmpty ? first.finalUrl : url,
      pageTitle: '',
      targets: [
        DownloadTarget(
          url: first.finalUrl.isNotEmpty ? first.finalUrl : url,
          label: 'TXT 直链',
          kind: 'txt',
        ),
      ],
    );
  }
  if (first.isDirectEpub) {
    return TxtFetchProbe(
      url: first.finalUrl.isNotEmpty ? first.finalUrl : url,
      pageTitle: '',
      targets: const [],
      error: '这是 EPUB 直链，请用「导入本地文件」传进来（应用内能切 EPUB 章节）',
    );
  }
  final html = first.body;
  final base = first.finalUrl.isNotEmpty ? first.finalUrl : url;
  final probe = probeDownloadPage(html, baseUrl: base);
  return TxtFetchProbe(
    url: base,
    pageTitle: probe.title,
    targets: probe.targets,
  );
}

/// 一次 GET 的探测结果：是直链还是 HTML 详情页。
class FetchProbe {
  FetchProbe({
    required this.body,
    required this.bytes,
    required this.status,
    required this.finalUrl,
    required this.contentType,
  });

  final String body;
  final Uint8List bytes;
  final int status;
  final String finalUrl;
  final String contentType;

  bool get ok => status > 0 && status < 400;

  String get _ct => contentType.toLowerCase();

  bool get isDirectTxt {
    if (_ct.contains('text/plain')) return true;
    if (_ct.contains('application/octet-stream')) return true;
    if (_looksLikeHtml(bytes)) return false;
    final path = _pathLower(finalUrl.isNotEmpty ? finalUrl : '');
    if (path.endsWith('.txt')) return true;
    // 没有 HTML 特征：取 body 前部试解码，看是否像纯文本。
    return _looksLikePlainText(bytes);
  }

  bool get isDirectEpub {
    final path = _pathLower(finalUrl);
    return path.endsWith('.epub') || _ct.contains('application/epub');
  }
}

/// GET 一次 url，拿到 body / bytes / 状态 / 最终地址 / Content-Type。
Future<FetchProbe> _probeUrl(String url) async {
  final res = await Net.get(
    url,
    timeout: const Duration(seconds: 30),
    headers: const {'Accept': 'text/html,application/xhtml+xml,text/plain,*/*'},
  );
  // FetchResult 只暴露 text/status/finalUrl；binary 另取一次（详情页一般用不到）。
  final bytes = Uint8List.fromList(utf8.encode(res.body));
  return FetchProbe(
    body: res.body,
    bytes: bytes,
    status: res.status,
    finalUrl: res.finalUrl,
    contentType: _contentTypeOf(res.body),
  );
}

/// `FetchResult` 没有暴露 Content-Type，这里退而根据 body 开头判断：
/// HTML 详情页以 `<` 开头，纯文本否则。真正决定直链与否交给 [FetchProbe] 的
/// 组合判据（URL 后缀 + 内容特征）。
String _contentTypeOf(String body) {
  final head = body.trimLeft();
  if (head.startsWith('<') || head.toLowerCase().startsWith('<!doctype')) {
    return 'text/html';
  }
  return 'text/plain';
}

/// 下载直链，返回字节；拿不到返回 null（由调用方给可执行建议）。
Future<Uint8List?> _download(String url, {required String referer}) async {
  return Net.fetchBytes(
    url,
    referer: referer,
    timeout: const Duration(seconds: 60),
  );
}

/// 字节开头是不是 HTML（登录页 / 错误页）。
bool _looksLikeHtml(Uint8List bytes) {
  final n = bytes.length < 512 ? bytes.length : 512;
  if (n == 0) return false;
  final head = latin1
      .decode(bytes.sublist(0, n), allowInvalid: true)
      .toLowerCase();
  final t = head.trimLeft();
  return t.startsWith('<') ||
      t.startsWith('<!doctype') ||
      t.contains('<html') ||
      t.contains('<head') ||
      t.contains('<body');
}

/// 字节看起来像纯文本（不含 NUL，且能当 UTF-8 或 GBK 读）。
bool _looksLikePlainText(Uint8List bytes) {
  final n = bytes.length < 512 ? bytes.length : 512;
  if (n == 0) return false;
  for (var i = 0; i < n; i++) {
    if (bytes[i] == 0) return false; // NUL → 二进制
  }
  // 是否包含明显的二进制控制字符
  var ctrl = 0;
  for (var i = 0; i < n; i++) {
    final b = bytes[i];
    if (b < 9 || (b > 13 && b < 32)) ctrl++;
  }
  return ctrl < n ~/ 20; // 5% 以内算文本
}

String _pathLower(String url) {
  try {
    return Uri.parse(url).path.toLowerCase();
  } catch (_) {
    return url.toLowerCase();
  }
}
