# 全资料下载阅读 App —— 站点适配与集成架构

> 底座：`so-novel`（抓取/清洗/导出骨架）+ `fanqienovel-downloader`（番茄签名与解密链路）
> 内核：Flutter（Dart）单进程 + 规则引擎 + 原生通道
> 范围：网文 58 站、文献 33 站、漫画 13 站、代码检索 4 源
> 阅读能力：文本 / EPUB / 漫画内置阅读；PDF / DOC / CAJ **只下载 + 唤起外部打开**，不做内部解析预览

标注约定：
- **已知** = 有公开实现或官方文档可对照（仓库 / 接口 / 字段写具体值）
- **待核实** = 站点存在、路径需抓包确认（写形态，不写猜测的具体串）
- **漂移** = 域名或签名算法历史上多次变更，必须做运行时探测

---

## 1. 项目溯源简表

| 项目 | 语言 | 覆盖 | 可复用的东西 | 不建议照搬的东西 | 位置 |
|---|---|---|---|---|---|
| **so-novel** | Java (JavaFX) | 起点/番茄/七猫/QQ阅读/纵横等 20+ 网文站 | 站点规则的组织方式（Rule 类 → 搜索/目录/正文三段）、EPUB 打包器、章节清洗器、并发下载骨架 | JavaFX UI、单机内存任务队列、硬编码在类里的规则（无法热更新） | `github.com/freeok/so-novel` |
| **fanqienovel-downloader** | Python | 番茄小说 | 番茄请求签名（`sign` + `device_id`）、正文解密 `Base64(iv‖AES-CBC(gzip(markup)))`、`crypt_status==2` 时重新 registerkey 的时序 | 串行下载、无断点续传、Cookie 手工填写 | `github.com/ying-ck/fanqienovel-downloader` |
| **legado（阅读）** | Kotlin | 通用书源规范 | **书源 JSON 规范**（searchUrl / ruleSearch / ruleToc / ruleContent）、`@` 逐层下钻语义、JS 规则的注入点 | Android 端 UI、Dalvik 上的 JS 引擎绑定 | `github.com/gedoor/legado` |
| **LightNovel-Crawler** | Python | 数百个轻小说/网文源 | 源定义的声明式写法（`sources/*.py` 里 search/parse 分离）、多语言站点模板 | 已有大量源直接抄会有版权与维护风险 | `github.com/dipu-bd/lightnovel-crawler` |
| **zlibrary（Go）** | Go | Z-Library | `/eapi/book/search` 与 `/eapi/book/<id>/<hash>/file` 的调用顺序、个人域名登录换 cookie | 已停止维护 | `github.com/zu1k/zlibrary` |
| **gutendex** | Python | 古登堡 | Gutenberg 的 JSON 检索层（比直连 OPDS 好解析） | — | `gutendex.com` |
| **arxiv 官方 API** | — | arXiv | Atom 检索 + `pdf` 直链拼接 | — | `export.arxiv.org/api/query` |
| **Open Library / Internet Archive** | — | 开放图书馆 | `search.json` 检索、`ia` 借阅元数据 | 借阅内容有 DRM，只取 metadata | `openlibrary.org/developers/api` |
| **CORE / DOAJ** | — | 开放获取论文 | OAI-PMH 与 REST 检索，`fullTextLink` 直接给 PDF | CORE 需 API key | `core.ac.uk/services/api`、`doaj.org/api/v2` |

**取舍结论**：把 so-novel 的「三段式规则」抽成 JSON（可热更新、可 import legado 书源），把 fanqienovel-downloader 的番茄链路做成**独立适配器**（签名+解密不能塞进通用规则引擎），其余站点以规则覆盖率优先、代码适配器兜底。

---

## 2. 全站点适配规则

### 2.1 统一适配层

三种适配器，`manifest` 里用 `adapter` 字段选择：

| adapter | 适用 | 能力 |
|---|---|---|
| `rule` | 绝大多数网文/漫画站 | JSON 规则：搜索 / 详情 / 目录 / 正文 / 图片；支持 XPath、CSS、JSONPath、正则、`@` 下钻、`<js>` 片段 |
| `native` | 番茄、微信读书、拷贝漫画、哔哩哔哩漫画 | Dart 实现签名、解密、分页游标；规则引擎只负责调度 |
| `index` | NovelUpdates、鸠摩搜书、Anna's Archive | 只做**跨站检索**，命中后转交下游站点适配器 |

### 2.2 规则 JSON（so-novel / legado 兼容）

字段与 legado 书源一一对应，额外补 so-novel 需要的导出信息：

```json
{
  "schema": "moyue.source/2",
  "name": "番茄小说",
  "url": "https://fanqienovel.com",
  "type": "novel",
  "adapter": "native",
  "enabled": true,
  "group": "网文/免费",
  "charset": "utf-8",
  "timeoutMs": 12000,
  "concurrency": 3,
  "headers": {
    "User-Agent": "Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/120 Mobile Safari/537.36",
    "Referer": "https://fanqienovel.com/"
  },
  "searchUrl": "https://fanqienovel.com/api/author/search/search_book/v1?filter=127,127,127,127&page_count=10&page_index={{page}}&query_type=0&query_word={{key}}",
  "ruleSearch": {
    "bookList": "$.data.search_book_data_list[*]",
    "name": "$.book_name",
    "author": "$.author",
    "bookUrl": "/page/{{$.book_id}}",
    "coverUrl": "$.thumb_url",
    "intro": "$.abstract",
    "kind": "$.category"
  },
  "ruleBookInfo": {
    "init": "/page/{{$.book_id}}",
    "name": "meta[property=og:novel:book_name]@content",
    "author": "meta[property=og:novel:author]@content",
    "coverUrl": "meta[property=og:image]@content",
    "intro": "meta[property=og:description]@content",
    "tocUrl": ""
  },
  "ruleToc": {
    "chapterList": "$.data.chapterList[*]",
    "chapterName": "$.title",
    "chapterUrl": "/reader/{{$.item_id}}"
  },
  "ruleContent": {
    "content": "$.data.content"
  },
  "nativeHooks": {
    "search": "fanqie.search",
    "toc": "fanqie.toc",
    "content": "fanqie.content",
    "sign": "fanqie.sign"
  },
  "crypto": {
    "contentEncoding": "base64(aes-cbc(gzip(html)))",
    "keySource": "registerkey",
    "retryOnCryptStatus": 2
  },
  "health": {
    "lastOkAt": "2026-11-18T22:10:00+08:00",
    "successRate30d": 0.94,
    "avgLatencyMs": 780,
    "state": "ok"
  }
}
```

规则能力矩阵（与 legado 对齐，实现见规则引擎）：

| 语法 | 含义 | 例子 |
|---|---|---|
| `$.a.b` | JSONPath | `$.data.list[*]` |
| `//div[@class="x"]` | XPath | `//ul[@id="chapterList"]/li/a` |
| `a@href` | `@` 取属性 | 与 legado 的 `@` **同义**（逐层下钻语义相反，见 2.5） |
| `<js>...</js>` | JS 片段，`result` 为入参/出参 | `<js>result.replace(/\s+/g,'')</js>` |
| `{{key}}` | URL 模板 | `{{page}}`、`{{$.book_id}}` |
| `##regex##` | 正则替换 | `##第(.*?)章##$1` |
| `@Header:{Referer:host}` | 图片请求头 | 防盗链 CDN |

### 2.3 网文站点（58）

`适配` 栏第一个值是适配器类型，第二个值是该源的**来源仓库/规则出处**。
`接口` 栏写的是**首个可用入口**；`·` 后为鉴权方式。`防护` 栏写加密/反爬手段。

| # | 站点 | 主域名 / 备用 | 适配 | 接口 · 鉴权 | 防护 | 限制 | 状态 |
|---|---|---|---|---|---|---|---|
| 1 | 起点中文网 | `www.qidian.com` / `m.qidian.com` | rule+native · so-novel 规则 + 自建签名适配器 | `m.qidian.com/majax/search` · Cookie(`_csrfToken`,`ywguid`,`ywkey`) | 正文自定义字体映射（`font-family: qd_*`），需字体表还原 | VIP 章需订阅；免费章可抓 | 已知，需重登 |
| 2 | 起点读书（App） | `qidian.com` | native · 自建适配器（签名/解密） | App 私有 protobuf 接口 | 设备指纹 + 签名 | 需真实登录态 | 待核实 |
| 3 | 起点国际 | `www.webnovel.com` | rule · so-novel / legado 书源 | `www.webnovel.com/search?keywords=` · 无 | 部分章节 `privilege` 限权 | 免费章可抓 | 已知 |
| 4 | QQ阅读 | `book.qq.com` / `yuedu.qq.com` | rule · so-novel / legado 书源 | `book.qq.com/search?keyword=` · Cookie | 与起点同源字体加密 | VIP 限权 | 已知 |
| 5 | 微信读书 | `weread.qq.com` | native · 自建适配器（签名/解密） | `weread.qq.com/web/book/info`、`/web/book/chapterInfos` · Cookie(`wr_vid`,`wr_skey`) | 正文 `e_` 加密字段，需 hmac 解 | 无限卡/付费书不可取 | 已知 |
| 6 | 七猫中文网 | `www.qimao.com` / `m.qimao.com` | native · 自建适配器（签名/解密） | `api-bc.wtzw.com/api/v1/search?q=`、`/api/v1/chapter/content` · 无登录 | `sign` = md5(参数排序+盐)，盐随版本变 | 免费站，限频 | 已知，签名漂移 |
| 7 | 番茄小说 | `fanqienovel.com` | native · 自建适配器（签名/解密） | `api.fanqienovel.com/api/author/search/search_book/v1` · Cookie(`sessionid`)+`sign` | 正文 `Base64(iv‖AES-CBC(gzip))`，`crypt_status==2` 需重取 key | 免费站，强风控 | 已知 |
| 8 | 书旗小说 | `www.shuqi.com` / `m.shuqi.com` | rule · so-novel / legado 书源 | `www.shuqi.com/search?keyword=` · 无 | 部分书需登录 | 限频 | 待核实 |
| 9 | 纵横中文网 | `www.zongheng.com` | rule · so-novel / legado 书源 | `search.zongheng.com/search/book` · 无 | 正文分页 `_1.html` | VIP 限权 | 已知 |
| 10 | 掌阅 | `www.zhangyue.com` / `ireader.com` | rule · so-novel / legado 书源 | `www.zhangyue.com/search` · 登录 | H5 加密正文 | 付费书不可取 | 待核实 |
| 11 | 咪咕阅读 | `www.migu.cn` / `m.migu.cn` | rule · so-novel / legado 书源 | `www.migu.cn/read/search` · 登录 | 内容接口签名 | 需手机号登录 | 待核实 |
| 12 | 华为阅读 | `reader.huawei.com` | native · 自建适配器（签名/解密） | App/H5 私有接口 | 华为账号 OAuth | 需设备生态登录 | 待核实 |
| 13 | 小米阅读 | `reader.mi.com` | rule · so-novel / legado 书源 | `reader.mi.com/search` · 小米账号 | 内容加密 | 需小米账号 | 待核实 |
| 14 | 晋江文学城 | `www.jjwxc.net` | rule · so-novel / legado 书源 | `www.jjwxc.net/search.php?kw=` · Cookie | 正文使用**反爬字体**（PUA 映射）+ `novelid` 校验 | VIP 章需订阅 | 已知 |
| 15 | 创世中文网 | `chuangshi.qq.com` | rule · so-novel / legado 书源 | `chuangshi.qq.com/bk/` · QQ 登录 | 与 QQ阅读同源 | VIP 限权 | 已知 |
| 16 | 云起书院 | `yunqi.qq.com` | rule · so-novel / legado 书源 | `yunqi.qq.com/search` · QQ 登录 | 同上 | VIP 限权 | 已知 |
| 17 | 潇湘书院 | `www.xxsy.net` | rule · so-novel / legado 书源 | `www.xxsy.net/search` · 登录 | 正文分页 | 部分付费 | 待核实 |
| 18 | 红袖添香 | `www.hongxiu.com` | rule · so-novel / legado 书源 | `www.hongxiu.com/search` · 登录 | 与潇湘同源 | 部分付费 | 待核实 |
| 19 | 17K 小说网 | `www.17k.com` | rule · so-novel / legado 书源 | `www.17k.com/search.html?q=` · 无 | 章节分页 `/p1.html` | VIP 限权 | 已知 |
| 20 | 四月天 | `www.4yt.net` | rule · so-novel / legado 书源 | `www.4yt.net/search` · 登录 | 正文混淆 | 部分付费 | 待核实 |
| 21 | 塔读文学 | `www.tadu.com` | rule · so-novel / legado 书源 | `www.tadu.com/search` · 无 | 章节 JSON 接口 | 限频 | 已知 |
| 22 | 飞卢小说网 | `b.faloo.com` | rule · so-novel / legado 书源 | `b.faloo.com/y_0_0_0_0_2_0_0_1.html?k=` · Cookie | 正文 JS 二次拼接 | VIP 限权 | 已知 |
| 23 | 黑岩阅读 | `www.heiyan.com` | rule · so-novel / legado 书源 | `www.heiyan.com/search` · 登录 | 正文图片化（部分书） | 付费占多 | 待核实 |
| 24 | 息壤中文网 | `www.xrzww.com` | rule · so-novel / legado 书源 | `www.xrzww.com/search` · 无 | 常规 HTML | 无 | 已知 |
| 25 | SF 轻小说 | `book.sfacg.com` | rule · so-novel / legado 书源 | `book.sfacg.com/List/default.aspx?keywords=` · 无 | 正文 `ChapterContent` div | 上架章限权 | 已知 |
| 26 | 刺猬猫 | `www.ciweimao.com` | rule · so-novel / legado 书源 | `www.ciweimao.com/search/result?keyword=` · 登录 | 正文 `chapter-article` + 图片章 | 上架章付费 | 已知 |
| 27 | 不可能的世界 | `www.bukeneng.com` | rule · so-novel / legado 书源 | `www.bukeneng.com/search` · 无 | 常规 | 无 | 待核实 |
| 28 | 奇想宇宙 | `www.qixiang.cc` | rule · so-novel / legado 书源 | 站内搜索 | 常规 | 无 | 待核实 |
| 29 | 轻之文库 | `www.linovel.net` | rule · so-novel / legado 书源 | `www.linovel.net/search?k=` · 无 | 常规 | 部分付费 | 已知 |
| 30 | 次元姬 | `www.ciyuanji.com` | rule · so-novel / legado 书源 | 站内搜索 · 登录 | 常规 | 部分付费 | 待核实 |
| 31 | 长佩文学 | `www.gongzicp.com` | rule · so-novel / legado 书源 | `www.gongzicp.com/search?keyword=` · Cookie | 正文接口 JSON + 短时 token | 部分付费 | 已知 |
| 32 | 书耽 | `www.shubl.com` | rule · so-novel / legado 书源 | `www.shubl.com/search` · 登录 | 常规 | 部分付费 | 待核实 |
| 33 | 盐言故事 | `www.zhihu.com`（盐选专栏） | native · 自建适配器（签名/解密） | 知乎 API · Cookie(`z_c0`) | 内容签名 `x-zse-96` | 会员内容不可取 | 待核实 |
| 34 | 豆瓣阅读 | `read.douban.com` | rule · so-novel / legado 书源 | `read.douban.com/search?q=` · 登录 | 正文 AES 加密 | 付费书不可取 | 已知 |
| 35 | 海棠 | 域名漂移（`haitang*`） | rule · so-novel / legado 书源 | HTML 解析 · Cookie | Cloudflare + 频繁换域 | 需登录 | 漂移 |
| 36 | 废文 | `sosad.fun` | rule · so-novel / legado 书源 | 站内搜索 · 邀请码登录 | Cloudflare | 邀请制 | 漂移 |
| 37 | 白熊阅读 | `www.bearead.com` | rule · so-novel / legado 书源 | `www.bearead.com/search` · 登录 | 常规 | 部分付费 | 待核实 |
| 38 | 花语女生网 | `www.huayu.com` | rule · so-novel / legado 书源 | 站内搜索 · 无 | 常规 | 无 | 待核实 |
| 39 | 趣阅 | `www.quyue.com` | rule · so-novel / legado 书源 | 站内搜索 | 常规 | 部分付费 | 待核实 |
| 40 | 米读小说 | `www.miduread.com` | native · 自建适配器（签名/解密） | App 接口 + 签名 | 强风控，设备指纹 | 免费站 | 待核实 |
| 41 | 红豆免费小说 | `hongdou.*` | rule · so-novel / legado 书源 | 站内搜索 | 常规 | 免费站 | 待核实 |
| 42 | 红果免费短剧/小说 | `fanqie` 系同源 | native · 自建适配器（签名/解密） | 复用番茄链路 | 同番茄 | 同番茄 | 待核实 |
| 43 | 乐读 | `www.ledu.com` | rule · so-novel / legado 书源 | 站内搜索 | 常规 | 部分付费 | 待核实 |
| 44 | 淘小说 | App 内 | native · 自建适配器（签名/解密） | 私有接口 | 设备指纹 | 免费站 | 待核实 |
| 45 | TapRead | `www.tapread.com` | rule · so-novel / legado 书源 | `www.tapread.com/search?keyword=` · 无 | 常规 | 部分付费 | 已知 |
| 46 | NovelUpdates | `www.novelupdates.com` | index · 自建索引转接器 | `www.novelupdates.com/?s=&post_type=seriesplans` · 无 | Cloudflare 中等 | 仅索引，不含正文 | 已知 |
| 47 | BoxNovel | `boxnovel.com` | rule · so-novel / legado 书源 | `boxnovel.com/?s=&post_type=wp-manga` · 无 | Cloudflare | 广告多 | 已知 |
| 48 | FoxNovel | `www.foxnovel.com` | rule · so-novel / legado 书源 | WordPress 搜索 | Cloudflare | 广告多 | 待核实 |
| 49 | 连城读书 | `www.lcwang.com` | rule · so-novel / legado 书源 | 站内搜索 · 登录 | 常规 | 部分付费 | 待核实 |
| 50 | 逐浪小说网 | `www.zhulang.com` | rule · so-novel / legado 书源 | `www.zhulang.com/search` · 无 | 章节分页 | VIP 限权 | 已知 |
| 51 | 烟雨红尘 | `www.cc222.com` | rule · so-novel / legado 书源 | 站内搜索 | 常规 | 部分付费 | 待核实 |
| 52 | 凤鸣轩 | `www.fmx.cn` | rule · so-novel / legado 书源 | 站内搜索 | 常规 | 部分付费 | 待核实 |
| 53 | 世纪文学 | `www.2100book.com` | rule · so-novel / legado 书源 | 站内搜索 | 常规 | 无 | 待核实 |
| 54 | 幻剑书盟 | `www.hjsm.tom.com` | rule · so-novel / legado 书源 | 站内搜索 | 常规 | 站点多处半停 | 待核实 |
| 55 | 翠微居 | `www.cuiweiju.com` | rule · so-novel / legado 书源 | 站内搜索 | 常规 | 部分付费 | 待核实 |
| 56 | 看书网 | `www.kanshu.com` | rule · so-novel / legado 书源 | 站内搜索 | 常规 | 部分付费 | 待核实 |
| 57 | 铁血读书 | `book.tiexue.net` | rule · so-novel / legado 书源 | `book.tiexue.net/search` | 常规 | 军事类限权 | 待核实 |
| 58 | 中读 / 每天读点故事 | `www.zhongdu.cn`、`www.dudiangushi.com` | rule · so-novel / legado 书源 | 站内搜索 · 登录 | 常规 | 付费占多 | 待核实 |

### 2.4 文献站点（33）

文献类统一策略：**只取元信息 + 直链，绝不内嵌解析 PDF**。取到直链后保存原文件，交给系统 `ACTION_VIEW`。

| # | 站点 | 主域名 / 备用 | 适配 | 接口 · 鉴权 | 防护 | 限制 | 状态 |
|---|---|---|---|---|---|---|---|
| 1 | Z-Library | `z-lib.io` / `z-library.sk` / `1lib.sk` | native · 自建适配器（签名/解密） | `POST /eapi/book/search`、`GET /eapi/book/{id}/{hash}/file` · 个人域名登录 cookie | Cloudflare + 域名轮换 | 每日下载额度 | 漂移 |
| 2 | Libgen | `libgen.is` / `libgen.rs` / `libgen.st` | rule · so-novel / legado 书源 | `search.php?req=` → `md5` → `get.php?md5=` | 无强防护，镜像多 | 单 IP 限流 | 已知 |
| 3 | Sci-Hub | `sci-hub.se` / `.st` / `.ru` | rule · so-novel / legado 书源 | `/{doi}` 页面内嵌 `pdf` iframe/embed | Cloudflare | DOI 需有库存 | 漂移 |
| 4 | Anna's Archive | `annas-archive.org` / `.li` / `.se` | native · 自建适配器（签名/解密） | `/search?q=`、`/dyn/api/fast_download.json?md5=` · API key（免费账号） | Cloudflare + 限速 | 快速下载需会员 | 已知 |
| 5 | BookFI | `bookfi.net` | rule · so-novel / legado 书源 | Libgen 前端，同 2 | 同 2 | 同 2 | 已知 |
| 6 | BookSC | `booksc.org` | rule · so-novel / legado 书源 | Libgen 前端 | 同 2 | 同 2 | 已知 |
| 7 | PDF Drive | `www.pdfdrive.com` | rule · so-novel / legado 书源 | `www.pdfdrive.com/search?q=` → `/download/` | Cloudflare | 广告中间页 | 已知 |
| 8 | Free PDF Books | 未核实 | rule · so-novel / legado 书源 | 站内搜索 | — | — | 待核实 |
| 9 | 古登堡 | `www.gutenberg.org` | rule · so-novel / legado 书源 | `gutendex.com/books?search=`（推荐）或 OPDS | 无 | 公共领域 | 已知 |
| 10 | Open Library | `openlibrary.org` | rule · so-novel / legado 书源 | `openlibrary.org/search.json?q=`、`/works/{id}.json` | 无 | 借阅本有 DRM，只取元数据 | 已知 |
| 11 | ManyBooks | `manybooks.net` | rule · so-novel / legado 书源 | `manybooks.net/search?q=` | 中等 | 免费书为主 | 已知 |
| 12 | Standard Ebooks | `standardebooks.org` | rule · so-novel / legado 书源 | `/ebooks?query=`、OPDS `/opds/all` | 无 | 公共领域 | 已知 |
| 13 | DOAJ | `doaj.org` | rule · so-novel / legado 书源 | `doaj.org/api/v2/search/articles/{query}` | 无 | 只给元数据+外链 | 已知 |
| 14 | CORE | `core.ac.uk` | native · 自建适配器（签名/解密） | `api.core.ac.uk/v3/search/works` · API key | 配额限速 | 免费 key 有额度 | 已知 |
| 15 | arXiv | `arxiv.org` | rule · so-novel / legado 书源 | `export.arxiv.org/api/query?search_query=` → `pdf` 直链 | 无 | 每小时请求上限 | 已知 |
| 16 | PubMed Central | `www.ncbi.nlm.nih.gov` | rule · so-novel / legado 书源 | E-utilities `esearch`/`efetch` · 无（建议带 tool+email） | 3 req/s 上限 | OA subset 才有全文 | 已知 |
| 17 | 百度文库 | `wenku.baidu.com` | native · 自建适配器（签名/解密） | `wenku.baidu.com/search` · 登录 | 强反爬（`wappass`、验证码、字体混淆） | 付费文档不可取 | 高风险 |
| 18 | 豆丁网 | `www.docin.com` | rule · so-novel / legado 书源 | `www.docin.com/search.do?searchcat=` | 中等 | 付费文档不可取 | 待核实 |
| 19 | 道客巴巴 | `www.doc88.com` | rule · so-novel / legado 书源 | 站内搜索 → `/p-{id}.html` | 图片化预览、需登录 | 付费文档不可取 | 待核实 |
| 20 | 原创力文档 | `max.book118.com` | rule · so-novel / legado 书源 | 站内搜索 | 图片化预览 | 付费 | 待核实 |
| 21 | 爱学术 | `www.ixueshu.com` | rule · so-novel / legado 书源 | 站内搜索 | 中等 | 部分需机构 | 待核实 |
| 22 | 知网 | `www.cnki.net` | native · 自建适配器（签名/解密） | 检索页 + 机构登录 | 强签名、`KNS` 加密参数 | 需机构订阅 | 高风险 |
| 23 | 万方 | `www.wanfangdata.com.cn` | native · 自建适配器（签名/解密） | 检索页 + 机构登录 | 强签名 | 需机构订阅 | 高风险 |
| 24 | 维普 | `www.cqvip.com` | native · 自建适配器（签名/解密） | 检索页 + 机构登录 | 强签名 | 需机构订阅 | 高风险 |
| 25 | 超星 | `www.chaoxing.com` | native · 自建适配器（签名/解密） | 检索 + 机构登录；`ssreader` 阅读器协议 | 强签名 | 需机构订阅 | 高风险 |
| 26 | 国家数字图书馆 | `www.nlc.cn` | rule · so-novel / legado 书源 | 站内检索 | 中等 | 部分需读者卡 | 待核实 |
| 27 | 世界数字图书馆 | `www.wdl.org` → `loc.gov` 归档 | rule · so-novel / legado 书源 | `loc.gov` 检索 API | 无 | 已并入 LOC | 已知 |
| 28 | 鸠摩搜书 | `www.jiumodiary.com` | index · 自建索引转接器 | 聚合检索（网盘/文献） | 中等 | 结果外链，需二次抓 | 已知 |
| 29 | Bookzz | `bookzz.org` → Z-Library | rule · so-novel / legado 书源 | 同 1（旧域名跳转） | 同 1 | 同 1 | 漂移 |
| 30 | Ebookee | `ebookee.com` | rule · so-novel / legado 书源 | 站内搜索 | 中等 | 广告中间页 | 待核实 |
| 31 | Sci-Hub 镜像集 | 多镜像 | rule · so-novel / legado 书源 | 同 3 | 同 3 | 同 3 | 漂移 |
| 32 | Libgen 镜像集 | `libgen.li` 等 | rule · so-novel / legado 书源 | 同 2 | 同 2 | 同 2 | 漂移 |
| 33 | PubMed（摘要） | `pubmed.ncbi.nlm.nih.gov` | rule · so-novel / legado 书源 | E-utilities | 同 16 | 无全文时只存摘要 | 已知 |

### 2.5 漫画站点（13）

漫画统一：批量拉图 → 按话打包 → 内置阅读器（`PageView` + 预取前后各 2 话）。图片请求头按 CDN 单独配。

| # | 站点 | 主域名 / 备用 | 适配 | 接口 · 鉴权 | 防护 | 限制 | 状态 |
|---|---|---|---|---|---|---|---|
| 1 | 哔哩哔哩漫画 | `manga.bilibili.com` | native · 自建适配器（签名/解密） | Twirp：`/twirp/comic.v1.Comic/Search`、`/Comic/GetImageIndex` · Cookie(`SESSDATA`) | 图片 `Referer` 校验 + 短时 `token` | 付费话不可取 | 已知 |
| 2 | 腾讯动漫 | `ac.qq.com` | rule · so-novel / legado 书源 | `ac.qq.com/Comic/searchList` · 无 | 图片 `Referer` | VIP 话限权 | 待核实 |
| 3 | 快看漫画 | `www.kuaikanmanhua.com` | native · 自建适配器（签名/解密） | `api.kkmh.com` 检索+章节 · 无 | `nonce`+`sign`，图片 CDN 防盗链 | 付费话不可取 | 待核实 |
| 4 | 爱奇艺漫画 | `manhua.iqiyi.com` | rule · so-novel / legado 书源 | 站内搜索 | 图片防盗链 | 部分付费 | 待核实 |
| 5 | 微博动漫 | `manhua.weibo.com` | rule · so-novel / legado 书源 | 站内搜索 · 微博登录 | 图片防盗链 | 部分付费 | 待核实 |
| 6 | 漫画台 | `www.manhuatai.com` | rule · so-novel / legado 书源 | 站内搜索 | 常规 | 部分付费 | 待核实 |
| 7 | 古风漫画网 | `www.gufengmh.com` | rule · so-novel / legado 书源 | 站内搜索 | 常规 | 部分付费 | 待核实 |
| 8 | 极速漫画 | `www.1kkk.com` | rule · so-novel / legado 书源 | 站内搜索 | 图片分页 `?p=` | 部分付费 | 待核实 |
| 9 | 拷贝漫画 | `copymanga.site` / `copymanga.tv` | native · 自建适配器（签名/解密） | `api.copymanga.tv/api/v3/search/comic`、`/comic/{path}/chapter2` | Cloudflare + 图片 `cbc` 加密 | 部分需登录 | 已知，漂移 |
| 10 | 动漫之家 | `www.dmzj.com` | native · 自建适配器（签名/解密） | `api.dmzj.com` v3（参数 AES 加密） | 图片 `Referer` + 接口加密 | 部分付费 | 已知 |
| 11 | 咚漫 | `www.dongmanmanhua.cn` | rule · so-novel / legado 书源 | 站内搜索 · 无 | 图片防盗链 | 部分付费 | 待核实 |
| 12 | PODO | `www.podomanga.com` | rule · so-novel / legado 书源 | 站内搜索 | 防盗链 | 付费为主 | 待核实 |
| 13 | 禁漫天堂 | 域名漂移（`18comic.*`） | native · 自建适配器（签名/解密） | 检索 + `/photo/{id}` 分片图 | Cloudflare + 图片 URL 动态拼接 + 分片 | 需登录 | 漂移 |

### 2.6 代码检索源（4）

用途：找适配器、书源规则、抓包脚本。**只读源码，不整仓镜像**。

落地优先级（每站按此顺序选型，命中即停）：

1. **成熟下载器**已有该站实现 → 只取其规则/接口知识，重写进本仓 manifest；
2. 无 → 检索 **legado 书源**，取 JSON 规则，按 2.7-① 的语义适配；
3. 仍无 → 读**抓包脚本/半成品仓库**的请求构造，落成 `native` 适配器；
4. 都没有 → 手工抓包，写成 `rule` + 必要的 `<js>` 片段。

| 源 | 接口 | 鉴权 | 限流 | 检索要点 |
|---|---|---|---|---|
| GitHub | `api.github.com/search/repositories?q=` 、`/search/code?q=` | 可选 token（`Authorization: Bearer`） | 未鉴权 60/h，鉴权 5000/h | `q=legado 书源 stars:>100 pushed:>2025-01-01`；按 `pushed_at` 排活跃度 |
| Gitee | `gitee.com/api/v5/search/repositories?q=` | 可选 token | 未鉴权 60/min | 国内镜像多，注意 fork 落后 |
| GitCode | `gitcode.com/api/v5/projects?search=` | 可选 token | 未鉴权较严 | GitLab 衍生，路径同 v4 |
| GitLab | `gitlab.com/api/v4/projects?search=` | 可选 token | 未鉴权 10/min（search） | `order_by=last_activity_at` |

筛选打分（`score = 0.45*stars_norm + 0.35*recency + 0.20*adapter_density`）：
`stars_norm = min(1, log10(stars+1)/4)`，`recency = exp(-days_since_push/180)`，
`adapter_density` = 仓库内规则/源文件数 / 100 封顶。低于 0.35 不入库。

### 2.7 坑位清单

1. **两套 `@` 语义相反**：本仓库 `rule_engine` 的 `@` 是「取属性」，`legado_rule` 的 `@` 是「逐层下钻」。导入 legado 源必须走 `legado_rule` 解析器，不能混用。
2. **`sign` 类接口不要写死盐**：七猫、快看、番茄的盐随版本变，必须运行时从 JS 或资源包提取，提取失败立刻降级为 HTML 解析。
3. **字体反爬三态**：① 字体文件静态 → 一次性建映射表；② 字体文件带随机盐 → 每次会话重建；③ PUA 动态映射 → 只能靠 OCR 兜底，成功率写进 `health`。
4. **图片防盗链**：`Referer` 必须用该话章节页的 origin，不能用站点首页。抓图前先 `HEAD`，403 就换 `Referer` 重试一次。
5. **付费/限权判定**：正文接口返回空 + 页面含「购买/订阅」标记 → 标 `locked`，不要把空内容写成空章节污染缓存。
6. **域名漂移**：`manifest` 里每个站留 `mirrors[]`，健康检查按顺序试，命中后回写 `lastGoodMirror`（有效期 24h）。

---

## 3. 集成架构

### 3.1 分层

```
┌──────────────────────────────────────────────────────────┐
│ UI 层（Flutter）                                          │
│  书架 / 找书（跨站搜索） / 详情（换源） / 阅读 / 漫画 / 我的 │
├──────────────────────────────────────────────────────────┤
│ 调度层                                                    │
│  CrossSearchPool · TaskQueue · ResumeStore · HealthMonitor │
├──────────────────────────────────────────────────────────┤
│ 适配层                                                    │
│  RuleAdapter · NativeAdapter(Fanqie/WeRead/Bili/Copymanga) │
│  IndexAdapter(NovelUpdates/Jiumo/Anna)                     │
├──────────────────────────────────────────────────────────┤
│ 基础层                                                    │
│  RequestPool（限速/Cookie/重试） · JsEngine(QuickJS)       │
│  Crypto(AES/CBC/gzip) · Cleaner · Packer(TXT/EPUB/CBZ)     │
├──────────────────────────────────────────────────────────┤
│ 存储层                                                    │
│  files/toc/<bookKey>.json · files/book/<key>/<ch>.txt      │
│  files/comic/<key>/<ch>/<n>.jpg · downloads/*.part         │
└──────────────────────────────────────────────────────────┘
```

### 3.2 路由分发

按 `sourceUrl` 前缀选适配器，`manifest` 是唯一事实来源（可热更新）：

```dart
enum AdapterKind { rule, native, index }

class SourceRouter {
  SourceRouter(this._manifest);
  final List<SourceManifest> _manifest;

  SourceManifest? resolve(String sourceUrl) {
    for (final m in _manifest) {
      if (sourceUrl == m.url) return m;
      for (final mirror in m.mirrors) {
        if (sourceUrl.startsWith(mirror)) return m;
      }
    }
    return null;
  }

  /// 构建执行体：native 优先，rule 兜底。
  SourceAdapter adapterFor(SourceManifest m) {
    if (m.adapter == AdapterKind.native) {
      final built = NativeRegistry.build(m.nativeHooks);
      if (built != null) return built;
    }
    if (m.adapter == AdapterKind.index) return IndexAdapter(m);
    return RuleAdapter(m, jsEngine: JsEngine.shared);
  }
}
```

`NativeRegistry` 是 `hook 名 → 实现` 的注册表，`main()` 里一次性注入：

```dart
void registerNativeAdapters() {
  NativeRegistry
    ..register('fanqie.search', FanqieAdapter.search)
    ..register('fanqie.toc', FanqieAdapter.toc)
    ..register('fanqie.content', FanqieAdapter.content)
    ..register('weread.content', WeReadAdapter.content)
    ..register('bili.search', BiliComicAdapter.search)
    ..register('copymanga.chapter', CopymangaAdapter.chapter);
}
```

**插件加载顺序**（决定「谁覆盖谁」）：

1. `assets/sources.json`（内置，随包）
2. `assets/sources_extra.json`（批量导入，默认不启用）
3. `files/user_sources.json`（用户导入，**覆盖**同 `url` 的内置定义）
4. `files/patches/*.json`（热修：只改单字段，`{url, set:{...}}`，启动时应用）

同 `url` 定义冲突时按上面顺序后写覆盖先写，`builtinUrls` 集合单独记录「不可删除、只能禁用」。

### 3.3 全局请求池

三个硬约束：**按域限速**、**Cookie 隔离**、**失败退避**。

```dart
class RequestPool {
  RequestPool({this.maxPerHost = 3, this.minGap = const Duration(milliseconds: 220)});

  final int maxPerHost;
  final Duration minGap;
  final Map<String, _HostState> _hosts = {};
  final Map<String, CookieJar> _jars = {};

  Future<HttpResponse> get(
    String url, {
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 12),
    int retries = 2,
  }) async {
    final uri = Uri.parse(url);
    final host = uri.host;
    final state = _hosts.putIfAbsent(host, _HostState.new);

    // 1) 并发放行：同一 host 最多 maxPerHost 路
    while (state.running >= maxPerHost) {
      await state.slot.future;
    }
    // 2) 最小间隔：避免「瞬间 20 个请求」被 WAF 判成爬虫
    final wait = state.lastAt.add(minGap).difference(DateTime.now());
    if (wait > Duration.zero) await Future<void>.delayed(wait);

    state.running++;
    state.lastAt = DateTime.now();
    try {
      return await _send(uri, headers: headers, timeout: timeout, retries: retries);
    } finally {
      state.running--;
      if (state.running < maxPerHost) state.slot.complete();
      state.slot = Completer<void>();
    }
  }

  Future<HttpResponse> _send(
    Uri uri, {
    Map<String, String>? headers,
    required Duration timeout,
    required int retries,
  }) async {
    var attempt = 0;
    while (true) {
      try {
        final jar = _jars.putIfAbsent(uri.host, CookieJar.new);
        final resp = await _client.get(
          uri,
          headers: {...?headers, ...jar.headerFor(uri)},
        ).timeout(timeout);
        jar.absorb(uri, resp.headers['set-cookie']);
        // 429 / 503 单独退避：直接抛会被上层当「源失效」，其实是自己太快
        if (resp.status == 429 || resp.status == 503) {
          throw _Throttled(resp.status);
        }
        return resp;
      } on _Throttled catch (e) {
        if (attempt++ >= retries) rethrow;
        await Future<void>.delayed(Duration(seconds: 2 << attempt));
      } catch (_) {
        if (attempt++ >= retries) rethrow;
        await Future<void>.delayed(Duration(milliseconds: 400 * attempt));
      }
    }
  }
}
```

要点：
- **Cookie 按 host 隔离**：同一集团的 `qidian.com` 与 `book.qq.com` 各存一份，登录态互不污染。
- **429 不当失败计数**：退避重试，不写 `_failCount`，否则一次限流会把好源判死。
- `Retry-After` 头存在时优先用它。

### 3.4 断点续传

三处都要断点：**章节正文**、**文件下载**、**漫画图片**。

```dart
/// 文件级续传：.part + 已完成分片索引。
class ResumableDownload {
  ResumableDownload(this.url, this.target);
  final String url;
  final File target;

  File get _part => File('${target.path}.part');
  File get _meta => File('${target.path}.part.json');

  Future<void> run({void Function(int got, int total)? onProgress}) async {
    var offset = 0;
    var etag = '';
    if (await _meta.exists()) {
      final m = jsonDecode(await _meta.readAsString()) as Map<String, dynamic>;
      etag = (m['etag'] as String?) ?? '';
      offset = (m['offset'] as int?) ?? 0;
      // 服务端换了文件就不能续，直接重下
      if (await _remoteEtag() != etag) offset = 0;
    }
    final raf = await _part.open(mode: FileMode.append);
    try {
      final req = HttpClient().getUrl(Uri.parse(url));
      final r = await req;
      final total = r.contentLength + (offset > 0 ? offset : 0);

      if (offset > 0 && etag.isNotEmpty) {
        // 标准 Range 续传
        final origin = await HttpClient().openUrl('GET', Uri.parse(url));
        origin.headers.set('Range', 'bytes=$offset-');
        origin.headers.set('If-Range', etag);
        final rr = await origin.close();
        if (rr.statusCode == 206) {
          await for (final chunk in rr) {
            raf.writeFromSync(chunk);
            offset += chunk.length;
            onProgress?.call(offset, total);
          }
        } else {
          offset = 0; // 206 没给，退化为整段重下
        }
      }

      await _meta.writeAsString(jsonEncode({'etag': etag, 'offset': offset}));
      await raf.close();
      await _part.rename(target.path);
      await _meta.delete();
    } catch (_) {
      await raf.close();
      rethrow;
    }
  }

  Future<String> _remoteEtag() async {
    final req = await HttpClient().headUrl(Uri.parse(url));
    final r = await req.close();
    return r.headers.value('etag') ?? '';
  }
}
```

章节正文的续传不用 Range，用**目录游标**：

```dart
/// 目录级：第 k 章抓好就落盘，进程被杀后从第一个缺章继续。
class ChapterResume {
  ChapterResume(this.bookKey);
  final String bookKey;

  File get _dir => Directory('files/book/$bookKey');
  File _ch(int i) => File('${_dir.path}/$i.txt');

  int firstMissing(int total) {
    for (var i = 0; i < total; i++) {
      final f = _ch(i);
      if (!f.existsSync() || f.lengthSync() == 0) return i;
    }
    return total;
  }
}
```

漫画按 **话 → 图片序号** 两级：`files/comic/<key>/<ch>/<n>.jpg` 缺失即重抓；单话内并发 4，跨话串行（CDN 限速）。

### 3.5 失效检测

不做「全量巡检」，做**分层探测**：

| 层 | 频率 | 成本 | 判据 |
|---|---|---|---|
| L1 运行期 | 每次请求 | 0 | 连续失败 3 次 → `score -= 0.2` |
| L2 抽样 | 每天 1 次，抽 8% 源 | 每源 1 次搜索 | 搜索返回 0 结果且 HTTP 200 → `suspect` |
| L3 深检 | 用户手动 / 每周 | 搜索+目录+首章 | 三段全通 → `ok`，任一失败 → `broken` |

```dart
class HealthMonitor {
  HealthMonitor(this.pool, this.router);

  /// 单源体检：搜索 → 目录 → 首章正文，任一环节空/异常即降级。
  Future<SourceHealth> probe(SourceManifest m, {String keyword = '剑来'}) async {
    final sw = Stopwatch()..start();
    try {
      final adapter = router.adapterFor(m);
      final books = await adapter.search(keyword).timeout(
        const Duration(seconds: 15),
      );
      if (books.isEmpty) {
        return SourceHealth(state: HealthState.suspect, reason: 'search-empty',
            latencyMs: sw.elapsedMilliseconds);
      }
      final toc = await adapter.toc(books.first).timeout(
        const Duration(seconds: 20),
      );
      if (toc.isEmpty) {
        return SourceHealth(state: HealthState.broken, reason: 'toc-empty',
            latencyMs: sw.elapsedMilliseconds);
      }
      final body = await adapter.content(toc.first).timeout(
        const Duration(seconds: 25),
      );
      if (body.trim().isEmpty) {
        // 正文空 ≠ 源坏：可能是限权章，换个中间章再试一次
        final mid = toc[toc.length ~/ 2];
        final again = await adapter.content(mid);
        if (again.trim().isEmpty) {
          return SourceHealth(state: HealthState.broken, reason: 'content-empty',
              latencyMs: sw.elapsedMilliseconds);
        }
      }
      return SourceHealth(state: HealthState.ok, latencyMs: sw.elapsedMilliseconds);
    } catch (e) {
      return SourceHealth(
        state: HealthState.broken,
        reason: e.runtimeType.toString(),
        latencyMs: sw.elapsedMilliseconds,
      );
    }
  }

  /// 默认启用集合只认实测：改默认集合必须同时把 [kHealthVersion] +1。
  static const int kHealthVersion = 4;
}
```

「默认启用」的落地规则：新装用户只启用 `state == ok` 的源；已装用户若 `user_sources.json` 里的 `healthVersion` 小于当前值，**只对 broken 的源做一次自动禁用**，用户手动开启过的不动（记 `pinned: true`）。

### 3.6 跨站搜索

```dart
class CrossSearchPool {
  CrossSearchPool(this.router, this.pool, {this.concurrency = 6});

  final SourceRouter router;
  final RequestPool pool;
  final int concurrency;

  /// [only] 非空时只搜这一个源（找书页的「指定书源」）。
  Stream<SearchHit> run(
    String keyword, {
    MediaKind? kind,
    String? only,
    int perSourceLimit = 20,
  }) async* {
    final targets = router
        .manifestFor(kind)
        .where((m) => m.enabled && (only == null || m.url == only))
        .where((m) => m.health.canTry)
        .toList()
      ..sort((a, b) => b.weight.compareTo(a.weight));

    final controller = StreamController<SearchHit>();
    var cursor = 0;
    var running = 0;

    void pump() {
      while (running < concurrency && cursor < targets.length) {
        final m = targets[cursor++];
        running++;
        () async {
          try {
            final adapter = router.adapterFor(m);
            final hits = await adapter.search(keyword).timeout(
              const Duration(seconds: 15),
            );
            for (final h in hits.take(perSourceLimit)) {
              if (!controller.isClosed) controller.add(h);
            }
          } catch (_) {
            // 单源失败不影响整体：记一次失败，继续
          } finally {
            running--;
            if (cursor >= targets.length && running == 0) {
              await controller.close();
            } else {
              pump();
            }
          }
        }();
      }
    }

    pump();
    yield* controller.stream;
  }
}
```

合并去重（同名书跨源合并成一个「作品」，源作为可切换项）：

```dart
/// 归并键：书名（去标点、全角转半角）+ 作者。作者为空时只按书名归并，
/// 但要额外要求「简介前 40 字相似度 > 0.6」，否则同名的不同书会被并在一起。
String mergeKey(SearchHit h) {
  final n = h.name.replaceAll(RegExp(r'[\s《》「」【】（）()·,，.。!！?？]'), '');
  final a = h.author.replaceAll(RegExp(r'\s'), '');
  return '$n|$a';
}
```

### 3.7 任务队列与并发预算

| 任务 | 并发 | 单任务超时 | 重试 |
|---|---|---|---|
| 跨站搜索（源级） | 6 | 15 s | 1 |
| 目录抓取 | 1 源串行 | 30 s | 2 |
| 正文抓取（同书） | 4 章并行 | 20 s | 2 |
| 图片下载（同话） | 4 | 15 s | 2 |
| 文件下载（PDF 等） | 2 | 无（可续传） | 1 |

同书正文必须**顺序写盘 + 顺序编号**，避免乱序章节导致 `ChapterResume.firstMissing` 判错。

### 3.8 导出

| 产物 | 实现 | 备注 |
|---|---|---|
| TXT | 章节拼接 + `\n\n` 分隔 | 编码统一 UTF-8，去 BOM |
| EPUB 3 | `mimetype`(store) → `META-INF/container.xml` → `OEBPS/content.opf` → 每章 xhtml → `nav.xhtml` | `mimetype` 必须第一个条目且**不压缩**，否则阅读器拒绝 |
| CBZ | 图片按 `0001.jpg` 命名 → zip(store) | 阅读器按文件名排序，补零到 4 位 |
| 原始文档 | 保留原文件名 + `.part` 续传 | 完成后 `ACTION_VIEW` 外部打开 |

EPUB 的 `mimetype` 写法（容易踩）：

```dart
final out = File('$tmp/${book.name}.epub');
final sink = out.openWrite();
// 第一段：mimetype，store（不压缩）
final writer = ZipWriter(sink, level: 0);
writer.addEntry('mimetype', utf8.encode('application/epub+zip'));
// 其后切到 deflate
writer.level = 6;
```

### 3.9 全局不变量

1. **文件先写 `.tmp` 再 rename**，任何写盘都不允许「原地覆盖」。
2. **章节表与元数据分离**：`state.json` 只存元数据，章节表 `files/toc/<bookKey>.json`，按 `长度|首章URL|末章URL` 签名增量写。
3. **空正文不入库**：`content.trim().isEmpty` 一律当失败，不写占位文本。
4. **限额章要标记**：`locked: true`，UI 显示「该章需在源站购买」，不要静默跳过。
5. **JS 规则必须可中止**：QuickJS 死循环 3 s 内 kill，避免一条烂规则卡死整本书。
6. **付费 / DRM 内容不做绕过**：只取公开可访问的正文与文件；需要订阅或机构的章节，只记录元信息与购买入口。

---

## 4. 版权风险声明

本工具**仅用于个人学习与研究**：

- 抓取内容仅限**公开可访问**的页面与文件，不绕过付费墙、不破解 DRM、不绕过订阅鉴权。
- 所有内容版权归原作者与出版方所有；下载所得不得用于**商业用途、二次分发、公开传播或任何形式的售卖**。
- 文献库（Z-Library / Libgen / Sci-Hub 等）在多数司法辖区存在版权争议，使用者须自行确认所在地法律法规，并**优先使用 DOAJ、CORE、arXiv、PubMed Central、古登堡、Open Library 等开放获取渠道**。
- 站点条款（ToS）可能明确禁止自动化访问；请遵守目标站点的 `robots.txt`、限速与访问频率约定，本架构的默认限速（同域 3 并发 / 220 ms 间隔）即为此设。
- 因使用本工具产生的任何法律责任，由使用者自行承担。

---

## 附录 A：`manifest` 字段速查

| 字段 | 类型 | 必填 | 说明 |
|---|---|---|---|
| `schema` | string | ✓ | 固定 `moyue.source/2` |
| `name` / `url` | string | ✓ | 站点名 / 源地址（唯一键） |
| `mirrors` | string[] | | 备用域名，健康检查按序试 |
| `type` | enum | ✓ | `novel` / `comic` / `doc` / `index` |
| `adapter` | enum | ✓ | `rule` / `native` / `index` |
| `group` | string | | 分类，用于书架筛选 |
| `charset` | string | | `utf-8` / `gbk`（老站必需） |
| `headers` | map | | 默认请求头（UA / Referer） |
| `concurrency` | int | | 覆盖全局预算 |
| `searchUrl` / `ruleSearch` | | ✓（rule） | 搜索链路 |
| `ruleBookInfo` / `ruleToc` / `ruleContent` | | ✓（rule） | 详情 / 目录 / 正文 |
| `nativeHooks` | map | ✓（native） | hook 名 → 注册表键 |
| `crypto` | object | | `contentEncoding` / `keySource` / `retryOnCryptStatus` |
| `health` | object | | `lastOkAt` / `successRate30d` / `avgLatencyMs` / `state` |
| `locked` | bool | | 该源整体需登录/订阅 |

## 附录 B：健康状态机

```
        ┌────────── probe 三段全通 ──────────┐
        ▼                                   │
      [ok] ──连续 3 次请求失败──► [degraded] ──probe 仍失败──► [broken]
        ▲                            │                        │
        └──────── probe 通过 ─────────┘                        │
                                                              ▼
                                              [disabled]（自动禁用，可手动重开）
```

`canTry` 只在 `ok` / `degraded` 为 true；`broken` 的源不参与默认搜索，但用户点「强制尝试」仍会跑一次（并回写结果）。
