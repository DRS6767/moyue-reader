/// 探索（原「推荐」）候选池的硬规则回归：
///   1. 小说只从**正规平台源**搜（盗版采集站一律不进池），且**只留有封面的**；
///   2. 涉黄 / 成人向的条目**不进池**；池子不够就**少推**，不拿别的站补位；
///   3. 漫画从**全部图源随机**搜（不再固定腾讯/快看/包子几个种子），
///      同样只留带封面的，腾讯榜单只作兜底。
///
/// 这几条坏掉时的表现很安静：页面照样有书、照样能点，只是「永远那几本、
/// 永远是盗版采集站、一半是灰底首字占位」——用户不会报错，只会觉得没意思。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:moyue_reader/data/models.dart';
import 'package:moyue_reader/data/source_repo.dart';
import 'package:moyue_reader/manga/manga_models.dart';
import 'package:moyue_reader/manga/manga_repository.dart';
import 'package:moyue_reader/manga/manga_source.dart';
import 'package:moyue_reader/recommend/content_gate.dart';
import 'package:moyue_reader/recommend/explore_loader.dart';
import 'package:moyue_reader/recommend/recommend_repo.dart';

BookSource _src(String name, {String? url}) => BookSource(
  name: name,
  // v1.28.0：候选池只收正规平台源，夹具默认用起点（白名单里的 host）。
  url: url ?? 'https://m.qidian.com',
  searchUrl: 'https://$name.example/search?q={key}',
  enabled: true,
);

Book _book(
  String name, {
  String cover = 'https://img.example/c.jpg',
  String author = '',
  String srcUrl = 'https://m.qidian.com',
  String srcName = '起点',
}) => Book(
  name: name,
  author: author,
  coverUrl: cover,
  bookUrl: '$srcUrl/$name',
  sourceUrl: srcUrl,
  sourceName: srcName,
);

void main() {
  group('探索：只从正规平台随机取样 + 只要带封面', () {
    test('没有封面的书被丢掉', () async {
      final repo = SourceRepo();
      repo.registerBuiltin(_src('a'));
      repo.registerBuiltin(_src('b'));
      final out = await exploreNovels(
        repo,
        seed: 7,
        search: (src, kw) async => [
          _book('无封面', cover: ''),
          _book('有封面'),
        ],
      );
      expect(out, isNotEmpty);
      expect(out.every((b) => b.coverUrl.trim().isNotEmpty), isTrue);
    });

    test('番茄 / 七猫仍在大站梯队，并保住自己的份额', () async {
      // v1.28.0：大站梯队的判据从 `isBigSource`（fanqie/qimao 子串）换成了
      // host 白名单 + 第一梯队（番茄/七猫/起点/QQ阅读），这里钉住「它们仍在」。
      final repo = SourceRepo();
      repo.registerBuiltin(_src('fanqie', url: 'https://fanqienovel.com'));
      repo.registerBuiltin(_src('qimao', url: 'https://www.qimao.com'));
      // 第二梯队：刺猬猫（正规，但不是第一梯队）。
      // **每个源必须用不同 URL** —— `SourceRepo.registerBuiltin` 按 url 去重
      // （见 source_repo.dart:312），十个源写同一个 host 会被并成一条，
      // 池子直接少一大半。用子域区分，host 仍命中白名单。
      for (var i = 0; i < 10; i++) {
        repo.registerBuiltin(_src('n$i', url: 'https://n$i.ciweimao.com'));
      }
      final hitSources = <String>{};
      final out = await exploreNovels(
        repo,
        seed: 3,
        search: (src, kw) async {
          hitSources.add(src.name);
          // 一个词回三条：够把两家的配额（各 kBigShare/2）填满。
          return [
            for (var i = 0; i < 3; i++)
              _book('${src.name}-$kw-$i', srcUrl: src.url, srcName: src.name),
          ];
        },
      );

      expect(hitSources.contains('fanqie'), isTrue, reason: '番茄必须参与');
      expect(hitSources.contains('qimao'), isTrue, reason: '七猫必须参与');
      expect(out.length, kExploreTarget);

      final bigCount = out.where((b) => isBigSource(b.sourceUrl)).length;
      expect(
        bigCount,
        greaterThanOrEqualTo((kBigShare * 0.9).floor()),
        reason: '大站保底 $kBigShare 条，实际只有 $bigCount 条',
      );
      expect(
        bigCount / out.length,
        greaterThan(0.3),
        reason: '大站占比过低，探索页又会退化成小站样本库',
      );
    });

    test('盗版采集站的书不进池', () async {
      // 一个 legit 源 + 一个盗版源，两边都回带封面的书 —— 输出里只能有前者。
      final repo = SourceRepo();
      repo.registerBuiltin(_src('legit', url: 'https://fanqienovel.com'));
      repo.registerBuiltin(
        _src('pirate', url: 'http://23.225.143.232'),
      );
      final out = await exploreNovels(
        repo,
        seed: 13,
        search: (src, kw) async => [
          _book('来自${src.name}的书', srcUrl: src.url, srcName: src.name),
        ],
      );
      expect(out, isNotEmpty);
      expect(
        out.any((b) => b.sourceUrl.contains('23.225.143.232')),
        isFalse,
        reason: '盗版采集站的书不该出现在探索池里',
      );
      expect(out.every((b) => b.sourceUrl.contains('fanqienovel.com')), isTrue);
    });

    test('成人内容不进池，正常书留下', () async {
      final repo = SourceRepo();
      repo.registerBuiltin(_src('legit', url: 'https://www.qimao.com'));
      final out = await exploreNovels(
        repo,
        seed: 17,
        search: (src, kw) async => [
          _book('18禁禁爱', srcUrl: src.url, srcName: src.name),
          _book('凡人修仙传', srcUrl: src.url, srcName: src.name),
        ],
      );
      expect(out.map((b) => b.name), ['凡人修仙传']);
    });

    test('池子不够就少推，不拿别的站补位', () async {
      final repo = SourceRepo();
      repo.registerBuiltin(_src('legit', url: 'https://www.ciweimao.com'));
      final out = await exploreNovels(
        repo,
        seed: 19,
        search: (src, kw) async => [
          _book('一号', srcUrl: src.url),
          _book('二号', srcUrl: src.url),
          _book('三号', srcUrl: src.url),
        ],
      );
      expect(out.length, 3);
    });

    test('两段是交错的，不是「大站在前、其余在后」', () async {
      // 仓库取 24 本是从池子里滑窗口（turn % pool.length）。若池子分成前后
      // 两截，窗口一滑就整页只剩一批 —— 这是交错存在的唯一理由。
      final repo = SourceRepo();
      repo.registerBuiltin(_src('fanqie', url: 'https://fanqienovel.com'));
      repo.registerBuiltin(_src('qimao', url: 'https://www.qimao.com'));
      for (var i = 0; i < 10; i++) {
        repo.registerBuiltin(_src('n$i', url: 'https://www.ciweimao.com'));
      }
      final out = await exploreNovels(
        repo,
        seed: 5,
        search: (src, kw) async => [
          for (var i = 0; i < 3; i++)
            _book('${src.name}-$kw-$i', srcUrl: src.url, srcName: src.name),
        ],
      );

      var longestSmallRun = 0;
      var run = 0;
      for (final b in out) {
        if (isBigSource(b.sourceUrl)) {
          run = 0;
        } else {
          run++;
          if (run > longestSmallRun) longestSmallRun = run;
        }
      }
      // 中小源 16 条、大站 14 条，理想交错下连续小源不超过 2 条；
      // 给到 4 是留余地（配额没填满时队列尾会剩一小段）。
      expect(
        longestSmallRun,
        lessThanOrEqualTo(4),
        reason: '连续 $longestSmallRun 条都来自中小源，说明两段没有交错',
      );
    });

    test('没作者的书只当备胎（有作者的优先）', () async {
      // 用第二梯队源（刺猬猫）才有「备胎」这条路径：第一梯队是保底来源，
      // 它只收有作者的；第二梯队补位时没作者的书先留着当备胎。
      final repo = SourceRepo();
      repo.registerBuiltin(_src('a', url: 'https://www.ciweimao.com'));
      repo.registerBuiltin(_src('b', url: 'https://s.sfacg.com'));
      final out = await exploreNovels(
        repo,
        seed: 9,
        search: (src, kw) async => [
          _book('无名-$kw', srcUrl: src.url),
          _book('有名-$kw', author: '某作者', srcUrl: src.url),
        ],
      );
      expect(out, isNotEmpty);
      expect(
        out.first.author.trim().isNotEmpty,
        isTrue,
        reason: '正位该先给有作者的书',
      );
    });

    test('全是没作者的书时也能凑出结果（备胎兜底）', () async {
      final repo = SourceRepo();
      repo.registerBuiltin(_src('a'));
      final out = await exploreNovels(
        repo,
        seed: 11,
        search: (src, kw) async => [_book('无名-$kw', srcUrl: src.url)],
      );
      expect(out, isNotEmpty, reason: '没有作者就空手而归，探索页会一片空白');
    });

    test('isBigSource 认第一梯队的四家 host，且大小写不敏感', () {
      expect(isBigSource('https://fanqienovel.com'), isTrue);
      expect(isBigSource('https://QIMao.com'), isTrue);
      expect(isBigSource('https://www.qimao.com'), isTrue);
      expect(isBigSource('https://m.qidian.com'), isTrue);
      expect(isBigSource('https://book.qq.com'), isTrue);
      // 第二梯队与盗版站都不算「大站」。
      expect(isBigSource('https://www.ciweimao.com'), isFalse);
      expect(isBigSource('https://biquge.example'), isFalse);
      expect(isBigSource(''), isFalse);
    });

    test('去重：同一本书被多个源搜到只留一条', () async {
      final repo = SourceRepo();
      repo.registerBuiltin(_src('a'));
      final same = _book('重复');
      final out = await exploreNovels(
        repo,
        seed: 1,
        search: (src, kw) async => [same, same],
      );
      expect(out.where((b) => b.name == '重复').length, 1);
    });

    test('没有可搜索书源时返回空，不抛异常', () async {
      expect(await exploreNovels(SourceRepo(), seed: 1), isEmpty);
    });

    test('只有盗版源可搜时返回空，不降级取样', () async {
      final repo = SourceRepo();
      repo.registerBuiltin(_src('pirate', url: 'http://www.xs5200.com/'));
      final out = await exploreNovels(
        repo,
        seed: 1,
        search: (src, kw) async => [_book('盗版书', srcUrl: src.url)],
      );
      expect(out, isEmpty);
    });
  });

  group('探索：漫画随机平台 + 只要带封面', () {
    test('会从所有图源搜，且丢掉没有封面的', () async {
      final mangaRepo = MangaRepository();
      // 清掉全部真实图源（否则会真联网），只留一个可控的假源。
      mangaRepo.sources
        ..clear()
        ..['fake'] = _FakeMangaSource();
      final recommend = RecommendRepository(
        mangaRepo: mangaRepo,
        loadNovels: () async => const [],
      );
      final out = await recommend.loadMangaForTest();
      expect(out, isNotEmpty);
      expect(out.every((b) => b.cover.trim().isNotEmpty), isTrue);
      expect(out.any((b) => b.sourceId == 'fake'), isTrue);
      expect(out.any((b) => b.title.startsWith('无封面')), isFalse,
          reason: '没有封面的作品不该进候选池');
    });

    test('漫画标题涉黄的不进池', () async {
      final mangaRepo = MangaRepository();
      mangaRepo.sources
        ..clear()
        ..['fake'] = _FakeMangaSource();
      final recommend = RecommendRepository(
        mangaRepo: mangaRepo,
        loadNovels: () async => const [],
      );
      final out = await recommend.loadMangaForTest();
      expect(out.any((b) => b.title.contains('18禁')), isFalse);
    });
  });

  group('RecommendRepository：小说池的最终闸门', () {
    test('注入的池子里混进盗版书时，仓库层也要滤掉', () async {
      final repo = RecommendRepository(
        mangaRepo: MangaRepository(),
        loadNovels: () async => [
          _book('正规书'),
          _book('盗版书', srcUrl: 'http://23.225.143.232', srcName: '自动配源'),
        ],
      );
      await repo.refreshNovels();
      expect(repo.novels.map((c) => c.title), ['正规书']);
    });
  });
}

/// 假图源：搜索永远回三条（一条有封面、一条没有、一条涉黄有封面），榜单空。
class _FakeMangaSource extends MangaSource {
  @override
  String get id => 'fake';
  @override
  String get name => '假源';
  @override
  String get baseUrl => 'https://fake.example';
  @override
  bool get canSearch => true;

  @override
  Future<List<MangaBrief>> search(String keyword) async => [
    MangaBrief(
      id: 'ok',
      title: '有封面$keyword',
      cover: 'https://fake.example/c.jpg',
      sourceId: id,
      url: 'https://fake.example/ok',
    ),
    MangaBrief(
      id: 'no',
      title: '无封面$keyword',
      cover: '',
      sourceId: id,
      url: 'https://fake.example/no',
    ),
    MangaBrief(
      id: 'adult',
      title: '18禁$keyword',
      cover: 'https://fake.example/a.jpg',
      sourceId: id,
      url: 'https://fake.example/adult',
    ),
  ];

  @override
  Future<List<MangaBrief>> ranking() async => const [];

  @override
  Future<MangaDetail> detail(MangaBrief brief) => throw UnimplementedError();

  @override
  Future<List<MangaPage>> pages(MangaDetail detail, MangaChapter chapter) =>
      throw UnimplementedError();
}