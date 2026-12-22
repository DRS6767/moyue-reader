/// 禁漫（JMComic）官方 App API 图源（仅限成年人，默认锁定）。
///
/// 协议从 APK 1.8.2 的 assets/index.android.bundle 还原，实现见
/// [JmApi]。与另一条「禁漫大王」网页源（jmdw）不同，这条走官方
/// JSON API：搜索/详情/章节列表都是结构化数据，图片 CDN 为
/// `img_host/media/photos/<chapterId>/<文件名>`。
library;

import '../../data/jm_api.dart';
import '../../data/jm_native.dart';
import '../manga_models.dart';
import '../manga_rating.dart';
import '../manga_source.dart';

class JmComicSource extends MangaSource {
  @override
  String get id => 'jm';

  @override
  String get name => '禁漫(JM)';

  @override
  String get baseUrl => 'https://www.cdnutc.club';

  @override
  MangaAgeRating get ageRating => MangaAgeRating.adult;

  @override
  bool get canSearch => true;

  void _ensureGate() {
    if (!JmApi.instance.gateEnabled) {
      throw const MangaException(
        MangaErrorKind.unknown,
        '成人模式未开启，请先在设置中开启',
      );
    }
  }

  @override
  Future<List<MangaBrief>> search(String keyword) async {
    _ensureGate();
    final kw = keyword.trim();
    if (kw.isEmpty) return const <MangaBrief>[];
    await JmApi.instance.ensureSetting();
    final list = await JmApi.instance.search(kw);
    return <MangaBrief>[
      for (final a in list)
        MangaBrief(
          id: a.id,
          title: a.name,
          cover: a.cover,
          latest: a.category,
          sourceId: id,
          url: '${JmApi.instance.base}/album/${a.id}',
          updateAt: a.updateAt,
        ),
    ];
  }

  @override
  Future<MangaDetail> detail(MangaBrief brief) async {
    _ensureGate();
    await JmApi.instance.ensureSetting();
    final al = await JmApi.instance.album(brief.id);
    final chapters = <MangaChapter>[];
    if (al.series.isNotEmpty) {
      for (var i = 0; i < al.series.length; i++) {
        final c = al.series[i];
        chapters.add(
          MangaChapter(
            id: c.id,
            name: c.name.isEmpty ? '第 ${i + 1} 话' : c.name,
            url: 'manga:$id:${al.id}:${c.id}',
            index: i,
          ),
        );
      }
    } else {
      chapters.add(
        MangaChapter(
          id: al.id,
          name: al.name.isEmpty ? brief.title : al.name,
          url: 'manga:$id:${al.id}:${al.id}',
          index: 0,
        ),
      );
    }

    final introParts = <String>[];
    if (al.description.trim().isNotEmpty) introParts.add(al.description.trim());
    if (al.tags.isNotEmpty) introParts.add('标签：${al.tags.join(' / ')}');
    if (al.works.isNotEmpty) introParts.add('作品：${al.works.join(' / ')}');
    if (al.actors.isNotEmpty) introParts.add('角色：${al.actors.join(' / ')}');
    introParts.add('浏览 ${al.views} · 点赞 ${al.likes} · 评论 ${al.comments}');

    return MangaDetail(
      brief: MangaBrief(
        id: al.id,
        title: al.name.isEmpty ? brief.title : al.name,
        cover: JmApi.instance.albumCover(al.id),
        latest: chapters.isEmpty ? '' : chapters.last.name,
        sourceId: id,
        url: '${JmApi.instance.base}/album/${al.id}',
      ),
      author: al.authors.join(' / '),
      intro: introParts.join('\n'),
      categories: al.tags.join(' '),
      tags: al.tags,
      status: '',
      lastChapter: chapters.isEmpty ? '' : chapters.last.name,
      chapters: chapters,
      likeCount: al.likes,
      commentCount: al.comments,
      liked: al.liked,
      isFavorite: al.isFavorite,
      seriesId: al.seriesId,
    );
  }

  @override
  Future<List<MangaPage>> pages(
    MangaDetail detail,
    MangaChapter chapter,
  ) async {
    _ensureGate();
    await JmApi.instance.ensureSetting();
    final cid = chapter.id.isNotEmpty ? chapter.id : detail.id;
    final data = await JmApi.instance.chapter(cid);
    if (data.images.isEmpty) {
      throw const MangaException(MangaErrorKind.notFound, '这一话没有图片');
    }
    final scramble = await JmApi.instance.scrambleId(cid);
    // 条带数算法用的是本子（album）ID，不是章节（series/chapter）ID。
    final aid = int.tryParse(detail.id) ?? 0;
    // 章内图片条带数一次性 Rust 批量 MD5（>=268850 且图片较多时才有收益）。
    final batch = aid >= 268850 && data.images.length >= 8
        ? nativeJmScrambleNums(scramble, aid, data.images)
        : null;
    final out = <MangaPage>[];
    for (var i = 0; i < data.images.length; i++) {
      final filename = data.images[i];
      final num = batch != null && i < batch.length
          ? batch[i]
          : jmScrambleNum(scramble, aid, filename);
      final url = JmApi.instance.imageUrl(cid, filename);
      out.add(
        MangaPage(
          url: num > 1 ? '$url#jms=$num' : url,
          width: 0,
          height: 0,
        ),
      );
    }
    return out;
  }

  @override
  Map<String, String> imageHeaders(String imageUrl, {String chapterUrl = ''}) {
    return <String, String>{
      'User-Agent': kJmUserAgent,
      'Referer': '${JmApi.instance.base}/',
      'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8',
    };
  }
}
