/// 极速漫画（1kkk / 动漫之家系）图源。
///
/// 【实测链路 2026-11-10】
///   1. 搜索：`/search?title=..&language=1` → 静态 HTML 结果卡。
///   2. 目录：`/manhua{id}/` 的 `#chapterlistload` 里是**完整静态章节列表**
///      （实测 1300+ 话），不需要额外 AJAX。
///   3. 图片：章节页给出 `DM5_CID / DM5_MID / DM5_IMAGE_COUNT /
///      DM5_VIEWSIGN / DM5_VIEWSIGN_DT`；`chapterfun.ashx` 每次返回一段
///      Dean Edwards packer 脚本，`d` 数组里是图片相对路径与**当次有效的
///      key 签名**。由 [JsPacker] 纯文本还原，无需 JS 引擎。
///      第 N 页返回第 N、N+1 张图，所以按 1,3,5… 请求并去重。
///
/// 图片签名每次刷新，必须现取现用，不能复用上一次的 URL。
/// 仅供本地个人学习研究。
library;

import '../dm5_native.dart';
import '../manga_models.dart';
import '../manga_source.dart';
import 'js_packer.dart';

final RegExp _kOneKkkSearchRe = RegExp(
  r'''<a\s+href="(/manhua(\d+)/)"\s+title="([^"]+)"''',
  caseSensitive: false,
);
final RegExp _kOneKkkSearchAltRe = RegExp(
  r'''<a[^>]*title="([^"]+)"[^>]*href="/manhua(\d+)/"''',
  caseSensitive: false,
);
final RegExp _kOneKkkChapterRe = RegExp(
  r'''href="/ch(\d+)-(\d+)/"[^>]*title="([^"]*)"''',
  caseSensitive: false,
);
final RegExp _kOneKkkDescRe = RegExp(
  r'''<meta\s+name="description"\s+content="([^"]*)"''',
  caseSensitive: false,
);
final RegExp _kOneKkkKeyInputRe = RegExp(
  r'''id="dm5_key"\s+value="([^"]*)"''',
  caseSensitive: false,
);
final RegExp _kOneKkkCidRe = RegExp(r'DM5_CID\s*=\s*(\d+)');
final RegExp _kOneKkkMidRe = RegExp(r'DM5_MID\s*=\s*(\d+)');
final RegExp _kOneKkkCountRe = RegExp(r'DM5_IMAGE_COUNT\s*=\s*(\d+)');
final RegExp _kOneKkkDtDqRe = RegExp(r'DM5_VIEWSIGN_DT\s*=\s*"([^"]*)"');
final RegExp _kOneKkkDtSqRe = RegExp(r"DM5_VIEWSIGN_DT\s*=\s*'([^']*)'");
final RegExp _kOneKkkSignDqRe = RegExp(r'DM5_VIEWSIGN\s*=\s*"([^"]*)"');
final RegExp _kOneKkkSignSqRe = RegExp(r"DM5_VIEWSIGN\s*=\s*'([^']*)'");

class OneKkkRules {
  OneKkkRules._();

  static const base = 'https://www.1kkk.com';

  static String search(String keyword) =>
      '$base/search?title=${Uri.encodeQueryComponent(keyword.trim())}&language=1';

  static String detail(String id) => '$base/manhua$id/';

  /// 章节号前缀站点不校验，固定给 1 即可
  static String chapter(String cid) => '$base/ch1-$cid/';

  static String chapterFun({
    required String cid,
    required String mid,
    required String dt,
    required String sign,
    required int page,
    String key = '',
  }) {
    final q = {
      'cid': cid,
      'page': '$page',
      'key': key,
      'language': '1',
      'gtk': '6',
      '_cid': cid,
      '_mid': mid,
      '_dt': dt,
      '_sign': sign,
    };
    final s = q.entries
        .map((e) => '${e.key}=${Uri.encodeQueryComponent(e.value)}')
        .join('&');
    return '$base/chapterfun.ashx?$s';
  }
}

class OneKkkComicSource extends MangaSource {
  @override
  String get id => '1kkk';

  @override
  String get name => '极速漫画';

  @override
  String get baseUrl => OneKkkRules.base;

  @override
  Map<String, String> imageHeaders(String imageUrl, {String chapterUrl = ''}) =>
      {
        'User-Agent': kMangaUserAgent,
        'Referer': '${OneKkkRules.base}/',
        'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8',
      };

  @override
  Future<List<MangaBrief>> search(String keyword) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return const [];
    final r = await fetchHtml(OneKkkRules.search(kw));
    return parseSearch(r.body);
  }

  /// 纯函数，便于用真实 HTML 样本离线回归。
  static List<MangaBrief> parseSearch(String html) {
    final native = Dm5Native.parseKkkSearch(html);
    if (native != null && native.isNotEmpty) {
      final out = <MangaBrief>[];
      final seen = <String>{};
      for (final e in native) {
        final id = e.id;
        if (id.isEmpty || !seen.add(id)) continue;
        out.add(
          MangaBrief(
            id: id,
            title: MangaSource.plain(e.title),
            cover: '',
            sourceId: '1kkk',
            url: OneKkkRules.detail(id),
          ),
        );
      }
      if (out.isNotEmpty) return out;
    }
    final out = <MangaBrief>[];
    final seen = <String>{};
    for (final m in _kOneKkkSearchRe.allMatches(html)) {
      final id = m.group(2)!;
      if (!seen.add(id)) continue;
      out.add(
        MangaBrief(
          id: id,
          title: MangaSource.plain(m.group(3)!),
          cover: '',
          sourceId: '1kkk',
          url: OneKkkRules.detail(id),
        ),
      );
    }
    if (out.isNotEmpty) return out;
    // 兼容 title / href 顺序颠倒的写法
    for (final m in _kOneKkkSearchAltRe.allMatches(html)) {
      final id = m.group(2)!;
      if (!seen.add(id)) continue;
      out.add(
        MangaBrief(
          id: id,
          title: MangaSource.plain(m.group(1)!),
          cover: '',
          sourceId: '1kkk',
          url: OneKkkRules.detail(id),
        ),
      );
    }
    return out;
  }

  @override
  Future<MangaDetail> detail(MangaBrief brief) async {
    final r = await fetchHtml(
      OneKkkRules.detail(brief.id),
      timeout: const Duration(seconds: 25),
    );
    return parseDetail(r.body, brief);
  }

  static MangaDetail parseDetail(String html, MangaBrief brief) {
    final native = Dm5Native.parseKkkDetail(html);
    if (native != null) {
      final chapters = <MangaChapter>[];
      final seen = <String>{};
      for (final e in native.chapters) {
        final cid = e.cid;
        if (!seen.add(cid)) continue;
        final name = MangaSource.plain(e.title);
        chapters.add(
          MangaChapter(
            id: cid,
            name: '第 ${e.num} 回${name.isEmpty ? '' : ' · $name'}',
            url: 'manga:1kkk:${brief.id}:$cid',
            index: chapters.length,
          ),
        );
      }
      if (chapters.isEmpty) {
        throw const MangaException(
          MangaErrorKind.parse,
          '极速漫画没有返回目录，可能站点结构变化或触发了访问限制',
        );
      }
      return MangaDetail(
        brief: brief,
        intro: MangaSource.plain(native.desc),
        chapters: chapters,
        lastChapter: chapters.last.name,
      );
    }
    final start = html.indexOf('id="chapterlistload"');
    final scope = start < 0
        ? html
        : html.substring(start, _firstUlEnd(html, start));
    final chapters = <MangaChapter>[];
    final seen = <String>{};
    for (final m in _kOneKkkChapterRe.allMatches(scope)) {
      final cid = m.group(2)!;
      if (!seen.add(cid)) continue;
      final num = m.group(1)!;
      final name = MangaSource.plain(m.group(3)!);
      chapters.add(
        MangaChapter(
          id: cid,
          name: '第 $num 回${name.isEmpty ? '' : ' · $name'}',
          url: 'manga:1kkk:${brief.id}:$cid',
          index: chapters.length,
        ),
      );
    }
    if (chapters.isEmpty) {
      throw const MangaException(
        MangaErrorKind.parse,
        '极速漫画没有返回目录，可能站点结构变化或触发了访问限制',
      );
    }
    final intro = _kOneKkkDescRe.firstMatch(html)?.group(1);
    return MangaDetail(
      brief: brief,
      intro: MangaSource.plain(intro ?? ''),
      chapters: chapters,
      lastChapter: chapters.last.name,
    );
  }

  static int _firstUlEnd(String html, int from) {
    final i = html.indexOf('</ul>', from);
    return i < 0 ? html.length : i;
  }

  @override
  Future<List<MangaPage>> pages(
    MangaDetail detail,
    MangaChapter chapter,
  ) async {
    final r = await fetchHtml(
      OneKkkRules.chapter(chapter.id),
      timeout: const Duration(seconds: 20),
    );
    final cid = _kOneKkkCidRe.firstMatch(r.body)?.group(1) ?? '';
    final mid = _kOneKkkMidRe.firstMatch(r.body)?.group(1) ?? '';
    final dt =
        (_kOneKkkDtDqRe.firstMatch(r.body) ??
                _kOneKkkDtSqRe.firstMatch(r.body))
            ?.group(1) ??
        '';
    final sign =
        (_kOneKkkSignDqRe.firstMatch(r.body) ??
                _kOneKkkSignSqRe.firstMatch(r.body))
            ?.group(1) ??
        '';
    final key = _kOneKkkKeyInputRe.firstMatch(r.body)?.group(1) ?? '';
    final count =
        int.tryParse(_kOneKkkCountRe.firstMatch(r.body)?.group(1) ?? '') ?? 0;
    if (cid.isEmpty || mid.isEmpty || dt.isEmpty || sign.isEmpty) {
      throw const MangaException(
        MangaErrorKind.parse,
        '章节页缺少取图参数，可能是付费章节或站点改版',
      );
    }

    final seen = <String>{};
    final urls = <String>[];
    final maxPage = count > 0 ? count : 20;
    for (
      var page = 1;
      page <= maxPage && urls.length < (count > 0 ? count : 20);
      page += 2
    ) {
      final res = await fetchHtml(
        OneKkkRules.chapterFun(
          cid: cid,
          mid: mid,
          dt: dt,
          sign: sign,
          page: page,
          key: key,
        ),
        referer: OneKkkRules.chapter(cid),
        timeout: const Duration(seconds: 15),
      );
      final js = JsPacker.unpack(res.body);
      if (js == null) continue;
      for (final u in JsPacker.imageUrls(js)) {
        final k = u.split('?').first;
        if (seen.add(k)) urls.add(u);
      }
    }
    if (urls.isEmpty) {
      throw const MangaException(
        MangaErrorKind.parse,
        '取图接口没有返回图片（签名可能已过期，重试一次）',
      );
    }
    return [for (final u in urls) MangaPage(url: u)];
  }
}
