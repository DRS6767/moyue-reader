/// AI 助手 · 模型选择面板（设置页与聊天页共用）
///
/// 【为什么是「拉」不是写死】内置四个渠道各挂几十到几百个模型（llm7 87 个、
/// Kilo 461 个，见 `docs/免费源.md`）；写死一份表隔天就会过期。面板自己发
/// `/models`、自己缓存，把选中的模型名交回去 —— 于是「每个模型都能被选择」
/// 不依赖我们预先知道有哪些模型。
///
/// 【两种用法】
///   · `multi: false`（换模型）：点一行立刻返回，交给调用方更新档案；
///   · `multi: true`（批量新增）：勾几个交出几个，调用方一份档案一个模型建出来。
///
/// 【为什么要搜索框】Kilo 461 个模型，不筛选就只能一路划。列表超过 8 条就
/// 出现筛选框，输入时按子串匹配（大小写不敏感）。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/bus.dart' show toast;
import '../../core/ios27.dart';
import '../../core/theme.dart';
import '../../ui/ios27/icons.dart';
import '../../ui/motion/stagger.dart';
import '../../ui/widgets.dart' show Pressable, showSheet;
import '../config/model_pick.dart';
import '../core/llm_fc.dart';

/// 弹出模型选择面板。返回选中的模型名（1 个或多个），取消返回 null。
Future<List<String>?> showModelPicker(
  BuildContext context, {
  required String baseUrl,
  String apiKey = '',
  String? current,
  bool multi = false,
}) {
  return showSheet<List<String>>(
    context,
    ModelPickSheet(
      baseUrl: baseUrl,
      apiKey: apiKey,
      current: current,
      multi: multi,
    ),
  );
}

class ModelPickSheet extends StatefulWidget {
  const ModelPickSheet({
    super.key,
    required this.baseUrl,
    required this.apiKey,
    this.current,
    this.multi = false,
  });

  final String baseUrl;
  final String apiKey;

  /// 当前在用的模型（列表里高亮，避免「我到底选的是哪个」）
  final String? current;

  final bool multi;

  @override
  State<ModelPickSheet> createState() => _ModelPickSheetState();
}

class _ModelPickSheetState extends State<ModelPickSheet> {
  /// 同「地址 + key」拉到的列表在本次运行内复用：Kilo 那 461 条要等好几秒，
  /// 来回点「换模型」不该每次都重拉。点右上角刷新可以强制重来。
  static final Map<String, List<String>> _cache = {};

  List<String>? _all;
  String _err = '';
  bool _loading = false;
  String _q = '';
  final Set<String> _picked = <String>{};
  final _search = TextEditingController();

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  String get _key => '${widget.baseUrl.trim()}|${widget.apiKey.trim()}';

  Future<void> _load({bool force = false}) async {
    if (!force) {
      final hit = _cache[_key];
      if (hit != null) {
        setState(() => _all = hit);
        return;
      }
    }
    setState(() {
      _loading = true;
      _err = '';
    });
    try {
      final list = await LlmFcClient.fetchModels(
        baseUrl: widget.baseUrl,
        apiKey: widget.apiKey,
      );
      if (!mounted) return;
      // `parseModels` 已经按字母排好；这里再把免费档提前、顺手去重。
      final sorted = orderModelsForPick(list);
      if (sorted.isNotEmpty) _cache[_key] = sorted;
      setState(() {
        _all = sorted;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _err = e is LlmFcException ? e.message : '$e';
      });
    }
  }

  List<String> get _shown {
    final all = _all ?? const <String>[];
    final q = _q.trim().toLowerCase();
    if (q.isEmpty) return all;
    return [
      for (final m in all)
        if (m.toLowerCase().contains(q)) m,
    ];
  }

  void _toggle(String m) {
    if (_picked.contains(m)) {
      setState(() => _picked.remove(m));
      return;
    }
    if (_picked.length >= kMaxModelBatch) {
      toast('一次最多加 $kMaxModelBatch 个，多了配置列表会很难找。');
      return;
    }
    setState(() => _picked.add(m));
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final maxH = MediaQuery.of(context).size.height * 0.72;
    final shown = _shown;
    final all = _all;
    return Container(
      constraints: BoxConstraints(maxHeight: maxH),
      // 键盘避让已由 showSheet（showIosSheet）统一处理；这里再乘一次会让
      // 内容被顶高两倍，留 8dp 自身呼吸位即可。
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 14, 10, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    widget.multi ? '选择模型（可多选）' : '选择模型',
                    style: T.section,
                  ),
                ),
                if (all != null)
                  Text(
                    '${all.length} 个',
                    style: TextStyle(fontSize: 11.5, color: AppColors.inkFaint),
                  ),
                IconButton(
                  onPressed: _loading ? null : () => _load(force: true),
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.all(6),
                  constraints: const BoxConstraints(),
                  tooltip: '重新拉取',
                  icon: Icon(
                    IosIcons.refresh_rounded,
                    size: 16,
                    color: _loading ? AppColors.inkFaint : AppColors.accent,
                  ),
                ),
              ],
            ),
          ),
          if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 34),
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          else if (_err.isNotEmpty)
            _hintBlock(
              '拉取失败',
              '$_err\n\n接口没实现 /models 也没关系：关掉这一页，'
                  '在「模型名」里手填一样能用。',
              action: '重试',
              onAction: () => _load(force: true),
            )
          else if (all == null || all.isEmpty)
            _hintBlock('这个接口没给模型列表', '可能没实现 /models。关掉这一页，在「模型名」里手填即可。')
          else ...[
            Flexible(
              child: Column(
                children: [
                  if (all.length > 8)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
                      child: _searchField(),
                    ),
                  Flexible(
                    child: shown.isEmpty
                        ? Padding(
                            padding: const EdgeInsets.fromLTRB(18, 18, 18, 26),
                            child: Text(
                              '没有包含「${_q.trim()}」的模型。',
                              style: TextStyle(
                                fontSize: 12.5,
                                color: AppColors.inkSoft,
                              ),
                            ),
                          )
                        : ListView.builder(
                            shrinkWrap: true,
                            padding: const EdgeInsets.only(bottom: 4),
                            itemCount: shown.length,
                            // 【v1.32.0 错峰入场】模型一行一行落位。
                            itemBuilder: (_, i) => StaggerItem.maybe(
                              index: i,
                              group: 'model-pick',
                              track: false,
                              child: _row(shown[i]),
                            ),
                          ),
                  ),
                ],
              ),
            ),
            if (widget.multi) _multiBar(),
          ],
        ],
      ),
    );
  }

  Widget _searchField() {
    return TextField(
      controller: _search,
      style: TextStyle(fontSize: 13, color: AppColors.ink),
      onChanged: (v) => setState(() => _q = v),
      decoration: InputDecoration(
        isDense: true,
        hintText: '筛选模型名',
        hintStyle: TextStyle(fontSize: 12.5, color: AppColors.inkFaint),
        prefixIcon: Icon(
          IosIcons.search_rounded,
          size: 15,
          color: AppColors.inkFaint,
        ),
        prefixIconConstraints: const BoxConstraints(
          minWidth: 34,
          minHeight: 20,
        ),
        contentPadding: const EdgeInsets.symmetric(vertical: 9),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: AppColors.line),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: AppColors.line),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: AppColors.accent),
        ),
      ),
      onTapOutside: (_) => FocusScope.of(context).unfocus(),
    );
  }

  Widget _row(String m) {
    final on = widget.multi ? _picked.contains(m) : m == (widget.current ?? '');
    return Pressable(
      onTap: () {
        if (widget.multi) {
          _toggle(m);
        } else {
          Navigator.of(context).pop([m]);
        }
      },
      scale: 0.995,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
        child: Row(
          children: [
            if (widget.multi) ...[
              Icon(
                on ? IosIcons.check_circle_rounded : IosIcons.circle_outlined,
                size: 17,
                color: on ? AppColors.accent : AppColors.inkFaint,
              ),
              const SizedBox(width: 10),
            ],
            Expanded(
              child: Text(
                m,
                style: TextStyle(
                  fontSize: 13,
                  fontFamily: 'monospace',
                  fontFamilyFallback: const ['Roboto Mono', 'Courier'],
                  color: on ? AppColors.accent : AppColors.ink,
                  fontWeight: on ? FontWeight.w600 : FontWeight.normal,
                ),
              ),
            ),
            if (!widget.multi && on)
              Icon(IosIcons.check_rounded, size: 15, color: AppColors.accent),
            if (isFreeTierModel(m))
              Padding(
                padding: const EdgeInsets.only(left: 8),
                child: Text(
                  '免费档',
                  style: TextStyle(fontSize: 10, color: AppColors.inkFaint),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _multiBar() {
    final n = _picked.length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              n == 0 ? '勾选想要的模型' : '已选 $n 个',
              style: TextStyle(fontSize: 12, color: AppColors.inkSoft),
            ),
          ),
          SizedBox(
            height: 38,
            child: FilledButton(
              onPressed: n == 0
                  ? null
                  : () => Navigator.of(context).pop(_picked.toList()),
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.accent,
                shape: Ios27Radii.shape(Ios27Radii.pill),
              ),
              child: Text(
                n <= 1 ? '使用这个' : '添加 $n 个模型',
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _hintBlock(
    String title,
    String detail, {
    String? action,
    VoidCallback? onAction,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 16, 22, 28),
      child: Column(
        children: [
          Text(
            title,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: AppColors.ink,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            detail,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12,
              height: 1.5,
              color: AppColors.inkSoft,
            ),
          ),
          if (action != null && onAction != null) ...[
            const SizedBox(height: 12),
            TextButton(onPressed: onAction, child: Text(action)),
          ],
        ],
      ),
    );
  }
}
