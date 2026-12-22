/// 展开状态在「元素被销毁又重建」之间的存活（v1.26.83）。
///
/// 对话页是 `ListView(children: …)`：滑出缓存区（默认 250px）的子元素会被
/// **销毁**，滑回来时重新创建。而「这张卡我点开过」「这段思考我展开了」是
/// 各组件自己的 `bool _open` —— 元素一销毁就没了。
///
/// 用户看到的现象：点开一张搜索卡看命中了什么，往下翻两屏再往回翻，卡自己
/// 收起来了。规范要求的「结束后可以上下翻看每一步和每张搜索卡片」在这种
/// 行为下是做不到的。
///
/// 这里用 `PageStorage`（`Navigator` 每条路由自带一个 bucket）：它是 Flutter
/// 专门给「跨销毁保存轻量界面状态」用的，不需要把状态往上提到页面、也不用
/// 改任何父组件的构造参数。只存一个 bool，不操心内存 —— 一条会话里展开过
/// 的卡片数量级是几十，远小于滚动位置那类状态的开销。
///
/// 为什么不存进会话数据：展开/收起是**读的时候的临时意愿**，不是对话内容的
/// 一部分。存进会话会污染导出、也会让「同一段历史」在不同设备上长得不一样。
library;

import 'package:flutter/widgets.dart';

/// 读一次展开状态。没有记录过返回 null（调用方用自己的默认值）。
///
/// [id] 必须**全局稳定且唯一**：同一条会话里同一张卡换一次 id，记录就断了。
/// 约定用 `类型:会话id:轮次:消息下标` 这种形式。
bool? readExpandState(BuildContext context, String id) {
  final bucket = PageStorage.maybeOf(context);
  if (bucket == null) return null;
  final v = bucket.readState(context, identifier: id);
  return v is bool ? v : null;
}

/// 记一次展开状态。没有 `PageStorage` 祖先时是空操作（单测里独立挂组件就是
/// 这种情况），不会抛。
void writeExpandState(BuildContext context, String id, bool open) {
  PageStorage.maybeOf(context)?.writeState(context, open, identifier: id);
}
