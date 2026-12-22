/// 探索页的两个候选池加载器：**只从正规平台取样 + 过成人内容闸**。
///
/// 【v1.28.0 口径：正规平台 + 成人内容闸，不再从盗版采集站取样】
/// 用户原话：「识别哪些的 18 禁的，不要出现在推荐页中……推荐干脆只能推正规
/// 平台的书」。所以现在口径只有一句：**进入候选池的每一条，都必须来自正规
/// 平台（白名单见 `content_gate.dart`），并且过成人内容闸**。
///
/// 以前的问题有两层：
///   1. 番茄的榜单接口要逐本开书籍页二次抓取（每本一次 HTTP + 字体混淆解码），
///      一轮 48 本 = 几十次请求，慢且容易半路失败；
///   2. 于是 v1.26.38 改成「大站保底 + 中小源补充」，但「中小源」实际是
///      `assets/sources_live.json` 里那 58 条 biquge 镜像 / 纯 IP / `.info`
///      野域名 —— 探索页的书名全靠采集站，成人向标题也就跟着进来了。
///
/// 现在的分桶（都必须是 legit 源）：
///   · **第一梯队**（番茄 / 七猫 / 起点 / QQ阅读）：内容审核规范、封面与评分
///     齐全，保底占 [kBigShare] 条，每站多给几个关键词；
///   · **第二梯队**（刺猬猫 / 飞卢 / SF / 17K / 轻小说 / 文库等其它正规站）：
///     补满剩下的位置。其中最优先的是 assets 里的**规则源**（便宜），
///     之后才是 goSite 适配器源（专用接口、单本抓取代价高，每个源只发 1 个词）。
///
/// **池子不够就少推**：`target` 是上限不是指标，返回少于 [kExploreTarget]
/// 是合法结果 —— 宁可少推，也不拿盗版站的书补位。
///
/// 两段按比例**交错**排进池子，而不是「大站全在前、其它全在后」：仓库取 24 本
/// 时是从池子里按 `turn` 滑一个窗口（见 `RecommendRepository._pickNext`），
/// 如果池子分成前后两截，窗口滑到后半截时整页就只剩第二梯队了。
library;

import 'dart:math';

import '../data/adult_gate.dart';
import '../data/models.dart';
import '../data/source_repo.dart';
import 'content_gate.dart';

/// 探索页一次要凑多少条候选（仓库再从中挑 24 本）。这是**上限**，不是指标。
const int kExploreTarget = 30;

/// 第一梯队（番茄 / 七猫 / 起点 / QQ阅读）在候选池里保底占多少条。
///
/// 池子 30 条、仓库取 24 条 → 24 条里大约 11 条来自第一梯队（约 46%）。
/// 不再往上调的原因：探索页的价值一半在「发现没见过的书」，全是榜首
/// 那几本就变成「首页热榜」，用户已经在别处看过十遍了。
const int kBigShare = 14;

/// 第一梯队（番茄 / 七猫 / 起点 / QQ阅读）的 host。
///
/// 这四家各有专用接口（签名 / 字体混淆 / 正文 AES），和普通 HTML 规则源不是
/// 一条链路，所以按 URL 判而不是按 name —— 用户可能把源改名。
const List<String> kBigSourceHosts = <String>[
  'fanqienovel.com',
  'qimao.com',
  'qidian.com',
  'book.qq.com',
  'reader.qq.com',
];

/// 这个源是不是第一梯队的大站。
///
/// 按 **host** 判（相等或以 `.条目` 结尾），不是 `contains('fanqie')` ——
/// 后者会把 `fanqie-pirate.xyz` 也算成大站。大小写不敏感。
bool isBigSource(String url) {
  final raw = url.trim();
  if (raw.isEmpty) return false;
  var host = Uri.tryParse(raw)?.host ?? '';
  if (host.isEmpty) host = raw.split('/').first;
  host = host.toLowerCase();
  for (final h in kBigSourceHosts) {
    if (host == h || host.endsWith('.$h')) return true;
  }
  return false;
}

/// 随机书源检索用的关键词池。
///
/// 覆盖玄幻 / 都市 / 言情 / 悬疑 / 科幻等大类，单个源搜「玄幻」能出几十条，
/// 洗牌后取前几条，不同源命中完全不同的书 —— 正好是「随机一点」要的效果。
const List<String> kExploreKeywords = <String>[
  '玄幻',
  '修真',
  '都市',
  '言情',
  '悬疑',
  '科幻',
  '历史',
  '穿越',
  '重生',
  '网游',
  '校园',
  '仙侠',
  '武侠',
  '异能',
  '末世',
  '无限',
  '总裁',
  '甜宠',
  '宫斗',
  '推理',
  '灵异',
  '青春',
  '军事',
  '竞技',
];

/// 一次探索最多摸几个第二梯队源。太多 → 一轮几十个请求、慢且容易撞限流；
/// 太少 → 又是那几家。6~8 个在「够杂」和「够快」之间。
const int _novelSourceFanout = 7;

/// 每个第二梯队的**规则源**发几个关键词。每个词只取前几条，避免单源刷屏。
const int _keywordsPerSource = 2;

/// 第二梯队里的 **goSite 适配器源**每站只发 1 个词。
///
/// 它们走的是 go-novel-dl 的专用接口，单本抓取还要二次开详情页，代价明显
/// 高于普通规则源；发多了会把一轮探索拖成十几秒。
const int _goSiteKeywordsPerSource = 1;

/// 第一梯队每站发几个关键词。给得比第二梯队多：它们是保底来源，
/// 两三个词常常凑不满 [kBigShare]（番茄单次搜索约 10~20 条，七猫更少）。
const int _bigKeywordsPerSource = 4;

/// 一次探索可注入的搜索函数（默认 `repo.searchOne`）。测试用假数据替换，
/// 免得为了验「只留正规站 + 非成人」这条规则真去联网。
typedef ExploreSearch = Future<List<Book>> Function(
  BookSource src,
  String keyword,
);

/// 从正规平台源里抽一批**有封面、非成人**的书。
///
/// [seed] 固定时结果可复现，便于测试。
/// [search] 不传时走 [SourceRepo.searchOne]。
Future<List<Book>> exploreNovels(
  SourceRepo repo, {
  int target = kExploreTarget,
  int seed = 0,
  Random? rng,
  ExploreSearch? search,
}) async {
  final doSearch = search ?? repo.searchOne;

  // 只留正规平台源：盗版采集站一律不进池。
  // 注意**不再** `where((s) => s.goSite.isEmpty)` —— 放开后 goSite 适配器
  // （起点 / 刺猬猫 / 飞卢 / SF / 轻小说 / 文库…）才能进来，否则池子里
  // 就只剩番茄 / 七猫两家。
  final legit = repo.enabled
      .where(
        (s) =>
            !s.isAdult && isLegitPlatform(s.url, sourceName: s.name),
      )
      .toList();
  if (legit.isEmpty) return const [];

  final big = legit.where((s) => isBigSource(s.url)).toList();
  final others = legit.where((s) => !isBigSource(s.url)).toList();

  final random = rng ?? Random(seed == 0 ? DateTime.now().microsecond : seed);
  final keywords = List<String>.from(kExploreKeywords)..shuffle(random);

  final seen = <String>{};

  /// 一个源跑若干个词，把结果分别放进 [into]（合格）和 [spare]（备胎）。
  ///
  /// 返回时 [into] 最多 [limit] 条；[spare] 不设上限（它是兜底，只在
  /// 合格的不够时才被取用）。去重键是「源 + 书 URL」，同一本书被多个源
  /// 搜到只留先到的那个。
  ///
  /// **每一条都必须过 [recommendAllowed]**：盗版源的书、成人内容、无封面、
  /// 明显不是书（漫画 / 资源 / 下载页）全部丢弃。备胎也要过 —— 备胎只是
  /// 「没作者的 legit 书」，绝不是盗版书的替补席。
  Future<void> run(
    BookSource src,
    int kwCount,
    int limit,
    List<Book> into, {
    List<Book>? spare,
  }) async {
    final start = random.nextInt(keywords.length);
    for (var i = 0; i < kwCount; i++) {
      if (into.length >= limit) break;
      final kw = keywords[(start + i) % keywords.length];
      try {
        final list = await doSearch(src, kw);
        for (final b in list) {
          if (into.length >= limit) break;
          if (!recommendAllowed(b, sourceUrl: src.url, sourceName: src.name)) {
            continue;
          }
          final id = '${b.sourceUrl}|${b.bookUrl}';
          if (!seen.add(id)) continue;
          // 没作者的书先不占正位：卡片上光秃秃的一行字，点进去也可能没有正文。
          // 作为备胎留着，正位不够时再上。
          if (spare != null && b.author.trim().isEmpty) {
            if (spare.length < limit) spare.add(b);
            continue;
          }
          into.add(b);
        }
      } catch (_) {
        // 单个源 / 单个词失败无所谓：还有别的源在跑。
      }
    }
  }

  // ---- 第一梯队：番茄 / 七猫 / 起点 / QQ阅读 保底 ----
  //
  // 每家先收进**自己的**桶里（上限 [perBig]），再轮流取出来合并：
  // 共用一个桶的话，先跑完的那家会把 14 个位置全占掉，另一家判定「已满」
  // 直接收工 —— 那就等于只提了一家。
  final bigOut = <Book>[];
  if (big.isNotEmpty) {
    final perBig = (kBigShare / big.length).ceil();
    final buckets = await Future.wait([
      for (final s in big)
        () async {
          final bucket = <Book>[];
          await run(s, _bigKeywordsPerSource, perBig, bucket);
          return bucket;
        }(),
    ]);
    // 轮流取：第 1 家第 1 条、第 2 家第 1 条、第 1 家第 2 条……
    for (var i = 0; i < perBig && bigOut.length < kBigShare; i++) {
      for (final b in buckets) {
        if (i < b.length && bigOut.length < kBigShare) {
          bigOut.add(b[i]);
        }
      }
    }
  }

  // ---- 第二梯队：其它正规站补满剩下的位置 ----
  //
  // 顺序有讲究：**先便宜的规则源，再贵的 goSite 适配器**。规则源一次 HTTP
  // 就能出一页；goSite 要开详情页二次抓取，池子填满了就不该再去摸它们。
  final rest = <Book>[];
  final restLimit = (target - bigOut.length).clamp(0, target);
  if (restLimit > 0 && others.isNotEmpty) {
    final ruleSources = others.where((s) => s.goSite.isEmpty).toList()
      ..shuffle(random);
    final goSources = others.where((s) => s.goSite.isNotEmpty).toList()
      ..shuffle(random);
    final picked = <BookSource>[
      ...ruleSources.take(_novelSourceFanout),
      ...goSources.take(_novelSourceFanout),
    ];
    final spare = <Book>[];
    for (final s in picked) {
      if (rest.length >= restLimit) break;
      await run(
        s,
        s.goSite.isEmpty ? _keywordsPerSource : _goSiteKeywordsPerSource,
        restLimit,
        rest,
        spare: spare,
      );
    }
    // 补不满时用备胎（备胎同样过了 recommendAllowed，是 legit 书）。
    // 仍然不够就**少推** —— 不拿盗版 / 成人内容填格子。
    if (rest.length < restLimit) {
      rest.addAll(spare.take(restLimit - rest.length));
    }
  }

  // ---- 按比例交错，避免池子分成「第一梯队前半截 / 第二梯队后半截」 ----
  return _weave(bigOut, rest);
}

/// 把两段按各自长度均匀交错：第一梯队 14 条 + 第二梯队 16 条 → 大约 7:8 交替。
///
/// 不用 `List.shuffle` 混合：那样连续多条可能全来自同一段，滑动窗口
/// 取 24 条时比例会跟着抖。按比例插空是确定性的，任何长度都能保持配比。
List<Book> _weave(List<Book> big, List<Book> rest) {
  if (big.isEmpty) return rest;
  if (rest.isEmpty) return big;
  final out = <Book>[];
  final total = big.length + rest.length;
  var bi = 0;
  var ri = 0;
  for (var i = 0; i < total; i++) {
    // 目标：走到第 i 个位置时，大站应该已经放了 i*big/total 条。
    final wantBig = (i * big.length / total).floor();
    if (bi < big.length && (bi <= wantBig || ri >= rest.length)) {
      out.add(big[bi++]);
    } else {
      out.add(rest[ri++]);
    }
  }
  return out;
}
