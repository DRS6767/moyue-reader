/// 缓存「内容」的版本号（性能卡 A3 第二次交付）。
///
/// 以前设置页的「下载」占用统计监听的是全局 [AppState]：阅读进度、搜索历史、
/// 书签……任何一次 [ChangeNotifier.notifyListeners] 都会让设置页以为缓存变了。
/// 现在把触发条件收窄成「真的写了或删了缓存文件」：正文写入 / 清理、图片章、
/// 漫画章节、文献文件、批量删除等落盘成功后调用 [markCacheContentChanged]。
///
/// 只有真正改变「下载」口径内容的地方才该调用它；普通 [AppState.save] /
/// `touch` / 书籍元数据刷新不能调用。
library;

import 'package:flutter/foundation.dart';

/// 缓存内容版本。每次真正写入 / 删除缓存文件后自增。
final ValueNotifier<int> cacheContentRevision = ValueNotifier<int>(0);

/// 记一次缓存内容变化：版本自增，通知所有监听者（设置页统计控制器）。
void markCacheContentChanged() {
  cacheContentRevision.value = cacheContentRevision.value + 1;
}

/// 仅供测试把全局版本归零，避免用例之间互相影响。
@visibleForTesting
void resetCacheContentRevisionForTest() {
  cacheContentRevision.value = 0;
}