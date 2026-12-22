/// 给一张结果卡提供「它在会话里的身份」。
///
/// 【v1.26.83】卡片内部有折叠列表（「展开全部 N 条」）、诊断行（展开看堆栈）
/// 这些**局部展开态**。对话页是 `ListView(children:)`，卡片滑出缓存区就被
/// 销毁，这些状态跟着没了 —— 用户往回翻时，刚才展开的那条清单自己合上了。
///
/// 要在这些组件里做持久化就需要一个稳定的键。逐个给八张卡加构造参数太啰嗦，
/// 而且卡片内部往往隔了好几层才用到键（卡 → 折叠列表 → 行）。这里用一个
/// 短小的 `InheritedWidget`：对话页在渲染卡片时包一层，卡片内部随用随取，
/// 中间层完全不用知道这件事。
///
/// 只放一个 [id]，不放任何可变状态：它不参与重建判定之外的事，也不需要
/// `updateShouldNotify` 为真（身份在一个位置上是固定的；真变了说明卡片被
/// 换成了另一条消息，本来就该重来）。
library;

import 'package:flutter/widgets.dart';

class PersistScope extends InheritedWidget {
  /// 这张卡在当前会话里的稳定身份（`会话id:轮次:消息下标:类型`）。
  final String id;

  const PersistScope({super.key, required this.id, required super.child});

  static String? idOf(BuildContext context) {
    final s = context.dependOnInheritedWidgetOfExactType<PersistScope>();
    return s?.id;
  }

  @override
  bool updateShouldNotify(PersistScope old) => old.id != id;
}
