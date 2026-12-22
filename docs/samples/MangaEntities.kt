@file:Suppress("unused")
package com.moyue.moyue_reader.manga

/**
 * 漫画统一实体类（与 Flutter 侧 lib/manga/manga_models.dart 一一对应）。
 *
 * 设计对齐项目里已有的 Book / Chapter 结构：
 *   MangaBrief   ≈ 搜索结果 / 小说 Book(简略)
 *   MangaDetail  ≈ 书籍详情 + 目录
 *   MangaChapter ≈ Chapter（url 是虚拟地址，交给 Dart 层解析）
 *   MangaPage    ≈ 正文里的一页图片
 *
 * 用法：把本文件与 QqComicParser.kt 一起拷到
 * android/app/src/main/kotlin/com/moyue/moyue_reader/manga/ 即可。
 * 当前 Flutter 版本实际运行的是 Dart 实现，这份是原生侧的等价参考。
 * 仅供本地个人学习研究。
 */

/** 搜索/列表里的一条漫画 */
data class MangaBrief(
    val id: String,             // 图源内部 id（腾讯动漫是数字 comicId）
    val title: String,          // 标题
    val cover: String,          // 封面绝对地址
    val sourceId: String = "qq",// 图源短 id
    val url: String,            // 详情页绝对地址
    val latest: String = "",    // 「更新至 N 话」
)

/** 详情：封面、标题、简介、分类、章节列表 */
data class MangaDetail(
    val brief: MangaBrief,
    val author: String = "",
    val intro: String = "",
    val categories: String = "",   // 分类/标签，逗号或 · 分隔
    val status: String = "",       // 连载中 / 已完结
    val lastChapter: String = "",
    val chapters: List<MangaChapter> = emptyList(),
) {
    val id: String get() = brief.id
    val title: String get() = brief.title
    val cover: String get() = brief.cover
}

/** 一话 */
data class MangaChapter(
    val id: String,             // cid
    val name: String,
    val url: String,            // 虚拟地址 manga:qq:{comicId}:{cid}
    val index: Int,
)

/** 一页图片。带宽高是为了阅读器在图片加载前就能算出占位高度 */
data class MangaPage(
    val url: String,
    val width: Int = 0,
    val height: Int = 0,
) {
    val aspect: Float get() = if (width > 0 && height > 0) width.toFloat() / height else 0.7f
}

/** 统一错误（对齐 Dart 侧 MangaException） */
class MangaException(val kind: Kind, message: String, val detail: String = "") :
    Exception(message) {
    enum class Kind { NETWORK, TIMEOUT, HTTP, PARSE, NOT_FOUND, UNKNOWN }
}
