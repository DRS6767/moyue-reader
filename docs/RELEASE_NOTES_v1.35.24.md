# 耄耋阅读 v1.35.24（versionCode 500）

## 一、搜索相关性：默认按「相关度」排，原作一定排最前

**病灶**：聚合搜索的默认档是「时间正序」，排序主键是「更新时间」，文本相关性只是同时间的 tie-break。
搜「蛊真人」时，书名精确命中的正主（更新时间新）反而会被「蛊真人xxx」「xxx之蛊真人」这类二创/同人压在后面。

**现在**：

- 新增 `SearchSortMode.relevance`（「相关度」）并设为**小说/听书搜索页的默认档**；
  排序菜单变为 `相关度 / 时间正序 / 时间倒序 / 热度评分`。
  文献库（`lit_page`）与漫画（`manga_search_page`）仍只给时间两档（`kTimeBasedSortModes`），默认档与旧版一致。
- 相关度档比较器（`SearchResultIndex.sorted`）：
  1. **文本相关性**：书名精确 `10,000,000` > 书名前缀 `8,000,000+` > 书名包含 `6,000,000+` >
     曾用名/别名（`9,600,000 / 7,800,000 / 5,800,000`）> 作者精确 `4,000,000+` > 作者包含 `2,000,000`；
     同档内补得越短 / 命中越靠前的分数越高（`_closer`）。
  2. **源权重**：番茄 `1200` > 七猫 `1100` > 人人书库 `1000` > **正规平台 `900`** > 聚合站 `0`。
  3. 更新时间新的靠前。
  4. 首次到达顺序兜底。
- 新增 `SourceRepo.kLegitWeight = 900`：`weightOfBook` 对 `recommend/content_gate.dart` 的
  「正规平台白名单」（`isLegitPlatform`：起点 / SF 轻小说 / 刺猬猫 / 飞卢 / 17K / QQ阅读 / 轻之国度 /
  次元姬 / ESJ / 若初 / 爱奇艺文学 / 小说阅读网 …）给 900 权重，排在三个内置官方源之后、采集站之前：
  - 相关度同档时，有正规平台版本的书排在只有采集站版本的书前面；
  - 同一本书多源命中时，卡片打头的版本优先用正规平台（`mergeSearchBooks` 按 `weightOfBook` 降序排组内书目）。
- 实网验证（348 个启用源、搜「蛊真人」共返回 18,055 条结果）：相关性最高档 `14,100,000`
  全是书名「蛊真人」+ 作者「蛊真人」的精确命中（≥60 个源），合并成一张「蛊真人」卡片；按「相关度」排序后它排第 1，
  其次才是 `蛊真人xxx`（前缀档）、`xxx之蛊真人`（包含档），只有作者命中的排最后。

## 二、搜索提速：并发 12 → 24（实测数据支撑）

- 逐源实测（348 个启用源、并发 12，实网）：整轮 **≈98s**；单源耗时 p50≈1.8s、p75≈3.1s、p90≈8.3s、
  p95≈10.0s；64 个源 ≥5s（就爱读镜像 8–9s、十几个超时源 10–15s）。
  整轮耗时 ≈ 全部单源耗时之和 ÷ 并发数（实测槽位总和 1066s ÷ 12 ≈ 89s，加尾部抖动即 98s）。
- 并发扫参（同一批 348 源、同一台机器，实网）：

  | 并发 | 整轮耗时 | 失败源 | 有结果的源 | 单源 p50 | 单源 p90 |
  |---|---|---|---|---|---|
  | 12（旧） | 97.9s | 27 | 296 | 1.8s | 8.3s |
  | 16 | 86.6s | 30 | 297 | 2.2s | 8.4s |
  | 24（新默认） | 85.1s | 35 | — | 3.8s | 10.8s |
  | 32 | 62.9s | 37 | 274 | 3.6s | 9.8s |

  - 本机出口在 24 并发下已出现争用（单源 p50 1.8s → 3.8s，槽位总和 1066s → 1703s），所以没取 32
    （32 并发掉到 274 个有结果的源，比 12 并发少 22 个）。取 **24** 折中：本机 98s → 85s（-13%），
    在延迟/带宽更好的手机上收益应接近线性（槽位时间÷2）。
- **不动**单源 `searchSourceTimeout = 15s`：就爱读（jadxs）镜像实测 8–15s，砍超时会丢源，影响「≥50 源命中目标书」。
- 不改 18s 软预算（只换提示语）与 10 分钟硬兜底；用户可随时「停止搜索」。
- 测试同步：`search_page_all_sources_test.dart`、`team03_search_ux_deterministic_test.dart`
  里写死的并发断言 12 → 24（40 源两波派完、30 源 24 在途 + 5 补派 + 1 排队未派发）。

## 三、涉及文件

| 文件 | 改动 |
|---|---|
| `lib/ui/search_sort.dart` | 新增 `SearchSortMode.relevance`、`kTimeBasedSortModes`；`SearchResultHeader/SearchSortButton` 新增可选 `modes`（默认时间三档，兼容文献/漫画页）；默认档判断随菜单档位自适应；相关度图标 `auto_awesome_rounded` |
| `lib/ui/search_result_index.dart` | 「相关度」档比较器：相关性 → 源权重 → 更新时间新者靠前 → 到达顺序；其余档位口径不变 |
| `lib/data/source_repo.dart` | 新增 `kLegitWeight = 900`；`weightOfBook` 给正规平台白名单 900 权重（低于番茄/七猫/人人，高于聚合站） |
| `lib/ui/search_page.dart` | `_sort` 默认 `relevance`；小说/听书结果头 `modes: SearchSortMode.values`；漫画分支用 `_mangaSort`（相关度落到漫画按时间正序）；`sources.search(concurrency: 24)` |
| `test/search_relevance_sort_test.dart`（新增） | 相关度排序（精确正主 > 前缀 > 包含 > 作者）、正规源优先（番茄 > SF > 采集站）、组内代表版本、权重关系、菜单档位 |
| `test/search_result_index_test.dart`、`test/bench/search_stream_test.dart` | 增加相关度档参照实现（与 `SearchResultIndex` 逐批比对） |
| `test/search_page_all_sources_test.dart`、`test/team03_search_ux_deterministic_test.dart` | 并发断言 12 → 24 |

## 四、验证

- `dart analyze`：改动文件无 error / warning（仅仓库既有 4 条 info）。
- 单测：搜索排序/合并/UI 回归/索引基准等 **89 项** + 相邻的 explore/recommend/web_novel/bookstore/source_assets/inflight 等 **53 项**，全部通过。
- 探针（未提交）：`test/_probe_search_slow.manual.dart`、`test/_probe_search_conc.manual.dart`，日志在 `.tmp/`。
- 未出 APK；真机未验证。
