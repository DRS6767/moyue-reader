/// 「手动下载」清单的编解码（v1.26.49）。
///
/// 【为什么需要这份清单】章节正文只有一套文件：用户在目录里点下载、读到哪
/// 一章顺手缓存，写出来的都是 `chapters/<书键>_<章号>.txt`。下载管理页看到
/// 的「已下载 120 章」里，可能 12 章是刻意下的、108 章只是翻过的。用户想
/// 腾空间时没法只清「翻过的」，一键删光又把刻意下的也删了 —— 这版给刻意
/// 下的打上记号，两个数分开显示，清理也分开做。
///
/// 清单存在 `chapters/dl_<书键>.json`，结构 `{"v":1,"i":[1,2,9]}`。
/// 只信「文件确实在」的那部分：清单漏了顶多算成阅读缓存，多了也不会凭空
/// 变出正文。
library;

import 'dart:convert';

/// 解析清单。任何异常输入都返回空集合 —— 这是个附属记录，坏掉不能连累
/// 整张下载清单打不开。
Set<int> parseDownloadManifest(String? raw) {
  if (raw == null || raw.trim().isEmpty) return <int>{};
  try {
    final j = jsonDecode(raw);
    final list = switch (j) {
      final List l => l, // 早期写成裸数组也能读
      final Map m => (m['i'] as List?) ?? const [],
      _ => const <dynamic>[],
    };
    return {
      for (final e in list)
        if (e is num && e >= 0) e.toInt(),
    };
  } catch (_) {
    return <int>{};
  }
}

String encodeDownloadManifest(Set<int> indexes) {
  final sorted = indexes.where((i) => i >= 0).toList()..sort();
  return jsonEncode({'v': 1, 'i': sorted});
}
