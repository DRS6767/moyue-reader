# 耄耋阅读 v1.31.2（versionCode 281）

## 一、漫画档里只剩漫画

**病根不是界面，是字段**。`lib/data/models.dart` 里存盘时写的是：

```dart
'bookSourceType': type == MediaKind.comic ? 1 : 0,   // 旧代码
```

Legado 的 `bookSourceType` 里 **1 是音频**、2 才是图片（漫画）。漫画存成 1，音频存成 0，存一轮再读回来就串了；读的时候又是「只要有 `mediaType` 且不等于 comic，一律当小说」，于是 `mediaType: audio` 的源一律变小说。

现在三档映射是对称的：

| 形态 | `mediaType` | `bookSourceType` |
|---|---|---|
| 小说 | `novel` | 0 |
| 听书 | `audio` | 1 |
| 漫画 | `comic` | 2 |

并且在解析时加了一层**单向降级**（`refineKind`）：名字/域名/分组里带 `fm / radio / music / 听书 / 有声 / 评书 / 电台 / 音乐 / ximalaya / qingting / lizhi / 9ku` 这些特征的源，不管它声明成什么，一律归到「听书」。反方向（按名字猜成漫画）**故意不做**——实测「🎨 韩漫吧」`m.hmba.vip`、「🎨 好吧漫画」`hao8.net` 名字里带漫画，主页漫画计数 0、小说计数 18/13，是文字站；按名字往上抬只会把小说站塞进漫画档。

数据层同步改了三处（都有 curl 证据）：

| 源 | 域名 | 原来 | 现在 | 依据 |
|---|---|---|---|---|
| 话本小说② | so.ihuaben.com | 2 图片 | 0 文本 | title「搜索-话本小说网」 |
| ◯ 包子漫画 | cn.bzmanga.com | 1 音频 | 2 图片 | 真图源（`.comics-card` 18 条） |
| 🎨 韩漫吧 / 🎨 好吧漫画 | m.hmba.vip / hao8.net | 3 文件 | 0 文本 | 内容全是小说/TXT |

结果：**「漫画」档现在只有 10 条真图源**（包子漫画、友漫画、霓虹漫画、嘿咻漫画、一个漫画、滴答漫画、背窝韩漫、MOXI…），「听书」档 3 条（360听小说网、九酷音乐、听书阁）。

## 二、那些音频源到底能不能用（实测，不是猜）

| 站点 | 首页 | 搜索 | 能拿到可播地址 | 结论 |
|---|---|---|---|---|
| 九酷音乐（随包唯一音频源） | 404 | 404 | 无 | **站已撤**，nginx 全站 404，不是被墙 |
| 酷我 kuwo.cn | 200 | `search.kuwo.cn/r.s` 200 | `antiserver convert_url` → 206 audio/mpeg | **唯一可用** |
| 喜马拉雅 | 200 | 400「risk invalid, riskLevel 5」 | 无 | 匿名风控 + 要登录 |
| 猫耳 FM | 200 | `dramaapi/search` 200 | soundurl 空 | 可搜不可取直链（要 App 签名） |
| 荔枝 FM | 200 | `/search` 404（改版） | 无 | 不可用 |
| 蜻蜓 FM | 200 | 页面 JS 渲染，接口 000 | 无 | 半可用 |
| 酷狗 / 网易云 | 200 | 200 | 直链为空（要 cookie/VIP） | 半可用 |
| 轻音乐网 m.htqyy.com | 200 | 搜索页无静态结果 | 首页无直链 | 只放轻音乐，没有有声书 |

一句话：**随包这条音频源已经死了，站没了。** 想听书，唯一不用签名的路是酷我（搜索 JSON + `antiserver` 取直链），要不要我接下来做一条酷我音频源，你说了算。

## 三、把「确定死了」的源删掉（需要开代理的留着）

先用公网 DoH 复核了一遍域名真伪，原因写在下面 —— 这一步很关键：

- 旧的体检报告说 284 个域名「dead」，但抽查发现 `www.jwdushu.com`、`www.yuanzunxs.cc` 这类在本机 `nslookup` 返回 `0.0.0.0` / 查不到，**公网 DNS 都能正常解析**（45.145.73.196 / 178.107.204.106）。也就是说它们不是死站，是**本机 DNS 被劫持**，挂代理就能用。
- 按你的口径，这批**不删**。真正删的是公网 DNS 也查不到 NXDOMAIN 的、地址本身是残的、以及确认关站/空壳的。

本轮删除 **49 条**（`assets/sources_pack.json` 1160 → 1111）：

| 类别 | 条数 | 例子 |
|---|---|---|
| 域名已不存在（NXDOMAIN） | 41 | `m.leanclo.com`、`book.yuntuxs.com`、`www.iswsk.com` |
| 地址本身是残的 | 4 | `www.zmcc`、`www.xbiquge.laa`、`www.zhuishushenqi.com停` |
| 确认关站 / 空壳 / 根本不是书源 | 4 | 九酷音乐（全站 404）、MOXI动漫（1796B 空壳）、【优品PPT】（PPT 模板站） |

删掉的地址同时写进 `assets/dead_sources.json` 黑名单（261 → 302 条），这样以后导入订阅也拉不回来。

漫画侧下线 **ComicABC**（主域 403 Cloudflare「Attention Required」，备用域 `articles.onemoreplace.tw` 已被回收成一个桌游博客），注册表 11 → 10。

保留但仍不可用的，主要两类，都**没删**：
- 本机 DNS 被劫持、需要代理的 ~200 条；
- 站点活着但 403 / 5xx 拦爬虫的 72 个域名（76 条源）。

## 四、新书源：本轮已验证并入 15 条

镜像枚举池的 299 条候选跑完四环节（搜索 → 详情 → 目录 ≥5 章 → 中间章正文 ≥300 字），过 15 条，`assets/sources_pool.json` 从 61 条涨到 **76 条**：

```
biquge100.com 128章 · bqg98.cc 112章 · zw33.net 101章 · ik258.net 100章
xs111.com 100章 · xiaoshuo88.com 100章 · bqg97.cc 66章 · bqg99.cc 50章
nidedizhi1/2/10.com 各 50章 · biqu7.com 42章 · bqg161.cc 33章
xiaoshuo5.com 22章 · hao76.net 15章
```

失败 284 条里有 **50 条是全程吃 403/409/5xx 风控码**（出口 IP 被这批站共用的 WAF 记上了），不是规则错；剩下的是搜索入口探不通（站点把 `/search.php` 全改 404）或目录 0 章。

另有一批更大的候选（从各公开书源包挖出 **356 条自带完整规则**的站，去掉了 6 条已死、5 条纯 API 端点、2 条 WAF 盾、2 条同后台重复）正在用同一套四环节验证器跑，跑完并进 `assets/sources_fresh.json`，下一版一起发。

## 五、质量门

- `flutter analyze lib`：0 error / 0 warning
- `flutter test`：2790 通过 / 1 skip / 0 失败（新增 `test/source_media_kind_test.dart` 11 条，锁形态映射与「不按名字乱猜漫画」）
- APK：`dist/maodie-v1.31.2+281-arm64.apk`，39,752,758 B，versionCode 281
