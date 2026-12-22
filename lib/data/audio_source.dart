/// 音频源（Legado `bookSourceType: 1`）的播放地址解析。
///
/// 音频源和小说源共用同一套 Legado 规则：搜索、详情、目录都是 CSS 规则。
/// 区别只在最后一步 —— 小说源的章节页给的是正文 HTML，音频源的章节页给的是
/// 一个播放器页面，真正的 mp3 地址藏在 `<script>` 里的 `mp3:"..."`，或者
/// `<audio src="...">`，或者源里写死的 `ruleContent` 正则。
///
/// 这里的职责就是把「章节页 URL」变成「能直接塞给 just_audio 的音频地址」：
///   1. 章节 URL 本身就是音频直链 → 直接用（部分源目录直接给 mp3）；
///   2. 否则抓章节页 HTML，按 `ruleContent` 规则提取；
///   3. 规则匹配不到时按常见写法兜底扫一遍（mp3: / <audio> / data-src / 裸链接）。
///
/// 三步都失败才抛异常 —— 抛出的信息带上「规则是什么、页面多大」，
/// 用户报「点了没声音」时能一眼看出是规则坏了还是页面结构变了。
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'models.dart';
import 'net.dart';
import 'rule_eval.dart';
import 'rule_engine.dart';

/// 已知的音频扩展名。命中就把 URL 当直链，不再多抓一次章节页。
const List<String> kAudioExtensions = [
  '.mp3',
  '.m4a',
  '.aac',
  '.ogg',
  '.opus',
  '.flac',
  '.wav',
  '.wma',
  '.ape',
  '.m3u8',
  '.mp4',
];

/// `ruleContent` 里「替换串只由分组引用组成」的判断（`$1` / `${1}`）。
final RegExp _kAudioGroupOnlyRe = RegExp(r'^\$\{?(\d+)\}?$');
final RegExp _kAudioGroupRefRe = RegExp(r'\$\{?(\d+)\}?');

/// 同一音频源的 `ruleContent` 每章都相同，正则编译一次复用（最多 64 条）。
final Map<String, RegExp> _kAudioRuleReCache = <String, RegExp>{};

RegExp _audioRuleRe(String pattern) {
  final cached = _kAudioRuleReCache[pattern];
  if (cached != null) return cached;
  final re = RegExp(pattern, multiLine: true);
  if (_kAudioRuleReCache.length >= 64) _kAudioRuleReCache.clear();
  _kAudioRuleReCache[pattern] = re;
  return re;
}

/// 规则没覆盖到时的兜底扫描正则（顺序即优先级，见 [AudioSource.scanHtml]）。
final List<RegExp> _kAudioScanPatterns = <RegExp>[
  RegExp(
    r'''(?:mp3|m4a|audio|url|src)\s*[:=]\s*["']([^"']+\.(?:mp3|m4a|aac|ogg|m3u8|flac)(?:\?[^"']*)?)["']''',
    caseSensitive: false,
  ),
  RegExp(
    r'''<audio[^>]*>[^<]*<source[^>]+src=["']([^"']+)["']''',
    caseSensitive: false,
  ),
  RegExp(r'''<audio[^>]+src=["']([^"']+)["']''', caseSensitive: false),
  RegExp(
    r'''(?:data-src|data-url|data-mp3)\s*=\s*["']([^"']+)["']''',
    caseSensitive: false,
  ),
  RegExp(
    r'''["'](https?://[^"'\s]+\.(?:mp3|m4a|aac|ogg|m3u8|flac)(?:\?[^"'\s]*)?)["']''',
    caseSensitive: false,
  ),
];

/// URL 看起来是不是一个音频地址（含查询串的情况也认）。
///
/// 只看 path 部分：`/play/123.mp3?token=xx` 要认成音频，
/// 而 `/mp3/123.html` 这种「带 mp3 字样的网页」不能被误判成直链。
bool looksLikeAudioUrl(String url) {
  final u = url.trim();
  if (u.isEmpty) return false;
  Uri? uri;
  try {
    uri = Uri.tryParse(u);
  } catch (_) {
    uri = null;
  }
  final path = (uri?.path ?? u).toLowerCase();
  for (final ext in kAudioExtensions) {
    if (path.endsWith(ext)) return true;
  }
  return false;
}

class AudioResolveError implements Exception {
  AudioResolveError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 解析音频章节的播放地址。
class AudioResolver {
  /// 已解析过的地址（同一章重复点「重试」不再抓一遍）。
  /// 只放内存，进程退出即失效 —— 音频站的地址常带时效签名，
  /// 落盘反而会在第二天播出一个 403。
  static final Map<String, String> _cache = <String, String>{};

  static String cacheKey(String sourceUrl, String chapterUrl) =>
      '$sourceUrl|$chapterUrl';

  static void clearCache() => _cache.clear();

  /// 把章节页变成音频直链。
  ///
  /// [src] 必须是这个章节所属的源（`ruleContent` 从这里取）；
  /// [chapterUrl] 是目录里的章节地址。
  static Future<String> resolve({
    required BookSource src,
    required String chapterUrl,
    bool useCache = true,
  }) async {
    final url = chapterUrl.trim();
    if (url.isEmpty) throw AudioResolveError('这一章没有地址');
    if (looksLikeAudioUrl(url)) return url;

    final key = cacheKey(src.url, url);
    if (useCache) {
      final hit = _cache[key];
      if (hit != null && hit.isNotEmpty) return hit;
    }

    final headers = src.requestHeaders;
    FetchResult res;
    try {
      res = await Net.get(
        url,
        referer: src.effectiveUrl,
        headers: headers.isEmpty ? null : headers,
        timeout: const Duration(seconds: 16),
      );
    } on Exception catch (e) {
      throw AudioResolveError('打不开章节页：$e');
    }
    if (res.status >= 400) {
      throw AudioResolveError('章节页返回 HTTP ${res.status}');
    }
    final html = res.body;
    if (html.trim().isEmpty) {
      throw AudioResolveError('章节页是空的（HTTP ${res.status}）');
    }

    var found = await extractFromHtml(
      src.ruleContent['content'] ?? '',
      html,
      res.finalUrl,
      jsLib: src.jsLib,
    );
    if (found.trim().isEmpty) found = scanHtml(html);
    found = found.trim();
    if (found.isEmpty) {
      final rule = (src.ruleContent['content'] ?? '').trim();
      throw AudioResolveError(
        '没在章节页里找到音频地址'
        '${rule.isEmpty ? '（这个源没写 ruleContent）' : '（规则：$rule）'}',
      );
    }
    // 规则可能给出的是相对地址（`/mp3/xx.mp3`），按最终页面地址补全。
    final abs = RuleEngine.resolveUrl(res.finalUrl, found);
    if (useCache) {
      if (_cache.length > 400) _cache.clear();
      _cache[key] = abs;
    }
    return abs;
  }

  /// 跑 `ruleContent.content`。
  ///
  /// Legado 的正文规则支持两级写法：
  ///   · `body##正则##替换`：先在页面上跑选择器拿到文本，再做净化；
  ///   · `##正则##替换`（body 为空）：**直接在整页 HTML 上跑正则** ——
  ///     音频源几乎都这么写（`##mp3:"([^"]+)"\}##$1###`），
  ///     因为它们只要那个藏在 script 里的地址，不需要 DOM 文本。
  ///
  /// 第二种是这条链路上最容易漏的一点：按普通规则跑，body 为空 → 文本为空 →
  /// 替换空串 → 永远拿不到地址。
  /// 从章节页 HTML 里按 `ruleContent.content` 提取地址。
  ///
  /// 单独开放出来是为了能离线测：真实站点会变，规则语义不该跟着站变。
  @visibleForTesting
  static Future<String> extractFromHtml(
    String rule,
    String html,
    String baseUrl, {
    String jsLib = '',
  }) async {
    final r = rule.trim();
    if (r.isEmpty) return '';
    final segs = r.split('##');
    final body = segs[0].trim();

    if (body.isEmpty && segs.length >= 3) {
      // ① 替换串只由分组引用组成（`##正则##$1##` / `##正则##${1}##`）：
      //    音频源几乎都这么写，意图就是「把这一组取出来」。直接返回捕获组，
      //    而不是做整页替换 —— 整页替换的结果是「整页 HTML 里那一小段被换掉」，
      //    紧接着的 resolve 会把整页当地址，永远播不了。
      for (var i = 1; i + 1 < segs.length; i += 2) {
        final pattern = segs[i];
        final repl = segs[i + 1].trim();
        final only = _kAudioGroupOnlyRe.firstMatch(repl);
        if (pattern.isEmpty || only == null) continue;
        final gi = int.tryParse(only.group(1) ?? '');
        if (gi == null) continue;
        try {
          final m = _audioRuleRe(pattern).firstMatch(html);
          final v = m?.group(gi)?.trim() ?? '';
          if (v.isNotEmpty) return v;
        } catch (_) {
          return '';
        }
      }

      // ② 普通替换：替换完从结果里挑第一个像音频地址的子串。
      var text = html;
      for (var i = 1; i + 1 < segs.length; i += 2) {
        final pattern = segs[i];
        if (pattern.isEmpty) continue;
        try {
          final re = _audioRuleRe(pattern);
          text = text.replaceAllMapped(re, (m) => _expand(re, segs[i + 1], m));
        } catch (_) {
          // 规则里的正则写坏了不能让整页打不开 —— 让底下的兜底扫描接手。
          return '';
        }
      }
      final picked = scanHtml(text);
      if (picked.isNotEmpty) return picked;
      return text.trim();
    }

    // 剩下的情况交给通用规则引擎（支持 js: / json: / @ 链式选择器），
    // 它在同一份 HTML 上跑，拿到的文本再自己走一遍 ## 净化。
    try {
      final doc = RuleDoc(raw: html, baseUrl: baseUrl, prelude: jsLib);
      return await RuleEval.strOfDoc(r, doc);
    } catch (_) {
      return '';
    }
  }

  /// `$1` / `${1}` 分组替换（Legado 的替换串写法）。
  static String _expand(RegExp re, String repl, Match m) {
    if (!repl.contains(r'$')) return repl;
    return repl.replaceAllMapped(_kAudioGroupRefRe, (g) {
      final i = int.tryParse(g.group(1) ?? '');
      if (i == null || i < 0 || i > m.groupCount) return '';
      return m.group(i) ?? '';
    });
  }

  /// 规则没覆盖到时按常见写法兜底。
  ///
  /// 顺序按「误判代价」排：先认播放器脚本里的 `mp3:"..."`（音频站最常见的写法），
  /// 再认 `<audio src>` / `data-src`，最后才认裸的 http 音频链接。
  /// 抓到第一个就返回，不继续找 —— 一页里挂多首试听时，第一个就是正片。
  @visibleForTesting
  static String scanHtml(String html) {
    if (html.isEmpty) return '';
    for (final re in _kAudioScanPatterns) {
      final m = re.firstMatch(html);
      final v = m?.group(1)?.trim() ?? '';
      if (v.isNotEmpty) return v;
    }
    return '';
  }
}
