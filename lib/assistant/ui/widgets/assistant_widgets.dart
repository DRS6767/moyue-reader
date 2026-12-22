/// AI 助手 · 通用小组件（提示条 / 玻璃卡片 / 工具轨迹 / 书单卡 / 下载面板）
///
/// 全部自绘，不引第三方包。颜色一律取 `AppColors`（浅/深色由 ThemeScope 切），
/// 圆角一律走 `Ios27Radii`（连续曲率），与全站其它页面观感一致。
library;

import 'package:flutter/material.dart';

import '../../../core/ios27.dart';
import '../../../core/theme.dart';
import '../../../lit/lit_models.dart' show LitDownload, LitHit;
import '../../search/book_search_service.dart';
import '../../tools/tool.dart';
import '../web_view_page.dart';
import 'expand_state.dart';
import 'persist_scope.dart';
import '../../../ui/ios27/components.dart' show showIosDialog;
import '../../../ui/ios27/icons.dart';
import '../../../ui/widgets.dart' show Cover, heroCoverRectTween, heroFlightCover;

final RegExp _kTraceWsRe = RegExp(r'\s+');
final RegExp _kTraceUrlRe = RegExp(r'https?://\S+');

String _clipRunes(String s, int max) {
  if (s.runes.length <= max) return s;
  return '${String.fromCharCodes(s.runes.take(max))}…';
}

/// 免费源不稳定提示条：设置页常驻；对话页可关（点了记住不再显示）。
class FreeSourceBanner extends StatelessWidget {
  /// 右侧的关闭按钮（对话页给，设置页不给——那里是配置唯一入口）
  final VoidCallback? onClose;

  /// 点「换成我自己的 API」时的跳转
  final VoidCallback? onOpenSettings;

  const FreeSourceBanner({super.key, this.onClose, this.onOpenSettings});

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final amber = AppColors.warning;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
      decoration: BoxDecoration(
        color: amber.withValues(alpha: AppColors.isDark ? 0.13 : 0.09),
        borderRadius: BorderRadius.circular(Ios27Radii.md),
        border: Border.all(color: amber.withValues(alpha: 0.28), width: 0.6),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(IosIcons.info_outline_rounded, size: 15, color: amber),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '当前用的是公益免费源',
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.35,
                    fontWeight: FontWeight.w600,
                    color: amber,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '共享限流，随时可能变慢或失效，仅适合体验。'
                  '建议换成你自己的 API（OpenAI / DeepSeek / 通义等），更稳定也更私密。',
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.45,
                    color: AppColors.isDark
                        ? AppColors.inkSoft
                        : const Color(0xFF6B4A0F),
                  ),
                ),
                if (onOpenSettings != null) ...[
                  const SizedBox(height: 6),
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: onOpenSettings,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '去设置自己的接口',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: amber,
                            ),
                          ),
                          const SizedBox(width: 2),
                          Icon(
                            IosIcons.chevron_right_rounded,
                            size: 13,
                            color: amber,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (onClose != null)
            IconButton(
              onPressed: onClose,
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.all(4),
              constraints: const BoxConstraints(),
              icon: Icon(
                IosIcons.close_rounded,
                size: 15,
                color: AppColors.inkFaint,
              ),
            ),
        ],
      ),
    );
  }
}

/// 通用圆角卡片（表面色 + 细描边）
class PanelCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry margin;

  const PanelCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.fromLTRB(16, 14, 16, 12),
    this.margin = const EdgeInsets.symmetric(horizontal: 16),
  });

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Container(
      margin: margin,
      padding: padding,
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(Ios27Radii.md),
        border: Border.all(color: AppColors.line, width: 0.5),
      ),
      child: child,
    );
  }
}

/// 一次工具调用的轨迹行（对话气泡下方「已调用 xxx」）
/// 一次工具调用在对话里的呈现。
///
/// 【交互：默认收起，只留一行状态】
/// 以前这里把 `result.message` 整段铺在气泡流里 —— 抓一本 800 章的书会留下
/// 七八行小字，把用户真正的回答挤到看不见；而且每条都长，扫一眼全是细节，
/// 反而看不到「它现在在干什么」。
///
/// 现在的规则：
///   · **收起态只有一行**：状态图标 + 动作名 + 一句摘要（`809 章 · 512 万字`）；
///   · 点这一行才展开完整返回（可选中复制）；
///   · 运行中显示中间进度（「正在扒取第 12/809 章 · https://…」），
///     **地址可点**，直接在 App 内打开那一页 —— 用户能亲眼确认它在扒什么。
///
/// 这套折叠 / 展开 / 进度，就是主流客户端对工具调用的处理方式：过程不喧哗，
/// 需要时可以下钻。
class ToolTraceTile extends StatefulWidget {
  final String name;
  final OpResult? result; // null = 执行中

  /// 执行中的中间进度（来自 `toolProgress` 事件），只在 [result] 为空时显示。
  final String? progress;

  /// 展开层内容（在原始 message 文本之上、可交互的富内容）。
  ///
  /// 【v1.26.81】以前展开层只有一段 `SelectableText(msg)`。网页搜索这类
  /// 工具的结果其实是**结构化的**（标题 / 站点 / 链接 / 摘要），把它当纯
  /// 文本铺在卡片外面（`WebSourceStrip` 单列一列，默认露 3 条）既占屏又和
  /// 「工具结果默认折叠、点开原地看详情」的交互不符。
  ///
  /// 现在统一：折叠态一行（状态 + 摘要），展开态 = [details]（若有）+ 原始
  /// 文本。搜索结果、关键词、可点链接都进了展开层。
  final Widget? details;

  /// 展开状态的持久标识（`会话id:轮次:消息下标` 之类）。
  ///
  /// 【v1.26.83】不传就没有持久化 —— 单测里独立挂一张卡不需要它。传了以后
  /// 用户点开的卡在滑出屏幕、被 `ListView` 销毁再重建之后仍然是展开的：
  /// 对话页是 `ListView(children:)`，滑远一点的卡片会被卸载，而展开态存在
  /// 组件私有字段里，一销毁就回到收起 —— 用户往回翻时会觉得「我刚才明明
  /// 点开过」。
  final String? persistId;

  const ToolTraceTile({
    super.key,
    required this.name,
    this.result,
    this.progress,
    this.details,
    this.persistId,
  });

  /// 工具名 → 人话
  static String label(String name) => switch (name) {
    'search_books' => '搜索书源',
    'download_book' => '下载并入库',
    'search_novels' => '搜索网络小说',
    'search_papers' => '检索文献',
    'download_paper' => '下载文献并入库',
    'fetch_novel' => '抓取整本小说',
    'convert_book' => '转换格式',
    'create_artifact' => '保存产物',
    'web_search' => '联网搜索',
    'web_fetch' => '读取网页',
    'scrape_book' => '扒取整本书',
    'source_list' => '查看书源',
    'source_toggle' => '开关书源',
    'source_add' => '导入书源',
    'source_test' => '试跑书源',
    'source_subscribe' => '管理订阅',
    'reading_stats' => '统计阅读',
    'chapter_locate' => '定位章节',
    'reader_next_page' => '下一页',
    'reader_prev_page' => '上一页',
    'reader_next_chapter' => '下一章',
    'reader_prev_chapter' => '上一章',
    'reader_goto_chapter' => '跳转章节',
    'reader_goto_page' => '跳转页码',
    'reader_goto_position' => '跳转位置',
    'reader_open_toc' => '打开目录',
    'reader_resume_last' => '回到上次进度',
    'reader_book_info' => '读取当前书籍',
    'reader_set_font_size' => '调整字号',
    'reader_set_line_height' => '调整行距',
    'reader_set_page_mode' => '切换翻页模式',
    'reader_set_font' => '更换字体',
    'reader_add_bookmark' => '添加书签',
    'reader_add_note' => '写批注',
    'reader_list_notes' => '查看笔记',
    'reader_remove_bookmark' => '删除书签',
    'reader_delete_note' => '删除批注',
    'reader_record_progress' => '记录进度',
    'reader_mark_read' => '标记已读',
    'reader_mark_reading' => '标记在读',
    'shelf_search' => '搜索书架',
    'shelf_book_info' => '查书籍信息',
    'shelf_import' => '导入本地文件',
    'shelf_delete' => '删除书籍',
    'shelf_sort' => '书架排序',
    'shelf_set_progress' => '设置进度',
    'shelf_history' => '查看历史',
    'app_set_theme' => '切换外观',
    _ => name,
  };

  /// 收起态那一句摘要。优先从结构化 `data` 里取硬数字 —— 它比 message
  /// 的第一行准，也短。
  ///
  /// 【v1.26.81】加了 [name]：网页搜索的收起态要显示「「关键词」命中 N 条」，
  /// 而不是 `message` 的第一行（`联网搜索「xxx」找到 8 条结果：` 截断后半句
  /// 只剩冒号）。关键词本身也在 `data['query']` 里，一并露出来，用户不展开
  /// 也知道它搜了什么。
  static String summaryOf(OpResult? r, {String name = ''}) {
    if (r == null) return '';
    final d = r.data;
    if (d != null) {
      if (name == 'web_search') {
        final items = d['items'];
        final hits = items is List ? items.length : 0;
        final q = d['query'];
        final kw = q is String && q.trim().isNotEmpty
            ? _clipOneLine(q.trim(), 18)
            : '';
        if (hits > 0) return kw.isEmpty ? '命中 $hits 条' : '「$kw」命中 $hits 条';
        return kw.isEmpty ? '没有搜到结果' : '「$kw」没有搜到结果';
      }
      final chapters = d['chapters'];
      if (chapters is num && chapters > 0) {
        final chars = d['chars'];
        if (chars is num && chars > 0) {
          final wan = chars / 10000;
          return '$chapters 章 · ${wan >= 1 ? '${wan.toStringAsFixed(1)} 万字' : '$chars 字'}';
        }
        return '$chapters 章';
      }
      for (final key in const ['count', 'hits', 'total', 'results']) {
        final v = d[key];
        if (v is num && v > 0) return '$v 条';
        if (v is List && v.isNotEmpty) return '${v.length} 条';
      }
      final title = d['title'];
      if (title is String && title.trim().isNotEmpty) return title.trim();
    }
    // 没有结构化数据就退回消息首行（截短）。
    final first = r.message.split('\n').first.trim();
    if (first.isEmpty) return r.ok ? '完成' : '失败';
    return first.length > 42 ? '${first.substring(0, 42)}…' : first;
  }

  @override
  State<ToolTraceTile> createState() => _ToolTraceTileState();
}

/// 把一段可能带换行的文字压成一行，超长截断加省略号。
String _clipOneLine(String s, int max) {
  final flat = s.replaceAll(_kTraceWsRe, ' ').trim();
  return _clipRunes(flat, max);
}

class _ToolTraceTileState extends State<ToolTraceTile> {
  bool _open = false;

  /// 上一帧用过的存储键。键变了（卡片被换成另一条消息）就重新取状态 ——
  /// Flutter 按位置复用同类型 Element，不重读会继承上一张卡的展开态。
  String? _keyCache;

  /// 展开状态的存储键。没有 [ToolTraceTile.persistId] 时返回 null（不持久化）。
  String? _keyOf(BuildContext context) {
    final id = widget.persistId;
    return id == null ? null : 'tool-open:$id';
  }

  void _toggle() {
    final next = !_open;
    setState(() => _open = next);
    final k = _keyCache;
    if (k != null) writeExpandState(context, k, next);
  }

  /// 进度里可能带一个地址。点它就在 App 内打开 —— 用户不用复制出去，
  /// 也不会因为切浏览器丢掉当前对话。
  void _openUrl(String url) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) =>
            InAppWebPage(url: url, title: Uri.tryParse(url)?.host ?? '网页'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    // 【v1.26.83】恢复上次的展开态。放在 build 而不是 initState：键可能在
    // 生命周期内变化（卡片被复用），需要每帧对一下。
    final k = _keyOf(context);
    if (k != _keyCache) {
      _keyCache = k;
      _open = k == null ? false : (readExpandState(context, k) ?? false);
    }
    final r = widget.result;
    final running = r == null;
    final ok = r?.ok ?? false;
    final color = running
        ? AppColors.inkFaint
        : (ok ? AppColors.success : AppColors.danger);
    final msg = (r?.message ?? '').trim();
    final bubble = (widget.progress ?? '').trim();

    final canExpand = msg.isNotEmpty || widget.details != null;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            // 展开才可点；运行中没有内容可展，点了也没反应，干脆不给水波纹。
            onTap: canExpand ? _toggle : null,
            borderRadius: BorderRadius.circular(Ios27Radii.sm),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: running
                        ? SizedBox(
                            width: 11,
                            height: 11,
                            child: CircularProgressIndicator(
                              strokeWidth: 1.4,
                              valueColor: AlwaysStoppedAnimation(
                                AppColors.inkFaint,
                              ),
                            ),
                          )
                        : Icon(
                            ok
                                ? IosIcons.check_circle_rounded
                                : IosIcons.error_outline_rounded,
                            size: 12,
                            color: color,
                          ),
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: running
                        ? _progressLine(bubble)
                        : _idleLine(ok, msg, canExpand),
                  ),
                  if (canExpand)
                    Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: AnimatedRotation(
                        turns: _open ? 0.5 : 0,
                        duration: const Duration(milliseconds: 160),
                        child: Icon(
                          IosIcons.expand_more_rounded,
                          size: 14,
                          color: AppColors.inkFaint,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: _open && canExpand
                ? Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(top: 4, left: 18, bottom: 4),
                    padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                    decoration: BoxDecoration(
                      color: AppColors.surfaceAlt,
                      borderRadius: BorderRadius.circular(Ios27Radii.sm),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // 结构化详情（搜索命中列表等）在上，原始文本在下：
                        // 用户点开一张卡多半是想看「搜到了什么」，而不是读
                        // 一行「联网搜索完成，命中 8 条」的摘要句。
                        if (widget.details != null) ...[
                          widget.details!,
                          if (msg.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: Divider(
                                height: 1,
                                thickness: 0.5,
                                color: AppColors.line,
                              ),
                            ),
                        ],
                        if (msg.isNotEmpty)
                          SelectableText(
                            msg,
                            style: TextStyle(
                              fontSize: 11,
                              height: 1.6,
                              color: AppColors.inkSoft,
                            ),
                          ),
                      ],
                    ),
                  )
                : const SizedBox(width: double.infinity),
          ),
        ],
      ),
    );
  }

  /// 收起态：动作名（实一些）+ 摘要（淡一些）。
  Widget _idleLine(bool ok, String msg, bool canExpand) {
    final label = ToolTraceTile.label(widget.name);
    final summary = ToolTraceTile.summaryOf(widget.result, name: widget.name);
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: ok ? label : '$label失败',
            style: TextStyle(
              fontSize: 11.5,
              height: 1.45,
              color: ok ? AppColors.inkSoft : AppColors.danger,
            ),
          ),
          if (summary.isNotEmpty)
            TextSpan(
              text: '  $summary',
              style: TextStyle(
                fontSize: 11.5,
                height: 1.45,
                color: AppColors.inkFaint,
              ),
            ),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }

  /// 运行中：进度文字，里面若有网址就切成可点的。
  Widget _progressLine(String bubble) {
    final text = bubble.isEmpty
        ? '正在${ToolTraceTile.label(widget.name)}…'
        : bubble;
    final m = _kTraceUrlRe.firstMatch(text);
    if (m == null) {
      return Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 11.5,
          height: 1.45,
          color: AppColors.inkFaint,
        ),
      );
    }
    final url = m.group(0)!;
    final before = text.substring(0, m.start);
    final after = text.substring(m.end);
    // 地址太长会把这一行撑爆：显示时只留域名 + 前一段路径。
    final shown = _clipRunes(url, 44);
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: before,
            style: TextStyle(
              fontSize: 11.5,
              height: 1.45,
              color: AppColors.inkFaint,
            ),
          ),
          WidgetSpan(
            alignment: PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            child: GestureDetector(
              onTap: () => _openUrl(url),
              child: Text(
                shown,
                style: TextStyle(
                  fontSize: 11.5,
                  height: 1.45,
                  color: AppColors.accent,
                  decoration: TextDecoration.underline,
                  decorationColor: AppColors.accent.withValues(alpha: 0.5),
                ),
              ),
            ),
          ),
          if (after.isNotEmpty)
            TextSpan(
              text: after,
              style: TextStyle(
                fontSize: 11.5,
                height: 1.45,
                color: AppColors.inkFaint,
              ),
            ),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }
}

/// 搜书结果里的一条（渲染成卡片）
class BookHitView {
  final String key;
  final String title;
  final String author;
  final String ext;

  /// 【v1.26.2】来源（LitHit）给的是人类可读文本，如「1 MB」「未知」。
  /// 旧代码按 int 解析（`as num?`），遇到字符串直接抛 TypeError，
  /// 整条消息列表崩掉 —— 这正是「AI 找到书就白屏」的根因。
  /// 统一按字符串承载，只在确实拿到数字时才做换算。
  final String size;
  final String source;
  final String year;
  final String language;

  /// 【v1.26.4】完整命中。点卡片进详情页 / 入书架时用它还原成 [LitHit]。
  /// 可能为空（旧缓存的书单 JSON 没存全字段）——那种情况退化成按记录
  /// 反查登记表，再不行就只看得到标题、给可读提示。
  final LitHit? hit;

  const BookHitView({
    required this.key,
    required this.title,
    required this.author,
    required this.ext,
    required this.size,
    required this.source,
    required this.year,
    required this.language,
    this.hit,
  });

  static BookHitView? fromJson(Map<String, dynamic> j) {
    final key = j['key']?.toString();
    final title = j['title']?.toString();
    if (key == null || title == null || title.isEmpty) return null;
    // size 兼容三种来源：字符串（LitHit 原样）/ 数字（字节数）/ 空。
    final rawSize = j['size'];
    String sizeText;
    if (rawSize is num) {
      final n = rawSize.toInt();
      sizeText = n <= 0
          ? '大小未知'
          : (n > 1 << 20
                ? '${(n / (1 << 20)).toStringAsFixed(1)} MB'
                : '${(n / 1024).toStringAsFixed(0)} KB');
    } else {
      final s = rawSize?.toString().trim() ?? '';
      sizeText = s.isEmpty ? '大小未知' : s;
    }
    // 【v1.26.4】完整命中优先用卡片里内嵌的 hit；没有就按 key 到登记表反查。
    // 还原出来才能点进详情页（下载 / 入书架都走那套生产链路）。
    LitHit? hit;
    final rawHit = j['hit'];
    if (rawHit is Map) {
      try {
        final h = LitHit.fromJson(Map<String, dynamic>.from(rawHit));
        if (h.key == key) hit = h;
      } catch (_) {}
    }
    hit ??= BookSearchService.instance.hitByKey(key);
    if (hit != null) BookSearchService.instance.register(hit);

    return BookHitView(
      key: key,
      title: title,
      author: j['author']?.toString() ?? '',
      ext: j['ext']?.toString() ?? '',
      size: sizeText,
      source: j['source']?.toString() ?? '',
      year: j['year']?.toString() ?? '',
      language: j['language']?.toString() ?? '',
      hit: hit,
    );
  }

  /// 序列化：把完整命中（若有）一起存进会话文件，这样重启后卡片仍可点进详情页。
  Map<String, dynamic> toJson() => {
    'key': key,
    'title': title,
    'author': author,
    'ext': ext,
    'size': size,
    'source': source,
    'year': year,
    'language': language,
    if (hit != null) 'hit': hit!.toJson(),
  };

  String get sizeText => size;

  String get meta {
    final parts = <String>[
      if (author.isNotEmpty) author,
      if (ext.isNotEmpty) ext.toUpperCase(),
      if (year.isNotEmpty) year,
      sizeText,
    ];
    return parts.join(' · ');
  }
}

/// 书单卡片：横向滚动，每张一个「下载」按钮。
///
/// 【v1.26.4】点卡片主体 = 打开详情页（与正常搜书一致，能看简介、入书架、
/// 阅读）；点右侧「下载」= 就地下载入库。两个动作分开，别互相顶掉。
class BookCardStrip extends StatelessWidget {
  final List<BookHitView> hits;
  final ValueChanged<BookHitView> onDownload;

  /// 点卡片主体（除「下载」按钮外的区域）打开详情页。
  final ValueChanged<BookHitView>? onOpen;
  final String? downloadingKey;

  const BookCardStrip({
    super.key,
    required this.hits,
    required this.onDownload,
    this.onOpen,
    this.downloadingKey,
  });

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    if (hits.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      height: 108,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(0, 2, 4, 2),
        itemCount: hits.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, i) {
          final h = hits[i];
          final busy = downloadingKey == h.key;
          final card = Container(
            width: 214,
            padding: const EdgeInsets.fromLTRB(11, 10, 11, 8),
            decoration: BoxDecoration(
              color: AppColors.surfaceAlt,
              borderRadius: BorderRadius.circular(Ios27Radii.sm),
              border: Border.all(color: AppColors.line, width: 0.5),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  h.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.3,
                    fontWeight: FontWeight.w600,
                    color: AppColors.ink,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  h.meta,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 10.5, color: AppColors.inkFaint),
                ),
                const Spacer(),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        h.source,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10,
                          color: AppColors.inkFaint,
                        ),
                      ),
                    ),
                    SizedBox(
                      height: 24,
                      child: TextButton(
                        onPressed: busy ? null : () => onDownload(h),
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          foregroundColor: AppColors.accent,
                        ),
                        child: busy
                            ? SizedBox(
                                width: 11,
                                height: 11,
                                child: CircularProgressIndicator(
                                  strokeWidth: 1.4,
                                  valueColor: AlwaysStoppedAnimation(
                                    AppColors.accent,
                                  ),
                                ),
                              )
                            : const Text(
                                '下载',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
          // 只有给了 onOpen 才把整张卡做成可点（否则保持原样只是个展示块）。
          if (onOpen == null) return card;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => onOpen!(h),
            child: card,
          );
        },
      ),
    );
  }
}

/// AI 搜书命中的一条（封面卡片用）。小说与漫画统一成这一种视图。
///
/// 【v1.26.29】用户要「AI 搜到小说 / 漫画也弹书籍卡片，能滑动、点进去看详情」，
/// 且「封面 + 书名 + 来源」，点进详情的封面飞入/退出动画和探索页一致，只是卡片
/// 封面更小一点。实际跳转由对话页决定（小说进 DetailPage、漫画进 MangaDetailPage）。
class NovelCardView {
  final String key;
  final String title;
  final String author;
  final String sourceName;
  final String coverUrl;

  /// 取封面时带的 Referer（漫画留空，走图源 baseUrl）。
  final String referer;
  final bool isManga;

  /// 【v1.26.31】卡片自带完整书目信息，不再只靠「内存登记表 + key 反查」。
  ///
  /// 以前点网文卡是 `WebNovelService.hitByKey(key)` 去内存里找 —— 那个表只在
  /// 本次运行有效，**重启 App、或换到别的会话再回来，表就空了**。于是用户
  /// 点卡片一律被弹「搜索结果已过期，请重新搜一次」，连详情页都进不去。
  /// （用户原话：「AI 收到的书不能直接点开」「点不进详情页」。）
  ///
  /// 现在搜索结果里把 `sourceUrl` / `bookUrl` / `intro` / `lastChapter` 一并
  /// 存进卡片（它们随会话 JSON 落盘），点开时反查不到就用卡片字段直接重建书目，
  /// 详情页照常打开。
  final String sourceUrl;
  final String bookUrl;
  final String intro;
  final String lastChapter;

  const NovelCardView({
    required this.key,
    required this.title,
    required this.coverUrl,
    this.author = '',
    this.sourceName = '',
    this.referer = '',
    this.isManga = false,
    this.sourceUrl = '',
    this.bookUrl = '',
    this.intro = '',
    this.lastChapter = '',
  });
}

/// AI 搜书结果的**封面卡片条**（横向滑动）。
///
/// 和文献的 [BookCardStrip] 分开：那个是纯文字卡（一行书名 + 元信息），
/// 网文 / 漫画要的是「封面大图 + 书名 + 来源」的探索页式迷你卡片。点卡片主体
/// 进详情页（封面 Hero 飞入），右下角一个小的「加入书架/下载」动作。
class CoverCardStrip extends StatelessWidget {
  final List<NovelCardView> items;
  final ValueChanged<NovelCardView> onOpen;
  final ValueChanged<NovelCardView>? onAction;
  final String actionLabel;
  final String? busyKey;

  /// 封面 Hero 的 tag 前缀。调用方按场景给不同前缀，避免 home 子树里出现
  /// 两个同 tag Hero（HeroController 会 assert）。
  final String heroPrefix;

  const CoverCardStrip({
    super.key,
    required this.items,
    required this.onOpen,
    this.onAction,
    this.actionLabel = '加入书架',
    this.busyKey,
    this.heroPrefix = 'ai',
  });

  static const double _cardW = 104;
  static const double _coverH = 138;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    if (items.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      height: _coverH + 44,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(2, 2, 4, 2),
        itemCount: items.length,
        separatorBuilder: (_, _) => const SizedBox(width: 10),
        itemBuilder: (context, i) {
          final it = items[i];
          final busy = busyKey == it.key;
          final tag = '$heroPrefix:cover:${it.key}';
          return SizedBox(
            width: _cardW,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => onOpen(it),
                  child: Hero(
                    tag: tag,
                    flightShuttleBuilder: heroFlightCover,
                    createRectTween: heroCoverRectTween(tag),
                    child: ClipRRect(
                      borderRadius: Ios27Radii.radius(Ios27Radii.md),
                      child: Cover(
                        url: it.coverUrl,
                        title: it.title,
                        width: _cardW,
                        height: _coverH,
                        referer: it.referer,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  it.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.25,
                    fontWeight: FontWeight.w600,
                    color: AppColors.ink,
                  ),
                ),
                const SizedBox(height: 1),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        it.sourceName.isNotEmpty
                            ? it.sourceName
                            : (it.author.isEmpty ? '\u2014' : it.author),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10,
                          color: AppColors.inkFaint,
                        ),
                      ),
                    ),
                    if (onAction != null)
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: busy ? null : () => onAction!(it),
                        child: Padding(
                          padding: const EdgeInsets.only(left: 4),
                          child: busy
                              ? SizedBox(
                                  width: 10,
                                  height: 10,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 1.3,
                                    valueColor: AlwaysStoppedAnimation(
                                      AppColors.accent,
                                    ),
                                  ),
                                )
                              : Text(
                                  actionLabel,
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w600,
                                    color: AppColors.accent,
                                  ),
                                ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// 封面选择卡：AI 找来几张封面，用户点哪张就把那本书的封面换成哪张。
///
/// 【为什么单独做一个，不复用 [CoverCardStrip]】
/// 那个条是「搜索结果」：点卡片主体进详情、右下角一个动作按钮。这里语义完全
/// 不同 —— 图本身就是「选择」对象，点一下就直接生效，没有第二层跳转。混用会
/// 让用户在「点了图怎么跳走了」和「点了怎么没反应」之间反复猜。
class CoverPickStrip extends StatelessWidget {
  final List<CoverOptionView> items;

  /// 当前选中的那张（书现在用的封面地址），画一个对勾。
  final String selected;

  /// 正在应用的地址（点了但还没落盘），那一格转圈且不接受第二次点击。
  final String busyUrl;

  final ValueChanged<CoverOptionView> onPick;

  const CoverPickStrip({
    super.key,
    required this.items,
    required this.onPick,
    this.selected = '',
    this.busyUrl = '',
  });

  static const double _cardW = 96;
  static const double _coverH = 128;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    if (items.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      height: _coverH + 34,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(2, 2, 4, 2),
        itemCount: items.length,
        separatorBuilder: (_, _) => const SizedBox(width: 10),
        itemBuilder: (context, i) {
          final it = items[i];
          final busy = busyUrl == it.url && busyUrl.isNotEmpty;
          final chosen = selected.isNotEmpty && selected == it.url;
          return SizedBox(
            width: _cardW,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: busy ? null : () => onPick(it),
                  child: Stack(
                    children: [
                      ClipRRect(
                        borderRadius: Ios27Radii.radius(Ios27Radii.md),
                        child: Cover(
                          url: it.url,
                          title: it.source,
                          width: _cardW,
                          height: _coverH,
                          referer: it.referer.isEmpty ? null : it.referer,
                        ),
                      ),
                      // 序号徽标：左上角，和右上角的选中对勾各占一角不打架。
                      // 用户对着它说「用第 3 个」——数字必须就是模型的 index。
                      Positioned(
                        left: 5,
                        top: 5,
                        child: Container(
                          width: 18,
                          height: 18,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: AppColors.bg.withValues(alpha: 0.82),
                            shape: BoxShape.circle,
                          ),
                          child: Text(
                            '${it.index > 0 ? it.index : i + 1}',
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                              color: AppColors.ink,
                            ),
                          ),
                        ),
                      ),
                      // 选中框 + 对勾：用户点过之后要能一眼看出「现在是这张」。
                      if (chosen)
                        Positioned.fill(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              borderRadius: Ios27Radii.radius(Ios27Radii.md),
                              border: Border.all(
                                color: AppColors.accent,
                                width: 2.5,
                              ),
                            ),
                          ),
                        ),
                      if (chosen)
                        Positioned(
                          right: 5,
                          top: 5,
                          child: Container(
                            padding: const EdgeInsets.all(2.5),
                            decoration: BoxDecoration(
                              color: AppColors.accent,
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              IosIcons.check_rounded,
                              size: 12,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      if (busy)
                        Positioned.fill(
                          child: ColoredBox(
                            color: AppColors.bg.withValues(alpha: 0.45),
                            child: Center(
                              child: SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 1.6,
                                  valueColor: AlwaysStoppedAnimation(
                                    AppColors.accent,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  it.source.isEmpty ? '封面 ${i + 1}' : it.source,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 10, color: AppColors.inkFaint),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// 一张封面候选（`propose_book_covers` 返回的 `items` 里的一项）。
class CoverOptionView {
  final String url;
  final String source;
  final String referer;

  /// 1 开始的序号，和模型说「用第几个」时用的数字是同一个（`items[].n`）。
  /// 0 = 旧数据没带，界面退回按位置 +1 显示。
  final int index;

  const CoverOptionView({
    required this.url,
    this.source = '',
    this.referer = '',
    this.index = 0,
  });

  static CoverOptionView? fromJson(Map<String, dynamic> j) {
    final u = j['url']?.toString().trim() ?? '';
    if (u.isEmpty) return null;
    final raw = j['n'];
    final n = raw is int ? raw : (int.tryParse('${raw ?? ''}') ?? 0);
    return CoverOptionView(
      url: u,
      source: j['source']?.toString() ?? '',
      referer: j['referer']?.toString() ?? '',
      index: n,
    );
  }
}

/// 下载进度（对话内联小条，不弹全屏）
class DownloadProgressTile extends StatelessWidget {
  final String title;
  final double? progress;
  final String status;

  const DownloadProgressTile({
    super.key,
    required this.title,
    required this.progress,
    required this.status,
  });

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return Container(
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        color: AppColors.surfaceAlt,
        borderRadius: BorderRadius.circular(Ios27Radii.sm),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                IosIcons.download_rounded,
                size: 13,
                color: AppColors.accent,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: AppColors.ink),
                ),
              ),
              if (progress != null)
                Text(
                  '${(progress! * 100).clamp(0, 100).toStringAsFixed(0)}%',
                  style: TextStyle(fontSize: 10.5, color: AppColors.inkFaint),
                ),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: LinearProgressIndicator(
              value: progress,
              minHeight: 3,
              backgroundColor: AppColors.line,
              valueColor: AlwaysStoppedAnimation(AppColors.accent),
            ),
          ),
          if (status.isNotEmpty) ...[
            const SizedBox(height: 5),
            Text(
              status,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 10.5, color: AppColors.inkFaint),
            ),
          ],
        ],
      ),
    );
  }
}

/// 下载一本书：带进度回调，供对话页 / 书单卡共用。
///
/// 把「进度 → UI」的桥接收在这里，两个调用方不用各写一份。
Future<LitDownload> downloadWithProgress(
  String key, {
  required void Function(double? p, String status) onTick,
}) {
  return BookSearchService.instance.downloadAndImport(
    key,
    onProgress: (p, _, _) => onTick(p, ''),
    onStatus: (s) => onTick(null, s),
  );
}

/// 点「下载」后先问一句（不可逆感：会写盘、进书架）
///
/// 用全站统一的玻璃 dialog：Material 原生 AlertDialog 在 PageChrome 的
/// 透明 Material 上会画成一块不透明白板（深色下也是纯白），文字又继承
/// 不到 AppColors，看起来就是「找到书后一片白、被什么东西挡住」。
Future<bool> confirmDownload(BuildContext context, String title) async {
  final r = await showIosDialog<bool>(
    context: context,
    title: '下载这本书？',
    message: '《$title》会下载到本机并加入书架。',
    actionsBuilder: (dctx) {
      ThemeScope.watch(dctx);
      return [
        TextButton(
          onPressed: () => Navigator.of(dctx).pop(false),
          child: Text('取消', style: TextStyle(color: AppColors.inkSoft)),
        ),
        TextButton(
          onPressed: () => Navigator.of(dctx).pop(true),
          child: Text('下载', style: TextStyle(color: AppColors.accent)),
        ),
      ];
    },
  );
  return r ?? false;
}

/// 删除类操作确认
Future<bool> confirmDestructive(
  BuildContext context,
  String message, {
  String ok = '确定',
}) async {
  final r = await showIosDialog<bool>(
    context: context,
    title: '确认操作',
    message: message,
    actionsBuilder: (dctx) {
      ThemeScope.watch(dctx);
      return [
        TextButton(
          onPressed: () => Navigator.of(dctx).pop(false),
          child: Text('取消', style: TextStyle(color: AppColors.inkSoft)),
        ),
        TextButton(
          onPressed: () => Navigator.of(dctx).pop(true),
          child: Text(ok, style: TextStyle(color: AppColors.danger)),
        ),
      ];
    },
  );
  return r ?? false;
}

/// 供对话页用的时间格式（消息分组、会话列表）
String formatClock(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  final now = DateTime.now();
  final sameDay =
      d.year == now.year && d.month == now.month && d.day == now.day;
  final hh = d.hour.toString().padLeft(2, '0');
  final mm = d.minute.toString().padLeft(2, '0');
  if (sameDay) return '$hh:$mm';
  return '${d.month}/${d.day} $hh:$mm';
}

/// AI 书架命中卡的一条（`shelf_search` / `shelf_filter` 用）。
///
/// 和搜索结果的 [NovelCardView] 不同：这些是**已经在书架上的书**，点进去是
/// 直接打开阅读器（不是详情页、不是下载）。所以单独一个轻量视图，只带
/// 打开阅读器需要的 bookId + 封面。
class ShelfCardView {
  final String bookId;
  final String title;
  final String author;
  final String coverUrl;

  /// 阅读进度文案（如「第 12/300 章」）
  final String progressText;
  final bool isComic;

  const ShelfCardView({
    required this.bookId,
    required this.title,
    this.author = '',
    this.coverUrl = '',
    this.progressText = '',
    this.isComic = false,
  });
}

/// AI 书架命中卡条：封面 + 书名 + 进度，点一下直接打开这本书继续读。
///
/// 【为什么做它】用户问 AI「我有哪些书 / 帮我找那本 XX」，AI 用
/// `shelf_search` / `shelf_filter` 答了，但以前只回一段文字 —— 用户还得自己
/// 回书架一本本翻。这里把命中的书摆成封面卡片条，点卡片就直接进阅读器，
/// 省掉「记住书名→回书架→找封面」这一整段。
class ShelfCardStrip extends StatelessWidget {
  final List<ShelfCardView> items;
  final ValueChanged<ShelfCardView> onOpen;

  const ShelfCardStrip({super.key, required this.items, required this.onOpen});

  static const double _cardW = 104;
  static const double _coverH = 138;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    if (items.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      height: _coverH + 46,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(2, 2, 4, 2),
        itemCount: items.length,
        separatorBuilder: (_, _) => const SizedBox(width: 10),
        itemBuilder: (context, i) {
          final it = items[i];
          return SizedBox(
            width: _cardW,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => onOpen(it),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  ClipRRect(
                    borderRadius: Ios27Radii.radius(Ios27Radii.md),
                    child: Cover(
                      url: it.coverUrl,
                      title: it.title,
                      width: _cardW,
                      height: _coverH,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    it.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.25,
                      fontWeight: FontWeight.w600,
                      color: AppColors.ink,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Row(
                    children: [
                      if (it.isComic) ...[
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 3.5,
                            vertical: 0.5,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.accent.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(3),
                          ),
                          child: Text(
                            '漫画',
                            style: TextStyle(
                              fontSize: 8.5,
                              fontWeight: FontWeight.w600,
                              color: AppColors.accent,
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                      ],
                      Expanded(
                        child: Text(
                          it.progressText.isNotEmpty
                              ? it.progressText
                              : (it.author.isEmpty ? '\u2014' : it.author),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10,
                            color: AppColors.inkFaint,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

// ====================================================================
// 结构化数据可视化卡（v1.26.70）
//
// 以前 reading_stats / cache_report / task_status 只把一句人话铺出来：
// 用户问「缓存占多少」，AI 答「共 X MB，其中孤儿 Y MB」，可他看不到「哪本书
// 最占地方」的相对大小，也看不到读完/在读/没翻的比例。这里把这三类结果是
// 结构化 data 的部分画成小图表 —— 数字仍是数字，但一眼能看出分布。
// ====================================================================

String fmtBytes(int bytes) {
  if (bytes >= 1073741824) {
    return '${(bytes / 1073741824).toStringAsFixed(2)} GB';
  }
  if (bytes >= 1048576) return '${(bytes / 1048576).toStringAsFixed(1)} MB';
  if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  return '$bytes B';
}

/// 卡内长列表的通用折叠外壳。
///
/// 【为什么需要】有些工具结果天然条目多：`source_list` 一次最多 200 条书源、
/// `app_diagnostics` 最多 100 条错误、`reader_list_notes`、`source_health` 也可能
/// 十几条往上。以前这些卡把条目**整段平铺**，一条就能把对话顶下去好几屏——
/// 用户只是想问「有多少」，却要先划过一整面墙。这里统一收口：默认只露前
/// [collapsedCap] 条 + 一行「展开全部 N 条 / 收起」，点一下才铺开。
///
/// 条目数 ≤ [collapsedCap] 时完全等价于直接平铺（连外壳都不出现），所以短列表
/// 的观感一点不变；只有真的长列表才收起来。
class _FoldList extends StatefulWidget {
  /// 每个元素 = 一条逻辑条目（不是分隔线、也不是「一行里塞两件事」）。
  /// 折叠按这个列表的**长度**计数，与渲染出来的 widget 数量无关。
  final List<Widget> items;

  /// 默认最多露几条。默认 5：够看出「这是些什么」，又不至于占满半屏。
  final int collapsedCap;

  /// 是否在相邻条目之间插一条细分隔线。有些行（诊断行 / 健康行）自己带
  /// 分隔或间距逻辑，就传 false。
  final bool dividers;

  /// 展开状态的持久标识。
  ///
  /// 【v1.26.83】与 `ToolTraceTile.persistId` 同一个问题：卡片滑出屏幕会被
  /// 销毁，「展开全部 N 条」这个意图跟着丢。键从祖先的 `PersistScope` 取
  /// （对话页在卡片外包了一层），拼上一条固定后缀即可。
  /// 【v1.26.94】删掉 `persistId` 参数：没有任何一处调用传过它，留着等于
  /// 给「键从哪来」留了第二条谁也不走的路。
  const _FoldList({
    required this.items,
    this.collapsedCap = 5,
    this.dividers = false,
  });

  @override
  State<_FoldList> createState() => _FoldListState();
}

class _FoldListState extends State<_FoldList> {
  bool _open = false;

  /// 上一帧用过的存储键。键变了（换卡片身份）就重新取状态：Flutter 按位置
  /// 复用同类型 Element，不重读会让新卡片继承上一张的展开态。
  String? _keyCache;

  String? _keyOf(BuildContext context) {
    // 卡片自己传了就用它，否则向祖先要（对话页在卡片外包了 `PersistScope`）。
    // 两条路都通，是为了让单测可以独立挂一张卡：那时没有 `PersistScope`，
    // 也不会写任何状态。
    final id = PersistScope.idOf(context);
    return id == null ? null : 'fold-open:$id';
  }

  void _toggle() {
    final next = !_open;
    setState(() => _open = next);
    final k = _keyCache;
    if (k != null) writeExpandState(context, k, next);
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final k = _keyOf(context);
    if (k != _keyCache) {
      _keyCache = k;
      _open = k == null ? false : (readExpandState(context, k) ?? false);
    }
    final all = widget.items;
    final cap = widget.collapsedCap;
    if (all.length <= cap) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: _buildRows(all),
      );
    }
    final shown = _open ? all : all.take(cap).toList();
    final hidden = all.length - shown.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ..._buildRows(shown),
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: InkWell(
            onTap: _toggle,
            borderRadius: BorderRadius.circular(Ios27Radii.sm),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _open ? '收起' : '展开全部 ${all.length} 条',
                    style: TextStyle(fontSize: 11.5, color: AppColors.accent),
                  ),
                  AnimatedRotation(
                    turns: _open ? 0.5 : 0,
                    duration: const Duration(milliseconds: 160),
                    child: Icon(
                      IosIcons.expand_more_rounded,
                      size: 14,
                      color: AppColors.accent,
                    ),
                  ),
                  if (!_open && hidden > 0) ...[
                    const SizedBox(width: 2),
                    Text(
                      '（还有 $hidden 条）',
                      style: TextStyle(
                        fontSize: 10.5,
                        color: AppColors.inkFaint,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  List<Widget> _buildRows(List<Widget> rows) {
    if (!widget.dividers) return rows;
    final out = <Widget>[];
    for (var i = 0; i < rows.length; i++) {
      if (i > 0) {
        out.add(Divider(height: 12, thickness: 0.5, color: AppColors.line));
      }
      out.add(rows[i]);
    }
    return out;
  }
}

/// 阅读统计卡：三个大数字（书架/读完/在读）+ 一条比例条 + 类型分布。
class StatsCard extends StatelessWidget {
  final Map<String, dynamic> data;
  const StatsCard({super.key, required this.data});

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final total = (data['total'] as num?)?.toInt() ?? 0;
    final finished = (data['finished'] as num?)?.toInt() ?? 0;
    final started = (data['started'] as num?)?.toInt() ?? 0;
    final unread = (data['unread'] as num?)?.toInt() ?? 0;
    final chapters = (data['chapters'] as num?)?.toInt() ?? 0;
    final byKind = data['byKind'];
    if (total <= 0) return const SizedBox.shrink();

    // 【v1.26.78】后端已是互斥分桶，reading/finished/unread 三者相加=总数。
    // 优先用后端给的 reading；老数据没有就读 started（此时可能含已读完的，
    // 但 clamp 兜底不会越界）。不再自己减 finished，避免双删。
    final reading =
        (data['reading'] as num?)?.toInt() ?? started.clamp(0, total);
    final done = finished.clamp(0, total);
    final fresh = unread.clamp(0, total);

    return PanelCard(
      margin: const EdgeInsets.fromLTRB(2, 2, 2, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _BigStat('书架', '$total', AppColors.ink),
              _BigStat('读完', '$done', AppColors.accent),
              _BigStat('在读', '$reading', AppColors.success),
              _BigStat('没翻', '$fresh', AppColors.inkFaint),
            ],
          ),
          const SizedBox(height: 10),
          if (total > 0)
            _SegBar(
              segments: [
                (done, AppColors.accent),
                (reading, AppColors.success),
                (fresh, AppColors.inkFaint),
              ],
              total: total,
            ),
          const SizedBox(height: 8),
          Text(
            '合计 $chapters 章${byKind is Map && byKind.isNotEmpty ? ' · ${byKind.entries.map((e) => '${e.key} ${e.value}').join(' / ')}' : ''}',
            style: TextStyle(fontSize: 11, color: AppColors.inkFaint),
          ),
        ],
      ),
    );
  }
}

class _BigStat extends StatelessWidget {
  final String label;
  final String value;
  final Color color;
  const _BigStat(this.label, this.value, this.color);
  @override
  Widget build(BuildContext context) => Expanded(
    child: Column(
      children: [
        Text(
          value,
          style: TextStyle(
            fontSize: 20,
            height: 1.1,
            fontWeight: FontWeight.w700,
            color: color,
          ),
        ),
        const SizedBox(height: 1),
        Text(
          label,
          style: TextStyle(fontSize: 10.5, color: AppColors.inkFaint),
        ),
      ],
    ),
  );
}

/// 分段比例条。每段一个颜色，宽度按占比。
class _SegBar extends StatelessWidget {
  final List<(int, Color)> segments;
  final int total;
  const _SegBar({required this.segments, required this.total});
  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final active = segments.where((s) => s.$1 > 0).toList();
    if (active.isEmpty || total <= 0) {
      return Container(
        height: 8,
        decoration: BoxDecoration(
          color: AppColors.surfaceAlt,
          borderRadius: BorderRadius.circular(4),
        ),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: SizedBox(
        height: 8,
        child: Row(
          children: [
            for (final s in active)
              Expanded(
                flex: (s.$1 * 1000 / total).round().clamp(1, 100000),
                child: Container(color: s.$2),
              ),
          ],
        ),
      ),
    );
  }
}

/// 缓存占用卡：总计 + 可清理量 + 每本书的相对占用条（前 6 本）。
class CacheReportCard extends StatelessWidget {
  final Map<String, dynamic> data;
  const CacheReportCard({super.key, required this.data});

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final totalBytes = (data['total_bytes'] as num?)?.toInt() ?? 0;
    final orphanBytes = (data['orphan_bytes'] as num?)?.toInt() ?? 0;
    final staleBytes = (data['stale_bytes'] as num?)?.toInt() ?? 0;
    final raw = data['books'];
    if (raw is! List || raw.isEmpty) return const SizedBox.shrink();
    final books = raw
        .whereType<Map>()
        .map((e) => e.cast<String, dynamic>())
        .toList();
    if (books.isEmpty) return const SizedBox.shrink();
    final maxBytes = books
        .map((b) => (b['bytes'] as num?)?.toInt() ?? 0)
        .fold<int>(1, (a, b) => b > a ? b : a);
    final top = books.take(6).toList();

    return PanelCard(
      margin: const EdgeInsets.fromLTRB(2, 2, 2, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                fmtBytes(totalBytes),
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  height: 1,
                  color: AppColors.ink,
                ),
              ),
              const SizedBox(width: 6),
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Text(
                  '共 ${books.length} 本',
                  style: TextStyle(fontSize: 11, color: AppColors.inkFaint),
                ),
              ),
            ],
          ),
          if (orphanBytes > 0 || staleBytes > 0) ...[
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                if (orphanBytes > 0)
                  _Tag('孤儿 ${fmtBytes(orphanBytes)}', AppColors.danger),
                if (staleBytes > 0)
                  _Tag('久未读 ${fmtBytes(staleBytes)}', AppColors.inkSoft),
              ],
            ),
          ],
          const SizedBox(height: 10),
          for (final b in top) ...[
            _CacheBar(
              title: b['title']?.toString() ?? '未知',
              bytes: (b['bytes'] as num?)?.toInt() ?? 0,
              chapters: (b['chapters'] as num?)?.toInt() ?? 0,
              ratio: ((b['bytes'] as num?)?.toInt() ?? 0) / maxBytes,
              orphan: b['orphan'] == true,
              stale: b['stale'] == true,
              comic: b['comic'] == true,
            ),
            const SizedBox(height: 6),
          ],
        ],
      ),
    );
  }
}

class _Tag extends StatelessWidget {
  final String text;
  final Color color;
  const _Tag(this.text, this.color);
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(4),
    ),
    child: Text(
      text,
      style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: color),
    ),
  );
}

class _CacheBar extends StatelessWidget {
  final String title;
  final int bytes;
  final int chapters;
  final double ratio;
  final bool orphan;
  final bool stale;
  final bool comic;
  const _CacheBar({
    required this.title,
    required this.bytes,
    required this.chapters,
    required this.ratio,
    required this.orphan,
    required this.stale,
    required this.comic,
  });

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final color = orphan
        ? AppColors.danger
        : (stale ? AppColors.inkFaint : AppColors.accent);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            if (comic) ...[
              _Tag('漫画', AppColors.accent),
              const SizedBox(width: 4),
            ],
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11.5, color: AppColors.ink),
              ),
            ),
            Text(
              fmtBytes(bytes),
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ],
        ),
        const SizedBox(height: 3),
        ClipRRect(
          borderRadius: BorderRadius.circular(2.5),
          child: SizedBox(
            height: 5,
            child: Row(
              children: [
                Expanded(
                  flex: (ratio.clamp(0.02, 1.0) * 1000).round(),
                  child: Container(color: color),
                ),
                Expanded(
                  flex: ((1 - ratio.clamp(0.0, 1.0)) * 1000).round().clamp(
                    0,
                    1000,
                  ),
                  child: Container(color: AppColors.surfaceAlt),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 1),
        Text(
          '$chapters 章${orphan ? ' · 书已删' : (stale ? ' · 久未读' : '')}',
          style: TextStyle(fontSize: 9.5, color: AppColors.inkFaint),
        ),
      ],
    );
  }
}

/// 后台任务卡：每个任务一行（标题 + 类别 + 进度条 + 状态）。
class TaskStatusCard extends StatelessWidget {
  final Map<String, dynamic> data;
  const TaskStatusCard({super.key, required this.data});

  @override
  Widget build(BuildContext context) {
    final raw = data['items'];
    if (raw is! List) return const SizedBox.shrink();
    final tasks = raw
        .whereType<Map>()
        .map((e) => e.cast<String, dynamic>())
        .toList();
    if (tasks.isEmpty) return const SizedBox.shrink();

    return PanelCard(
      margin: const EdgeInsets.fromLTRB(2, 2, 2, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _FoldList(
            dividers: true,
            items: [for (final t in tasks) _TaskRow(t)],
          ),
        ],
      ),
    );
  }
}

class _TaskRow extends StatelessWidget {
  final Map<String, dynamic> task;
  const _TaskRow(this.task);

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final title = task['title']?.toString() ?? '';
    final kind = task['kind']?.toString() ?? '';
    final done = (task['done'] as num?)?.toInt() ?? 0;
    final total = (task['total'] as num?)?.toInt() ?? 0;
    final finished = task['finished'] == true;
    final error = task['error']?.toString();

    final (stateText, color) = error != null
        ? ('失败', AppColors.danger)
        : (finished
              ? ('已完成', AppColors.success)
              : ('进行中', AppColors.accent));
    final ratio = total > 0 ? (done / total).clamp(0.0, 1.0) : 0.0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.ink,
                ),
              ),
            ),
            const SizedBox(width: 6),
            _Tag(kind, AppColors.inkSoft),
            const SizedBox(width: 4),
            _Tag(stateText, color),
          ],
        ),
        if (total > 0) ...[
          const SizedBox(height: 5),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: SizedBox(
              height: 6,
              child: Row(
                children: [
                  Expanded(
                    flex: (ratio * 1000).round().clamp(0, 1000),
                    child: Container(color: color),
                  ),
                  Expanded(
                    flex: ((1 - ratio) * 1000).round().clamp(0, 1000),
                    child: Container(color: AppColors.surfaceAlt),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 2),
          Text(
            '$done / $total 章 · ${(ratio * 100).round()}%',
            style: TextStyle(fontSize: 9.5, color: AppColors.inkFaint),
          ),
        ] else if (error != null) ...[
          const SizedBox(height: 2),
          Text(
            error,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 10, color: AppColors.danger),
          ),
        ],
      ],
    );
  }
}

/// 导出成品卡：AI 把一本书导出成文件后，直接在对话里给出「分享 / 打开」按钮。
///
/// 【为什么需要】以前 `export_book` 只回一段文字把文件路径塞给用户 ——
/// 手机上那个路径他根本点不进去，还得自己找文件管理器。这里把成品摆成一张
/// 卡：书名 + 格式 + 大小，两个按钮当场把文件交给系统分享面板或其它应用打开。
class ExportResultCard extends StatelessWidget {
  final String title;
  final String format;
  final String path;
  final int bytes;
  final VoidCallback onShare;
  final VoidCallback onOpen;

  const ExportResultCard({
    super.key,
    required this.title,
    required this.format,
    required this.path,
    required this.bytes,
    required this.onShare,
    required this.onOpen,
  });

  String get _sizeText => fmtBytes(bytes);

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    return PanelCard(
      margin: const EdgeInsets.fromLTRB(2, 2, 2, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: AppColors.accentSoft,
                  borderRadius: Ios27Radii.radius(Ios27Radii.sm),
                ),
                child: Icon(
                  IosIcons.description_outlined,
                  size: 20,
                  color: AppColors.accent,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AppColors.ink,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${format.toUpperCase()} · $_sizeText',
                      style: TextStyle(fontSize: 11, color: AppColors.inkFaint),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _ExportBtn(
                  label: '分享',
                  icon: IosIcons.ios_share_rounded,
                  filled: true,
                  onTap: onShare,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _ExportBtn(
                  label: '打开',
                  icon: IosIcons.article_outlined,
                  filled: false,
                  onTap: onOpen,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 运行时诊断卡：AI 调 `app_diagnostics` 后，把错误记录摆成可直接读的卡片。
///
/// 【为什么需要】以前诊断结果只是一段带堆栈的纯文本 —— 堆栈在手机上是
/// 最劝退的内容。这里把每条错误收成一行：时间 + 来源标签 + 一句话，堆栈默认
/// 折叠，点一下才展开。顶部一行环境快照（版本 / 书源 / 书架 / 后台任务）。
class DiagnosticsCard extends StatelessWidget {
  final Map<String, dynamic> data;
  const DiagnosticsCard({super.key, required this.data});

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final raw = data['items'];
    final items = raw is List
        ? raw.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList()
        : <Map<String, dynamic>>[];
    final env = data['env'] is Map
        ? (data['env'] as Map).cast<String, dynamic>()
        : <String, dynamic>{};
    final total = (data['total'] as num?)?.toInt() ?? items.length;

    final envText = [
      if (env['version'] != null) 'v${env['version']}',
      if (env['sources'] != null)
        '书源 ${env['sources_enabled'] ?? 0}/${env['sources']}',
      if (env['shelf'] != null) '书架 ${env['shelf']}',
      if (env['running_tasks'] != null) '后台 ${env['running_tasks']}',
    ].join(' · ');

    return PanelCard(
      margin: const EdgeInsets.fromLTRB(2, 2, 2, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                IosIcons.error_outline_rounded,
                size: 14,
                color: items.isEmpty ? AppColors.inkFaint : AppColors.danger,
              ),
              const SizedBox(width: 5),
              Text(
                items.isEmpty ? '运行时诊断 · 无错误记录' : '运行时诊断 · $total 条记录',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.ink,
                ),
              ),
            ],
          ),
          if (envText.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              envText,
              style: TextStyle(fontSize: 10, color: AppColors.inkFaint),
            ),
          ],
          if (items.isEmpty) ...[
            const SizedBox(height: 8),
            Text(
              '没有捕获到未处理异常。如果功能确实不正常，多半是逻辑层问题，'
              '可以说清楚在哪个页面点了什么。',
              style: TextStyle(
                fontSize: 11,
                color: AppColors.inkSoft,
                height: 1.45,
              ),
            ),
          ] else ...[
            const SizedBox(height: 8),
            _FoldList(
              collapsedCap: 6,
              items: [
                for (var i = 0; i < items.length; i++)
                  _DiagRow(items[i], first: i == 0, index: i),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _DiagRow extends StatefulWidget {
  final Map<String, dynamic> item;
  final bool first;

  /// 这一行在整批诊断里的序号，用来做展开态的持久键。
  final int index;

  const _DiagRow(this.item, {this.first = false, this.index = 0});

  @override
  State<_DiagRow> createState() => _DiagRowState();
}

class _DiagRowState extends State<_DiagRow> {
  bool _open = false;

  /// 上一帧用过的存储键。键变了（换了卡片身份）要重新取状态 ——
  /// Flutter 会按位置复用同类型的 Element，不重读的话新卡片会继承上一张
  /// 的展开态。
  String? _keyCache;

  String? _keyOf(BuildContext context) {
    final cardId = PersistScope.idOf(context);
    return cardId == null ? null : 'diag-open:$cardId:${widget.index}';
  }

  void _toggle() {
    final next = !_open;
    setState(() => _open = next);
    final k = _keyCache;
    if (k != null) writeExpandState(context, k, next);
  }

  String _fmtTime(String? iso) {
    if (iso == null || iso.isEmpty) return '';
    final t = DateTime.tryParse(iso)?.toLocal();
    if (t == null) return '';
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final k = _keyOf(context);
    if (k != _keyCache) {
      _keyCache = k;
      _open = k == null ? false : (readExpandState(context, k) ?? false);
    }
    final d = widget.item;
    final source = d['source']?.toString() ?? '';
    final message = d['message']?.toString() ?? '';
    final stack = d['stack']?.toString() ?? '';
    final time = _fmtTime(d['at']?.toString());
    final hasStack = stack.isNotEmpty;

    return Container(
      margin: EdgeInsets.only(top: widget.first ? 0 : 6),
      padding: const EdgeInsets.fromLTRB(8, 7, 8, 7),
      decoration: BoxDecoration(
        color: AppColors.surfaceAlt,
        borderRadius: Ios27Radii.radius(Ios27Radii.sm),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _Tag(source.isEmpty ? '未知' : source, AppColors.danger),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  time,
                  style: TextStyle(fontSize: 9.5, color: AppColors.inkFaint),
                ),
              ),
              if (hasStack)
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _toggle,
                  child: Row(
                    children: [
                      Text(
                        _open ? '收起' : '堆栈',
                        style: TextStyle(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.accent,
                        ),
                      ),
                      AnimatedRotation(
                        turns: _open ? 0.5 : 0,
                        duration: const Duration(milliseconds: 160),
                        child: Icon(
                          IosIcons.expand_more_rounded,
                          size: 13,
                          color: AppColors.accent,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            message,
            style: TextStyle(fontSize: 11.5, color: AppColors.ink, height: 1.4),
          ),
          if (hasStack && _open) ...[
            const SizedBox(height: 6),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(7),
              decoration: BoxDecoration(
                color: AppColors.bg,
                borderRadius: Ios27Radii.radius(Ios27Radii.sm),
              ),
              child: Text(
                stack,
                style: TextStyle(
                  fontSize: 9.5,
                  fontFamily: 'monospace',
                  height: 1.5,
                  color: AppColors.inkSoft,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _ExportBtn extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool filled;
  final VoidCallback onTap;
  const _ExportBtn({
    required this.label,
    required this.icon,
    required this.filled,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final fg = filled ? Colors.white : AppColors.accent;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        height: 34,
        decoration: BoxDecoration(
          color: filled ? AppColors.accent : AppColors.surfaceAlt,
          borderRadius: Ios27Radii.radius(Ios27Radii.sm),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 14, color: fg),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: fg,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 书源健康卡：把 `source_health` 的战绩做成横向条形对比。
///
/// 【为什么需要】以前只是「《源名》成3/败9 分-41」一串文字，用户没法一眼看出
/// 谁最烂。这里每行一根横条：长度 = 相对健康分（负分在左半、正分在右半），
/// 颜色分档（红/橙/绿）；右侧标成功/失败次数与平均耗时。默认按「从差到好」，
/// 用户扫一眼就知道该关哪几个源。
class SourceHealthCard extends StatelessWidget {
  final Map<String, dynamic> data;
  const SourceHealthCard({super.key, required this.data});

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final raw = data['items'];
    if (raw is! List) return const SizedBox.shrink();
    final rows = raw
        .whereType<Map>()
        .map((e) => e.cast<String, dynamic>())
        .toList();
    if (rows.isEmpty) return const SizedBox.shrink();

    // 把分数映射到 [-64, +36] 上的可见长度；越界归并。
    const minScore = -64.0;
    const maxScore = 36.0;

    return PanelCard(
      margin: const EdgeInsets.fromLTRB(2, 2, 2, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                IosIcons.travel_explore_rounded,
                size: 14,
                color: AppColors.accent,
              ),
              const SizedBox(width: 5),
              Text(
                '书源健康 · ${rows.length} 个有战绩',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.ink,
                ),
              ),
              const Spacer(),
              if (data['worst'] != null)
                _Tag('${data['worst']} 个垫底', AppColors.danger),
            ],
          ),
          const SizedBox(height: 9),
          _FoldList(
            collapsedCap: 8,
            items: [
              for (var i = 0; i < rows.length; i++)
                _SourceHealthRow(
                  row: rows[i],
                  minScore: minScore,
                  maxScore: maxScore,
                  showDivider: i > 0,
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SourceHealthRow extends StatelessWidget {
  final Map<String, dynamic> row;
  final double minScore;
  final double maxScore;
  final bool showDivider;
  const _SourceHealthRow({
    required this.row,
    required this.minScore,
    required this.maxScore,
    this.showDivider = false,
  });

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final name = row['name']?.toString() ?? '未知源';
    final score = (row['score'] as num?)?.toInt() ?? 0;
    final ok = (row['ok'] as num?)?.toInt() ?? 0;
    final fail = (row['fail'] as num?)?.toInt() ?? 0;
    final avgMs = (row['avg_ms'] as num?)?.toInt() ?? 0;
    final enabled = row['enabled'] != false;

    final color = score < -10
        ? AppColors.danger
        : (score < 10 ? AppColors.warning : AppColors.success);

    // 以 0 为基准中点：负分向左、正分向右，长条可视化。
    final span = maxScore - minScore;
    final normalized = ((score - minScore) / span).clamp(0.0, 1.0);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (showDivider)
          Divider(height: 14, thickness: 0.5, color: AppColors.line),
        Row(
          children: [
            Expanded(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: enabled ? AppColors.ink : AppColors.inkFaint,
                ),
              ),
            ),
            if (!enabled) ...[
              const SizedBox(width: 4),
              _Tag('已关', AppColors.inkFaint),
            ],
            const SizedBox(width: 6),
            Text(
              '成$ok / 败$fail',
              style: TextStyle(fontSize: 10, color: AppColors.inkFaint),
            ),
            if (avgMs > 0) ...[
              const SizedBox(width: 5),
              Text(
                '${avgMs}ms',
                style: TextStyle(fontSize: 10, color: AppColors.inkFaint),
              ),
            ],
            const SizedBox(width: 6),
            SizedBox(
              width: 30,
              child: Text(
                '$score',
                textAlign: TextAlign.right,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: color,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        // 条：底色浅，填充色按分档；0 处放一条细刻度线。
        LayoutBuilder(
          builder: (context, c) {
            final w = c.maxWidth;
            final zeroX = w * ((0 - minScore) / span);
            return Stack(
              children: [
                Container(
                  height: 6,
                  decoration: BoxDecoration(
                    color: AppColors.surfaceAlt,
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
                Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  child: Container(
                    width: w * normalized,
                    height: 6,
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.85),
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                ),
                Positioned(
                  left: zeroX - 0.5,
                  top: 0,
                  child: Container(width: 1, height: 6, color: AppColors.line),
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}

/// 批量操作汇总卡：`clean_cache` / `fix_missing_covers` 这类「一次处理一批」
/// 的工具跑完，用一张卡把「做了什么 / 释放多少 / 哪几本」讲清楚。
///
/// 【为什么需要】这些工具以前只回一句「已清理 3 本书的缓存（42 个章节文件），
/// 释放约 128 MB：…」—— 处理结果全糊在一段话里。这里拆成：一个大字结论 +
/// 两个小指标 + 一排书名 chip + 一句脚注，扫一眼就懂干了啥。
class BulkActionCard extends StatelessWidget {
  final String title;
  final IconData icon;
  final String headline;
  final String caption;
  final Map<String, String> stats;
  final List<String> chips;
  final String? chipsLabel;
  final Color accent;
  final String? footnote;
  const BulkActionCard({
    super.key,
    required this.title,
    required this.icon,
    required this.headline,
    required this.caption,
    this.stats = const {},
    this.chips = const [],
    this.chipsLabel,
    required this.accent,
    this.footnote,
  });

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    const maxChips = 8;
    final shownChips = chips.take(maxChips).toList();
    final more = chips.length - shownChips.length;

    return PanelCard(
      margin: const EdgeInsets.fromLTRB(2, 2, 2, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 14, color: accent),
              const SizedBox(width: 5),
              Text(
                title,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.ink,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                headline,
                style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w800,
                  height: 1.0,
                  color: accent,
                ),
              ),
              const SizedBox(width: 6),
              Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: Text(
                  caption,
                  style: TextStyle(fontSize: 11, color: AppColors.inkSoft),
                ),
              ),
            ],
          ),
          if (stats.isNotEmpty) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                for (final e in stats.entries) ...[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          e.value,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: AppColors.ink,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          e.key,
                          style: TextStyle(
                            fontSize: 9.5,
                            color: AppColors.inkFaint,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ],
          if (chips.isNotEmpty) ...[
            const SizedBox(height: 10),
            if (chipsLabel != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 5),
                child: Text(
                  chipsLabel!,
                  style: TextStyle(fontSize: 9.5, color: AppColors.inkFaint),
                ),
              ),
            Wrap(
              spacing: 5,
              runSpacing: 5,
              children: [
                for (final c in shownChips) _Tag(c, accent),
                if (more > 0) _Tag('+$more', AppColors.inkFaint),
              ],
            ),
          ],
          if (footnote != null && footnote!.isNotEmpty) ...[
            const SizedBox(height: 9),
            Text(
              footnote!,
              style: TextStyle(
                fontSize: 10,
                height: 1.4,
                color: AppColors.inkFaint,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 单本书信息卡：`shelf_book_info` 返回时把封面 + 作者/来源/章节数/进度画成一张卡，
/// 「继续读」按钮一键进阅读器。
///
/// 【为什么需要】以前只回一句「《斗破苍穹》· 天蚕土豆，共 1648 章，读到第 512 章（31%）」，
/// 用户看完还得自己回书架翻。这里把封面摆出来、进度做成条，点按钮直接从上次的位置续读。
class BookInfoCard extends StatelessWidget {
  final Map<String, dynamic> data;
  final VoidCallback? onOpen;
  const BookInfoCard({super.key, required this.data, this.onOpen});

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final title = data['title']?.toString() ?? '';
    if (title.isEmpty) return const SizedBox.shrink();
    final author = data['author']?.toString() ?? '';
    final cover = data['cover']?.toString() ?? '';
    final source = data['source']?.toString() ?? '';
    final chapter = (data['chapter_index'] as num?)?.toInt() ?? 0;
    final count = (data['chapter_count'] as num?)?.toInt() ?? 0;
    final progress = ((data['progress'] as num?)?.toDouble() ?? 0).clamp(
      0.0,
      1.0,
    );
    final isComic = data['isComic'] == true;
    // 【v1.26.79】优先用后端给的互斥分桶，和老数据兼容（老数据没这个字段时
    // 退回按章节号推断）。
    final bucket =
        data['readBucket']?.toString() ??
        (count > 0 && chapter >= count - 1
            ? 'finished'
            : (chapter == 0 ? 'unread' : 'reading'));

    final pct = (progress * 100).clamp(0, 100).round();
    final String progressText;
    final String actionLabel;
    if (count <= 0) {
      progressText = '暂无目录';
      actionLabel = '开始阅读';
    } else if (bucket == 'unread') {
      // 一个字没读：别假装「第 1 章 · 0%」，直接说清还没开始。
      progressText = '共 $count 章 · 还没开始';
      actionLabel = '开始阅读';
    } else if (bucket == 'finished') {
      progressText = '共 $count 章 · 已读完';
      actionLabel = '重新读';
    } else {
      progressText = '第 ${(chapter + 1).clamp(1, count)} / $count 章 · $pct%';
      actionLabel = '继续读';
    }

    return PanelCard(
      margin: const EdgeInsets.fromLTRB(2, 2, 2, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: Ios27Radii.radius(Ios27Radii.md),
                child: Cover(url: cover, title: title, width: 60, height: 80),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              height: 1.25,
                              color: AppColors.ink,
                            ),
                          ),
                        ),
                        if (isComic) ...[
                          const SizedBox(width: 5),
                          _Tag('漫画', AppColors.accent),
                        ],
                      ],
                    ),
                    if (author.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        author,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          color: AppColors.inkSoft,
                        ),
                      ),
                    ],
                    const SizedBox(height: 8),
                    Text(
                      progressText,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: AppColors.ink,
                      ),
                    ),
                    const SizedBox(height: 5),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(3),
                      child: SizedBox(
                        height: 5,
                        child: Row(
                          children: [
                            Expanded(
                              flex: (progress * 1000).round().clamp(0, 1000),
                              child: Container(color: AppColors.accent),
                            ),
                            Expanded(
                              flex: ((1 - progress) * 1000).round().clamp(
                                0,
                                1000,
                              ),
                              child: Container(color: AppColors.surfaceAlt),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (source.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      Text(
                        '来源 · $source',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 9.5,
                          color: AppColors.inkFaint,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          if (onOpen != null) ...[
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onOpen,
                child: Container(
                  height: 36,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: AppColors.accent,
                    borderRadius: Ios27Radii.radius(Ios27Radii.sm),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(
                        IosIcons.auto_stories_rounded,
                        size: 15,
                        color: Colors.white,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        actionLabel,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 书签/批注列表卡：`reader_list_notes` 返回时把每条书签画成一行（章节 + 页码 + 批注）。
///
/// 【为什么需要】以前只回一句「本书共 12 条书签，其中 5 条带批注」，具体在哪、写了啥
/// 全看不到。这里每条一行：章节名 + 页码 + 批注正文，带批注的给个小标记，方便回看。
class NotesCard extends StatelessWidget {
  final Map<String, dynamic> data;
  const NotesCard({super.key, required this.data});

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final raw = data['items'];
    if (raw is! List) return const SizedBox.shrink();
    final items = raw
        .whereType<Map>()
        .map((e) => e.cast<String, dynamic>())
        .toList();
    if (items.isEmpty) return const SizedBox.shrink();
    final withNote = items
        .where((e) => (e['note']?.toString() ?? '').trim().isNotEmpty)
        .length;

    return PanelCard(
      margin: const EdgeInsets.fromLTRB(2, 2, 2, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                IosIcons.bookmark_border_rounded,
                size: 14,
                color: AppColors.accent,
              ),
              const SizedBox(width: 5),
              Text(
                '书签批注 · ${items.length} 条',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.ink,
                ),
              ),
              const Spacer(),
              if (withNote > 0) _Tag('$withNote 条带批注', AppColors.accent),
            ],
          ),
          const SizedBox(height: 8),
          _FoldList(
            dividers: true,
            items: [for (final it in items) _NoteRow(it)],
          ),
        ],
      ),
    );
  }
}

class _NoteRow extends StatelessWidget {
  final Map<String, dynamic> item;
  const _NoteRow(this.item);

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final chapter = item['chapter']?.toString() ?? '';
    final page = (item['page'] as num?)?.toInt() ?? 0;
    final note = (item['note']?.toString() ?? '').trim();
    final hasNote = note.isNotEmpty;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                chapter.isEmpty ? '（无章节名）' : chapter,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.ink,
                ),
              ),
            ),
            if (page > 0) ...[
              const SizedBox(width: 5),
              Text(
                'P$page',
                style: TextStyle(fontSize: 9.5, color: AppColors.inkFaint),
              ),
            ],
            if (hasNote) ...[
              const SizedBox(width: 5),
              Icon(
                IosIcons.edit_note_rounded,
                size: 12,
                color: AppColors.accent,
              ),
            ],
          ],
        ),
        if (hasNote) ...[
          const SizedBox(height: 3),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(8, 5, 8, 5),
            decoration: BoxDecoration(
              color: AppColors.surfaceAlt,
              borderRadius: Ios27Radii.radius(Ios27Radii.sm),
            ),
            child: Text(
              note,
              style: TextStyle(
                fontSize: 11,
                height: 1.4,
                color: AppColors.inkSoft,
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// 书源清单卡：`source_list` 返回时把书源摆成可扫的列表（名称 + 类型 + 分组 + 启用态）。
class SourceListCard extends StatelessWidget {
  final Map<String, dynamic> data;
  const SourceListCard({super.key, required this.data});

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final raw = data['items'];
    if (raw is! List) return const SizedBox.shrink();
    final items = raw
        .whereType<Map>()
        .map((e) => e.cast<String, dynamic>())
        .toList();
    if (items.isEmpty) return const SizedBox.shrink();
    final total = (data['total'] as num?)?.toInt() ?? items.length;
    final enabled = (data['enabled'] as num?)?.toInt() ?? 0;

    return PanelCard(
      margin: const EdgeInsets.fromLTRB(2, 2, 2, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(IosIcons.dns_outlined, size: 14, color: AppColors.accent),
              const SizedBox(width: 5),
              Text(
                '书源清单 · $enabled/$total 启用',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.ink,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _FoldList(
            dividers: true,
            items: [for (final it in items) _SourceRow(it)],
          ),
        ],
      ),
    );
  }
}

class _SourceRow extends StatelessWidget {
  final Map<String, dynamic> item;
  const _SourceRow(this.item);

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final name = item['name']?.toString() ?? '';
    final group = item['group']?.toString() ?? '';
    final type = item['type']?.toString() ?? '';
    final enabled = item['enabled'] != false;
    final canSearch = item['can_search'] != false;
    final needsLogin = item['needs_login'] == true;

    return Row(
      children: [
        Container(
          width: 6,
          height: 6,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: enabled ? AppColors.success : AppColors.inkFaint,
          ),
        ),
        const SizedBox(width: 7),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                name.isEmpty ? '（未命名）' : name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: enabled ? AppColors.ink : AppColors.inkFaint,
                ),
              ),
              if (group.isNotEmpty)
                Text(
                  group,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 9.5, color: AppColors.inkFaint),
                ),
            ],
          ),
        ),
        const SizedBox(width: 5),
        if (type.isNotEmpty) _Tag(type, AppColors.inkSoft),
        if (needsLogin) ...[
          const SizedBox(width: 3),
          _Tag('需登录', AppColors.warning),
        ],
        if (!canSearch) ...[
          const SizedBox(width: 3),
          _Tag('仅详情', AppColors.inkFaint),
        ],
      ],
    );
  }
}

/// 书内搜索命中卡：`find_in_book` 返回时把「扫了多少章 / 命中多少处」+ 每章
/// 命中片段摆成一张卡，点某一章直接跳过去读。
///
/// 【为什么需要】以前结果是 `第 12 章「x」× 3 / …片段…` 一坨纯文字，用户想
/// 看某一章的上下文只能自己回书架翻。这里每章一行、片段缩进、右侧一个「读这章」，
/// 命中处数 / 扫描范围做成头部摘要。
class FindInBookCard extends StatelessWidget {
  final Map<String, dynamic> data;

  /// 点「读这章」：跳到该章。null 时该动作不显示。
  final ValueChanged<int>? onOpenChapter;
  const FindInBookCard({super.key, required this.data, this.onOpenChapter});

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final book = data['book']?.toString() ?? '';
    final raw = data['hits'];
    final hits = raw is List
        ? raw.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList()
        : <Map<String, dynamic>>[];
    final scanned = (data['scanned'] as num?)?.toInt() ?? 0;
    final chapterCount = (data['chapter_count'] as num?)?.toInt() ?? 0;
    final hitChapters = (data['hit_chapters'] as num?)?.toInt() ?? hits.length;
    final hitTotal = (data['hit_total'] as num?)?.toInt() ?? 0;
    final query = data['query']?.toString() ?? '';

    final noHit = hits.isEmpty && hitChapters == 0;
    final caption = noHit
        ? '没找到${query.isEmpty ? '' : '「$query」'} · 扫了 $scanned/$chapterCount 章'
        : '扫了 $scanned/$chapterCount 章 · $hitChapters 章命中 · 共 $hitTotal 处';

    return PanelCard(
      margin: const EdgeInsets.fromLTRB(2, 2, 2, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                IosIcons.search_rounded,
                size: 14,
                color: noHit ? AppColors.inkFaint : AppColors.accent,
              ),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  book.isEmpty ? '书内搜索' : '书内搜索 · $book',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.ink,
                  ),
                ),
              ),
              if (!noHit && hitTotal > 0) _Tag('$hitTotal 处', AppColors.accent),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            caption,
            style: TextStyle(fontSize: 10.5, color: AppColors.inkFaint),
          ),
          if (hits.isNotEmpty) ...[
            const SizedBox(height: 8),
            _FoldList(
              collapsedCap: 5,
              items: [
                for (final h in hits)
                  _FindHitRow(
                    hit: h,
                    query: query,
                    onOpen: onOpenChapter == null
                        ? null
                        : () => onOpenChapter!(
                            (h['chapter_index'] as num?)?.toInt() ?? 1,
                          ),
                  ),
              ],
            ),
          ] else ...[
            const SizedBox(height: 8),
            Text(
              '换几个更具体的关键词试试，或先 `read_book_text` 读读相关章节。',
              style: TextStyle(
                fontSize: 11,
                color: AppColors.inkSoft,
                height: 1.45,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _FindHitRow extends StatelessWidget {
  final Map<String, dynamic> hit;
  final String query;
  final VoidCallback? onOpen;
  const _FindHitRow({required this.hit, required this.query, this.onOpen});

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final idx = (hit['chapter_index'] as num?)?.toInt() ?? 0;
    final name = hit['chapter_name']?.toString() ?? '第 $idx 章';
    final count = (hit['count'] as num?)?.toInt() ?? 0;
    final rawSnips = hit['snippets'];
    final snips = rawSnips is List
        ? rawSnips.map((e) => e.toString()).where((s) => s.isNotEmpty).toList()
        : <String>[];

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '第 $idx 章 · $name',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.ink,
                  ),
                ),
              ),
              const SizedBox(width: 5),
              Text(
                '× $count',
                style: TextStyle(fontSize: 10, color: AppColors.inkFaint),
              ),
              if (onOpen != null) ...[
                const SizedBox(width: 6),
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onOpen,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '读这章',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.accent,
                        ),
                      ),
                      Icon(
                        IosIcons.expand_more_rounded,
                        size: 13,
                        color: AppColors.accent,
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
          for (final s in snips.take(2))
            Padding(
              padding: const EdgeInsets.only(top: 2, left: 2),
              child: Text(
                '…$s…',
                style: TextStyle(
                  fontSize: 11,
                  height: 1.4,
                  color: AppColors.inkSoft,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// AI 产物清单卡：`list_artifacts` 返回时每行一个文件（名字 + 类型 + 大小 + 时间）。
class ArtifactsCard extends StatelessWidget {
  final Map<String, dynamic> data;
  const ArtifactsCard({super.key, required this.data});

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final raw = data['items'];
    if (raw is! List) return const SizedBox.shrink();
    final items = raw
        .whereType<Map>()
        .map((e) => e.cast<String, dynamic>())
        .toList();
    if (items.isEmpty) return const SizedBox.shrink();
    final total = (data['total'] as num?)?.toInt() ?? items.length;

    return PanelCard(
      margin: const EdgeInsets.fromLTRB(2, 2, 2, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                IosIcons.folder_open_rounded,
                size: 14,
                color: AppColors.accent,
              ),
              const SizedBox(width: 5),
              Text(
                'AI 产物 · ${items.length}${total > items.length ? '/$total' : ''} 个',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.ink,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _FoldList(
            dividers: true,
            items: [for (final it in items) _ArtifactRow(it)],
          ),
        ],
      ),
    );
  }
}

class _ArtifactRow extends StatelessWidget {
  final Map<String, dynamic> item;
  const _ArtifactRow(this.item);

  static String _kindLabel(String k) => switch (k) {
    'writing' => '章节',
    'chat' => '对话',
    'note' => '笔记',
    _ => '文件',
  };

  static String _time(int at) {
    if (at <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(at).toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${d.month}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final name = item['name']?.toString() ?? '';
    final kind = item['kind']?.toString() ?? '';
    final bytes = (item['bytes'] as num?)?.toInt() ?? 0;
    final at = (item['at'] as num?)?.toInt() ?? 0;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Row(
        children: [
          Icon(
            IosIcons.description_outlined,
            size: 13,
            color: AppColors.inkFaint,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              name.isEmpty ? '（未命名）' : name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: AppColors.ink),
            ),
          ),
          if (kind.isNotEmpty) ...[
            const SizedBox(width: 5),
            _Tag(_kindLabel(kind), AppColors.inkSoft),
          ],
          const SizedBox(width: 6),
          Text(
            '${fmtBytes(bytes)}${at > 0 ? ' · ${_time(at)}' : ''}',
            style: TextStyle(fontSize: 9.5, color: AppColors.inkFaint),
          ),
        ],
      ),
    );
  }
}

/// 历史记录卡：`shelf_history` 返回时把最近的搜索/阅读词摆成 chips。
class HistoryCard extends StatelessWidget {
  final Map<String, dynamic> data;
  const HistoryCard({super.key, required this.data});

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final raw = data['history'];
    if (raw is! List) return const SizedBox.shrink();
    final items = raw
        .map((e) => e.toString())
        .where((s) => s.trim().isNotEmpty)
        .toList();
    if (items.isEmpty) return const SizedBox.shrink();

    return PanelCard(
      margin: const EdgeInsets.fromLTRB(2, 2, 2, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(IosIcons.history_rounded, size: 14, color: AppColors.accent),
              const SizedBox(width: 5),
              Text(
                '历史记录 · ${items.length} 条',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.ink,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final s in items.take(24))
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceAlt,
                    borderRadius: Ios27Radii.radius(Ios27Radii.sm),
                  ),
                  child: Text(
                    s,
                    style: TextStyle(fontSize: 11.5, color: AppColors.ink),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 书源试跑卡：`source_test` 返回时显示「规则可用 / 命中 N 条」+ 前几本书。
class SourceTestCard extends StatelessWidget {
  final Map<String, dynamic> data;
  final ValueChanged<Map<String, dynamic>>? onAdd;
  const SourceTestCard({super.key, required this.data, this.onAdd});

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final source = data['source']?.toString() ?? '';
    final keyword = data['keyword']?.toString() ?? '';
    final raw = data['books'];
    final books = raw is List
        ? raw.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList()
        : <Map<String, dynamic>>[];
    final count = (data['count'] as num?)?.toInt() ?? books.length;

    final ok = books.isNotEmpty;
    return PanelCard(
      margin: const EdgeInsets.fromLTRB(2, 2, 2, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                ok
                    ? IosIcons.check_circle_rounded
                    : IosIcons.error_outline_rounded,
                size: 14,
                color: ok ? AppColors.success : AppColors.danger,
              ),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  source.isEmpty ? '书源试跑' : '书源试跑 · $source',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.ink,
                  ),
                ),
              ),
              if (ok) _Tag('命中 $count 条', AppColors.success),
            ],
          ),
          if (keyword.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              '关键词「$keyword」${ok ? '' : ' · 0 条命中，多半是搜索地址或选择器写错了'}',
              style: TextStyle(fontSize: 10.5, color: AppColors.inkFaint),
            ),
          ],
          if (books.isNotEmpty) ...[
            const SizedBox(height: 8),
            _FoldList(
              dividers: true,
              items: [
                for (final b in books)
                  _SourceTestRow(
                    book: b,
                    onAdd: onAdd == null ? null : () => onAdd!(b),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _SourceTestRow extends StatelessWidget {
  final Map<String, dynamic> book;
  final VoidCallback? onAdd;
  const _SourceTestRow({required this.book, this.onAdd});

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final name = book['name']?.toString() ?? '';
    final author = book['author']?.toString() ?? '';
    final last = book['lastChapter']?.toString() ?? '';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name.isEmpty ? '（无书名）' : name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: AppColors.ink),
                ),
                if (author.isNotEmpty || last.isNotEmpty)
                  Text(
                    [
                      if (author.isNotEmpty) author,
                      if (last.isNotEmpty) last,
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 9.5, color: AppColors.inkFaint),
                  ),
              ],
            ),
          ),
          if (onAdd != null) ...[
            const SizedBox(width: 6),
            Text(
              '可加入书架',
              style: TextStyle(fontSize: 10, color: AppColors.accent),
            ),
          ],
        ],
      ),
    );
  }
}
