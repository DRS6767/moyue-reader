/// 正文清洗规则编辑器。
///
/// 【这个页面解决什么】书源正文里，内置规则（`ContentCleaner.isPromoLine`）
/// 只认「短行 + 站名」和裸网址，认不出每个站自己的花样：段落中间插域名、
/// 每段尾巴挂「（第N更）」、整段重复。这些花样换一个站就变一次，写死在内置
/// 规则里永远追不上，所以让用户自己补一条。
///
/// 【为什么规则就是「一行原文」】用户从别的阅读器（Legado 之类）抄规则过来，
/// 抄到的就是 `##xxx`、`/re/` 这种字符串。存成结构化的对象，保存时还得
/// 反解回字符串、显示时再拼一遍，来回两次就会丢格式；不如原样存、原样显示、
/// 编译时交给 [ContentCleaner.compile] 认这三种写法。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../core/ios27.dart';
import '../core/layout.dart';
import '../core/theme.dart';
import '../data/content_cleaner.dart';
import '../main.dart';
import 'ios27/icons.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'glass/glass_kit.dart';
import 'motion/stagger.dart';
import 'widgets.dart';

class CleanRulesPage extends StatefulWidget {
  const CleanRulesPage({super.key});

  @override
  State<CleanRulesPage> createState() => _CleanRulesPageState();
}

class _CleanRulesPageState extends State<CleanRulesPage> {
  late List<String> _rules;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _rules = List<String>.from(ContentCleaner.userRules);
    // 旧版把规则存在 `AppSettings.cleanRules`（正则 → 替换）里，喂的是另一条
    // 抽取链（AI 抓书）。第一次打开这里时把它们搬过来 —— 否则用户「明明配过
    // 三条，页面却是空的」，会当成规则丢了。搬完只写新的这一份，旧表不动：
    // 那边还有带「替换成」的规则，按行删除的语义装不下它，硬搬会把内容改坏。
    if (_rules.isEmpty) {
      final legacy = <String>[
        for (final r in app.settings.cleanRules)
          if (r.enabled && r.pattern.trim().isNotEmpty) r.pattern.trim(),
      ];
      if (legacy.isNotEmpty) {
        _rules = legacy;
        unawaited(ContentCleaner.savePersisted(List<String>.from(_rules)));
      }
    }
  }

  Future<bool> _persist() async {
    final ok = await ContentCleaner.savePersisted(List<String>.from(_rules));
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('保存规则失败，请稍后重试')),
      );
    }
    return ok;
  }

  Future<void> _add() async {
    if (_busy) return;
    final text = await showDialog<String>(
      context: context,
      builder: (_) => _AddRuleDialog(existing: List<String>.from(_rules)),
    );
    if (text == null || !mounted || _busy) return;
    _busy = true;
    try {
      if (_rules.contains(text)) return;
      setState(() => _rules.add(text));
      final ok = await _persist();
      if (!ok && mounted) {
        // 落盘失败要把列表和内存里的生效规则一起退回，
        // 否则界面显示已添加、磁盘上没有，重启后规则凭空消失。
        setState(() => _rules.remove(text));
        ContentCleaner.applyUserRules(List<String>.from(_rules));
      }
    } finally {
      _busy = false;
      // 原来只在 finally 里改字段不 setState：添加/删除一次后
      // 页面仍按 _busy=true 的旧构建把按钮全部禁用，直到别处触发重建。
      if (mounted) setState(() {});
    }
  }

  Future<void> _remove(int i) async {
    if (_busy || i < 0 || i >= _rules.length) return;
    _busy = true;
    try {
      final gone = _rules.removeAt(i);
      setState(() {});
      final ok = await _persist();
      if (!ok) {
        if (mounted) {
          setState(() => _rules.insert(i.clamp(0, _rules.length), gone));
          ContentCleaner.applyUserRules(List<String>.from(_rules));
        }
        return;
      }
      if (!mounted) return;
      // 删错了还能救回来：这是用户一条一条敲出来的东西。撤销时按原位置
      // 插回（期间新增/删除了别的规则就夹到合法范围），且不重复插入。
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 3),
          persist: false,
          content: Text('已删除「$gone」'),
          action: SnackBarAction(
            label: '撤销',
            onPressed: () {
              if (!mounted || _rules.contains(gone)) return;
              unawaited(() async {
                if (_busy) return;
                _busy = true;
                try {
                  final at = i.clamp(0, _rules.length);
                  setState(() => _rules.insert(at, gone));
                  final restored = await _persist();
                  if (!restored && mounted) {
                    setState(() => _rules.remove(gone));
                    ContentCleaner.applyUserRules(List<String>.from(_rules));
                  }
                } finally {
                  _busy = false;
                  if (mounted) setState(() {});
                }
              }());
            },
          ),
        ),
      );
    } finally {
      _busy = false;
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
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
            Expanded(child: Text('正文清洗规则', style: T.title)),
          ],
        ),
      ),
      content: TabletFrame(
        maxWidth: Layout.listMaxWidth,
        child: ListView(
          padding: EdgeInsets.fromLTRB(16, topInset + 8, 16, 32),
          children: [
            _intro(),
            if (_rules.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: EmptyHint(
                  icon: IosIcons.cleaning_services_outlined,
                  title: '还没有规则',
                  hint: '内置规则认不出的广告，写一条把它删掉',
                ),
              )
            else
              // 【v1.32.0 错峰入场】规则一条一条落位（只给头两屏）。
              for (var i = 0; i < _rules.length; i++)
                StaggerItem.maybe(
                  index: i,
                  group: 'clean-rules',
                  track: false,
                  child: _ruleTile(i),
                ),
            const SizedBox(height: 8),
            PrimaryButton(
              label: '添加规则',
              icon: IosIcons.add_rounded,
              onTap: _busy ? null : _add,
            ),
          ],
        ),
      ),
    );
  }

  Widget _intro() {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: ShapeDecoration(
        color: AppColors.surfaceAlt,
        shape: Ios27Radii.shape(Ios27Radii.lg),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                IosIcons.info_outline_rounded,
                size: 18,
                color: AppColors.inkSoft,
              ),
              const SizedBox(width: 8),
              Text(
                '抓回来的正文会逐行跑一遍这些规则',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: AppColors.ink,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '`##某段文字` 这行出现它就整行删掉；`/正则/` 按正则删；'
            '`//正则/i` 末尾的 i 表示忽略大小写（m 多行默认已开）。',
            style: TextStyle(
              fontSize: 13,
              height: 1.5,
              color: AppColors.inkSoft,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '内置规则已覆盖常见推广行与裸网址，这里只加你自己遇到的。'
            '编译不过的规则会被跳过，不会弄坏整本书。',
            style: TextStyle(
              fontSize: 13,
              height: 1.5,
              color: AppColors.inkSoft,
            ),
          ),
        ],
      ),
    );
  }

  Widget _ruleTile(int i) {
    final raw = _rules[i];
    // 编译不过的规则运行时会静默跳过 —— 这里必须标出来，否则用户以为它在生效。
    final bad = ContentCleaner.compile(raw) == null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
        decoration: ShapeDecoration(
          color: AppColors.surface,
          shape: Ios27Radii.shape(Ios27Radii.lg),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    raw,
                    style: TextStyle(
                      fontSize: 13,
                      fontFamily: 'monospace',
                      height: 1.4,
                      color: bad ? AppColors.danger : AppColors.ink,
                    ),
                  ),
                  if (bad) ...[
                    const SizedBox(height: 4),
                    Text(
                      '这条编译不过，不会生效',
                      style: TextStyle(fontSize: 12, color: AppColors.danger),
                    ),
                  ],
                ],
              ),
            ),
            IconButton(
              onPressed: _busy ? null : () => _remove(i),
              icon: const Icon(IosIcons.delete_outline_rounded),
              color: AppColors.inkFaint,
              tooltip: '删除',
            ),
          ],
        ),
      ),
    );
  }
}

/// 添加一条规则的弹窗。
///
/// 用 [Dialog] 而不是整页表单：加一条规则只有一个输入框，跳页面再跳回来
/// 会打断「看到一句广告 → 顺手加一条」的节奏；[Dialog] 还会自己把
/// `viewInsets` 算进内边距，键盘弹起来不会压住输入框。
class _AddRuleDialog extends StatefulWidget {
  const _AddRuleDialog({required this.existing});

  /// 已有的规则：同一条写两遍只会多跑一次正则，直接拦掉。
  final List<String> existing;

  @override
  State<_AddRuleDialog> createState() => _AddRuleDialogState();
}

class _AddRuleDialogState extends State<_AddRuleDialog> {
  final TextEditingController _c = TextEditingController();

  /// 点过「添加」之后才显示的错误（用户还在打字时别急着骂人）。
  String? _error;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  /// 校验一条规则。返回 null 表示可以保存。
  String? _validate(String t) {
    if (widget.existing.contains(t)) return '这条已经有了';
    if (ContentCleaner.compile(t) == null) {
      return '正则写错了：检查括号是否闭合、反斜杠是否转义';
    }
    return null;
  }

  bool get _canSave {
    final t = _c.text.trim();
    return t.isNotEmpty && _validate(t) == null;
  }

  void _submit() {
    final t = _c.text.trim();
    if (t.isEmpty) {
      setState(() => _error = '写点东西再保存');
      return;
    }
    final err = _validate(t);
    if (err != null) {
      setState(() => _error = err);
      return;
    }
    Navigator.of(context).pop(t);
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final err = _error;
    return GlassAlertDialog(
      title: const Text('添加规则'),
      contentPadding: const EdgeInsetsDirectional.fromSTEB(4, 2, 4, 8),
      titlePadding: const EdgeInsetsDirectional.fromSTEB(8, 4, 8, 4),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            r'例：##请记住本站　/第\d+更/　//广告/i',
            style: TextStyle(fontSize: 12, color: AppColors.inkFaint),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _c,
            autofocus: true,
            style: TextStyle(
              fontSize: 14,
              fontFamily: 'monospace',
              color: AppColors.ink,
            ),
            textInputAction: TextInputAction.done,
            onChanged: (_) => setState(() => _error = null),
            onSubmitted: (_) => _submit(),
            decoration: InputDecoration(
              hintText: r'##广告文字 或 /正则/ 或 //正则/i',
              hintStyle: TextStyle(fontSize: 13, color: AppColors.inkFaint),
              filled: true,
              fillColor: AppColors.surfaceAlt,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 10,
              ),
              border: OutlineInputBorder(
                borderRadius: Ios27Radii.radius(Ios27Radii.sm),
                borderSide: BorderSide.none,
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: Ios27Radii.radius(Ios27Radii.sm),
                borderSide: err == null
                    ? BorderSide.none
                    : BorderSide(color: AppColors.danger, width: 1),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: Ios27Radii.radius(Ios27Radii.sm),
                borderSide: BorderSide(
                  color: err == null ? AppColors.accent : AppColors.danger,
                  width: 1.2,
                ),
              ),
            ),
          ),
          if (err != null) ...[
            const SizedBox(height: 8),
            Text(
              err,
              style: TextStyle(fontSize: 12, color: AppColors.danger),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: _canSave ? _submit : null,
          child: const Text('添加'),
        ),
      ],
    );
  }
}
