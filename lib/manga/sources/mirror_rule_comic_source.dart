/// 镜像站规则族：瓜子 / 松子 / 榛果 / 火龙果漫画。
///
/// 这几个站共用同一套页面模板（同一作品、同一套章节数据，只换域名和图床），
/// 所以统一用 [RuleComicSource] 的选择器规则描述，不各写一份解析器。
/// 唯一共性差异：详情页章节列表是「最新在前」，而阅读器约定「第 1 话在前」，
/// 因此由 [ReversedRuleComicSource] 统一反转并重建 index。
///
/// 实测（2026-12-16，桌面 UA，无需登录/Cookie）：
///   · 瓜子 guazimanhua.com    搜索 /category.php?keyword=，章节 /chapter.php?id=
///   · 松子 songzimanhua.com   搜索 /search/?q=，章节 `/read/<id>/`
///   · 榛果 hazelmaka.com      搜索 /list/?keyword=，章节 `/chapter/<id>/`
///   · 火龙果 hlgmh.com        搜索 /search?keyword=，章节 `/chapter/<slug>`
/// 图床都校验站点 Referer；默认 imageHeaders 用 baseUrl 作 Referer 即可。
library;

import '../manga_models.dart';
import 'rule_comic_source.dart';

/// 规则源 + 章节倒序修正：把站点「最新在前」的目录翻转成「第 1 话在前」。
class ReversedRuleComicSource extends RuleComicSource {
  ReversedRuleComicSource(super.rule);

  @override
  Future<MangaDetail> detail(MangaBrief brief) async {
    return reverseNewestFirstDetail(await super.detail(brief));
  }
}

/// 把「最新章节在前」的目录翻成「第 1 话在前」，保持最新章名不变。
MangaDetail reverseNewestFirstDetail(MangaDetail d) {
  if (d.chapters.length < 2) return d;
  final newest = d.chapters.first.name;
  final ordered = d.chapters.reversed.toList(growable: false);
  final chapters = <MangaChapter>[
    for (var i = 0; i < ordered.length; i++)
      MangaChapter(
        id: ordered[i].id,
        name: ordered[i].name,
        url: ordered[i].url,
        index: i,
      ),
  ];
  return MangaDetail(
    brief: MangaBrief(
      id: d.brief.id,
      title: d.brief.title,
      cover: d.brief.cover,
      latest: newest,
      sourceId: d.brief.sourceId,
      url: d.brief.url,
    ),
    author: d.author,
    intro: d.intro,
    categories: d.categories,
    status: d.status,
    lastChapter: newest,
    chapters: chapters,
  );
}

/// 瓜子漫画。
class GuaziComicSource extends ReversedRuleComicSource {
  GuaziComicSource()
    : super(
        MangaSourceRule.fromJson(const {
          'id': 'guazi',
          'name': '瓜子漫画',
          'baseUrl': 'https://www.guazimanhua.com',
          'searchUrl': 'https://www.guazimanhua.com/category.php?keyword={keyword}',
          'searchItem': 'article.card',
          'searchTitle': 'h3 a',
          'searchCover': 'img.cover@src',
          'searchLink': 'h3 a@href',
          'detailCover': 'img.cinema-cover@src',
          'detailAuthor': '.cinema-strip b',
          'detailIntro': '.cinema-info p',
          'detailStatus': '.meta span.badge',
          'chapterItem': '.mobile-chapter-grid a',
          'pageImage': 'img.reading-image@src',
        }),
      );
}

/// 松子漫画。
class SongziComicSource extends ReversedRuleComicSource {
  SongziComicSource()
    : super(
        MangaSourceRule.fromJson(const {
          'id': 'songzi',
          'name': '松子漫画',
          'baseUrl': 'https://songzimanhua.com',
          'searchUrl': 'https://songzimanhua.com/search/?q={keyword}',
          'searchItem': 'a.comic-card',
          'searchTitle': 'strong',
          'searchCover': 'img@src',
          'searchLink': '@href',
          'detailCover': 'img[alt\$="封面"]@src',
          'detailAuthor': '.detail-author-line a',
          'detailIntro': 'p.intro',
          'detailStatus': '[data-detail-status]',
          'chapterItem': '#all-chapters a',
          'pageImage': 'img.reader-page-image@src',
        }),
      );
}

/// 榛果漫画。
class HazelComicSource extends ReversedRuleComicSource {
  HazelComicSource()
    : super(
        MangaSourceRule.fromJson(const {
          'id': 'hazel',
          'name': '榛果漫画',
          'baseUrl': 'https://hazelmaka.com',
          'searchUrl': 'https://hazelmaka.com/list/?keyword={keyword}',
          'searchItem': 'article.issue-card',
          'searchTitle': 'h3 a',
          'searchCover': 'a.cover-link img@src',
          'searchLink': 'h3 a@href',
          'detailCover': 'img.detail-cover@src',
          'detailAuthor': '.detail-meta dd',
          'detailIntro': '.detail-desc',
          'chapterItem': '.chapter-list a',
          'pageImage': 'img[data-reader-page]@src',
        }),
      );
}

/// 火龙果漫画。
class HlgComicSource extends ReversedRuleComicSource {
  HlgComicSource()
    : super(
        MangaSourceRule.fromJson(const {
          'id': 'hlg',
          'name': '火龙果漫画',
          'baseUrl': 'https://hlgmh.com',
          'searchUrl': 'https://hlgmh.com/search?keyword={keyword}',
          'searchItem': 'article.search-result-card',
          'searchTitle': 'h2 a',
          'searchCover': 'img@src|data-src',
          'searchLink': 'h2 a@href',
          'detailAuthor': '.comic-author a',
          'detailIntro': '.comic-summary-v2',
          'detailStatus': '.comic-meta-v2 a[data-comic-filter="status"]',
          'chapterItem': '.chapter-grid-v2 a',
          // 章节图是站内相对路径，parsePageHtml 会按章节页 URL 补全
          'pageImage': 'img.reader-page-image@src',
        }),
      );
}

/// 漫画之家（manhuagui.cc，与内置 manhuagui.com 不是同一站）。
/// 章节图里混有推荐位封面图，用 :not 排除 data-src 含 /cover/ 的图片。
class ManhuaguiCcComicSource extends ReversedRuleComicSource {
  ManhuaguiCcComicSource()
    : super(
        MangaSourceRule.fromJson(const {
          'id': 'mhguicc',
          'name': '漫画之家',
          'baseUrl': 'https://manhuagui.cc',
          'searchUrl': 'https://manhuagui.cc/search?q={keyword}',
          'searchItem': 'a.comics-card',
          'searchTitle': 'p.title',
          'searchCover': 'img@src',
          'searchLink': '@href',
          'detailCover': '.cover-wrapper img@src',
          'detailAuthor': '.meta-item b',
          'detailIntro': '.summary',
          'detailStatus': '.meta-item + .meta-item b',
          'chapterItem': 'a.chapter-item',
          'pageImage':
              '#reader-container img:not([data-src*="/cover/"])@data-src|src',
        }),
      );
}
