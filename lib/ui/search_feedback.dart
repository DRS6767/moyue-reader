import 'package:flutter/material.dart';

import '../core/ios27.dart';
import 'widgets.dart';

/// 结果为空或请求失败时使用相同的可滚动布局，避免横屏时操作被悬浮栏遮住。
class SearchFeedback extends StatelessWidget {
  const SearchFeedback({
    super.key,
    required this.top,
    required this.bottom,
    required this.icon,
    required this.title,
    this.hint,
    this.controller,
    this.retry,
    this.action,
  });

  final double top;
  final double bottom;
  final IconData icon;
  final String title;
  final String? hint;
  final ScrollController? controller;
  final VoidCallback? retry;
  final Widget? action;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    controller: controller,
    padding: EdgeInsets.only(top: top, bottom: bottom),
    child: EmptyHint(
      icon: icon,
      title: title,
      hint: hint,
      action: retry == null
          ? action
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                PrimaryButton(label: '重新搜索', onTap: retry),
                if (action != null) ...[
                  const SizedBox(height: Ios27Spacing.tight),
                  action!,
                ],
              ],
            ),
    ),
  );
}
