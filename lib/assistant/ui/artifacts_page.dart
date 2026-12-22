/// AI 产物页：模型生成的文件（Markdown / TXT / CSV）集中在这里。
///
/// 【用户口径 · v1.26.18】「加一个 AI 产物的选项，点进去可以看到 AI 生成的文件；
/// 和小说写作点进去可以看到 AI 生成的章节等」。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/bus.dart' show toast;
import '../../core/ios27.dart';
import '../../core/native.dart';
import '../../core/theme.dart';
import '../../ui/ios27/components.dart';
import '../../ui/ios27/icons.dart';
import '../../ui/ios27/page_chrome.dart';
import '../../ui/ios27/tablet.dart';
import '../../ui/motion/stagger.dart';
import '../../ui/widgets.dart' show showSheet;
import '../core/agent_memory.dart' show AgentMemory;
import '../core/artifact_store.dart';
import 'memory_editor_page.dart' show showMemoryEditor;
import 'render/markdown_view.dart';

class ArtifactsPage extends StatefulWidget {
  const ArtifactsPage({super.key});

  @override
  State<ArtifactsPage> createState() => _ArtifactsPageState();
}

class _ArtifactsPageState extends State<ArtifactsPage> {
  /// '' = 全部；'writing' = 写作章节；'chat' = 问答产物。
  String _filter = '';

  /// 文件名过滤词。产物超过一屏后光靠翻是找不着的。
  String _query = '';
  final _searchCtl = TextEditingController();

  @override
  void initState() {
    super.initState();
    ArtifactStore.instance.addListener(_onStore);
    ArtifactStore.instance.load();
  }

  void _onStore() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    ArtifactStore.instance.removeListener(_onStore);
    _searchCtl.dispose();
    super.dispose();
  }

  bool get _showSearch =>
      ArtifactStore.instance.items.length > 8 || _query.isNotEmpty;

  List<Artifact> get _items {
    var all = ArtifactStore.instance.items;
    if (_filter == 'writing') {
      all = all.where((a) => a.kind == 'writing').toList(growable: false);
    } else if (_filter == 'chat') {
      all = all.where((a) => a.kind != 'writing').toList(growable: false);
    }
    final q = ArtifactStore.normalizeName(_query);
    final list = q.isEmpty
        ? all.toList()
        : all
              .where((a) => ArtifactStore.normalizeName(a.name).contains(q))
              .toList();
    // 「AI 记忆.md」永远置顶：它是 AI 每一轮都在读写的那份文件，
    // 不是普通生成物，混在一堆里面用户根本找不着。
    return _pinMemory(list);
  }

  static bool _isMemory(Artifact a) =>
      a.name == AgentMemory.memName ||
      ArtifactStore.normalizeName(a.name) == 'ai记忆';

  static List<Artifact> _pinMemory(List<Artifact> list) {
    final i = list.indexWhere(_isMemory);
    if (i <= 0) return list;
    final m = list.removeAt(i);
    list.insert(0, m);
    return list;
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    const headH = 56.0;
    final topInset = PageChrome.topInsetOf(context, headH);
    final items = _items;

    return PageChrome(
      headerHeight: headH,
      background: AppColors.bg,
      contentMaxWidth: 760,
      header: Padding(
        padding: const EdgeInsets.fromLTRB(6, 2, 12, 6),
        child: Row(
          children: [
            const NavBack(),
            Expanded(child: Text('AI 产物', style: T.display)),
            Text(
              items.length == ArtifactStore.instance.items.length
                  ? '${items.length} 个'
                  : '${items.length} / ${ArtifactStore.instance.items.length}',
              style: TextStyle(fontSize: 12, color: AppColors.inkFaint),
            ),
          ],
        ),
      ),
      content: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Column(
              children: [
                SizedBox(height: topInset + 4),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Row(
                    children: [
                      _chip('全部', ''),
                      const SizedBox(width: 8),
                      _chip('文件', 'chat'),
                      const SizedBox(width: 8),
                      _chip('写作章节', 'writing'),
                    ],
                  ),
                ),
                if (_showSearch)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: _searchBox(),
                  ),
              ],
            ),
          ),
          if (items.isEmpty)
            SliverFillRemaining(hasScrollBody: false, child: _empty())
          else
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
              sliver: SliverList.builder(
                itemCount: items.length,
                itemBuilder: (_, i) => Padding(
                  padding: EdgeInsets.only(
                    bottom: i == items.length - 1 ? 0 : 8,
                  ),
                  // 【v1.32.0 错峰入场】产物一条一条落位。
                  child: StaggerItem.maybe(
                    index: i,
                    group: 'artifacts',
                    track: false,
                    child: _row(items[i]),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _searchBox() {
    return Container(
      height: 34,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: AppColors.surfaceAlt,
        borderRadius: BorderRadius.circular(Ios27Radii.pill),
        border: Border.all(color: AppColors.line, width: 0.5),
      ),
      child: Row(
        children: [
          Icon(IosIcons.search_rounded, size: 14, color: AppColors.inkFaint),
          const SizedBox(width: 6),
          Expanded(
            child: TextField(
              controller: _searchCtl,
              style: TextStyle(fontSize: 12.5, color: AppColors.ink),
              cursorColor: AppColors.accent,
              cursorHeight: 14,
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                contentPadding: EdgeInsets.zero,
                hintText: '搜文件名',
                hintStyle: TextStyle(fontSize: 12.5, color: AppColors.inkFaint),
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
          ),
          if (_query.isNotEmpty)
            GestureDetector(
              onTap: () {
                _searchCtl.clear();
                setState(() => _query = '');
              },
              behavior: HitTestBehavior.opaque,
              child: Padding(
                padding: const EdgeInsets.only(left: 6),
                child: Icon(
                  IosIcons.close_rounded,
                  size: 13,
                  color: AppColors.inkFaint,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _chip(String label, String value) {
    final on = _filter == value;
    return GestureDetector(
      onTap: () => setState(() => _filter = value),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: on
              ? AppColors.accent.withValues(alpha: 0.12)
              : AppColors.surfaceAlt,
          borderRadius: BorderRadius.circular(Ios27Radii.pill),
          border: Border.all(
            color: on
                ? AppColors.accent.withValues(alpha: 0.45)
                : AppColors.line,
            width: 0.5,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            color: on ? AppColors.accent : AppColors.inkSoft,
          ),
        ),
      ),
    );
  }

  Widget _empty() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            IosIcons.folder_open_rounded,
            size: 30,
            color: AppColors.inkFaint,
          ),
          const SizedBox(height: 10),
          Text(
            _query.isNotEmpty
                ? '没有文件名包含「$_query」的产物。'
                : _filter == 'writing'
                ? '还没有写作章节。让 AI 写一章，它会存成 .md 出现在这里。'
                : '还没有 AI 生成的文件。让它把结果存成文件就会出现在这里。',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12,
              height: 1.6,
              color: AppColors.inkFaint,
            ),
          ),
        ],
      ),
    );
  }

  Widget _row(Artifact a) {
    final isMem = _isMemory(a);
    return GestureDetector(
      onTap: () => isMem ? _openMemory() : _preview(a),
      onLongPress: () => _confirmDelete(a),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(Ios27Radii.lg),
          border: Border.all(
            color: isMem
                ? AppColors.accent.withValues(alpha: 0.35)
                : AppColors.line,
            width: 0.5,
          ),
        ),
        child: Row(
          children: [
            Icon(
              isMem
                  ? IosIcons.hub_outlined
                  : a.ext == 'md'
                  ? IosIcons.article_outlined
                  : IosIcons.description_outlined,
              size: 18,
              color: AppColors.accent,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          a.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            color: AppColors.ink,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      if (isMem) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.accent.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            '可编辑记忆',
                            style: TextStyle(
                              fontSize: 9.5,
                              color: AppColors.accent,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    isMem
                        ? 'AI 每轮读写 · 点开可编辑'
                        : '${_timeText(a.at)} · ${a.sizeText}'
                              '${a.kind == 'writing' ? ' · 写作' : ''}',
                    style: TextStyle(fontSize: 10.5, color: AppColors.inkFaint),
                  ),
                ],
              ),
            ),
            Icon(
              isMem
                  ? IosIcons.edit_note_rounded
                  : IosIcons.chevron_right_rounded,
              size: isMem ? 15 : 16,
              color: AppColors.inkFaint,
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openMemory() async {
    final saved = await showMemoryEditor(context);
    if (saved && mounted) setState(() {});
  }

  static String _timeText(int ms) {
    if (ms <= 0) return '';
    final t = DateTime.fromMillisecondsSinceEpoch(ms);
    final now = DateTime.now();
    final sameDay =
        t.year == now.year && t.month == now.month && t.day == now.day;
    final hm =
        '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    return sameDay ? hm : '${t.month}月${t.day}日 $hm';
  }

  Future<void> _preview(Artifact a) async {
    final text = await ArtifactStore.instance.read(a);
    if (!mounted) return;
    await showSheet<void>(
      context,
      _ArtifactPreview(artifact: a, text: text),
      tint: AppColors.surface.withValues(alpha: 0.985),
    );
  }

  Future<void> _confirmDelete(Artifact a) async {
    final ok = await showIosDialog<bool>(
      context: context,
      title: '删除产物',
      message: '「${a.name}」会被删掉，聊天记录不受影响。',
      actionsBuilder: (dctx) => [
        TextButton(
          onPressed: () => Navigator.of(dctx).pop(false),
          child: Text('取消', style: TextStyle(color: AppColors.inkSoft)),
        ),
        TextButton(
          onPressed: () => Navigator.of(dctx).pop(true),
          child: Text('删除', style: TextStyle(color: AppColors.danger)),
        ),
      ],
    );
    if (ok == true) await ArtifactStore.instance.remove(a);
  }
}

/// 预览面板：正文用可选中文本，长文件自己滚；底部给「复制」「分享」。
///
/// 产物是**真的文件**（不是塞在 json 里的一段字符串），所以能直接走系统
/// 分享面板发给别的应用——这是用户把 AI 写的东西带走的唯一出口，不放这里
/// 就只剩截屏一条路。
class _ArtifactPreview extends StatelessWidget {
  final Artifact artifact;
  final String text;
  const _ArtifactPreview({required this.artifact, required this.text});

  String get name => artifact.name;

  static const _mimes = {
    'md': 'text/markdown',
    'txt': 'text/plain',
    'csv': 'text/csv',
    'json': 'application/json',
    'html': 'text/html',
  };

  Future<void> _copy(BuildContext context) async {
    await Clipboard.setData(ClipboardData(text: text));
    toast('已复制全文');
  }

  Future<void> _share(BuildContext context) async {
    final ok = await Native.shareFile(
      artifact.path,
      mime: _mimes[artifact.ext] ?? 'text/plain',
      subject: name,
    );
    if (!ok) toast('没有可用的分享应用');
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final maxH = MediaQuery.sizeOf(context).height * 0.58;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        16,
        8,
        16,
        MediaQuery.paddingOf(context).bottom + 16,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: T.section,
                ),
              ),
              IconButton(
                onPressed: () => Navigator.of(context).maybePop(),
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.all(4),
                constraints: const BoxConstraints(),
                icon: Icon(
                  IosIcons.close_rounded,
                  size: 17,
                  color: AppColors.inkFaint,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxH),
            child: SingleChildScrollView(
              // 【v1.26.92】`.md` 走 Markdown 渲染：以前这里一律 SelectableText，
              // 于是模型写进文件的 `https://xxx.com` 和 `[站点](url)` 全是
              // 灰字，用户看到「资源站和入口」却点不进去。现在和对话里同一套
              // 渲染器 —— 链接是蓝色可点的，标题/列表/表格也有层级。
              //
              // 其它后缀（txt / csv / json / html 源码）保持纯文本：它们本来
              // 就不是 Markdown，套渲染器只会把 `#` `*` 变成标题和斜体。
              child: artifact.ext == 'md' && text.isNotEmpty
                  ? AssistantMarkdown(text: text)
                  : SelectableText(
                      text.isEmpty ? '（文件内容为空）' : text,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.7,
                        color: AppColors.inkSoft,
                      ),
                    ),
            ),
          ),
          const SizedBox(height: 10),
          Divider(height: 1, color: AppColors.line),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: TextButton.icon(
                  onPressed: text.isEmpty ? null : () => _copy(context),
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, 38),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  icon: Icon(
                    IosIcons.copy_rounded,
                    size: 16,
                    color: AppColors.inkSoft,
                  ),
                  label: Text(
                    '复制全文',
                    style: TextStyle(fontSize: 12.5, color: AppColors.inkSoft),
                  ),
                ),
              ),
              Container(width: 1, height: 18, color: AppColors.line),
              Expanded(
                child: TextButton.icon(
                  onPressed: () => _share(context),
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, 38),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  icon: Icon(
                    IosIcons.ios_share_rounded,
                    size: 16,
                    color: AppColors.accent,
                  ),
                  label: Text(
                    '分享文件',
                    style: TextStyle(
                      fontSize: 12.5,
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
  }
}
