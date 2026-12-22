# 漫画成人源：清单、连通性实测与接入规格

> 状态：**仅规格 + 探测结果，本轮不动 `assets/`**。
> 需求原话：「成人站点也要，不要默认打开就行」。
> 探测时间：2026-12-08，本机（Windows，中国大陆网络环境）。

---

## 1. 探测方法与一个必须先说的结论

### 1.1 方法

- HTTP：`curl -m 15 -L -A "<桌面 Chrome UA>"`，看状态码 / 耗时 / 响应体大小
- DNS：`socket.gethostbyname`
- **必须做的基线对照**：同一台机器、同一时刻，抓 `bing.com` / `ac.qq.com` / `webtoons.com` 全部通，才说明「本机网络本身没问题」

### 1.2 结论：**本机环境无法判定这批站的真存活状态**

| 域名 | DNS 解析出的 IP | 判定 |
|---|---|---|
| `e-hentai.org` | `104.244.43.167` | **污染**（Twitter 段） |
| `nhentai.net` | `50.117.117.42` | **污染** |
| `hitomi.la` | `31.13.95.33` | **污染**（Facebook 段） |
| `hentaipaw.com` | `104.26.6.226` | Cloudflare，疑似真实 |
| `18comic.vip`（禁漫） | `157.240.17.41` | **污染**（Facebook 段） |
| `jmcomic.me` | `69.63.187.12` | **污染**（Facebook 段） |
| `tw.manhuagui.com` | `185.60.218.50` | **污染**（Facebook 段） |
| `copymanga.site` | `162.125.32.10` | **污染**（Dropbox 段） |
| `toomics.com` | `199.59.149.208` | **污染**（Twitter 段） |
| `komiic.com` | `104.26.9.161` | Cloudflare，疑似真实 |
| `baozimh.com` | `178.249.208.174` | 疑似真实 |
| `ac.qq.com`（基线） | `120.232.22.66` | 真实（腾讯） |

**判据**：`157.240.x.x` = Facebook、`31.13.x.x` = Facebook、`104.244.x.x` / `199.59.x.x` = Twitter、`185.60.x.x` = Facebook、`162.125.x.x` = Dropbox。这些国际大厂段被大量用作 DNS 污染的「黑洞 IP」。九个站里有**八个**落在这些段，不可能都是真站。

所以：

- 用 `curl` 得到 `000`（连不上）**不代表站死了**，只代表「本机被污到了」
- **本报告不给「站还在不在」下结论**。要判定真存活，必须在**带代理的机器**或**境外网络**上重跑一遍

### 1.3 能在本机确认的

| 站 | 状态 | 证据 |
|---|---|---|
| `ac.qq.com`（腾讯漫画） | **200，可用** | 搜索页 57895B，`mod_book_cover` 命中 3 处 |
| `www.webtoons.com` | **200，可用** | `/en/` 200，1.9s |
| `kuaikan.com` | **200** | 首页 200；`api.kuaikanmanhua.com/v1/search/comic` 返回 `{"code":200,...}` |
| `www.baozimh.com` | **403** | 首页 302 可跟，`/search?q=` 直接 403（**风控**，不是死站） |
| `mangadex.org` | **405**（HEAD） | API `api.mangadex.org/manga` 返回 302，需带 `Accept: application/json` |

`baozimh.com` 的 403 值得记：它已经是**反爬**状态，源要能跑就必须带完整浏览器头 + 可能的 Cookie，这和我们 `lib/manga/sources/baozimh_comic_source.dart` 现在只有 75 行（最薄的源之一）对得上 —— 那个源大概是半残的。

---

## 2. Breeze 收录的 28 个插件源，分类

数据源：`Breeze-plugin-list` 的 `plugins_data.json`（GitHub Actions 每小时扫 `Breeze-plugin*` 仓库聚合）。

### 2.1 正规站（`ageRating: general`）

| 插件 | 仓库 | 站点性质 |
|---|---|---|
| MangaDex | `k623615746/Breeze-plugin-mangadex` | 国际开源漫画库，有正式 API |
| WEBTOON | `deretame/Breeze-plugin-webtoon` | Naver 官方条漫 |
| 包子漫画 / 包子漫画 Plus | `deretame/…-baozimh`、`Enigma-Soul/…-baozimh-plus` | 中文转载站 |
| 拷贝漫画 / Copy4000 | `deretame/…-copyComic`、`k623615746/…-copy4000` | 中文转载站 |
| 漫画柜 | `deretame/…-ManHuaGui` | 台版转载站（繁体） |
| 再漫画 | `deretame/…-zaiManHuan` | 中文转载站 |
| 蛙漫3 | `deretame/…-WaMan3` | 中文转载站 |
| 如漫画 | `deretame/…-RuManHua` | 中文转载站 |
| 哔咔漫画 | `deretame/…-bikaComic` | **边界**：主站含成人区，需登录分级 |
| JJ漫画 / G站漫画 / NoyAcg | `deretame/…-jjmhw`、`…-godamh`、`…-NoyAcg` | 中文转载站 |
| zero搬运网 | `k623615746/…-zerobyw` | 中文转载站 |
| WeebCentral | `k623615746/…-weebcentral` | 英文转载站 |
| WebDAV 漫画 | `yayoinoyume/…-webdav` | **本地/自建库**，不是站点爬取 |

### 2.2 成人站（`ageRating: adult`）

| 插件 | 仓库 | 说明 |
|---|---|---|
| e-hentai | `breeze-project-org/…-ehentai` | 国际最大同人库，游客可读大部分 |
| e-hentai-checkin | `koosq/…-ehentai-checkin` | e-hentai 的签到/积分变体 |
| 禁漫天堂（JM） | `deretame/…-JmComic` | 中文最大成人漫画站 |
| 禁漫天堂（mumushu0501-boop） | `Mumushu0501-boop/…-JmComic-change` | JM 的镜像改版 |
| nhentai | `deretame/…-nhentai` | 英文同人库 |
| 绅士漫画 | `deretame/…-shenShiManHua` | 中文成人站 |
| hitomi | `deretame/…-hitomi` | 日文/英文，图床分片 |
| HentaiPaw | `deretame/…-hentaipaw` | |
| Komiic | `deretame/…-komiic` | 中文，部分是正规向 |
| Toomics | `wuuduf/…-toomics` | 韩系成人条漫 |
| 코사이트 (korsite) | `k623615746/…-korsite` | 韩文站 |

**结论：28 个里 11 个是成人向（`adult`），1 个是边界（哔咔），16 个正规。**

---

## 3. 正规源 vs 成人源：**插件接口上没有任何区别**

这一点我逐项核过文档（`plugin-api-contract.md`、`runtime-api`、`plugin-kit.md`、`manhuagui.ts` 实现），**确认无差别**：

| 维度 | 正规源 | 成人源 | 依据 |
|---|---|---|---|
| `fnPath` 集合 | 同 11 个核心 + 可选 | **完全一样** | 契约文档只有一套接口 |
| 图片下载 | `fetchImageBytes` | **同一个** | 契约 §8 |
| Referer / UA 头 | 插件**自己**在 `fetch` 里带 | 同样 | `manhuagui.ts` 的 `buildHeaders()` 把 `Referer` 写死在插件里 |
| 登录 / Cookie | 用 `pluginConfig` 存 | 同样 | `breeze-plugin-kit` 的 `authConfig` |
| 年龄分级 | **无此字段** | **无此字段** | 契约里 grep 不到 `age` / `adult` / `nsfw` / `rating` |

**这是一个重要发现**：Breeze **自己没有年龄分级机制**。它对成人源的处理方式是「用户自己装不装那个插件」—— 插件商店里人人可见，装了就生效，没有任何默认关闭或提示。`Breeze-plugin-example/src/index.ts` 里 `getSettingsBundle()` 的 `content.adult` 是**示例插件自己写的**（`onAdultChanged` → `pluginConfig.save`），不是宿主强制。

也就是说：**Breeze 这条做法我们不能照抄**。它等于把「要不要成人内容」完全交给用户是否去插件市场点安装，没有防线。我们的做法必须比它强。

---

## 4. 我们该怎么收：源侧规格

### 4.1 `MangaSource` 加一个字段（不是删源）

`lib/manga/manga_source.dart` 的基类加：

```dart
/// 内容分级。默认为普通向 —— 新增源不写就是 general，
/// 只有明确是成人站才标 adult。
MangaAgeRating get ageRating => MangaAgeRating.general;
```

```dart
/// 漫画源内容分级。
///
/// 【为什么是源级不是书级】分级取决于「这个站整体是什么站」，
/// 不取决于某本书。以书级判定会碰到「正规站偶有几本成人向」
/// 这种没法一致处理的情况；源级是唯一能稳定判定的粒度。
enum MangaAgeRating {
  /// 一般向：任何人都能看到、能搜到
  general,

  /// 成人向：**默认不在搜索里出现**，用户手动开启该源后才参与
  adult,
}
```

新增文件：`lib/manga/manga_rating.dart`（放上面这个 enum，避免 `manga_source.dart` 与 `manga_models.dart` 循环依赖）。

### 4.2 默认值

成人源导进来就 `enabled: false`。落点在哪取决于这批源最后进哪个 JSON —— **这是 team-lead 要统一安排的事，这里的规格只写清规则**：

- 若进 `assets/sources.json`（内置源）：`enabled` 一律 `false`
- 若进 `assets/sources_pack.json`：同上
- **坑**：`lib/data/source_repo.dart` 的 `_loadAsset` 对同一 URL **只保留第一条**，加载顺序 `sources.json` → `sources_extra.json` → `sources_live.json` → `sources_pack.json`。所以成人源如果已在 `sources_live.json` 里有一份，塞进 `sources_pack.json` **不生效**，必须改前一份。加之前先按 URL 去重。

### 4.3 首次开启的一次性提示（不是拦截）

- 触发点：用户在源管理页把一个 `ageRating == adult` 的源从关拨到开
- 行为：弹**一次**确认 —— 「这个源含成人内容，仅限成年人使用」
- 确认后：写进 `lib/assistant/config/ui_prefs.dart` 的 pref 里（一个 `Set<String>` 存已确认过的 `sourceId`），**同一个源以后不再弹**
- 取消：开关不落盘，维持 `false`
- **不做**：每次打开都问、在阅读页拦、给内容打码

按你的要求，这条是「告知一次」而不是「每次拦」。

### 4.4 搜索侧

`MangaRepository.sources` 给搜索用的列表要过滤：`enabled && (ageRating == general || 用户已显式开启)`。这一条不涉及推荐池 —— `lib/recommend/content_gate.dart:94` 那份成人信号词表与 `:215` 的推荐池准入口径**不动**，推荐页仍然只推正规平台。

---

## 5. 如果自己实现，现在能抓通的

实测（本机，2026-12-08）：

| 源 | 状态 | 证据 | 现有实现 |
|---|---|---|---|
| 腾讯漫画 | ✅ **能抓通** | 搜索页 200 / 57895B / `mod_book_cover` × 3 | `qq_comic_source.dart` 664 行 |
| WEBTOON | ✅ 首页 200 | `/en/` 200, 1.9s | 无 |
| 快看漫画 | ✅ 接口 200 | `api.kuaikanmanhua.com/v1/search/comic` 返回 `code:200` | `kuaikan_comic_source.dart` |
| 包子漫画 | ⚠️ 403 风控 | 搜索页 403 | `baozimh_comic_source.dart` **仅 75 行，疑似半残** |
| MangaDex | ⚠️ 需 `Accept: application/json` | 无 Accept 时 302 | `mangadex_comic_source.dart` |
| 漫画柜 / 拷贝 / 禁漫 / e-hentai / nhentai / hitomi / toomics / 十八禁 | ❓ **本机 DNS 污染，无法判定** | 见 §1.2 | `manhuagui_comic_source.dart` 等 |

**下一代探测必须在带代理的环境重跑**（`curl --proxy` 或项目已有的 `lib/data/net.dart` 代理链），否则这批站永远是 `000`。

---

## 6. 本轮没做的、为什么

| 事项 | 为什么没做 |
|---|---|
| 真加源 | team-lead 明确说「加源属于批量工作，等我统一安排，避免和其他同事的 `assets/` 改动撞车」 |
| 判定成人站真存活 | 本机 DNS 污染，八个站被解析到大厂黑洞 IP，`000` 不可作为结论 |
| `MangaAgeRating` 落地到代码 | 同上，属「批量加源」的一部分；规格已写在 §4.1，等排期 |
| 哔咔的归类 | 主站含成人区但要登录分级，需要 team-lead 定「边界源」怎么算 |
## 7. 实现状态（2026-12-15）

- 漫画：MangaAgeRating（lib/manga/manga_rating.dart）与 JmComicSource（lib/manga/sources/jm_comic_source.dart）已落地，JmComicSource.ageRating=adult，默认隐藏；漫画搜索页提供成人图源开关，需输入确认语；推荐池 content_gate 未改动。
- 书源：lib/data/adult_gate.dart 已接入 SourceRepo 与设置页「我的书源」；普通搜索池/源选择器/可见源列表默认过滤成人源，用户确认后可开启并持久化。
- 验证：test/adult_gate_test.dart 通过；内置书源抽查 1336 条中 153 条为成人源，正常大站未误伤。
