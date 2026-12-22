/// TXT 目录规则设置页。
///
/// 规则体系移植自 Lumi_Books（Apache-2.0）的 `TxtTocRules.kt`：导入 TXT 时
/// 靠一组正则认章节，而不是代码里写死一条。这里把那张表暴露给用户 ——
/// 能看见每条规则管什么格式、能单独关掉、还能拿一段真实文本当场试。
///
/// 为什么值得做成可见的页面：以前目录认错，用户唯一的反馈渠道是「这本书
/// 目录不对」，我们只能猜是哪条规则误判。现在每条规则有名字、示例、正则，
/// 用户能自己指出「是这条把正文吃了」。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:moyue_reader/core/ios27.dart';
import 'package:moyue_reader/ui/ios27/icons.dart';

import '../core/layout.dart';
import '../core/theme.dart';
import '../data/app_state.dart';
import '../data/txt_toc.dart';
import '../main.dart';
import 'glass/glass_components.dart';
import 'ios27/components.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'motion/rolling_number.dart';
import 'package:moyue_reader/ui/glass/glass_kit.dart';

class TxtTocPage extends StatefulWidget {
  const TxtTocPage({super.key});

  @override
  State<TxtTocPage> createState() => _TxtTocPageState();
}

class _TxtTocPageState extends State<TxtTocPage> {
  ReaderSettings get _s => app.settings;

  bool _on(String id) => !_s.txtTocDisabled.contains(id);

  Future<void> _setEnabled(String id, bool on) async {
    final next = [..._s.txtTocDisabled];
    if (on) {
      next.remove(id);
    } else if (!next.contains(id)) {
      next.add(id);
    }
    _s.txtTocDisabled = next;
    await app.save();
    if (mounted) setState(() {});
  }

  Future<void> _reset() async {
    _s.txtTocDisabled = [...TxtTocRules.defaultDisabled];
    await app.save();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final strong = TxtTocRules.builtin.where((r) => r.strong).toList();
    final weak = TxtTocRules.builtin.where((r) => !r.strong).toList();
    final enabled = TxtTocRules.builtin.where((r) => _on(r.id)).length;

    const headH = 52.0;
    final topInset = PageChrome.topInsetOf(context, headH);
    return PageChrome(
      headerHeight: headH,
      background: AppColors.bg,
      header: Padding(
        padding: const EdgeInsets.fromLTRB(6, 4, 12, 4),
        child: Row(
          children: [
            const NavBack(),
            const SizedBox(width: 4),
            Expanded(child: Text('TXT 目录规则', style: T.title)),
            IconButton(
              tooltip: '试识别一段文本',
              icon: const Icon(IosIcons.search_rounded),
              onPressed: _probe,
            ),
          ],
        ),
      ),
      content: TabletFrame(
        maxWidth: Layout.listMaxWidth,
        child: ListView(
          padding: EdgeInsets.only(top: topInset + 8, bottom: 40),
          children: [
            _note(enabled),
            _groupTitle('强规则', '误判率极低，单独一轮就能定案'),
            _card([for (final r in strong) _ruleRow(r)]),
            _groupTitle('弱规则', '只在强规则一个都没认出时才参与'),
            _card([for (final r in weak) _ruleRow(r)]),
            _groupTitle('操作', null),
            _card([
              IosCell(
                icon: IosIcons.refresh_rounded,
                title: '恢复默认',
                subtitle: '只关掉「独立数字章节」一条，其余全开',
                onTap: _reset,
                showChevron: true,
              ),
            ]),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
              child: Text(
                '规则只影响「之后导入」的 TXT。已经进书架的书不会重切 —— '
                '要换规则重来，把书删掉再导入一次。',
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.5,
                  color: AppColors.inkFaint,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _note(int enabled) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: ShapeDecoration(
        color: AppColors.accentSoft,
        shape: Ios27Radii.shape(Ios27Radii.lg),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            IosIcons.info_outline_rounded,
            size: 18,
            color: AppColors.accent,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '导入 TXT 时按这 ${TxtTocRules.builtin.length} 条规则认章节，'
              '现在启用 $enabled 条。都认不出时整本按 6000 字切块，'
              '目录会变成「第 1 部分 / 第 2 部分」。点右上角可以拿一段'
              '真实文本先试一遍。',
              style: TextStyle(
                fontSize: 13,
                height: 1.55,
                color: AppColors.ink,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _groupTitle(String title, String? hint) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 18, 24, 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: AppColors.inkSoft,
              letterSpacing: 0.3,
            ),
          ),
          if (hint != null) ...[
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                hint,
                style: TextStyle(fontSize: 11.5, color: AppColors.inkFaint),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _card(List<Widget> children) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16),
      clipBehavior: Clip.antiAlias,
      decoration: ShapeDecoration(
        color: AppColors.surface,
        shape: Ios27Radii.shape(Ios27Radii.xl),
      ),
      child: Column(
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0)
              Divider(height: 1, thickness: 0.5, color: AppColors.line),
            children[i],
          ],
        ],
      ),
    );
  }

  Widget _ruleRow(TxtTocRule r) {
    final on = _on(r.id);
    return IosCell(
      icon: r.role == TocRole.volume
          ? IosIcons.collections_bookmark_rounded
          : IosIcons.format_list_bulleted_rounded,
      title: r.name,
      subtitle: r.example,
      onTap: () => _showPattern(r),
      showChevron: false,
      trailing: GlassToggle(value: on, onChanged: (v) => _setEnabled(r.id, v)),
    );
  }

  /// 点一行看正则：用户可以自己判断「这条会不会把我这本书的正文吃掉」。
  void _showPattern(TxtTocRule r) {
    showDialog<void>(
      context: context,
      builder: (ctx) => GlassAlertDialog(
        title: Text(r.name),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectableText(
              r.pattern,
              style: const TextStyle(
                fontFamily: 'monospace',
                fontSize: 12,
                height: 1.6,
              ),
            ),
            const SizedBox(height: 14),
            Text(
              '示例：${r.example}\n'
              '角色：${r.role == TocRole.volume ? '卷（有 ≥2 个章时剥掉这一行）' : '章'}'
              '\n类型：${r.strong ? '强规则（先跑）' : '弱规则（强规则没认出才跑）'}',
              style: TextStyle(
                fontSize: 12.5,
                height: 1.6,
                color: AppColors.inkSoft,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  /// 试识别：粘一段真实文本，当场看认出哪些标题。
  ///
  /// 这是唯一能自证的诊断口 —— 不用真去导入一本书再翻目录看对错。
  Future<void> _probe() async {
    final ctrl = TextEditingController();
    final result = await showDialog<TocScan>(
      context: context,
      builder: (ctx) => GlassAlertDialog(
        title: const Text('试识别'),
        content: SizedBox(
          width: 420,
          child: TextField(
            controller: ctrl,
            minLines: 8,
            maxLines: 12,
            autofocus: true,
            style: const TextStyle(fontSize: 13, height: 1.5),
            decoration: const InputDecoration(
              hintText: '把一本书的开头几百行粘进来，\n每个标题各占一行。',
              border: OutlineInputBorder(),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              final lines = ctrl.text.split('\n');
              Navigator.pop(
                ctx,
                scanToc(lines, disabledIds: _s.txtTocDisabled.toSet()),
              );
            },
            child: const Text('识别'),
          ),
        ],
      ),
    );
    // 不论取消还是确认都释放输入控制器；延迟到弹窗退场动画结束后，
    // 避免退场帧里 TextField 仍在引用已销毁的 controller。
    unawaited(
      Future<void>.delayed(
        const Duration(milliseconds: 500),
        ctrl.dispose,
      ),
    );
    if (result == null || !mounted) return;

    await showDialog<void>(
      context: context,
      builder: (ctx) => GlassAlertDialog(
        // 【v1.32.0 数字滚动】认出的标题数逐位滚。
        title: RollingText(
          result.ok ? '认出 ${result.headings.length} 个标题' : '没认出标题',
        ),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '规则：${result.ruleIds.isEmpty ? '—' : result.ruleIds.join(', ')}'
                '\n独立命中 ${result.hits} · 近距（正文里的章节号）${result.closeHits}'
                '${result.weakUsed ? '\n用了弱规则，结果置信度较低' : ''}',
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.6,
                  color: AppColors.inkSoft,
                ),
              ),
              const SizedBox(height: 12),
              if (result.headings.isEmpty)
                Text(
                  result.note ?? '整本会按 6000 字切块。',
                  style: TextStyle(fontSize: 13, color: AppColors.ink),
                )
              else
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 320),
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final h in result.headings.take(40))
                          Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: Text(
                              '${h.role == TocRole.volume ? '卷' : '章'} · '
                              '${h.title}',
                              style: TextStyle(
                                fontSize: 13,
                                color: AppColors.ink,
                              ),
                            ),
                          ),
                        if (result.headings.length > 40)
                          RollingText(
                            '…… 还有 ${result.headings.length - 40} 个',
                            style: TextStyle(
                              fontSize: 12,
                              color: AppColors.inkFaint,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }
}
