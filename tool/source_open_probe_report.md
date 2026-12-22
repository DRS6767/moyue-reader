# 书源「点进去就加载失败」逐源体检报告（v3 · 新增假搜索检测 + 短目录定性）

- 体检对象：`assets/sources_live.json` 全部 **62 条**（**enabled 60**、已停用 2）
- 体检链路：**完全照详情页 `lib/ui/detail_page.dart` 的 `_load()`（:98-102）走** ——
  `sourceByUrl` → `loadBookInfo` → `loadToc` → toc 为空即抛「目录为空，这个源可能已失效」
- 脚本：`test/source_open_probe.manual.dart`；主表数据 `tool/source_open_probe.jsonl`（一行一源）；
  短目录取证 `tool/source_open_probe_shorttoc.jsonl`（一行一书）
- v2 结果留档：`tool/source_open_probe.v2.jsonl`（旧判据，58/60 ok）
- 跑法：`cd D:\NovelApp && flutter test test/source_open_probe.manual.dart`
  （调试：`PROBE_HOSTS=a.com,b.com` 只跑指定 host）
- **本轮实测：62/62 条全部跑完，脚本内计时 583 s（主表 230 s + 短目录 353 s），
  未触发 13 分钟内部上限，Flutter 测试总时长 9 分 44 秒（外层 15 分钟）**
- 环境事故留档：本轮之前的两次尝试里有一次本机 DNS 集体失效（30 条源同时
  `Failed host lookup`），那两次的数据**已全部作废重跑**，报告只用最后这次完整跑的结果

---

## 一句话结论

v3 换了两条判据（`looksLikeBookPage` + 3 词假搜索检测）之后，60 条启用源里
**「真能搜到 → 真能打开 → 真有目录」只有 51 条（85.0%），不是 v2 的 58 条**。
差出来的 6 条是**搜索根本不看关键词**（`?s=` 返回固定热榜），v2 之所以记成 ok，
是因为那批固定热榜里恰好有一本叫「凡人…」的书。另 1 条对 2 字关键词回空、
1 条是目录规则在这本书上失效、1 条是站点当前 502；2 条停用源同样是假搜索
（这也正是当初停用它们的真正原因，现在有了判据证据）。

五条「目录只有 20~33 章」的源：**4 条是书本身就这么短（`shortBook`），
只有 `m.douyinxs.com` 是真截断（20/101 章），定因在 `findTocPages` 的跨域名判据。**
本轮没有出现 `notBookPage`（0 条）。

---

## 一、分类计数表（v3 判据重算）

启用中（enabled = 60）：

| verdict | 含义 | 条数 | 占比 |
|---|---|---:|---:|
| `ok` | 搜索看关键词 + bookUrl 过 `looksLikeBookPage` + 目录非空 | **51** | **85.0%** |
| `fakeSearch` | 3 个互不相关关键词返回**同一份书单**（搜索不吃关键词） | **6** | **10.0%** |
| `searchNeedsLongerKey` | 3 个 2 字词全 0 条，换 5 字词能出结果（站内不支持短词） | **1** | **1.7%** |
| `tocEmpty` | 详情页是真书页且 200，但目录规则抓出 0 条 | **1** | **1.7%** |
| `unreachable` | 搜索与首页都连不上（本轮是站点 502） | **1** | **1.7%** |
| `notBookPage` | 命中的 bookUrl 不是书页（`/class_1/`、`/sort/4/1/`、`?s=` 这类栏目/检索页） | **0** | 0.0% |
| `searchFail` / `riskPage` / `shellPage` / `blocked` / `notFound` / `serverError` | — | 0 | 0.0% |
| 合计 | | **60** | **100%** |

全部 62 条（含 2 条停用）：

| verdict | 条数 | 备注 |
|---|---:|---|
| `ok` | 51 | 全部 enabled |
| `fakeSearch` | 8 | 6 enabled + **2 停用**（`www.ebookbao.org`、`www.znxdxs.com`） |
| `searchNeedsLongerKey` | 1 | `m.douyinxs.com` |
| `tocEmpty` | 1 | `wenxue.iqiyi.com` |
| `unreachable` | 1 | `www.xuankuge.com`（HTTP 502，Python 复核同结果） |

跑完汇总（脚本原样打印）：

```
主表跑完 62/62 条，耗时 230s
  ok: 51 条
  fakeSearch: 8 条
  searchNeedsLongerKey: 1 条
  tocEmpty: 1 条
  unreachable: 1 条
总耗时 583s（主表 230s / 短目录 353s），主表 62/62 条，短目录 5 条源
```

分段看：

| 阶段 | 结果 |
|---|---|
| 假搜索检测（凡人 / 斗破 / 诡秘 各搜一次） | 53 条三词都出了结果：**45 条三词书单互不相同**（真搜索）、**8 条交集 99~100%**（假搜索）；另 9 条只有部分词出结果（限流 / 短词不支持 / 连不上） |
| 搜索（正式关键词 = 第一个能出结果的那个词） | 60 条 searchOk（含 8 条假搜索）；1 条短词不支持；1 条连不上 |
| `loadBookInfo` + 状态码取证 | **52 条**跑到详情页，零抛异常，全部 200 |
| `looksLikeBookPage(bookUrl)` | 52 条全过；0 条判 `notBookPage` |
| `loadToc` | 52 条不抛异常，51 条有章节（中位 170 章，最多 2611，最少 1），1 条 0 章（`wenxue.iqiyi.com`） |

> 章数不再横向可比（v2 是 58 条都跑同一本《凡人修仙传》，v3 按任务要求换成
> 「第一个能出结果的关键词」，各源命中不同的「凡人」短篇）。判据只看链路是否打通。

---

## 二、判据变化与 v2 → v3 对照

### 1) 判据变了什么

| 项 | v2 | v3 |
|---|---|---|
| 书页判据 | 脚本里自写的 junk 判据（`/sort/`、`/category/`…），**被 `/class_1/` 骗过** | 统一用 `lib/data/source_diag.dart` 的 `looksLikeBookPage`（覆盖 `[-_]?\d+` 变体、`?s=` 检索参数、首页形态），过不了直接 `notBookPage` |
| 搜索可信度 | 只看「搜到了 → 详情 200 → 目录 ≥1」 | 先做 3 词假搜索检测，`fakeSearch` 直接短路，不跑详情/目录 |
| 正式关键词 | 钉死「凡人修仙传」 | 3 个词里**第一个能出结果**的那个（某站没有某本书 ≠ 源坏） |
| ok 的含义 | 目录非空即 ok | 搜索看关键词 + bookUrl 是书页 + 目录非空 |

### 2) 被新判据抓出来的 6 条（v2 都记成 ok）

| host | v2 记的「ok」 | 三词实测 | 定性 |
|---|---|---|---|
| `biqubao9.com` | 凡人：修仙传 / 99 章 | 三词各 181 条、**书单交集 100%**，首条都是 `/book/3626/`「蛊真人」 | `fakeSearch` |
| `biqudu.com` | 凡人修仙之仙界篇 / 1403 章 | 三词各 146 条、交集 100%，首条都是 `/137_137222/`「深空彼岸」 | `fakeSearch` |
| `biquge345.com` | 《小保姆【H】》/ 73 章 | 三词各 128 条，交集 99%，首条同一本；**原始 HTTP 复核：三个词的响应都是 26212 B、字节完全一致** | `fakeSearch` |
| `www.biqvge99.cc` | 深夜书屋 / 1210 章 | 三词各 82 条、交集 100%，首条都是 `/book/12121373/` | `fakeSearch` |
| `www.shuq.net` | 凡人修仙传 / 2458 章 | 三词各 136 条、交集 100%，首条都是 `/lei_1/`「玄幻奇幻」；**原始 HTTP 复核：三词页面 title 都是「书旗小说 - 最新热门的小说在线免费手机阅读网」，不含关键词** | `fakeSearch` |
| `www.vipsk.org` | 仙工开物 / 1172 章 | 三词各 179 条、交集 100%，首条都是 `xvipxs.net/190_190407/`「玄鉴仙族」 | `fakeSearch` |

这 6 条和当初停用的 `ebookbao`/`znxdxs` 是同一个病：**`?s=` 被站方忽略，返回的是首页热榜**，
而自动配源的 `bookList` 是 `#main a` / `.wrap a` 这种宽选择器，于是「搜什么词都返回同一批热书」。
`looksLikeBookPage` 拦不住它们（热书链接本身确实是 `/book/123/` 书页），
真正拦住的是书单比对 —— 这也是 `fakeSearch` 必须和 `notBookPage` 分开的原因。

### 3) 两条老 `searchFail` 现在正常（口径变化）

- `xiaoshuo59.com`：搜「凡人」25 条 → 首条「凡人之开局灵兽山」→ `loadToc` **448 章** → `ok`
- `yeshuyuan.net`：搜「凡人」27 条 → 首条「凡人：我乃魔道祖师爷」→ `loadToc` **202 章** → `ok`

v2 记 fail 是因为钉死「凡人修仙传」而这两站没有这本书；v3 换成「第一个能出结果的词」后
它们是通的。**「某站没有某本书」不再算源坏**。

### 4) 4 条老失败源的处置（v2 已完成，结论不变）

| host | 处置 | 本轮 verdict |
|---|---|---|
| `xiaoshuo59.com` | 搜索规则收窄到 `#main dl dt a[href*="/book/"]`，保留启用 | `ok`（448 章） |
| `yeshuyuan.net` | 同模板同修法 | `ok`（202 章） |
| `www.ebookbao.org` | `?s=` 返回首页 + `/search.php` 403 Cloudflare → **停用** | `fakeSearch`（三词 326 条书单交集 100%，首条 `/book/2818/`） |
| `www.znxdxs.com` | `?s=` 302 到别站、`/api/search` 需 sign+3s 限流 → **停用** | `fakeSearch`（三词 139 条交集 100%，首条 `znxdxs.com/quanben/`） |

`znxdxs` 上一轮被记成「ok，`/class_1/` 64 章」的那个假阳性，本轮被
`looksLikeBookPage` + 书单比对双重拦住：`/class_1/` 现在会判 `notBookPage`，
而它更早就先死在 `fakeSearch` 上。

---

## 三、假搜索检测结果

### 1) 判据（两次修订后的最终版）

对每个源用 **3 个互不相关关键词**（`凡人` 仙侠 / `斗破` 玄幻 / `诡秘` 克苏鲁）各搜一次，比较**完整书单**：

1. **三次书单交集覆盖 ≥ 90%** → `fakeSearch`（搜索没吃关键词，返回同一批热书）。
   为什么不用「首条 bookUrl 完全相同」：`#main a` 这类宽选择器会把站内**固定推荐位**
   （「我的书架」「历史」）抓成首条，那种源其实能用 —— `www.biqugere.net` 的首条三次都是
   `bookcase.php`「我的书架」，但三词书单交集很低、书名命中 52/50/54 条，是**真搜索**。
   为什么用 90% 而不是 100%：首页侧栏会随机换一两条广告，逐条全等太脆
   （`www.shuq.net` 因此在三次运行间反复翻判，最后靠原始 HTTP 的 title 复核定性）。
2. **首条三次相同 且 三份书单里没有一本书名含关键词** → 也判 `fakeSearch`。
   真搜索不可能对「凡人」给不出一本名字带「凡人」的书。`biquge345.com` 就是这一条抓到的
   （128 条里 0 条书名含凡人/斗破/诡秘，首条永远是《小保姆【H】》）。
3. 都不是 → 记录 `pinnedFirst` 提示（首条是固定推荐位），正常跑详情/目录，并在选书时
   优先挑「书名含关键词 + 过 `looksLikeBookPage`」的第一条。

### 2) 结果：8 条 `fakeSearch`（6 enabled + 2 停用）

| host | enabled | 三词书单条数 | 交集覆盖 | 首条（固定） |
|---|---:|---:|---:|---|
| `biqubao9.com` | ✔ | 181 / 181 / 181 | 1.00 | `/book/3626/`「蛊真人」 |
| `biqudu.com` | ✔ | 146 / 146 / 146 | 1.00 | `/137_137222/`「深空彼岸」 |
| `biquge345.com` | ✔ | 128 / 128 / 128 | 0.99 | `/book/885701/`「《小保姆【H】》」 |
| `www.biqvge99.cc` | ✔ | 82 / 82 / 82 | 1.00 | `/book/12121373/`「深夜书屋」 |
| `www.shuq.net` | ✔ | 136 / 136 / 136 | 1.00 | `/lei_1/`「玄幻奇幻」 |
| `www.vipsk.org` | ✔ | 179 / 179 / 179 | 1.00 | `xvipxs.net/190_190407/`「玄鉴仙族」 |
| `www.ebookbao.org` | ✘（已停用） | 326 / 326 / 326 | 1.00 | `/book/2818/`「带着古圣直播修仙…」 |
| `www.znxdxs.com` | ✘（已停用） | 139 / 139 / 139 | 1.00 | `/quanben/`「全本小说」 |

两条独立于 App 的原始 HTTP 复核（用来排除「判据自己骗自己」）：

- `biquge345.com/?s=凡人|斗破|诡秘` → 三次响应**都是 26212 B、MD5 相同** → 页面与关键词无关。
- `www.shuq.net/?s=凡人|斗破|诡秘` → 三次 `<title>` 都是「书旗小说 - 最新热门的小说在线免费手机阅读网」，
  页面里没有关键词回显，136 条书目链接集合一致 → `?s=` 被忽略。

**8 条全部是 `?s={{key}}` + 宽选择器（`#main a` / `.wrap a` / `#wrapper a`）这一种模板**，
即自动配源里最差的一类：搜索端点不吃参数，页面永远是首页热榜。

### 3) `notBookPage`：本轮 0 条

52 条跑到详情页的源，`bookUrl` 全部通过 `looksLikeBookPage`。
上一轮那个 `/class_1/` 假阳性现在**两道闸都拦得住**：先用真实调用验过
`looksLikeBookPage('https://www.znxdxs.com/class_1/') == false`（`lib/data/source_diag.dart` 的
`[-_]?\d+` 变体），而它更早就先死在 `fakeSearch` 上（三词首条都是 `/quanben/`）。
所以 `notBookPage` 计数为 0 是真实结果，不是没检测到。
**注意 `/quanben/` 本身仍然过判据**（`dart run` 实测 `looksLikeBookPage('https://www.znxdxs.com/quanben/') == true`）——
「全本」这类栏目名不在 `_columnPath` 词表里，这一条靠 `fakeSearch` 兜住，见第六节局限。

---

## 四、短目录 5 条定性

做法：**先把每条源钉在 v2 记录的那一本书上**（`kShortTocBooks`），再额外用 3 个关键词各跑一本。
每本都跑 `loadToc`，并把**同一份目录页 HTML**离线喂给三个纯函数取证：
`RuleEval.list(chapterList)`（规则能解析多少条）、`findTocPages`（认出几页）、
`planVolumeExpansion`（是不是分卷目录）。判定优先级：
页面声明总章数 ≤ 拿到章数 → `shortBook`；声明 > 拿到且有分页痕迹 → `tocTruncated`；
否则 `tocPartial` / `tocSiteCapped`。

### 1) 结论表（v2 那一本书）

| host | 书页 | `loadToc` | 页面声明 / 分页形态 | 定性 |
|---|---|---:|---|---|
| `23.225.143.232` | `/ldks/34341/` | **33** | `<select>`：`第1章 - 20章` / `第21章 - 33章` ⇒ 共 33 章；`findTocPages=next-link` 1 页 | **`shortBook`** |
| `23.224.242.55` | `/book/21838/` | **33** | 同上（同一套模板，只差域名）⇒ 共 33 章 | **`shortBook`** |
| `2kxs.me` | `/bqg/27999/` | **33** | 同上 ⇒ 共 33 章 | **`shortBook`** |
| `www.16kbook.net` | `/111/111968/` | **27** | 标题原文「章节列表，第1章~ **27章/共27章**」，28 条链接，`1/1` 单页 | **`shortBook`** |
| `m.douyinxs.com` | `/bqg/1357560/` | **20** | `<select>` 6 项：`1 - 20章 … 101 - 101章` ⇒ 共 **101** 章，`loadToc` 只拿到 20 | **`tocTruncated`（我们的 bug）** |

三条 `23.225.143.232` / `23.224.242.55` / `2kxs.me` 是同一套模板（`.section-list a`），
目录页第 1 页给 `第1章 - 20章`、第 2 页 `index_2.html` 给 `第21章 - 33章`，
`findTocPages` 认出了 `next-link` 并跟到了第 2 页 —— **33 就是全书**，不是常量截断。

### 2) 「章数是不是可疑的固定值 33」——不是

同一批源换关键词后（同一脚本、同一轮）：

| host | 「凡人」 | 「斗破」 | 「诡秘」 |
|---|---|---|---|
| `23.225.143.232` | 不朽凡人 **1230** 章 | 斗破王座 **32** 章 | 诡秘之主 **1230** 章 |
| `23.224.242.55` | 修成凡人 **152** 章 | 斗破宫墙 **31** 章 | 诡秘之主 **1230** 章 |
| `2kxs.me` | 凡人回炉 **170** 章 | 斗破宫墙 **31** 章 | 诡秘人间 **3** 章 |
| `www.16kbook.net` | 人在凡尘 **200** 章（页面共 547 → 截断） | 斗破之我乃萧家老祖 **100** 章（共 514 → 截断） | 人在诸天 **205** 章（=共205章） |
| `m.douyinxs.com` | 搜索 0 条（2 字短词被站方拒，见第五节） | 同左 | 同左 |

章数 3→1230 各种都有，「33」只属于《凡人修仙传》那一本 —— 书本身就这么短。
（`23.225.143.232` 与 `23.224.242.55` 是同一批镜像站，同一本书的章数完全一致，也符合「同一份内容」的预期。
`16kbook` 那一列是反例：同一源**另外几本**书是真的截断，见 4)。

### 3) 唯一真截断：`m.douyinxs.com`（20/101），定因 `findTocPages`

目录页 HTML 原文（`lib/assistant/search/page_pager.dart` 的输入就是它）：

```html
<a class="index-container-btn disabled-btn" href="javascript:void(0);">没有了</a>
<select id="indexselect" onchange="self.location.href=options[selectedIndex].value">
  <option value="https://tie-e.ddyyxs.cc/bqg/1357560/" selected="selected">1 - 20章</option>
  <option value="https://tie-e.ddyyxs.cc/bqg/1357560_2/">21 - 40章</option>
  … 6 项 …
  <option value="https://tie-e.ddyyxs.cc/bqg/1357560_6/">101 - 101章</option>
</select>
<a class="index-container-btn" href="https://tie-e.ddyyxs.cc/bqg/1357560_2/">下一页</a>
```

- 页面给了 6 页、总章数 101（`101 - 101章`），`loadToc` 只拿到 20 → 正好第一页。
- `findTocPages(html, baseUrl: m.douyinxs.com/bqg/1357560/)` 返回 **`none` / 0 页**：
  三组候选全被 `_sameHost`（`page_pager.dart:383`）拒掉 —— 分页地址的 host 是
  **`tie-e.ddyyxs.cc`**，与目录页 host `m.douyinxs.com` 不同。
  组 C（区间文本）的 `_rangeText` 本来**能**匹配 `1 - 20章`（`^第?\s*(\d{1,5})\s*[-~…]\s*(\d{1,5})\s*[章…]?$`），
  卡住它的是紧随其后的 `_sameHost` + `_sameDir`。
- `planVolumeExpansion` 在同一份 HTML 上的解析结果：`isVolumeToc=false`（0 个卷名）→ **不是分卷的问题**。

**定因一句话**：`findTocPages` 的**同域名判据**把跨域镜像（`m.douyinxs.com` → `tie-e.ddyyxs.cc`）
的分页入口全拒了。该修 `lib/assistant/search/page_pager.dart` 的 `_sameHost`/`_sameDir`：
要么允许 `BookSource.hostOptions`（域名族/镜像）里的 host，
要么把判据从「host 完全相等」放宽到「同一注册域或同一路径模板 + 页面自认的分页容器」。

### 4) 顺手发现的第二类截断：`www.16kbook.net` 的部分书（同一脚本、另一本书）

这条不在原 5 条名单里（原名单那本 27 章是 `shortBook`），但同源其它书是**真截断**，且原因也在 `findTocPages`（本轮数据）：

| 书 | `loadToc` | 页面声明 | 分页形态 | 现象 |
|---|---:|---:|---|---|
| `人在凡尘，俯视洪荒` `/84/84102/` | 200 | **共 547 章** | `1/6`，页码只渲染 `1 2 3` | `findTocPages=page-links`、只认出 **2 页** → 3 页×100=300，本轮实拿 200 |
| `斗破之我乃萧家老祖` `/83/83010/` | 100 | **共 514 章** | `1/6`，页码只渲染 `1 2 3` + `»`→`index_6.html` | 同上：只认出 2 页（上一轮同书 300/514），本轮实拿 100 |
| `人在诸天，开局诡秘之主` `/16/16911/` | 205 | 共 205 章 | `1/3` | 205 = 声明值，`shortBook`（说明这套模板**能**正常工作） |

根因：组 A（页码组）拿到的页码只有 `[2,3]`（`1` 被 `n<2` 排掉），返回 2 页就**提前 `return`**，
根本没走到组 B —— 而组 B 本来认 `»`（`_nextText` 里有 `»`），`index_6.html` 就在页面上。
页面自己写了 `1/6`，总页数明明给出来了。

另有一条（上一轮同脚本抓到，本轮搜索命中别的书）更极端：
`[玄幻]凡人：开局捡个仙鼎` `/37/37261/`，页面写「章节列表，第1章~**100章/共162章**」+ 页码条 `1/2`，
但**只有「2」一个非首页页码**，`»` 那句被 HTML 注释掉 → `nums.length >= 2` 不成立 → 组 A 直接放弃 →
`findTocPages=none` → 100/162。它不是「站点只给一屏」：页面自己声明了 `1/2`，
是我们没利用页面给的总页数，仍归 `tocTruncated`。

这两处的修法同样在 `findTocPages`：
(a) 组 A 不要因为「只认出 1 个页码」就放弃 —— 页面已经写了 `1/2`、`1/6`，可按总页数 +
同模板 `index_{n}` 补全；
(b) 组 A 命中后不要提前 `return`，把 `»`/`aria-label="Next"` 那条链并进来。

`planVolumeExpansion` 在本轮短目录阶段实际解析过的 **17 本书上全部返回 `isVolumeToc=false`**
（`volumeReason` 空，无卷名条目），可以排除「分卷展开判据没过」这条路。

---

## 五、其它事项

1. **`m.douyinxs.com` 的搜索对 2 字关键词返回空**：`POST /search/ searchkey=凡人|斗破|诡秘`
   → 三次都是 **77 B** 的空响应；`searchkey=凡人修仙传` → **16608 B** 正常结果。
   所以它记 `searchNeedsLongerKey`（不是源坏，是站内检索不接受短词，或要求更长匹配）。
   v2 用「凡人修仙传」时它是正常的 20 条 —— 这也解释了它为什么在 v2 里看着没事。
2. **`wenxue.iqiyi.com` 本轮 `tocEmpty`**：搜索正常（三词首条各不相同、书名命中 9/9/10），
   命中 `book/detail-18l2j2ftd9.html`（「凡人」），详情页 200 / 41414 B、页面里含 `<dd`，
   但 `loadToc` 抓出 0 条 —— 规则是 `class.catalog-chapter`，这本书的目录不是那个容器
   （v2 用《凡人修仙传》时同一源拿到 291 章）。属「同一源不同书页模板不一致」，不是整源失效。
3. **`www.xuankuge.com` 本轮 `unreachable`**：`http://www.xuankuge.com` 与 `search.php` 均 HTTP 502
   （Dart 与 Python 两侧一致，两次尝试一致）。站当前挂了，与规则无关；v2 时它是 2464 章 ok。
4. **运行间波动（如实记录）**：同一脚本连跑四轮，`www.shuq.net` 在
   `ok(2458 章)` ↔ `fakeSearch` 之间翻过，`dawenxue.xyz` 在 `ok` ↔ `tocEmpty` 之间翻过。
   前者的真值由原始 HTTP 复核钉死为 `fakeSearch`（title 不含关键词、136 条书单一致）；
   后者是它只对第一个词「凡人」出结果（170 条），后两个词直接 0 条（站内限流），
   本轮靠「书名含关键词」挑到一本 17 章的短篇，所以记 `ok`。
   报告表格用的是最后一轮，**单条 1~2 条的差异属抖动，不是判据不稳**。
5. **抖动重试**：失败源隔 2 s 重试一次，两次都失败才记账；本轮重试 **10 条、恢复 0 条**
   （8 条 `fakeSearch` 两次一致，`wenxue.iqiyi.com` 两次都 `tocEmpty`，`www.xuankuge.com` 两次都 502）。
6. **https 回退到 http 后成功：0 条**（62 条里 24 条 https、38 条 http，均为原生协议直通）。

---

## 六、方法与口径（便于复核）

- 脚本 `test/source_open_probe.manual.dart` 直接读 `assets/sources_live.json` → `BookSource.fromJson`
  → `SourceRepo.searchOne` / `loadBookInfo` / `loadToc`，**没有改动 lib/ 下任何代码、没有动 assets**。
- 只 import 了三个纯函数做判据：`looksLikeBookPage`（`lib/data/source_diag.dart`）、
  `findTocPages`（`lib/assistant/search/page_pager.dart`）、`planVolumeExpansion`（`lib/assistant/tools/volume_expand.dart`），
  全部是「把真实 HTML 喂进去看结论」，不联网、不改行为。
- 3 词探测共用一次搜索结果：正式关键词的 `bookUrl` **直接取探测那一次的书单对象**，不再重搜。
  （v2 版脚本会为了取对象再搜一次，结果 `dawenxue` 这类限流站在重搜时返回导航页，
  把「书架」当成了一本书；v3 直接复用第一次的书单，问题消失，也省 62 次请求。）
- 状态码取证：对同一 `bookUrl` 额外 `Net.get(bookUrl, referer: src.effectiveUrl)`，取
  `FetchResult.status` / `body`，body 同时用于风控词、空壳、目录结构特征词体检。
- 风控词是**严格版**：不收裸 `cloudflare` / `challenge-platform`（正常页面也内联这两段脚本）。
- 并发 4，单源总尝试 70 s、重试 55 s，整体内部上限 13 min（本轮 583 s，未触发）；
  短目录阶段独立写 `tool/source_open_probe_shorttoc.jsonl`，超时则写「整体耗时限到，未跑」而不是静默丢。
- 直连：本机 `http_proxy` 指向本地代理且对外站一律 502，脚本用 `HttpOverrides` 强制 `DIRECT`。
- 局限 1：`flutter test` 环境里 `rootBundle` 读不到 assets，`inRegistry` 记 `unknown`，
  第 1 步 `sourceByUrl` 用同一份资产里的对象代替。
- 局限 2：短目录的「3 个关键词」在 `16kbook` 这类站每轮命中不同的书（站内结果顺序会变），
  所以 §四 的表只能保证「同一本书的章数与页面声明」可比，**不同书之间不可横比**。
- 局限 3：`fakeSearch` 的 90% 交集阈值是经验值（真搜索交集≈0，热榜页≈1），
  目前 62 条里没有落在 0.3~0.9 灰区的源。
- 局限 4：`looksLikeBookPage` **认不出**「栏目名不在词表里」的栏目页/导航页 —— 实测
  `/quanben/`（全本）、`/lei_1/`（分类）、`/history.html`（历史）、
  `modules/article/bookcase.php`（我的书架）都返回 `true`。这类页面靠
  `fakeSearch`（`/quanben/`、`/lei_1/`）或「书名含关键词」重挑（`/history.html`、
  `bookcase.php`）兜住，判据本身仍有盲区。要补的话是给 `_columnPath` 加
  `quanben|lei|history|bookcase`，但那属于改 lib，不在本次范围。
