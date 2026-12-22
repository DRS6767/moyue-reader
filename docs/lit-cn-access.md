# 不挂 VPN 检索文献：实测可达性、GitHub 项目、已落地实现

测试环境：2026-11-19，中国大陆家庭宽带，**无任何代理**，`curl` 直连；每条都是真实响应（状态码 / 大小 / 文件头），不是推断。

---

## 1. 结论先行

| 你的诉求 | 能不能做到 | 怎么做到的 |
|---|---|---|
| 搜 Z-Library | **不能**，客户端无解 | 官方所有域名与镜像在境内均不可达（见 §2）。GitHub 上那些 zlib 项目只是"客户端"，域名还是那些域名 |
| 搜 Anna's Archive | **不能** | 同上 |
| 搜 Libgen（书，含中文） | **能** | 走 `libgen.bz` 这一个可达镜像；下载 CDN 的 HTTPS 被阻断，**HTTP 是通的**，直链降级即可 |
| 搜论文 / 按 DOI 取 PDF | **能** | Sci-Hub `sci-hub.st` → `sci-net.xyz`，实测下到 5.5 MB 真 PDF |
| 搜公版精校书（EPUB） | **能** | Standard Ebooks，直链要带 `?source=download`，否则拿到的是跳转页 |
| 搜预印本 | **能**，有限流 | arXiv 官方 API，短时间多次会 `429 Rate exceeded.` |

一句话：**Z-Library 那条路在境内是断的，没有任何 App 能绕过去；Libgen 这条镜像路是通的，覆盖的品类基本一致。**

---

## 2. 实测可达性（2026-11-19）

`000` = 连不上（DNS 污染 / RST / TLS 阻断）。

| 站点 | 结果 | 备注 |
|---|---|---|
| `libgen.bz` | **200** | 检索 `/index.php?req=`、票据 `/ads.php?md5=`、`get.php` 均正常 |
| `libgen.pw` | 200 | 备选镜像 |
| `libgen.is` `.rs` `.st` `.la` `.li` `.gs` `.vg` `.lc` | 000 | 全灭 |
| `cdn5.booksdl.lc`（Libgen 文件 CDN） | **HTTPS 000 / HTTP 200** | 只封了 TLS，明文能下；实测 1,084,071 字节，文件头 `%PDF-1.4` |
| `library.lol` | 000 | Libgen 的另一个分发口，不通 |
| `sci-hub.st` | **200** → `sci-net.xyz` | 302 跳转；PDF 在页面 `<iframe src>` 或 `href="/storage/…pdf"` |
| `sci-hub.ru` | 200 | 备选 |
| `sci-hub.se` `.wf` | 000 | |
| `standardebooks.org` | **200** | EPUB 直链必须带 `?source=download`（不带会回 8.8 KB 的"下载已开始"页） |
| `export.arxiv.org` | 200 / 偶发 429 | Atom API；`arxiv.org/pdf/…` 直下 1.2 MB PDF 正常 |
| `pdfdrive.com` | 200 | 但搜索结果是 JS 渲染，没接（见 §3 取舍） |
| `jiumodiary.com`（鸠摩搜书） | 200 | 结果也是 JS 渲染，且外链大量指向被封域名，没接 |
| `ncpssd.org`（国家哲学社会科学文献中心） | 200 | 国内源，下载要注册，未接 |
| `z-lib.io` `z-library.sk` `1lib.sk` `singlelogin.re` `z-lib.gd` `z-lib.id` `z-lib.click` `z-lib.fm` `z-library.pub` `zlibrary.to` `singlelogin.rs` `1lib.domains` | 000 | 全灭 |
| `annas-archive.org` `.se` `.li` `.gs` `.gd` | 000 | 全灭 |
| `gutenberg.org`、`openlibrary.org`、`archive.org`、`doaj.org`、`core.ac.uk`、`manybooks.net`、`bookfi.net`、`booksc.org`、`en.wikisource.org` | 000 | 全灭 |

---

## 3. GitHub 上的相关项目（星数 / 最近提交取自 GitHub API，2026-11-19）

| 项目 | 星 | 最近提交 | 是什么 | 对"不用 VPN"有用吗 |
|---|---|---|---|---|
| `janeczku/calibre-web` | 18580 | 2026-11-15 | 自建 calibre 书库的 Web 前端 | 有用但间接：书得你自己有，检索是本地书库 + 豆瓣/Google 元数据 |
| `zu1k/book-searcher` | 6291 | 2026-03-06 | 把 Libgen 元数据 dump 灌进自建索引，本地极速搜索 | **有用**：检索完全离线；但**拿书**仍要访问境外存储 |
| `talebook/talebook` | 5910 | 2026-11-16 | 上面 calibre-web 的整合发行版 | 同上 |
| `ethanwillis/zotero-scihub` | 4189 | 2026-11-02 | Zotero 插件，按 DOI 自动抓 PDF | 思路同本仓库的 Sci-Hub 源 |
| `dstark5/Openlib` | 2524 | 2026-01-18 | Anna's Archive 下载/阅读客户端 | **没用**：域名本身在境内不可达 |
| `heartleo/zlib` | 2094 | 2026-11-19 | Z-Library 命令行客户端（搜索/下载/发到设备） | **没用**：要登录 zlib 域名 |
| `iosifache/annas-mcp` | 1129 | 2026-06-26 | Anna's Archive 的 MCP / CLI | 同上 |
| `leovan/SciHubEVA` | 1117 | 2026-03-08 | 跨平台 Sci-Hub 图形客户端 | 思路可用，我们直接实现了 DOI→PDF |
| `zaytoun/scihub.py` | 1078 | 2021-11-25 | Sci-Hub 的 Python API | 已停更，但镜像轮换逻辑可参考 |
| `zelestcarlyone/stacks` | 861 | 2026-03-03 | Anna's Archive 下载管理器 | 没用（域名不可达） |
| `sertraline/zlibrary` | 478 | 2025-04-12 | zlib 非官方 API 封装 | 没用（同上） |
| `harrison-broadbent/libgen-api` | 221 | 2024-07-18 | Libgen 检索 Python 库 | **有参考价值**：`search.php` 与 `ads.php → get.php` 的取链顺序 |
| `onurhanak/libgen-api-enhanced` | 80 | 2026-11-13 | 同上，加了直链 | 同上 |
| `LZZLHY/hlib` | 34 | 2026-06-27 | 鸿蒙 Z-Library 客户端，走"公开镜像 API" | 思路可看，镜像同样不可达 |

**关键判断**：这些项目解决的是"怎么用"，不解决"能不能连上"。境内唯一能改命的是**换一个可达的镜像入口**（Libgen 的 `.bz` 就是），或者**自建反代**（Cloudflare Worker / 境外 VPS 反代 zlib 域名，需要一个自己的域名）。前者已经能用，后者是运维问题、不是代码问题。

---

## 4. 本 App 已落地的实现

代码位置：`lib/lit/`（源适配器）+ `lib/ui/lit_page.dart`（界面），入口在「找书」页右上角 **文献**。

### 4.1 四个源

| 源 | 调用链 | 实测 |
|---|---|---|
| Libgen | `libgen.bz/index.php?req=` 检索 → `ads.php?md5=` 取票据 → `get.php` 拿 **307** → Location 指向 `cdnN.booksdl.lc` → **scheme 改 http** 再下 | 25 条结果 / 1,084,071 字节 `%PDF-1.4` |
| Sci-Hub | 查询串里提 DOI → `sci-hub.st/<doi>` 不跟随重定向拿落地域名 → 页内 `<iframe src>` 或 `href="/storage/…pdf"` | `10.1038/nature14539` → `sci-net.xyz/storage/…/Deep-learning.pdf`，5,549,808 字节 |
| Standard Ebooks | `/ebooks?query=` 列表 → `/ebooks/<作者>/<slug>/downloads/<作者>_<slug>.epub?source=download` | `pride and prejudice` → 831,932 字节 EPUB |
| arXiv | `export.arxiv.org/api/query?search_query=all:"…"` → Atom 里 `rel="related" title="pdf"` | 2 条 / `arxiv.org/pdf/…` 1,226,065 字节 |

### 4.2 三个只有踩过才知道的坑

1. **307 不是 302**。`libgen.bz/get.php` 返回 307，只认 301/302 的客户端会直接判失败。
2. **CDN 只封了 TLS**。`https://cdn5.booksdl.lc/…` 连接被掐（curl 退出码 35），`http://` 同路径 200。降级只对 `booksdl.lc` / `libgen.*` 自家的存储域做，别把正常站点也拖到明文。
3. **Standard Ebooks 不带 `?source=download` 会拿到 8.8 KB 的 HTML**，内容和真 EPUB 完全不同，不校验就会写进一个假文件。

### 4.3 下载后的分流

| 格式 | 去哪 | 说明 |
|---|---|---|
| EPUB / TXT | **内置阅读** | 直接 `app.importLocalFile()` 进书架，正文/目录/分页/听书全都可用 |
| ZIP / CBZ（漫画） | **内置阅读** | 走漫画导入通道 |
| PDF / DOC / DOCX / CAJ / DJVU / MOBI / AZW3 | **系统其他应用** | `ACTION_VIEW` + FileProvider；没有可处理的应用时自动转分享 |

PDF/DOC/CAJ 一律不在应用内解析——这是产品线约定，也省掉了字体、公式、扫描件 OCR 这一堆必然做不好的东西。

---

## 5. 怎么用

1. 「找书」→ 右上角 **文献**；
2. 输入书名/作者 → 默认四个源同时搜；也可以只选一个源；
3. 直接输 DOI（`10.1038/nature14539` 或 `https://doi.org/…`）→ Sci-Hub 单独出结果；
4. 点条目 → 自动下载：
   - EPUB/TXT → 提示"已导入《…》，共 N 章"，回书架就能读；
   - PDF 等 → 调起系统里的阅读器；文件同时留在 `files/lit/`，可随时分享。

命令行验证（开发用，不需要装 App）：

```bash
dart run tool/lit_smoke.dart "deep learning"
# [libgen] 25 条 → 直链 http://cdn5.booksdl.lc/... → 落盘 1084071 字节 %PDF-1.4
# [scihub] 10.1038/nature14539 → https://sci-net.xyz/storage/.../Deep-learning.pdf
# [se] 831932 字节 Pride and Prejudice
```

---

## 6. 边界

- 只做个人学习检索，下载内容不二次分发、不商用。
- Libgen 镜像会漂。适配器里 `hosts` 是列表，按顺序试；新增镜像只改这一个数组。

---

## 7. 2026-12 复测与 v1.26.9 的修正

上一版（§1/§2）的结论有几处已经过时，本节是重新实测后的口径。测试条件不变：境内家庭宽带、无代理、`curl` 直连。

### 7.1 复测结果

| 目标 | 结果 | 说明 |
|---|---|---|
| `api.unpaywall.org` | **200** | 免 key 免登录，只要一个 email 参数 |
| `api.crossref.org` | **200** | 书目元数据 |
| `export.arxiv.org` | **301 → 200** | Atom API 正常 |
| `libgen.bz` | **200** | 仍是唯一可用的 Libgen 镜像；`libgen.gl` 本轮已 000 |
| `annas-archive.gl` | **302** | 唯一回话的 Anna's 镜像，跟进去是 DDoS-Guard JS 挑战（403） |
| `annas-archive.gd` / `.pk` / `.org` / `.se` / `.li` | 000 | 全灭 |
| `z-lib.gd` / `.sk` / `zh.z-lib.gs` / `.gs` / `singlelogin.re` / `1lib.sk` / `zlibrary-global.se` | 000 | **全部 000**，无 DNS 或 RST |
| `openlibrary.org` / `gutendex.com` / `api.openalex.org` / `doaj.org` / `europepmc.org` / `scholar.archive.org` / `api.core.ac.uk` / `library.oapen.org` | 000 | 「十个免 key 学术源」那类宣传在本环境**全部不可用**，别照搬 |

一句话：**新增可用源只有 Unpaywall**；Anna's 只有 `.gl` 且需要真实浏览器；Z-Library 仍然全断。

### 7.2 因此改了什么

1. **新增 Unpaywall 源**（`lib/lit/unpaywall_source.dart`），排在 Sci-Hub 之前：先给合法 OA 全文，没有才走灰色渠道。Crossref 的下载链从「直接 Sci-Hub」改成「Unpaywall → Sci-Hub」两步。
   - 关键细节：**只认 `url_for_pdf`**。`best_oa_location.url` 常常是 PMC 的文章落地页，`LitNet.download` 会拿到 `text/html` 然后按类型闸门报「拿到的是一张网页」。
   - `doiOf()` 能从裸 DOI、`doi.org` 链接、甚至一句话里挖出 DOI，并去掉尾随的 `.,;)`。
2. **Anna's Archive 镜像表**从 `.org/.se/.li`（全灭）改成 `.gl/.gd/.pk`，并加**两级通道**：纯 HTTP 先试，遇 DDoS-Guard 挑战页（`<title>DDoS-Guard</title>` + `check.ddos-guard.net/check.js`）就升级到常驻 WebView（`GoWebChannel`）让真实浏览器把质询过掉。`HttpClient` 不执行 JS，永远过不去这一关 —— 这是纯 Dart 客户端的天花板。
3. **Z-Library 登录加「域名」输入框**：内置域名表在本环境全 000，用户必须能自己填一个当前可用的域名（`zlib doctor` 或官方渠道获取），否则登录接口形同虚设。

### 7.3 三个上游 MCP 仓库为什么没有照搬

`yashimosh/biblio-mcp`、`vernikr/biblio-mcp`、`jmrplens/libgen-mcp` 都是**本地 stdio 进程**（Node / Go），Flutter 起不来一个 Node/Go 子进程并做 stdio 握手；能移植的只有它们调用的 HTTP 接口。而它们的镜像表（Anna's `.is/.rs/.st/.gs/.vg`、Libgen `.is/...`、Z-Library 一堆域名）在本环境**全部 000**。所以「照搬它们的源表」= 把一批死域名搬进来，是负收益。这一版只移植了它们唯一真正提供了、而我们没有的能力：DOI → 合法 OA 全文（Unpaywall）。

