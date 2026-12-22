# 禁漫（JMComic / 禁漫天堂）APK 协议逆向记录

> 日期：2026-12-15。目标 APK：包名 jiaohua_browser，versionName 1.8.2，assets/index.android.bundle 为 React Native Metro bundle。
> 工作副本：D:\tmp\jm_apk；解包与模块索引：D:\tmp\jm_re。

## 1. 请求签名与响应解密

- API 基址（bundle 模块 650 常量 BASE_API）：https://www.cdnxxx-proxy.xyz/（本机不可达）。实测可达镜像：
  https://www.cdnutc.club、https://www.cdngwc.club、https://www.cdngwc.net、https://www.cdnutc.cc、https://www.cdnutc.me。
- 包内 token：模块 649（package.json）为 18comicAPPAPI；模块 650 主机常量 token 为 185Hcomic3PAPP7R（当前 1.8.2 请求实际使用后者）。
- 每次请求取秒级时间戳 ts（不带毫秒）：
  - 头 Token = MD5(String(ts) + '185Hcomic3PAPP7R')
  - 头 Tokenparam = '$ts,1.8.2'
  - User-Agent 用 Android WebView UA 即可。
- 响应为 JSON {code:200, data:<base64>}；data 用 AES-256-ECB + PKCS7 解密：
  - key = MD5(String(ts) + '185Hcomic3PAPP7R')（32 个 ASCII 字节，即 hex 字符串本身）
  - 解密后 JSON 才是业务数据。
- 已用纯 Dart 实现解密（无第三方 AES 包），单测向量见 test/jm_api_test.dart。

## 2. 主要端点（模块 650 常量）

/setting、/search、/hot_tags、/random_recommend、/promote、/promote_list、/latest、/chapter、/album、
/login、/register、/logout、/categories、/categories/filter、/forum、/comment、/comment_vote、/favorite、
/like、/watch_list、/week、/daily_list 等 58 个常量；实际接入只用了只读端点：

- GET /setting → version、img_host、base_url 等；img_host 实网：https://tencent.jmdanjonproxy.xyz（曾为 https://cdn-msp3.jmdanjonproxy.vip）。
- GET /search?search_query=<kw>&page=1 → {total, content:[{id,name,author,category:{title},update_at,...}]}。
- GET /album?id=<aid> → {id,name,description,author,tags,works,actors,total_photos,total_views,likes,comment_total,addtime,series:[{id,sort,name}],series_id,related_list}。
  series 为空表示单话本子，章节即 album id；非空时每个 series 项是一章。
- GET /chapter?id=<cid> → {id,name,images:["00001.webp",...],tags}。
- 图片：<img_host>/media/photos/<chapterId>/<filename>；封面：<img_host>/media/albums/<id>_3x4.jpg。
- 章节页反混淆参数：GET /chapter_view_template?id=<chapterId>&mode=vertical&page=0&app_img_shunt=1&express=off&v=<ts>，
  正则 /var\s+scramble_id\s*=\s*(\d+)/（实测 id=1497875 → scramble_id=220980）。

## 3. 图片条带反混淆

算法取自 jmcomic 2.7.16（jm_toolkit.get_num / decode_image）：

- num = 0：aid < scrambleId；
- num = 10：aid < 268850；
- 否则 x = aid < 421926 ? 10 : 8；
  num = md5('$aid$filenameWithoutExt').hex 最后一位 ASCII 码 % x * 2 + 2。
- 横向条带重排（h~/num, over=h%num, move=h~/num）：
  - i=0：m=move+over，ySrc=h-m，yDst=0；
  - i>0：ySrc=h-move*(i+1)-over，yDst=move*i+over；
  - 每行取 ySrc 起始的 move 行写到 yDst，最后重编码 PNG。

Dart 实现在 lib/data/jm_api.dart（jmScrambleNum）与 lib/ui/comic_page.dart（descrambleJm，dart:ui 像素重排）。

## 4. 本项目接入

- lib/data/jm_api.dart：纯 Dart JmApi（ensureSetting / search / album / chapter / scrambleId / decryptData / AES-256-ECB）；模型 JmBrief/JmSeriesItem/JmAlbum/JmChapterData。
- lib/manga/sources/jm_comic_source.dart：JmComicSource（id='jm'，名称「禁漫(JM)」，ageRating.adult）；图片 URL 带 #jms=N，comic_page 下载后反混淆。
- lib/manga/manga_rating.dart：MangaAgeRating { general, adult }；MangaSource.ageRating 默认 general。
- lib/manga/manga_repository.dart：注册 jm；成人图源默认隐藏，需在漫画搜索页图源管理里阅读风险告知并输入确认语开启；关闭时若当前源为成人源自动回退普通源；代理 URL 保留 #jms=N。
- lib/ui/manga/manga_search_page.dart：源列表只显示 visibleSources，显示成人标记与开关；开启弹窗引用 lib/data/adult_gate.dart。
- lib/recommend/explore_feed.dart：探索推荐只使用 general 图源；推荐内容门禁不变。
- test/jm_api_test.dart（AES 向量 + jmScrambleNum）、test/jm_descramble_test.dart（真实 webp 像素重排）、test/manga_multi_source_test.dart / yukina_sources_test.dart（内置源数 11）。
- 实网探针 tool/probe_jm.dart 已验证：search 80 条、album 17 图、chapter 17 页、封面/图片均 200。

## 5. 备注

- 旧开源版本（jmcomic 2.7.16 旧 APIConstant）的 magic=1614446604 / salt=18comicAPP 与当前 1.8.2 不通用，仅作字段结构参考。
- 漫画源默认隐藏且带 18+ 确认，不影响普通图源搜索与推荐。
