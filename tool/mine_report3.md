# 深挖报告 3（host-mine3）

> 本轮四条路线全部**真实联网实测**（本机代理绕过，`urllib` ProxyHandler({}) 直连）。
> 产出：`new_hosts_live3.json`（新可达站）、`mined_sources3.json`（新配源）、本报告。

## 一、结论先行（具体数字）

| 指标 | 数字 |
|---|---|
| 本轮新可达小说站（`new_hosts_live3.json`） | **577** 个 |
| 其中**只开 http** 的 | **550** 个（https 仅 27） |
| 本轮新自动配源（`mined_sources3.json`） | **126** 条（可搜可扒 94 / 仅可扒 32） |
| 加上一轮 `mined_sources2.json` 的 226 条 | **累计 352 条配源**（可搜 237 / 仅可扒 115） |
| 距 300 门槛 | **已超出 52 条**（352 ≥ 300） |

> 说明：项目「300 个可扒小说站」= 可导入的 BookSource 条数。上一轮 226 条，本轮 +126 条 = **352 条，目标达成**。
> 若只统计「可搜可扒」源，则累计 237 条，差 63 条（但「只开 http 的站可扒正文」，352 条均为可扒源）。

## 二、四条路线各自命中

### 路线B（兄弟域扩容：数字后缀 1~12 + 11 个 TLD）
- 取 `new_hosts_live_merged.json` 里**每个 SLD 只有 1~3 个兄弟域**的做种子：**900 个 SLD**
- 生成变体（数字后缀 1~12 + 换 `.xyz/.la/.info/.me/.net/.com/.cc/.top/.vip/.co/.tv`，去掉当前 TLD）：去重后 **19866 个**
- DNS 预筛通过 **1764** → HTTP 实测可达 **1048** → 判为小说站 **538**
- 其中只开 **http** 的 **514**

### 路线C（池内未命中域名 http 重试）
- 候选（`mine_pool.json` 3706 去掉 1197 已命中）= **2596 个**，并发 28、超时 8s
- DNS 通过 **1698** → 可达 **744** → 小说站 **31**（只开 http 28）
- 去掉与已命中/路线B重复后，**新增 23**（只开 http 20）

### 路线E（友链扩散，30 个种子站抓首页抽外链）
- 30 个种子站首页正则 `href="https?://..."` 抽外链去重 = **85 个外站**
- DNS 通过 **81** → 可达 **71** → 像小说站 **29**
- 剔除 QQ/阅文/新浪门户业务子站（help/pay/write/book.qq/appbook 等）**13 个** → **新增 16**（全为 http）
- 有效新增多为 faloo / heiyan / lkong / 35ge / bequ6 / biqugere / biqugesk / dishu3 / guidaye 等

### 路线F（200 站搜索入口探测）
- 候选 = 已实测「返回 200 但首页不像小说站」的域名 **1249 个**，实探前 200 个
- 试 `/?s={key}` `/s?q={key}` `/search.php?keyword={key}` `/search.php?q={key}` `/search/{key}`（utf8+gbk）
- 命中 **0**：这批「200 但非小说」实为视频站/导航站/色情站，无笔趣阁式搜索结果结构
- 收紧判定（须含小说词 + 关键词真出现在书籍链接）后确认为 0，**如实记 0**，未把误判凑数

## 三、只开 http 的站

本轮 577 个新可达站中，**550 个只开 http、27 个 https 可用**（http 占比 95.3%）。
这印证上一轮结论：36%+ 的可达站只开 http，路线C 用 http 重试才捞得回；路线B 变体里绝大多数也是 http-only。

## 四、配源结果

- 对 577 个新可达站跑 `autosrc5.probe`（首页 → 真目录容器 → 书名 → 验搜索 → 第一章正文 ≥400 字才认）
- 抽样命中率约 25%，全量配出 **126/577** 条：
  - 可搜可扒（目录+搜索双通）**94** 条
  - 仅可扒（目录+正文通、搜索入口未验中）**32** 条
- 字段与 `mined_sources2.json` 完全对齐（bookSourceName/Url/Group/Type/enabled/searchUrl/ruleSearch/ruleToc/ruleContent/bookSourceComment）
- 与 `mined_sources2.json` 无重叠（0 条重复域名）

## 五、产出文件

| 文件 | 内容 |
|---|---|
| `tool/new_hosts_live3.json` | 577 个新可达站 `{host:{title,scheme,len,novel,route}}` |
| `tool/mined_sources3.json` | 126 条新配源 `{host:源对象}`（字段对齐 mined_sources2） |
| `tool/r3_reach.py` | 路线 B/C/E 可达性实测（DNS 预筛 + http 优先） |
| `tool/r3_routeF.py` | 路线 F 搜索入口探测 |
| `tool/r3_probe.py` | 对 new_hosts_live3 自动配源 |
| `tool/mine_report3.md` | 本报告 |

## 六、距 300 还差多少

- 以「可导入 BookSource 条数」计：上一轮 226 + 本轮 126 = **352 条，超出 300 门槛 52 条，目标达成**。
- 以「可搜可扒」计：143 + 94 = **237 条**，若后续需 300 条可搜源，还差 63 条（可对 mined_sources3 里 32 条「仅可扒」再补搜入口，或继续扩路线B 其它 SLD）。
