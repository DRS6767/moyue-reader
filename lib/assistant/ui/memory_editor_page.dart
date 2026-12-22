/// AI 记忆的编辑页：让用户**直接改那份 Markdown**。
///
/// 【用户口径】「整理成 md 文件放到 AI 产物里面，用户可点进去修改整理」。
/// 所以这不是只读预览，而是一个真正的文本框：进来的内容就是 AI 正在用的
/// 那份记忆，用户改完点保存，下一次对话 AI 读到的就是改过的版本。
///
/// 两个入口共用本页：
///   · 设置页「AI 记忆」卡片里的「打开 AI 记忆.md」；
///   · AI 产物列表里点「AI 记忆.md」那一行（见 artifacts_page）。
library;

import 'package:flutter/material.dart';

import '../../core/bus.dart' show toast;
import '../../core/ios27.dart';
import '../../core/layout.dart';
import '../../core/theme.dart';
import '../../ui/ios27/page_chrome.dart';
import '../../ui/ios27/tablet.dart';
import '../core/agent_memory.dart';
import '../core/memory_doc.dart';

/// 打开编辑页。返回 true 表示保存过。
Future<bool> showMemoryEditor(BuildContext context) async {
  final r = await Navigator.of(context)
      .push<bool>(MaterialPageRoute(builder: (_) => const MemoryEditorPage()));
  return r == true;
}

class MemoryEditorPage extends StatefulWidget {
  const MemoryEditorPage({super.key});

  @override
  State<MemoryEditorPage> createState() => _MemoryEditorPageState();
}

class _MemoryEditorPageState extends State<MemoryEditorPage> {
  final _ctl = TextEditingController();
  bool _loading = true;
  bool _dirty = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final t = await AgentMemory.instance.read();
    if (!mounted) return;
    setState(() {
      _ctl.text = t.trim().isEmpty ? emptyMemoryDoc() : t;
      _loading = false;
    });
    _ctl.addListener(_onEdit);
  }

  void _onEdit() {
    if (!_dirty) setState(() => _dirty = true);
  }

  @override
  void dispose() {
    _ctl.removeListener(_onEdit);
    _ctl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await AgentMemory.instance.writeAll(_ctl.text);
      if (!mounted) return;
      setState(() => _dirty = false);
      toast('已保存，下次对话生效');
      Navigator.of(context).maybePop(true);
    } catch (e) {
      if (mounted) toast('保存失败：$e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    const headH = 56.0;
    final topInset = PageChrome.topInsetOf(context, headH);
    final bottomInset = PageChrome.bottomInsetOf(context);

    return PageChrome(
      headerHeight: headH,
      background: AppColors.bg,
      contentMaxWidth: 760,
      header: Padding(
        padding: const EdgeInsets.fromLTRB(6, 2, 12, 6),
        child: Row(
          children: [
            const NavBack(),
            Expanded(child: Text('AI 记忆', style: T.display)),
            if (_dirty)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: Text(
                  '未保存',
                  style: TextStyle(fontSize: 11.5, color: AppColors.danger),
                ),
              ),
            TextButton(
              onPressed: (_dirty && !_saving && !_loading) ? _save : null,
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 32),
                padding: const EdgeInsets.symmetric(horizontal: 10),
              ),
              child: _saving
                  ? SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.6,
                        valueColor: AlwaysStoppedAnimation(AppColors.accent),
                      ),
                    )
                  : const Text('保存', style: TextStyle(fontSize: 13)),
            ),
          ],
        ),
      ),
      content: _loading
          ? const Center(
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 1.8),
              ),
            )
          : Column(
              children: [
                SizedBox(height: topInset),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
                  child: Text(
                    '这就是 AI 正在用的记忆文件，随便改。用 `## 分区名` 分节，'
                    '每条一行；删掉的行 AI 下次就不记得了。',
                    style: TextStyle(
                      fontSize: 11.5,
                      height: 1.5,
                      color: AppColors.inkFaint,
                    ),
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      16,
                      0,
                      16,
                      MediaQuery.paddingOf(context).bottom +
                          (Layout.isTablet(context) ? 20 : 16),
                    ),
                    child: Container(
                      decoration: BoxDecoration(
                        color: AppColors.surface,
                        borderRadius: BorderRadius.circular(Ios27Radii.lg),
                        border: Border.all(color: AppColors.line, width: 0.5),
                      ),
                      padding: const EdgeInsets.all(14),
                      child: TextField(
                        controller: _ctl,
                        maxLines: null,
                        expands: true,
                        textAlignVertical: TextAlignVertical.top,
                        keyboardType: TextInputType.multiline,
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.65,
                          color: AppColors.ink,
                          fontFamily: 'monospace',
                          fontFamilyFallback: const ['Menlo', 'Consolas'],
                        ),
                        cursorColor: AppColors.accent,
                        decoration: const InputDecoration(
                          border: InputBorder.none,
                          isDense: true,
                          contentPadding: EdgeInsets.zero,
                          hintText: '# AI 记忆\n\n## 用户习惯\n\n## 资源站与入口\n',
                        ),
                      ),
                    ),
                  ),
                ),
                SizedBox(height: bottomInset > 0 ? 6 : 0),
              ],
            ),
    );
  }
}
