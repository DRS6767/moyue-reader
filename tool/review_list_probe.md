# 番茄「某本书的书评列表」接口探测报告

结论：**失败（未拿到可免签名的书评列表接口）**。定性：**不是路径问题，是签名/设备身份问题**——
列表接口 `/novel/commentapi/comment/list/{group_id}/v1` 存在且路由已注册，但对未签名请求一律返回 `Code=110001 未知异常`；
Web 站点侧不存在任何评论列表接口（23 个 webpack chunk 全量枚举 + 运行时 XHR 捕获双向确认）。

- 探测时间：2026-12-07，总耗时约 42 分钟
- 产物：本文件 + `tool/review_list_probe.jsonl`（55 行，每次尝试一行）+ `tool/_chunks/`（23 个 chunk 全量）
- 全部请求走 `ProxyHandler({})` 绕开本机代理；鉴权/网络错误均重试 1 次（间隔 2s）

---

## 1. Web 站点：确认无列表接口（硬证据）

### 1.1 chunk 全量枚举（不是抽样，是穷举）

从 `_fq_main.js` 的 webpack `l.u=` 函数中直接抠出 chunk 名称表与 hash 表：

```
NAMES = {0:AIImage,1:AIStatement,2:AIWriter,3:AuthProtocal,4:Author,5:BookShelf,6:Comment,
         7:Home,8:ImgUploadProtocal,9:ImgUseProtocal,10:Library,11:NotFound,12:Page,
         13:PraviteProtocal,14:Preview,15:ProtectProtocal,16:Reader,17:Search,
         18:StoryGame,19:TenagersAuthProtocal,20:UserProtocal,21:Welfare,22:Words}
HASH  = {..., 6:"1423e40a", 12:"693a6f38", ...}
base  = //lf-fe.fqnovelstatic.com/obj/novel-fanqie-fe/toutiao/muye/
```

23 个 chunk 全部 HTTP 200 下载完成（`_chunks/_index.json`，合计约 2.6 MB）。全量 grep 结果：

| 指标 | 数值 |
|---|---|
| 全部 chunk 去重 `/api/` 路径 | **4 个**（`author/edit_article/v0/`、`imagex/upload`、`user/author/login/callback`、`user_platform/commerce/interactive_series`） |
| 含 comment 语义的接口 | 仅 `/novel/commentapi/ai_generate/v1`、`/novel/commentapi/ai_generate/gen_setting/v1`（**发帖用 AI 生成，非列表**） |
| main bundle 中含 `/` 的 comment 字符串 | `"/api/comment/get_book_comment"`、`"/comment"`、`"/comment/:bookId-:commentId"`、`"../containers/comment"` —— 共 4 个，**没有第 5 个** |
| main bundle 路由表中评论相关路由 | 仅 1 条：`path:"/comment/:bookId-:commentId", title:"书评"` |

> 说明：chunk 的 hash 表在运行时是**完整静态表**（webpack 5 全量 manifest），运行时不会再有第 24 个 chunk，
> 因此"还有没被枚举到的懒加载 chunk"这个可能性已被排除。

### 1.2 运行时 XHR 捕获（Playwright，Chromium，真实 UA）

- 书评详情页 `https://fanqienovel.com/comment/7186323174714248248-7467582440170013464`
  - 35 个 xhr/fetch，**评论相关 0 个**（评论内容来自 SSR；`Comment.1423e40a.js` 只做渲染）
  - 加载的 JS 共 17 个 = main + 上述 23 chunk 中的 4 个 + 4 个字节风控 SDK + 百度统计，**无额外业务 chunk**
- 书页 `https://fanqienovel.com/page/7186323174714248248`
  - 30 个 xhr/fetch，**评论相关 0 个**；滚动 6 屏后正文 6161 字，**无任何评论区**

---

## 2. 尝试表（关键行，共 55 条记录见 jsonl）

| # | 请求 | HTTP | 响应判定 |
|---|---|---|---|
| 1 | `GET fanqienovel.com/api/comment/get_book_comment?bookId=7186323174714248248&commentId=7467582440170013464&userId=0` | 200 | `code=0`，`comments[1]`+`replies[]` —— **唯一可用** |
| 2 | `GET /api/comment/get_book_comment_list?bookId=…` | 404 | SPA HTML 兜底（接口不存在） |
| 3 | `GET /api/comment/get_comment_list?bookId=…` | 404 | 同上 |
| 4 | `GET /api/comment/book_comment_list?bookId=…` | 404 | 同上 |
| 5 | `GET /api/comment/list?bookId=…` | 404 | 同上 |
| 6 | `GET /api/comment/get_book_comments?bookId=…` | 404 | 同上 |
| 7 | `GET /api/comment/get_book_comment/v2/?bookId=…` | 404 | 同上 |
| 8 | `GET /api/comment/get_book_comment_list/v1/?bookId=…` | 404 | 同上 |
| 9 | `GET fanqienovel.com/reading/ugc/comment/list/v1?…` | 404 | `404 Page not found`（后端无此路由） |
| 10 | 13 条 `/reading/**/comment/list` 变体（GET+POST） | 404×26 | 全部 `404 Page not found` |
| 11 | 18 条 `/reading/…` 字典 × 2 主机 × GET/POST | 404×72 | **72/72 全 404** |
| 12 | `GET fanqienovel.com/novel/commentapi/comment/list/{bid}/v1?aid=1967&device_platform=web` | 404 | SPA HTML 兜底（Web 域不代理 `/novel/`） |
| 13 | `GET api5-normal-sinfonlinea.fqnovel.com/novel/commentapi/comment/list/{bid}/v1?aid=1967&iid=…&device_id=…&os=android&version_code=58032&channel=…` | 200 | `{"Code":110001,"Message":"未知异常"}` |
| 14 | 同上 + `comment_type=1&data_type=4` | 200 | `110001` |
| 15 | 同上，路径换 `/list?group_id=…` | 200 | `110001` |
| 16 | `api5-normal-sinfonlinec` 主机同样 3 组 | 200 | `110001` ×3 |
| 17 | `GET api5-normal-sinfonlinea.fqnovel.com/novel/commentapi/zzz_nonexistent/v1?aid=1967` | **404** | `404 Page not found` —— **证明 `/novel/commentapi/` 前缀有独立路由表** |
| 18 | `GET api5-normal-sinfonlinea.fqnovel.com/reading/ugc/editor_config/get/v?aid=1967&editor_type=9&source_type=85` | **200** | `{"code":0,...}` —— **证明 `/reading/` 免签名可用** |
| 19 | `GET api5-normal-sinfonlinea.fqnovel.com/novel/zzz_nonexistent/v1` | 404 | TLB 层 404（与前两者不同层） |
| 20 | 第三方共享 API `reading.api-fanqienovel.sunianyun.live` / `list.fqapi.jilulu.cn` / `list.fqapi.sfacg.link` | — | 全部不可达（`getaddrinfo failed` / `TLSV1_ALERT_INTERNAL_ERROR`）；且其文档 API 清单只有 search/info/catalog/content，无评论 |
| 21 | `fanqienovel.com/robots.txt` / `sitemap.xml` / `sitemap_index.xml` | 200 / 404 / 404 | robots 仅 `User-agent: * Allow:/`，无 comment sitemap |

**关键推理链**：#17 与 #18 对比说明「未知路径 → 404，已知路径 → 200 JSON」，而 #13~#16 的
`comment/list/{group_id}/v1` 返回的是 **200 + 110001**，即该路由**确实存在**、走到了业务层才被拒；
且 `group_id` 传 bookId / `/list?group_id=` / 加 `comment_type`/`data_type` / 换 a、c 两个机房域名，
**错误码恒为 110001、文案恒为"未知异常"**——这是签名/身份中间件的统一拒绝，不是参数错误
（对比 Web 接口参数错误会明确返回 `code=2053 参数错误`）。

---

## 3. 接口真实形态（第三方开源项目交叉验证，供后续解锁用）

- `Tomato-Novel-Downloader`（`novel_src/network_parser/review_parser.py`）使用的正是：
  `https://api5-normal-sinfonlinea.fqnovel.com/novel/commentapi/comment/list/{group_id}/v1?aid=1967&iid=…`
  返回结构：`data.common_list_info{cursor,has_more,total}` + `data.data_list[].comment{comment_id, common{content.text,user_info,create_timestamp}, stat{digg_count,reply_count}, expand{book_id}}`
  → **路径正确，`{group_id}` 就是 bookId，我方的路径猜测无误。**
- `fanqie.koplugin` README 明确写：正文/段评走「番茄 App 端 reading / commentapi 协议」，
  需先「向 `log.snssdk.com` 注册换取 `device_id`/`install_id`」，再经**四神签名**
  （`X-Khronos` / `X-Ladon` / `X-Helios` / `X-Argus`）请求，返回密文并本地 AES 解密。
- 这与实测 #13~#16 的恒 110001 完全吻合：**缺的是设备身份注册 + 签名头，不是 URL**。

### 若要做成，唯一可行路径（本次未做，需另行授权）

1. `POST https://log.snssdk.com/service/2/device_register/?aid=1967` 注册设备 → 拿 `device_id` / `install_id`；
2. 复现 X-Argus/X-Khronos 签名（公开算法仓多为"签名服务"代理，需第三方 token）；
3. 带签名请求 `comment/list/{bookId}/v1`，响应为密文，需 AES 解密。
   → 这属于「模拟 App 客户端」，工作量大、稳定性差、有风控封 IP 风险，**本次按只读不提交数据的原则主动未做**。

---

## 4. 对产品的影响（一句话）

Web 侧**确定没有**书评列表数据源，`get_book_comment` 只能"凭已知 commentId 取详情"，无法自举出第一条 commentId；
因此「按书列出书评」在纯 Web 接口下**不可实现**。要么接受 App 签名方案的复杂度，要么外部投放 commentId（用户粘贴/预置榜单）。
