/// 动漫屋（dm5.com）图源，和极速漫画同属 dm5 系。
///
/// 链路：
///   1. 搜索 `/search?title=..&language=1` → 静态结果卡 `.mh-item`；
///   2. 详情 `/manhua-slug/` 的 `#chapterlistload` 里是完整章节列表，
///      章节链接形如 `/m134620/`；
///   3. 章节页给出 `DM5_CID / DM5_MID / DM5_IMAGE_COUNT / DM5_VIEWSIGN`，
///      `chapterfun.ashx` 返回 packer 脚本，由 [JsPacker] 还原图片地址。
///
/// 仅供本地个人学习研究。
library;

import '../dm5_native.dart';
import '../manga_models.dart';
import '../manga_source.dart';
import 'js_packer.dart';

final RegExp _kDm5SearchRe = RegExp(
  r'''<a\s+href="(/manhua-[^"]+/)"\s+title="([^"]+)"''',
  caseSensitive: false,
);
final RegExp _kDm5ChapterRe = RegExp(
  r'''<a\s+href="/m(\d+)/"[^>]*>([\s\S]*?)</a>''',
  caseSensitive: false,
);
final RegExp _kDm5DescRe = RegExp(
  r'''<meta\s+name="Description"\s+content="([^"]*)"''',
  caseSensitive: false,
);
final RegExp _kDm5KeyInputRe = RegExp(
  r'''id="dm5_key"\s+value="([^"]*)"''',
  caseSensitive: false,
);
final RegExp _kDm5CidRe = RegExp(r'DM5_CID\s*=\s*(\d+)');
final RegExp _kDm5MidRe = RegExp(r'DM5_MID\s*=\s*(\d+)');
final RegExp _kDm5CountRe = RegExp(r'DM5_IMAGE_COUNT\s*=\s*(\d+)');
final RegExp _kDm5DtDqRe = RegExp(r'DM5_VIEWSIGN_DT\s*=\s*"([^"]*)"');
final RegExp _kDm5DtSqRe = RegExp(r"DM5_VIEWSIGN_DT\s*=\s*'([^']*)'");
final RegExp _kDm5SignDqRe = RegExp(r'DM5_VIEWSIGN\s*=\s*"([^"]*)"');
final RegExp _kDm5SignSqRe = RegExp(r"DM5_VIEWSIGN\s*=\s*'([^']*)'");

class Dm5ComicSource extends MangaSource {
  static const base = 'https://www.dm5.com';

  @override
  String get id => 'dm5';

  @override
  String get name => '动漫屋';

  @override
  String get baseUrl => base;

  @override
  Map<String, String> imageHeaders(String imageUrl, {String chapterUrl = ''}) =>
      {
        'User-Agent': kMangaUserAgent,
        'Referer': '$base/',
        'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8',
      };

  @override
  Future<List<MangaBrief>> search(String keyword) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return const [];
    final r = await fetchHtml(
      '$base/search?title=${Uri.encodeQueryComponent(kw)}&language=1',
    );
    return parseSearch(r.body);
  }

  static List<MangaBrief> parseSearch(String html) {
    // 没搜到时站点会塞 6 本推荐，不能当搜索结果。
    if (html.contains('相近搜索结果（-1）') || html.contains('很遗憾，您搜索的内容暂时没有找到')) {
      return const [];
    }
    final native = Dm5Native.parseDm5Search(html);
    if (native != null) {
      final out = <MangaBrief>[];
      final seen = <String>{};
      for (final e in native) {
        final path = e.path;
        if (!path.startsWith('/manhua-') ||
            !path.endsWith('/') ||
            path.length < 10) {
          continue;
        }
        if (!seen.add(path)) continue;
        out.add(
          MangaBrief(
            id: path.substring(8, path.length - 1),
            title: MangaSource.plain(e.title),
            cover: '',
            sourceId: 'dm5',
            url: '$base$path',
          ),
        );
      }
      return out;
    }
    final out = <MangaBrief>[];
    final seen = <String>{};
    for (final m in _kDm5SearchRe.allMatches(html)) {
      final path = m.group(1)!;
      if (!seen.add(path)) continue;
      out.add(
        MangaBrief(
          id: path.substring(8, path.length - 1),
          title: MangaSource.plain(m.group(2)!),
          cover: '',
          sourceId: 'dm5',
          url: '$base$path',
        ),
      );
    }
    return out;
  }

  @override
  Future<MangaDetail> detail(MangaBrief brief) async {
    final url = brief.url.isNotEmpty ? brief.url : '$base/manhua-${brief.id}/';
    final r = await fetchHtml(url, timeout: const Duration(seconds: 25));
    return parseDetail(r.body, brief);
  }

  static MangaDetail parseDetail(String html, MangaBrief brief) {
    final native = Dm5Native.parseDm5Detail(html);
    if (native != null) {
      final chapters = <MangaChapter>[];
      final seen = <String>{};
      for (final e in native.chapters) {
        final cid = e.cid;
        if (!seen.add(cid)) continue;
        final name = MangaSource.plain(e.raw);
        chapters.add(
          MangaChapter(
            id: cid,
            name: name.isEmpty ? '第 ${chapters.length + 1} 话' : name,
            url: 'manga:dm5:${brief.id}:$cid',
            index: chapters.length,
          ),
        );
      }
      if (chapters.isEmpty) {
        throw const MangaException(
          MangaErrorKind.parse,
          '动漫屋没有返回目录，可能是付费章节或站点改版',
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
    final end = start < 0 ? html.length : html.indexOf('</ul>', start);
    final scope = start < 0
        ? html
        : html.substring(start, end < 0 ? html.length : end);
    final chapters = <MangaChapter>[];
    final seen = <String>{};
    for (final m in _kDm5ChapterRe.allMatches(scope)) {
      final cid = m.group(1)!;
      if (!seen.add(cid)) continue;
      final name = MangaSource.plain(m.group(2)!);
      chapters.add(
        MangaChapter(
          id: cid,
          name: name.isEmpty ? '第 ${chapters.length + 1} 话' : name,
          url: 'manga:dm5:${brief.id}:$cid',
          index: chapters.length,
        ),
      );
    }
    if (chapters.isEmpty) {
      throw const MangaException(
        MangaErrorKind.parse,
        '动漫屋没有返回目录，可能是付费章节或站点改版',
      );
    }
    final intro = _kDm5DescRe.firstMatch(html)?.group(1);
    return MangaDetail(
      brief: brief,
      intro: MangaSource.plain(intro ?? ''),
      chapters: chapters,
      lastChapter: chapters.last.name,
    );
  }

  @override
  Future<List<MangaPage>> pages(
    MangaDetail detail,
    MangaChapter chapter,
  ) async {
    final chapterUrl = '$base/m${chapter.id}/';
    final r = await fetchHtml(chapterUrl, timeout: const Duration(seconds: 20));
    final cid = _kDm5CidRe.firstMatch(r.body)?.group(1) ?? '';
    final mid = _kDm5MidRe.firstMatch(r.body)?.group(1) ?? '';
    final dt =
        (_kDm5DtDqRe.firstMatch(r.body) ?? _kDm5DtSqRe.firstMatch(r.body))
            ?.group(1) ??
        '';
    final sign =
        (_kDm5SignDqRe.firstMatch(r.body) ??
                _kDm5SignSqRe.firstMatch(r.body))
            ?.group(1) ??
        '';
    final key = _kDm5KeyInputRe.firstMatch(r.body)?.group(1) ?? '';
    final count = int.tryParse(_kDm5CountRe.firstMatch(r.body)?.group(1) ?? '') ?? 0;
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
        _chapterFun(
          cid: cid,
          mid: mid,
          dt: dt,
          sign: sign,
          page: page,
          key: key,
        ),
        referer: chapterUrl,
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

  static String _chapterFun({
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
