@file:Suppress("unused")
package com.moyue.moyue_reader.manga

import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONObject
import java.net.URLEncoder
import java.util.Base64
import java.util.concurrent.TimeUnit
import java.util.regex.Pattern

/**
 * 腾讯动漫图源的 Kotlin 等价实现（与 lib/manga/sources/qq_comic_source.dart 同算法）。
 *
 * 借鉴 Mihon / Kotatsu / Cimoc 的分层：
 *   Source（站点能力） → Http（UA / Referer / 代理） → Parser（纯函数）
 * 新增图源时照着再写一个 Parser 即可，UI 与阅读器不用动。
 *
 * 接入方式：
 *   1. 把本文件与 MangaEntities.kt 拷到
 *      android/app/src/main/kotlin/com/moyue/moyue_reader/manga/
 *   2. app/build.gradle.kts 加：
 *      implementation("com.squareup.okhttp3:okhttp:4.12.0")
 *   3. 需要 INTERNET 权限（本项目 AndroidManifest 已声明）
 *
 * 【反爬要点，实测 2026-11-10】
 *   - 必须用桌面 UA：移动 UA 会把搜索页 302 到 m.ac.qq.com 的 JS 空壳页；
 *   - 章节页图片地址藏在 `var DATA = '...'`，是被插入垃圾字符的 base64 JSON；
 *   - 同页 `window[...] = ...` 里有 nonce「插入位置表」，且常有一个干扰项，
 *     逐个候选试解码即可；eval 表达式只有固定几类，见 [evalValue]。
 *   - 图片 CDN 目前不校验 Referer，但仍统一携带 UA + Referer。
 *
 * 仅供本地个人学习研究，请勿用于分发或商业用途。
 */
class QqComicParser(
    /** 图片代理模板：空 = 直连；支持 "{url}" 占位，或 "…?url=" 前缀 */
    var imageProxy: String = "",
) {
    companion object {
        const val BASE = "https://ac.qq.com"

        /** 防盗链第一道：常见浏览器 UA。刻意用桌面 UA，理由见类注释 */
        const val UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) " +
            "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/125.0.0.0 Safari/537.36"

        // ---- 规则集中区：站点改版只改这里 ----
        val COMIC_ID = Pattern.compile("/Comic/comicInfo/id/(\\d+)")
        val SEARCH_ITEM = Pattern.compile(
            "<li>\\s*<a[^>]*class=\"mod_book_cover[^\"]*\"[^>]*>(.*?)</a>",
            Pattern.DOTALL,
        )
        val DATA_ORIGINAL = Pattern.compile("data-original=['\"]([^'\"]+)['\"]")
        val UPDATE = Pattern.compile("mod_book_update[^>]*>([^<]+)<")
        val COVER = Pattern.compile(
            "<div class=\"works-cover[^\"]*\">.*?<img[^>]*src=\"([^\"]+)\"",
            Pattern.DOTALL,
        )
        val TITLE = Pattern.compile("<h1 class=\"works-intro-title[^\"]*\">\\s*<strong>([^<]+)</strong>")
        val STATUS = Pattern.compile("class=\"works-intro-status\"[^>]*>([^<]+)<")
        val AUTHOR = Pattern.compile("作者：<em[^>]*>([^<]+)")
        val INTRO = Pattern.compile("<p class=\"works-intro-short[^\"]*\">(.*?)</p>", Pattern.DOTALL)
        val KEYWORDS = Pattern.compile("<meta name=\"Keywords\" content=\"([^\"]*)\"", Pattern.CASE_INSENSITIVE)
        val ALL_CHAPTERS = Pattern.compile("<ol class=\"chapter-page-all[^\"]*\">(.*?)</ol>", Pattern.DOTALL)
        val ANCHOR = Pattern.compile("<a\\b[^>]*>", Pattern.DOTALL)
        val ATTR_TITLE = Pattern.compile("title=[\"']([^\"']*)[\"']")
        val ATTR_HREF = Pattern.compile("href=[\"']([^\"']*)[\"']")
        val CID = Pattern.compile("/cid/(\\d+)")

        val DATA = Pattern.compile("var\\s+DATA\\s*=\\s*'([^']+)'", Pattern.DOTALL)
        val WINDOW_ASSIGN = Pattern.compile("window\\[([^\\]]+)\\]\\s*=\\s*(.*?);", Pattern.DOTALL)
        val QUOTED = Pattern.compile("[\"']([^\"']*)[\"']")
        val NONCE_TOKEN = Pattern.compile(
            "eval\\((?:\"([^\"]*)\"|'([^']*)')\\)|'([^']*)'|\"([^\"]*)\"",
        )
        val NONCE_PAIR = Pattern.compile("\\d+[a-zA-Z]+")
        val LEADING_DIGITS = Pattern.compile("^\\d+")
        val INT_DIV = Pattern.compile("(\\d+)\\s*/\\s*(\\d+)")

        fun searchUrl(keyword: String) =
            "$BASE/Comic/searchList/search/${URLEncoder.encode(keyword, "UTF-8")}"

        fun detailUrl(id: String) = "$BASE/Comic/comicInfo/id/$id"
        fun chapterUrl(id: String, cid: String) = "$BASE/ComicView/index/id/$id/cid/$cid"

        /** //、/、http:// 三种前缀归一化为 https 绝对地址 */
        fun absolute(raw: String): String {
            val u = raw.trim().replace("&amp;", "&")
            return when {
                u.startsWith("//") -> "https:$u"
                u.startsWith("http://") -> "https://" + u.substring(7)
                u.startsWith("https://") -> u
                u.startsWith("/") -> "$BASE$u"
                else -> u
            }
        }

        fun plain(html: String): String = html
            .replace(Regex("<br\\s*/?>"), "\n")
            .replace(Regex("</p>"), "\n")
            .replace(Regex("<[^>]+>"), "")
            .replace("&nbsp;", " ").replace("&amp;", "&")
            .replace("&quot;", "\"").replace("&#39;", "'")
            .replace("&lt;", "<").replace("&gt;", ">").replace("&hellip;", "…")
            .trim()
    }

    private val client = OkHttpClient.Builder()
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(15, TimeUnit.SECONDS)
        .followRedirects(true)
        .build()

    /** 统一请求：UA + Referer，防盗链 / 反爬都靠它 */
    private fun get(url: String, referer: String = BASE): String {
        val req = Request.Builder()
            .url(url)
            .header("User-Agent", UA)
            .header("Referer", referer)
            .header("Accept-Language", "zh-CN,zh;q=0.9")
            .build()
        client.newCall(req).execute().use { resp ->
            if (!resp.isSuccessful) {
                throw MangaException(
                    MangaException.Kind.HTTP,
                    "图源返回 ${resp.code}，可能触发了访问限制",
                )
            }
            return resp.body?.string().orEmpty()
        }
    }

    // ---------- 1. 搜索 ----------

    fun parseSearch(html: String): List<MangaBrief> {
        val out = LinkedHashMap<String, MangaBrief>()
        val m = SEARCH_ITEM.matcher(html)
        while (m.find()) {
            val tag = m.group(0).orEmpty()
            val body = m.group(1).orEmpty()
            val id = COMIC_ID.matcher(tag).takeIf { it.find() }?.group(1) ?: continue
            val title = ATTR_TITLE.matcher(tag).takeIf { it.find() }?.group(1)?.trim().orEmpty()
            if (title.isEmpty() || out.containsKey(id)) continue
            val cover = DATA_ORIGINAL.matcher(body).takeIf { it.find() }?.group(1).orEmpty()
            val latest = UPDATE.matcher(body).takeIf { it.find() }?.group(1).orEmpty()
            out[id] = MangaBrief(
                id = id, title = title, cover = absolute(cover),
                sourceId = "qq", url = detailUrl(id), latest = plain(latest),
            )
        }
        return out.values.toList()
    }

    fun search(keyword: String): List<MangaBrief> {
        val html = get(searchUrl(keyword))
        val list = parseSearch(html)
        if (list.isNotEmpty()) return list
        // 书名精确命中时站点可能直接给详情页，把它当成唯一结果
        val id = COMIC_ID.matcher(html).takeIf { it.find() }?.group(1)
            ?: throw MangaException(MangaException.Kind.NOT_FOUND, "没有搜到结果，换个关键词试试")
        val title = TITLE.matcher(html).takeIf { it.find() }?.group(1) ?: keyword
        return listOf(
            MangaBrief(id = id, title = title, cover = "", sourceId = "qq", url = detailUrl(id)),
        )
    }

    // ---------- 2. 详情 + 目录 ----------

    fun parseDetail(html: String, comicId: String): MangaDetail {
        val title = TITLE.matcher(html).takeIf { it.find() }?.group(1)?.trim().orEmpty()
        if (title.isEmpty()) {
            throw MangaException(MangaException.Kind.PARSE, "没解析出漫画详情，站点可能改版")
        }
        val cover = COVER.matcher(html).takeIf { it.find() }?.group(1).orEmpty()
        val author = AUTHOR.matcher(html).takeIf { it.find() }?.group(1).orEmpty()
        val intro = INTRO.matcher(html).takeIf { it.find() }?.group(1).orEmpty()
        val status = STATUS.matcher(html).takeIf { it.find() }?.group(1)?.trim().orEmpty()
        val keywords = KEYWORDS.matcher(html).takeIf { it.find() }?.group(1).orEmpty()
        val categories = keywords.split(Regex("[,，]"))
            .map { it.trim() }
            .filter { it.isNotEmpty() && !it.contains(title) && !it.contains("在线阅读") && !it.contains("腾讯动漫") }
            .take(4).joinToString(" · ")

        // 只取 chapter-page-all，避免把「最新话」「热门推荐」混进目录
        val block = ALL_CHAPTERS.matcher(html).takeIf { it.find() }?.group(1).orEmpty()
        val chapters = ArrayList<MangaChapter>()
        val seen = HashSet<String>()
        val a = ANCHOR.matcher(block)
        while (a.find()) {
            val tag = a.group(0).orEmpty()
            val href = ATTR_HREF.matcher(tag).takeIf { it.find() }?.group(1).orEmpty()
            if (!href.contains("/ComicView/index/id/")) continue
            val cid = CID.matcher(href).takeIf { it.find() }?.group(1) ?: continue
            if (!seen.add(cid)) continue
            var name = ATTR_TITLE.matcher(tag).takeIf { it.find() }?.group(1)?.trim().orEmpty()
            if (name.startsWith("$title：") || name.startsWith("$title:")) {
                name = name.substring(title.length + 1).trim()
            }
            if (name.isEmpty()) name = "第 ${chapters.size + 1} 话"
            chapters += MangaChapter(cid, name, "manga:qq:$comicId:$cid", chapters.size)
        }
        return MangaDetail(
            brief = MangaBrief(comicId, title, absolute(cover), "qq", detailUrl(comicId)),
            author = plain(author), intro = plain(intro), categories = categories,
            status = status, lastChapter = chapters.lastOrNull()?.name.orEmpty(),
            chapters = chapters,
        )
    }

    fun detail(brief: MangaBrief): MangaDetail = parseDetail(get(brief.url), brief.id)

    // ---------- 3. 章节图片（DATA 解码） ----------

    /**
     * 站点 JS 里 (+eval("表达式")).toString() 的值。
     * 不用 JS 引擎：只用固定四类表达式；不认识的返回空串，交给候选机制兜底。
     */
    private fun evalValue(expr: String): String {
        val e = expr.trim().trim('"', '\'').trim()
        if (e.contains("document.children")) return "0"
        if (e.contains("substring")) return "3"
        if (e.contains("parseInt")) {
            val m = INT_DIV.matcher(e)
            if (m.find()) return (m.group(1)!!.toLong() / m.group(2)!!.toLong()).toString()
        }
        // !!1 == 1、!0 == 1，站点偶用
        val normalized = Regex("!!\\s*(\\d+)").replace(e) {
            if (it.groupValues[1].toInt() != 0) "1" else "0"
        }.let { s -> Regex("!\\s*(\\d+)").replace(s) { if (it.groupValues[1].toInt() == 0) "1" else "0" } }
        return SimpleArith(normalized.replace(Regex("\\s+"), "")).parse()?.toString() ?: ""
    }

    /** 找出页面里所有 nonce 候选（key 拼起来是 "nonce"），后出现的优先 */
    fun extractNonces(html: String): List<String> {
        val out = ArrayList<String>()
        val assign = WINDOW_ASSIGN.matcher(html)
        while (assign.find()) {
            val key = StringBuilder()
            val q = QUOTED.matcher(assign.group(1).orEmpty())
            while (q.find()) key.append(q.group(1))
            if (!key.toString().equals("nonce", ignoreCase = true)) continue

            val rhs = assign.group(2).orEmpty()
            val sb = StringBuilder()
            val tok = NONCE_TOKEN.matcher(rhs)
            while (tok.find()) {
                val e = tok.group(1) ?: tok.group(2)
                if (e != null) sb.append(evalValue(e))
                else sb.append(tok.group(3) ?: tok.group(4).orEmpty())
            }
            if (sb.isNotEmpty()) out += sb.toString()
        }
        return out.asReversed() // 站点常把真 nonce 放最后一个
    }

    /**
     * 关键解码：按 nonce 里的「数字+字母」倒序，从 DATA 里
     * splice(数字 & 255, 字母个数)，剩下的就是标准 base64 JSON。
     */
    fun decodeChapter(data: String, nonce: String): JSONObject {
        val chars = data.toMutableList()
        val pairs = ArrayList<String>()
        val pm = NONCE_PAIR.matcher(nonce)
        while (pm.find()) pairs += pm.group()
        for (p in pairs.asReversed()) {
            val lm = LEADING_DIGITS.matcher(p)
            val locate = if (lm.find()) (lm.group().toLong() and 255L).toInt() else 0
            val letters = p.replace(Regex("\\d+"), "")
            val start = locate.coerceIn(0, chars.size)
            val end = (start + letters.length).coerceIn(start, chars.size)
            if (start == end) continue
            repeat(end - start) { chars.removeAt(start) }
        }
        var b64 = chars.joinToString("")
            .replace(Regex("[^A-Za-z0-9+/=]"), "")
            .replace(Regex("=+$"), "")
        val rem = b64.length % 4
        if (rem == 1) throw IllegalArgumentException("非法 base64 长度")
        b64 += "=".repeat((4 - rem) % 4)
        return JSONObject(String(Base64.getDecoder().decode(b64), Charsets.UTF_8))
    }

    /** 逐个试候选 nonce，返回第一个能解出 JSON 的 */
    fun decodeChapterAuto(data: String, nonces: List<String>): JSONObject {
        var last: Exception? = null
        for (n in nonces) {
            try {
                return decodeChapter(data, n)
            } catch (e: Exception) {
                last = e
            }
        }
        throw MangaException(MangaException.Kind.PARSE, "章节数据解码失败，站点可能改版", last?.message.orEmpty())
    }

    /** 一话的图片地址数组（自动套图片代理） */
    fun pages(detail: MangaDetail, chapter: MangaChapter): List<MangaPage> {
        val url = chapterUrl(detail.id, chapter.id)
        val html = get(url, referer = detail.brief.url)
        val data = DATA.matcher(html).takeIf { it.find() }?.group(1).orEmpty()
        val json = decodeChapterAuto(data, extractNonces(html))
        val arr = json.optJSONArray("picture") ?: return emptyList()
        val out = ArrayList<MangaPage>(arr.length())
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            val raw = absolute(o.optString("url"))
            if (!raw.startsWith("http")) continue
            out += MangaPage(proxy(raw), o.optInt("width"), o.optInt("height"))
        }
        if (out.isEmpty()) {
            throw MangaException(MangaException.Kind.PARSE, "这一话没有取到图片，可能是付费章节")
        }
        return out
    }

    /** 图片代理：{url} 占位 / "…?url=" 前缀 / 空 = 直连 */
    fun proxy(imageUrl: String): String {
        val t = imageProxy.trim()
        if (t.isEmpty()) return imageUrl
        val enc = URLEncoder.encode(imageUrl, "UTF-8")
        return when {
            t.contains("{url}") -> t.replace("{url}", enc)
            t.contains("url=") -> t + enc
            else -> t + (if (t.contains("?")) "&" else "?") + "url=" + enc
        }
    }

    /** 极简整数表达式求值（+ - * / 与括号），给 evalValue 用 */
    private class SimpleArith(private val s: String) {
        private var i = 0
        fun parse(): Int? = expr()
        private fun expr(): Int? {
            var v = term() ?: return null
            while (i < s.length && (s[i] == '+' || s[i] == '-')) {
                val op = s[i++]
                val n = term() ?: return null
                v = if (op == '+') v + n else v - n
            }
            return v
        }
        private fun term(): Int? {
            var v = factor() ?: return null
            while (i < s.length && (s[i] == '*' || s[i] == '/')) {
                val op = s[i++]
                val n = factor() ?: return null
                if (op == '*') v *= n else {
                    if (n == 0) return null
                    v /= n
                }
            }
            return v
        }
        private fun factor(): Int? {
            if (i >= s.length) return null
            if (s[i] == '(') {
                i++
                val v = expr() ?: return null
                if (i >= s.length || s[i] != ')') return null
                i++
                return v
            }
            val start = i
            while (i < s.length && s[i].isDigit()) i++
            if (start == i) return null
            return s.substring(start, i).toIntOrNull()
        }
    }
}
