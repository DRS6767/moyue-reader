/// 包子漫画（cn.bzmanga.com）图源。
///
/// 用通用 CSS 规则源实现：站点是 AMP SSR 页面，搜索、详情、章节、图片
/// 都能直接从 HTML 取，不需要登录或额外 API。
/// 章节链接是 `/user/page_direct?...`，会 302 到真实章节页。
///
/// 仅供本地个人学习研究。
library;

import '../manga_models.dart';
import 'rule_comic_source.dart';

class BaozimhComicSource extends RuleComicSource {
  BaozimhComicSource()
    : super(
        MangaSourceRule.fromJson(const {
          'id': 'baozimh',
          'name': '包子漫画',
          'baseUrl': 'https://cn.bzmanga.com',
          'searchUrl': 'https://cn.bzmanga.com/search?q={keyword}',
          'searchItem': '.comics-card',
          'searchTitle': 'h3',
          'searchCover': 'amp-img@src',
          'searchLink': 'a@href',
          'detailAuthor': '.comics-detail__author',
          'detailIntro': '.comics-detail__desc',
          'detailStatus': '.tag-list',
          'chapterItem': '.comics-chapters__item',
          'pageImage': 'amp-img.comic-contain__item@data-src',
        }),
      );

  static final RegExp _kVolumeRe = RegExp(r'^第[0-9]+卷$');
  static final RegExp _kChapterNoRe = RegExp(r'^\s*(?:第\s*)?([0-9]+)');

  /// 包子漫画的目录顺序很乱：新话在前、旧话在后，中间还可能断成两段。
  /// 不能简单 reverse，直接按标题里的「第 N 话」数字从小到大排，才保证
  /// 「开始阅读」落到真正的第 1 话（不是最新话，也不是半截的第 417 话）。
  @override
  Future<MangaDetail> detail(MangaBrief brief) async {
    final d = await super.detail(brief);
    final keyed = <({MangaChapter c, int no})>[
      for (final c in d.chapters)
        if (!_kVolumeRe.hasMatch(c.name.trim()))
          (c: c, no: _chapterNo(c.name)),
    ];
    keyed.sort((a, b) {
      final na = a.no;
      final nb = b.no;
      if (na < 0 && nb < 0) return 0;
      if (na < 0) return -1;
      if (nb < 0) return 1;
      return na.compareTo(nb);
    });
    final chapters = <MangaChapter>[
      for (var i = 0; i < keyed.length; i++)
        MangaChapter(
          id: keyed[i].c.id,
          name: keyed[i].c.name,
          url: keyed[i].c.url,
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

  static int _chapterNo(String name) {
    final m = _kChapterNoRe.firstMatch(name);
    return m == null ? -1 : (int.tryParse(m.group(1)!) ?? -1);
  }
}
