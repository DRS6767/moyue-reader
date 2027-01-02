/// 删除后的「撤销」提示条。
///
/// 挂在 [rootMessengerKey] 上而不是页面自己的 `ScaffoldMessenger`：用户删完
/// 立刻返回 / 换页，这条「撤销」仍然留在屏幕上（页面一 pop 就跟着消失的
/// SnackBar 等于没给撤销）。真正的恢复逻辑在 `AppState.undoDelete` /
/// `AppHistory.restoreAll`，这里只负责把入口递到用户手边。
library;

import 'package:flutter/material.dart';

import '../data/undo_records.dart';
import 'bus.dart';

/// 弹出一条带「撤销」的 SnackBar。
///
/// [onUndo] 返回真正恢复的那条记录（没恢复成 / 已失效时返回 null）；
/// 按完后用一句 toast 告诉用户结果。
void showUndoSnack({
  required UndoRecord rec,
  required String message,
  required Future<UndoRecord?> Function(UndoRecord rec) onUndo,
  Duration duration = const Duration(seconds: 6),
}) {
  final m = rootMessengerKey.currentState;
  if (m == null) return;
  m
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        duration: duration,
        content: Text(message),
        action: SnackBarAction(
          label: '撤销',
          onPressed: () async {
            final done = await onUndo(rec);
            toast(done != null ? '已恢复：${done.label}' : '这条已无法恢复');
          },
        ),
      ),
    );
}
