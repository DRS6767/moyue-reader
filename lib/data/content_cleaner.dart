/// 内置正文清洗：把「广告行 / 夹在正文中间的网址 / 站点水印」剃掉。
///
/// 【为什么要单独一层，而不是只靠书源自带的 cleanTxt】
/// 书源的 `cleanTxt` 是**每个源自己写的正则**，绝大多数源只写了一条
/// 「本站域名」的替换，换个镜像站就失效；而且很多源干脆不写。用户看到的
/// 结果就是：正文中间突然冒出 `www.xxx.com`、「一秒记住本站」、
/// 「本章未完请点击下一页」这类东西，每本都要手动忍。
///
/// 这一层是**与源无关**的兜底：只认「整行就是一句推广」这种高置信度形状，
/// 以及行内裸露的网址。判据刻意保守 —— 宁可漏剃一行，也不能把正文里
/// 真出现的一句「求收藏」当成广告删掉整段。
///
/// 【用户可以加自己的规则】[normalizeUserRule] 负责把用户手写的一条正则
/// 收成可编译的形式；编译失败的规则会被跳过，不会让整个清洗链挂掉。
library;

import 'dart:convert';
import 'dart:io';

import '../core/atomic_io.dart';

class ContentCleaner {
  ContentCleaner._();

  /// 用户在设置里手写的清洗规则（原始字符串，未编译）。
  ///
  /// 存成静态可变列表而不是每次读盘：正文解析在阅读页每章都会走一遍，
  /// 那里同步、且没有 BuildContext。App 启动时把持久化的规则灌进来，
  /// 设置页改完再灌一次即可（[applyUserRules]）。
  static List<String> userRules = const [];

  static List<RegExp> _compiled = const [];

  /// Dart 编译得过的原始规则串（与 `_compiled` 一一对应）。
  ///
  /// 给 Rust 正文解析用：只把 Dart 确认合法的规则传过去，这样 Rust 侧
  /// 编译失败就能确定是「Rust regex 不支持的语法（lookaround/反向引用等）」，
  /// 从而整章回落 Dart，而不是静默跳过这条规则。
  static List<String> _validRules = const [];
  static List<String> get validUserRules => _validRules;

  /// 设置页保存后调用：编译一次，之后每章复用，不在热路径上反复 compile。
  static void applyUserRules(List<String> rules) {
    userRules = List<String>.unmodifiable(rules);
    final out = <RegExp>[];
    final valid = <String>[];
    for (final r in userRules) {
      final c = compile(r);
      if (c != null) {
        out.add(c);
        valid.add(r);
      }
    }
    _compiled = List<RegExp>.unmodifiable(out);
    _validRules = List<String>.unmodifiable(valid);
  }

  // ---------- 持久化 ----------

  /// 规则在磁盘上的键名。整个文件只有一个键，读写都按它走，
  /// 以后要往里加别的清洗偏好（比如开关）不用再改文件名。
  static const String prefsKey = 'clean.userRules';

  /// `files/clean_rules.json`。没走过 [loadPersisted] 时为 null —— 那时
  /// [savePersisted] 只让内存生效、不写盘（单测就是这么用的）。
  static File? _file;

  /// App 启动时读一次，把用户的规则灌进 [userRules] 并编译。
  ///
  /// 【为什么单独一个文件，而不是塞进 state.json】`AppState.init` 每次启动
  /// 都要重写整份 state.json（书架 + 阅读设置），清洗规则是纯字符串表，
  /// 跟着它一起写只会让「改一条规则」变成一次全量落盘；而且这块由设置页
  /// 自己管，坏了也只坏这一项。项目没有引 shared_preferences（见
  /// `manga/upscale_prefs.dart` 的说明），一个小 JSON 就够。
  static Future<void> loadPersisted(Directory baseDir) async {
    try {
      final f = File('${baseDir.path}/clean_rules.json');
      _file = f;
      if (!await f.exists()) {
        applyUserRules(const <String>[]);
        return;
      }
      final j = jsonDecode(await f.readAsString());
      final raw = j is Map ? j[prefsKey] : null;
      final rules = <String>[
        for (final e in (raw is List ? raw : const []))
          if (e is String && e.trim().isNotEmpty) e.trim(),
      ];
      applyUserRules(rules);
    } catch (_) {
      // 坏文件当「没配过」：清洗是增强项，不能因为它读不出来就卡启动。
      applyUserRules(const <String>[]);
    }
  }

  /// 设置页增删规则后调用：先让内存立刻生效，再落盘。
  ///
  /// 顺序不能反 —— 写盘是异步的，用户返回阅读页时新规则必须已经在
  /// [_compiled] 里了，否则「刚删掉的广告行还在」。
  static Future<bool> savePersisted(List<String> rules) async {
    applyUserRules(rules);
    final f = _file;
    if (f == null) return true;
    try {
      await atomicWriteString(f, jsonEncode({prefsKey: rules}));
      return true;
    } catch (_) {
      // 写失败由页面提示用户重试，不静默吞掉。
      return false;
    }
  }

  /// 这一行是否命中用户规则（命中即整行删除）。
  static bool matchesUser(String line) {
    for (final r in _compiled) {
      if (r.hasMatch(line)) return true;
    }
    return false;
  }

  /// 清洗收尾的两个小正则（以前每行现编一次）。
  static final RegExp _spaceTabRe = RegExp(r'[ \t]+');
  static final RegExp _leadPunctRe = RegExp(r'^[：:，,、\-—\s]+');

  /// 行内网址：`http(s)://…` 或 `www.…`。
  static final RegExp _inlineUrl = RegExp(
    r'(?:https?://|www\.)[\w\-./?=&%#:+~@!]+',
    caseSensitive: false,
  );

  /// 裸域名（`abc123.com` / `xx.net/read`）。只认常见 TLD，避免把
  /// 「3.5」这种小数或英文缩写当成域名。
  static final RegExp _bareDomain = RegExp(
    r'\b[\w\-]{2,}\.(?:com|net|org|cc|info|xyz|top|vip|cn|la|tv|me|co|io|app|site|club)\b'
    r'(?:/[^\s]*)?',
    caseSensitive: false,
  );

  /// 中文站点水印：出现在**整行**里才算广告。
  ///
  /// 分两段写是为了读得懂：前半是「这行以什么开头」，后半是「这行提到什么」。
  /// 它们都只在 [isPromoLine] 里对**短行**生效（见 [kPromoMaxChars]）。
  static final RegExp _promoLine = RegExp(
    r'^(?:一秒记住|请记住|记住本站|本站域名|本书首发|首发域名|记住本书|'
    r'手机用户请|手机版阅读|手机阅读|移动端阅读|手机站|'
    r'本章未完|本章尚未完|请点击下一页|点击下一页|下一页继续|'
    r'[（(【\[]?\s*本章(?:已完结|完结|已完|完)\s*[）)】\]]?$|'
    r'百度搜索|百度一下|搜索《|在百度|'
    r'加入书签|投推荐票|求推荐票|求收藏|求月票|求打赏|求订阅|双击屏幕|'
    r'最新章节地址|全文阅读地址|txt下载地址|下载地址)',
  );

  /// 整行推广的字符上限。正文里真出现「求收藏」时通常夹在长句中间，
  /// 只有**独立成行且很短**才判广告。
  static const int kPromoMaxChars = 40;

  /// 这一行是不是「整行就是一句推广」。
  static bool isPromoLine(String line) {
    final t = line.trim();
    if (t.isEmpty || t.length > kPromoMaxChars) return false;
    return _promoLine.hasMatch(t);
  }

  /// 把一行里的网址剃掉（只剃网址本身，不动这一行的其余文字）。
  static String stripUrls(String line) {
    var t = line;
    // 两条网址正则都必然包含 `.` 或 `://`，不含这两样的行直接跳过扫描；
    // 含 `://` 覆盖 `HTTP://localhost` 这类无点号大小写变体。
    if (t.contains('.') || t.contains('://')) {
      t = t.replaceAll(_inlineUrl, '');
      t = t.replaceAll(_bareDomain, '');
    }
    // 剃完常留下「请看：」这种尾巴，收一下多余空白与悬空标点。
    if (t.contains(' ') || t.contains('\t')) {
      t = t.replaceAll(_spaceTabRe, ' ');
    }
    t = t.trim();
    if (t.isNotEmpty && _leadPunctRe.hasMatch(t)) {
      t = t.replaceAll(_leadPunctRe, '').trim();
    }
    return t;
  }

  /// 清洗一整段正文（按行处理）。
  ///
  /// [userRules] 是用户在设置里手写的正则：命中即整行删除。编译失败的规则
  /// 直接跳过 —— 一条写错的正则不该让整本书读不出来。
  static String clean(String text, {List<String> userRules = const []}) {
    final compiled = <RegExp>[];
    for (final raw in userRules) {
      final r = compile(raw);
      if (r != null) compiled.add(r);
    }
    final out = <String>[];
    for (final raw in text.split('\n')) {
      var line = raw.trim();
      if (line.isEmpty) continue;
      if (isPromoLine(line)) continue;
      var hitUser = false;
      for (final r in compiled) {
        if (r.hasMatch(line)) {
          hitUser = true;
          break;
        }
      }
      if (hitUser) continue;
      line = stripUrls(line);
      if (line.isEmpty) continue;
      out.add(line);
    }
    return out.join('\n');
  }

  /// 把用户写的一条正则收成可编译形式。
  ///
  /// 允许三种写法，都是清洗工具里常见的：
  ///   · `www\.abc\.com`      —— 纯正则；
  ///   · `/www\.abc\.com/`    —— 带斜杠的 JS 风格，去掉斜杠再编译；
  ///   · `//www\.abc\.com/i`  —— 同上，斜杠后面是标志：`i` 忽略大小写；
  ///   · `##www\.abc\.com`    —— Legado 的替换语法前缀，去掉 `##`。
  static RegExp? compile(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return null;
    if (s.startsWith('##')) s = s.substring(2).trim();
    var ignoreCase = false;
    if (s.length >= 2 && s.startsWith('/')) {
      // `/re/flags` 形式：取第一个与最后一个斜杠之间的部分，斜杠后面是标志。
      // 标志里出现斜杠说明这串本身是正则正文（`/a/b`），不当标志处理。
      final i = s.lastIndexOf('/');
      if (i > 0) {
        final flags = s.substring(i + 1);
        if (!flags.contains('/')) {
          s = s.substring(1, i);
          // `i` 要真的转成 caseSensitive:false 才有意义 —— 只把标志剥掉
          // 等于骗人：用户写了 `/广告/i` 却发现「AD」没被删。
          ignoreCase = flags.contains('i');
        }
      }
    }
    if (s.isEmpty) return null;
    try {
      return RegExp(s, multiLine: true, caseSensitive: !ignoreCase);
    } catch (_) {
      return null;
    }
  }
}
