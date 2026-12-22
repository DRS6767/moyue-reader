/// Nuxt SSR 载荷解析（`window.__NUXT__=(function(a,b,...){...})(...)`）。
///
/// 快看漫画等 Nuxt 站点把首屏数据压进一个 IIFE：
/// 函数体里写的是 `id:i,title:gy` 这样的**变量引用**，真实值在结尾
/// 调用实参里按参数顺序一一对应。浏览器靠 JS 引擎求值，Dart 侧没有
/// JS 引擎，也不该为这点数据引入 WebView，所以这里做一个**只读、不求值**
/// 的文本映射：拆参数名 → 拆顶层实参 → 建立字典 → 解析对象数组。
///
/// 纯函数，不联网，方便用真实 HTML 样本做离线回归。
library;

/// 一条 `{id, title}` 记录（章节 / 漫画条目通用）。
class NuxtEntry {
  const NuxtEntry(this.id, this.title);
  final String id;
  final String title;
}

class NuxtPayload {
  NuxtPayload._(this._vars, this.body);

  final Map<String, String> _vars;

  /// IIFE 函数体（不含结尾实参），用于继续找数组。
  final String body;

  /// `arrays(key)` 结果缓存：快看章节页会对同一个 key 分别取 url / url1280，
  /// 之前每次都从头扫一遍整段 IIFE 函数体。
  final Map<String, List<String>> _arraysCache = <String, List<String>>{};

  static final RegExp _kEntryRe = RegExp(
    r'\{\s*id\s*:\s*([^,]+?)\s*,\s*title\s*:\s*([^,]+?)\s*(?:,|\})',
  );
  static final RegExp _kUrlAttrRe = RegExp(r'url\s*:\s*([^,}]+)');
  static final RegExp _kUrl1280AttrRe = RegExp(r'url1280\s*:\s*([^,}]+)');
  static final RegExp _kAnyUrlLiteralRe = RegExp(
    r'''(?:url|url1280)\s*:\s*"(https:[^"]+)"''',
  );
  static final RegExp _kUrlLiteralRe = RegExp(r'''url\s*:\s*"(https:[^"]+)"''');
  static final RegExp _kUrl1280LiteralRe = RegExp(
    r'''url1280\s*:\s*"(https:[^"]+)"''',
  );

  /// 从整页 HTML 里定位并解析 `window.__NUXT__=`。
  /// 找不到或结构不符返回 null（调用方据此给出「图源改版」提示）。
  static NuxtPayload? parse(String html) {
    final start = html.indexOf('window.__NUXT__=');
    if (start < 0) return null;
    final end = html.indexOf('</script>', start);
    final seg = html.substring(start, end < 0 ? html.length : end);

    final f = seg.indexOf('(function(');
    if (f < 0) return null;
    final from = f + '(function('.length;
    final pEnd = seg.indexOf(')', from);
    if (pEnd < 0) return null;
    final params = [
      for (final p in seg.substring(from, pEnd).split(','))
        if (p.trim().isNotEmpty) p.trim(),
    ];

    // 结尾形如  }}}}(false,0,true,"",...)  );
    final aStart = seg.lastIndexOf('}(');
    final aEnd = seg.lastIndexOf('));');
    if (aStart < 0 || aEnd <= aStart) return null;
    final args = splitTopLevel(seg.substring(aStart + 2, aEnd));

    final vars = <String, String>{};
    for (var i = 0; i < params.length && i < args.length; i++) {
      vars[params[i]] = args[i];
    }
    if (vars.isEmpty) return null;
    return NuxtPayload._(vars, seg.substring(0, aStart));
  }

  /// 按顶层逗号切分实参：字符串里的逗号、数组/对象里的逗号都不算。
  static List<String> splitTopLevel(String s) {
    final out = <String>[];
    var depth = 0;
    var quote = 0;
    var escaped = false;
    var start = 0;
    for (var i = 0; i < s.length; i++) {
      final cu = s.codeUnitAt(i);
      if (escaped) {
        escaped = false;
        continue;
      }
      if (cu == 0x5c) {
        escaped = true;
        continue;
      }
      if (quote != 0) {
        if (cu == quote) quote = 0;
        continue;
      }
      if (cu == 0x22 || cu == 0x27) {
        quote = cu;
        continue;
      }
      if (cu == 0x5b || cu == 0x7b || cu == 0x28) {
        depth++;
        continue;
      }
      if (cu == 0x5d || cu == 0x7d || cu == 0x29) {
        depth--;
        continue;
      }
      if (cu == 0x2c && depth == 0) {
        out.add(s.substring(start, i).trim());
        start = i + 1;
      }
    }
    if (start < s.length) out.add(s.substring(start).trim());
    return out;
  }

  /// 把一个 token 还原成字符串：变量引用查字典，字符串字面量去引号并
  /// 还原 Nuxt 为防 `</script>` 截断而做的 `\u002F` / `\u0026` 转义。
  String? value(String token) {
    var raw = token.trim();
    raw = _vars[raw] ?? raw;
    if (raw.length >= 2) {
      final q = raw.codeUnitAt(0);
      if ((q == 0x22 || q == 0x27) && raw.codeUnitAt(raw.length - 1) == q) {
        return unescape(raw.substring(1, raw.length - 1));
      }
    }
    return raw;
  }

  static String unescape(String s) {
    if (!s.contains('\\') && !s.contains('&')) return s;
    return s
        .replaceAll(r'\u002F', '/')
        .replaceAll(r'\u002f', '/')
        .replaceAll(r'\u0026', '&')
        .replaceAll(r'\/', '/')
        .replaceAll(r"\'", "'")
        .replaceAll(r'\"', '"')
        .replaceAll('&amp;', '&');
  }

  /// 取 `key:[ ... ]` 的数组内容（自动处理嵌套方括号）。
  /// 页面里往往有多个同名数组（推荐位 + 正文位），全部返回。
  List<String> arrays(String key) {
    final cached = _arraysCache[key];
    if (cached != null) return List<String>.of(cached);
    final out = <String>[];
    final marker = '$key:[';
    final len = body.length;
    var pos = 0;
    while (true) {
      final i = body.indexOf(marker, pos);
      if (i < 0) break;
      final open = i + marker.length - 1;
      var depth = 0;
      var j = open;
      var quote = 0;
      var escaped = false;
      for (; j < len; j++) {
        final cu = body.codeUnitAt(j);
        if (escaped) {
          escaped = false;
          continue;
        }
        if (cu == 0x5c) {
          escaped = true;
          continue;
        }
        if (quote != 0) {
          if (cu == quote) quote = 0;
          continue;
        }
        if (cu == 0x22 || cu == 0x27) {
          quote = cu;
          continue;
        }
        if (cu == 0x5b) depth++;
        if (cu == 0x5d) {
          depth--;
          if (depth == 0) break;
        }
      }
      if (depth != 0) break;
      out.add(body.substring(open + 1, j));
      pos = j + 1;
    }
    _arraysCache[key] = out;
    return List<String>.of(out);
  }

  /// 从所有 `key:[{id:..,title:..},...]` 里抽记录，按 id 去重。
  /// 变量引用与直接字面量都支持。
  List<NuxtEntry> entries(String key) {
    final seen = <String>{};
    final out = <NuxtEntry>[];
    for (final block in arrays(key)) {
      for (final m in _kEntryRe.allMatches(block)) {
        final id = value(m.group(1) ?? '');
        final title = value(m.group(2) ?? '');
        if (id == null || id.isEmpty || !seen.add(id)) continue;
        out.add(NuxtEntry(id, title ?? ''));
      }
    }
    return out;
  }

  /// 抽 `attr:"..."` 或 `attr:变量名` 的值（变量会经 [value] 还原）。
  /// 快看漫画的 `url1280` 有时是字面量、有时是 IIFE 变量，必须两者都支持。
  List<String> urlValues(String key, {required String attr}) {
    final out = <String>[];
    final re = attr == 'url'
        ? _kUrlAttrRe
        : attr == 'url1280'
        ? _kUrl1280AttrRe
        : RegExp('$attr\\s*:\\s*([^,}]+)');
    for (final block in arrays(key)) {
      for (final m in re.allMatches(block)) {
        final v = value(m.group(1) ?? '');
        if (v != null && v.startsWith('http')) out.add(unescape(v));
      }
    }
    return out;
  }

  /// 直接抽数组里的 URL 字符串字面量（如 `comic_images` 的 `url:"https:..."`）。
  /// `attr` 可传 `url` 或 `url1280`；传 '' 表示所有 `https:` 字面量。
  List<String> urlsIn(String key, {String attr = ''}) {
    final out = <String>[];
    final seen = <String>{};
    final re = attr.isEmpty
        ? _kAnyUrlLiteralRe
        : attr == 'url'
        ? _kUrlLiteralRe
        : attr == 'url1280'
        ? _kUrl1280LiteralRe
        : RegExp('$attr\\s*:\\s*"(https:[^"]+)"');
    for (final block in arrays(key)) {
      for (final m in re.allMatches(block)) {
        final u = unescape(m.group(1) ?? '');
        if (u.isEmpty || !seen.add(u)) continue;
        out.add(u);
      }
    }
    return out;
  }
}
