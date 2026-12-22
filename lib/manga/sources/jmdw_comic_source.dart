/// 禁漫大王（jmdw7.com）图源。
///
/// 【为什么它不是一条 JSON 规则源】
/// 这个站的搜索不是 GET 一个带参数的地址，而是 `POST /cata.php`，
/// 表单字段就一个 `key`。JSON 规则源的 [RuleComicSource.search] 只会拼
/// GET 地址，所以只能覆写 [search] 自己发 POST；详情、章节、取图这三步
/// 都是普通 HTML，继续复用规则源那套解析（少写三份重复代码）。
///
/// 实测（2026-12-10）：
///   · `POST /cata.php  key=幼惑` → 200，`div.lists-content ul li` 一条；
///   · 不需要 Cookie、不需要登录，只带 UA + Referer 即可；
///   · 详情页章节在 `div.playlist li a`，第一条是「开始阅读」（重复指向第 1 话）；
///   · 章节页图片在 `img[data-index]`，真地址在 `data-src`，
///     图片 CDN `img.nnpic.xyz` 不校验 Referer。
///
/// 域名会变（jmdw6.org 已 301 到 jmdw7.com），所以搜索里挂了一串备用域名，
/// 主域名连不上就依次试下一个。
library;

import '../../data/net.dart';
import '../manga_models.dart';
import '../manga_rating.dart';
import '../manga_source.dart';
import 'rule_comic_source.dart';

class JmdwComicSource extends RuleComicSource {
  JmdwComicSource()
    : super(
        MangaSourceRule.fromJson(const {
          'id': 'jmdw',
          'name': '禁漫大王',
          'baseUrl': 'https://jmdw7.com',
          // 这个字段只用来让 canSearch 为 true；真正的请求由下面的
          // search() 覆写发出（POST，不走这条 GET 模板）。
          'searchUrl': 'https://jmdw7.com/cata.php',
          'searchItem': '.lists-content ul li',
          // 书名的 title 属性比正文文本干净（正文里带换行与制表符）
          'searchTitle': 'h2 a@title',
          'searchCover': 'img.lazy@data-original',
          'searchLink': 'a.thumbnail@href',
          'detailCover': 'header.product-header img@data-original',
          'detailAuthor': '.product-excerpt span',
          'chapterItem': '.playlist li a',
          'pageImage': 'img[data-index]@data-src',
        }),
      );

  @override
  MangaAgeRating get ageRating => MangaAgeRating.adult;

  /// 主域名连不上时依次尝试的备用地址。
  /// 这类站换域名很勤，写死一个就等于「今天能用、下月打不开」。
  static const List<String> _hosts = ['https://jmdw7.com', 'https://jmdw6.org'];

  static final RegExp _kSpaceRe = RegExp(r'\s');
  static final RegExp _kChapterNoRe = RegExp(r'第\s*([0-9]+)\s*[话話]');

  @override
  Future<List<MangaBrief>> search(String keyword) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return const [];

    final errors = <String>[];
    for (final host in _hosts) {
      try {
        final r = await Net.postForm(
          '$host/cata.php',
          {'key': kw},
          referer: '$host/',
          ua: kMangaUserAgent,
          headers: const {'Accept-Language': 'zh-CN,zh;q=0.9'},
          timeout: const Duration(seconds: 18),
        );
        if (r.status >= 400) {
          errors.add('$host → HTTP ${r.status}');
          continue;
        }
        final list = parseSearchHtml(r.body, rule);
        // 搜索页命中 0 条是正常结果（这本书站里没有），不该当故障去换域名。
        return list;
      } catch (e) {
        errors.add('$host → $e');
      }
    }
    throw MangaException(
      MangaErrorKind.network,
      '禁漫大王连不上（主站可能在换域名）',
      errors.join('\n'),
    );
  }

  /// 详情页目录里第一条是「开始阅读」，指向第 1 话。
  /// 留着他会让第 1 话在目录里出现两次，阅读器的「上一话/下一话」在
  /// 开头两话之间来回跳。
  @override
  Future<MangaDetail> detail(MangaBrief brief) async {
    final d = await super.detail(brief);
    final list = <MangaChapter>[
      for (final c in d.chapters)
        if (c.name.trim().isNotEmpty &&
            c.name.replaceAll(_kSpaceRe, '') != '开始阅读')
          c,
    ];

    // 【带原始下标的排序，不是直接 sort】
    // Dart 的 List.sort 不稳定：解析不出的章（番外、上/下篇）拿到的序号是
    // -1，两条 -1 之间谁的先后是不确定的，每次打开目录顺序都可能不一样。
    // 挂上原下标做次级键，无编号的按站点给的原始顺序排、并且排在编号章之后
    // （「番外」「后记」这类通常就在最后）。
    final keyed = <({int no, int idx, MangaChapter chapter})>[
      for (var i = 0; i < list.length; i++)
        (no: _chapterNo(list[i].name), idx: i, chapter: list[i]),
    ];
    keyed.sort((a, b) {
      final na = a.no;
      final nb = b.no;
      if (na >= 0 && nb >= 0 && na != nb) return na.compareTo(nb);
      if (na >= 0 && nb < 0) return -1;
      if (na < 0 && nb >= 0) return 1;
      return a.idx.compareTo(b.idx);
    });

    final chapters = <MangaChapter>[
      for (var i = 0; i < keyed.length; i++)
        MangaChapter(
          id: keyed[i].chapter.id,
          name: keyed[i].chapter.name,
          url: keyed[i].chapter.url,
          index: i,
        ),
    ];
    return MangaDetail(
      brief: d.brief,
      author: d.author,
      intro: d.intro,
      categories: d.categories,
      status: d.status,
      lastChapter: chapters.isEmpty ? d.lastChapter : chapters.last.name,
      chapters: chapters,
    );
  }

  /// 【必须同时认简繁两种「话」】这个站的翻译组不统一，同一本漫画里
  /// 一半是「第7话」一半是「第19話」。只认简体的话，繁体那批全被判成
  /// 「无序号」，排序时被扔到 -1 那一档，目录就变成「第19話」打头、
  /// 「第7话」垫底 —— 看起来像站点目录坏了，其实是解析器只认一半字。
  static int _chapterNo(String name) {
    final m = _kChapterNoRe.firstMatch(name);
    return m == null ? -1 : (int.tryParse(m.group(1)!) ?? -1);
  }
}
