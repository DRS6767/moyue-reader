/// AI 助手 · 输入框上方的「引导条」。
///
/// 它只画 [SteerQueue] 里的东西，不决定什么时候发 —— 派发全在队列层
/// （`lib/assistant/core/steer_queue.dart`），且**只由用户按 ▶ 触发**。
///
/// 【v1.26.92】不再有倒计时。以前这里有「8s 后发出」，用户反馈「几秒后自己
/// 发出去」不可接受 —— 排队就只是排队，发不发由他决定。
///
/// 两种状态共用一条气泡，位置和尺寸都不变：
///  · 待发送：只剩「▶ 现在发 / 改 / 删」
///  · 已插入：已进当前这一轮，只剩一个回执，几秒后自己消失
///
/// 交互按用户口径：拖动排序（右侧手柄）、左滑删除、点字改词。不弹窗、不抢焦点、
/// 不停止当前输出 —— 当前那轮回答一直留在屏幕上继续往下写。
library;

import 'package:flutter/material.dart';

import '../../core/ios27.dart';
import '../../core/theme.dart';
import '../../ui/ios27/icons.dart';
import '../../ui/widgets.dart' show Pressable;
import '../core/steer_queue.dart';

/// 输入框上方那叠气泡。空队列时高度归零，不占对话区一寸地方。
class SteerQueueBar extends StatefulWidget {
  const SteerQueueBar({super.key});

  @override
  State<SteerQueueBar> createState() => _SteerQueueBarState();
}

class _SteerQueueBarState extends State<SteerQueueBar> {
  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: SteerQueue.instance,
      builder: (context, _) {
        final items = SteerQueue.instance.items;
        return AnimatedSwitcher(
          duration: Ios27Motion.fast,
          switchInCurve: Ios27Motion.easeOut,
          transitionBuilder: (child, anim) => SizeTransition(
            sizeFactor: anim,
            alignment: Alignment.bottomCenter,
            child: FadeTransition(opacity: anim, child: child),
          ),
          child: items.isEmpty
              ? const SizedBox.shrink(key: ValueKey<String>('steer-empty'))
              : _bar(items),
        );
      },
    );
  }

  Widget _bar(List<SteerItem> items) {
    return Container(
      key: const ValueKey<String>('steer-items'),
      // 最多露出两条半：再长就把对话区挤没了。里面可以继续滚。
      constraints: const BoxConstraints(maxHeight: 148),
      margin: const EdgeInsets.fromLTRB(10, 2, 10, 0),
      decoration: ShapeDecoration(
        color: AppColors.surfaceAlt,
        shape: Ios27Radii.shape(Ios27Radii.md)
            .copyWith(side: BorderSide(color: AppColors.line, width: 0.5)),
      ),
      child: ReorderableListView.builder(
        shrinkWrap: true,
        padding: const EdgeInsets.symmetric(vertical: 4),
        itemCount: items.length,
        buildDefaultDragHandles: false,
        // 只有右侧那颗手柄能拖：正文要能选中、按钮要能点，整行可拖会把它们
        // 的点击全吃掉。
        proxyDecorator: (child, _, _) =>
            Material(color: Colors.transparent, child: child),
        onReorderItem: (oldIndex, newIndex) =>
            SteerQueue.instance.reorder(oldIndex, newIndex),
        itemBuilder: (context, i) => _Bubble(
          key: ValueKey<String>(items[i].id),
          item: items[i],
          index: i,
        ),
      ),
    );
  }
}

class _Bubble extends StatefulWidget {
  const _Bubble({super.key, required this.item, required this.index});

  final SteerItem item;
  final int index;

  @override
  State<_Bubble> createState() => _BubbleState();
}

class _BubbleState extends State<_Bubble> {
  bool _editing = false;
  late final TextEditingController _edit = TextEditingController(
    text: widget.item.text,
  );

  @override
  void dispose() {
    _edit.dispose();
    super.dispose();
  }

  void _commitEdit() {
    if (_edit.text.trim().isEmpty) return;
    // 改词不影响任何计时 —— 排队中的条目没有计时。
    SteerQueue.instance.edit(widget.item.id, _edit.text);
    setState(() => _editing = false);
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final it = widget.item;
    return Dismissible(
      key: ValueKey<String>('dismiss-${it.id}'),
      // 只从右往左滑删除；从左滑回来的「撤销」没有对应的队列操作，
      // 双向开放会让用户以为能撤销。
      direction: DismissDirection.endToStart,
      confirmDismiss: (_) async => true,
      onDismissed: (_) => SteerQueue.instance.remove(it.id),
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 14),
        decoration: ShapeDecoration(
          color: AppColors.danger.withValues(alpha: 0.16),
          shape: Ios27Radii.shape(Ios27Radii.md),
        ),
        child: Icon(
          IosIcons.delete_outline_rounded,
          size: 17,
          color: AppColors.danger,
        ),
      ),
      child: Container(
        margin: const EdgeInsets.fromLTRB(6, 3, 6, 3),
        padding: const EdgeInsets.fromLTRB(8, 6, 4, 6),
        decoration: ShapeDecoration(
          color: AppColors.surface,
          shape: Ios27Radii.nested(Ios27Radii.md, const EdgeInsets.symmetric(horizontal: 6.5, vertical: 7.5))
              .copyWith(side: BorderSide(color: AppColors.line, width: 0.5)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            // 拖动手柄：只这一小块响应长按拖动。
            ReorderableDelayedDragStartListener(
              index: widget.index,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: Icon(
                  IosIcons.format_list_bulleted_rounded,
                  size: 15,
                  color: AppColors.inkFaint,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Expanded(child: _content(it)),
            const SizedBox(width: 4),
            _actions(it),
          ],
        ),
      ),
    );
  }

  Widget _content(SteerItem it) {
    if (_editing) {
      return Row(
        children: [
          Expanded(
            child: TextField(
              controller: _edit,
              autofocus: true,
              maxLines: 2,
              minLines: 1,
              style: TextStyle(fontSize: 12.5, color: AppColors.ink),
              decoration: InputDecoration(
                isDense: true,
                filled: false,
                border: InputBorder.none,
                contentPadding: EdgeInsets.zero,
              ),
              onSubmitted: (_) => _commitEdit(),
            ),
          ),
          Pressable(
            onTap: _commitEdit,
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Icon(
                IosIcons.check_rounded,
                size: 16,
                color: AppColors.accent,
              ),
            ),
          ),
          Pressable(
            onTap: () => setState(() => _editing = false),
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Icon(
                IosIcons.close_rounded,
                size: 16,
                color: AppColors.inkFaint,
              ),
            ),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            _stateChip(it),
            const SizedBox(width: 6),
            if (it.isPending)
              Text(
                // 没有倒计时：等的是用户的手指，不是时间。
                '等按 ▶',
                style: TextStyle(fontSize: 10.5, color: AppColors.inkFaint),
              ),
          ],
        ),
        const SizedBox(height: 2),
        Text(
          it.text,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 12.5, height: 1.4, color: AppColors.ink),
        ),
      ],
    );
  }

  Widget _stateChip(SteerItem it) {
    final pending = it.isPending;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: ShapeDecoration(
        color: pending
            ? AppColors.accentSoft
            : AppColors.inkFaint.withValues(alpha: 0.22),
        shape: const StadiumBorder(),
      ),
      child: Text(
        it.stateLabel,
        style: TextStyle(
          fontSize: 10,
          color: pending ? AppColors.accent : AppColors.inkSoft,
        ),
      ),
    );
  }

  Widget _actions(SteerItem it) {
    if (!it.isPending) {
      // 「引导中」是回执，没有可操作项：它已经进当前这一轮了，改/删都来不及。
      return const SizedBox(width: 26);
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Pressable(
          onTap: () => SteerQueue.instance.sendNow(it.id),
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: IosIcon(
              IosIcons.play_arrow_rounded,
              size: 16,
              color: AppColors.accent,
            ),
          ),
        ),
        Pressable(
          onTap: () => setState(() {
            _edit.text = it.text;
            _editing = true;
          }),
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: Icon(
              IosIcons.edit_note_rounded,
              size: 16,
              color: AppColors.inkSoft,
            ),
          ),
        ),
        Pressable(
          onTap: () => SteerQueue.instance.remove(it.id),
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: Icon(
              IosIcons.close_rounded,
              size: 16,
              color: AppColors.inkFaint,
            ),
          ),
        ),
      ],
    );
  }
}
