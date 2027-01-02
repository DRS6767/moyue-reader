import 'dart:async';

import 'package:flutter/material.dart';

import '../core/bus.dart';
import '../core/ios27.dart';
import '../core/recent_deletes.dart';
import '../core/theme.dart';
import 'ios27/components.dart';
import 'ios27/icons.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'widgets.dart';

void showUndo(DeletedItem entry) {
  WidgetsBinding.instance.addPostFrameCallback((_) {
    final messenger = rootMessengerKey.currentState;
    if (messenger == null || !RecentDeletes.instance.items.contains(entry)) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text('已删除「${entry.label}」'),
        duration: const Duration(seconds: 5),
        persist: false,
        action: SnackBarAction(label: '撤销', onPressed: () => unawaited(_restore(entry))),
      ));
  });
  WidgetsBinding.instance.ensureVisualUpdate();
}

Future<void> _restore(DeletedItem item) async {
  final ok = await RecentDeletes.instance.restore(item);
  toast(ok ? '已恢复' : '暂时无法恢复，请在设置的「最近删除」中重试');
}

class RecentDeletesPage extends StatelessWidget {
  const RecentDeletesPage({super.key});

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final store = RecentDeletes.instance;
    const header = 52.0;
    return PageChrome(
      background: AppColors.bg,
      headerHeight: header,
      header: Padding(
        padding: const EdgeInsets.only(left: NavBack.leading),
        child: Row(children: [
          const NavBack(),
          Expanded(child: Text('最近删除', style: T.title)),
        ]),
      ),
      content: ListenableBuilder(listenable: store, builder: (context, _) {
        final entries = store.items;
        final busy = entries.any((e) => e.restoring);
        return ListView(
          padding: EdgeInsets.fromLTRB(Ios27Spacing.gutter,
              PageChrome.topInsetOf(context, header) + 8, Ios27Spacing.gutter, 48),
          children: [
            Text('本次运行内可恢复最近 30 次操作。应用进程结束后记录失效，暂存文件在下次启动时清理。',
                style: T.caption),
            const SizedBox(height: Ios27Spacing.cell),
            if (entries.isEmpty)
              const EmptyHint(icon: IosIcons.delete_outline_rounded, title: '没有可恢复的内容'),
            if (entries.isNotEmpty)
              IosSurface(child: Column(children: [
                for (final item in entries)
                  IosCell(
                    icon: IosIcons.history_rounded, title: item.label,
                    subtitle: item.failed ? '恢复失败，请检查原位置是否已有新内容' : null,
                    value: item.restoring ? '正在恢复…' : '恢复',
                    showChevron: false,
                    onTap: busy ? null : () => unawaited(_restore(item)),
                  ),
              ])),
          ],
        );
      }),
    );
  }
}
