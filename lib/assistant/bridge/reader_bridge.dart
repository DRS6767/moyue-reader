/// AI 助手 · 阅读器桥（旧代码只碰这一个文件）
///
/// 阅读器是 `StatefulWidget` 的私有状态机（当前章、当前页、滚动偏移、分页结果
/// 全在 `_ReaderPageState` 私有字段里）。任何跨进程方案都拿不到这份实时状态。
///
/// 所以这里定义：
///  - [ReaderOps]：阅读器实现这个接口（唯一侵入点，见方案文档 §4.1）；
///  - [ReaderBridge]：全局单例注册表。阅读页 `attach` / `detach`；
///    工具层调 [dispatch] 发命令。
///
/// 阅读页只用 `attach(this)` / `detach()` 两行 + 一个转发类，
/// 不改任何已有方法体（见方案文档 §4.1）。
library;

import '../tools/tool.dart';

/// 阅读器实时状态快照（「当前书籍信息」工具用）
class ReaderState {
  final String bookId;
  final String bookTitle;
  final String sourceName;
  final int chapterIndex;
  final int chapterCount;
  final String chapterName;
  final int pageIndex;
  final int pageCount;
  final int fontSize;
  final double lineHeight;
  final int pageMode; // 0 滚动 1 左右滑动 2 覆盖 3 无动画 4 书本翻页
  final double progress; // 0..1

  const ReaderState({
    required this.bookId,
    required this.bookTitle,
    required this.sourceName,
    required this.chapterIndex,
    required this.chapterCount,
    required this.chapterName,
    required this.pageIndex,
    required this.pageCount,
    required this.fontSize,
    required this.lineHeight,
    required this.pageMode,
    required this.progress,
  });

  Map<String, dynamic> toJson() => {
    'book_id': bookId,
    'book_title': bookTitle,
    'source_name': sourceName,
    'chapter_index': chapterIndex,
    'chapter_count': chapterCount,
    'chapter_name': chapterName,
    'page_index': pageIndex,
    'page_count': pageCount,
    'font_size': fontSize,
    'line_height': lineHeight,
    'page_mode': pageMode,
    'progress': progress,
  };
}

/// 一条阅读器命令
class ReaderCommand {
  final String method;
  final Map<String, dynamic> args;
  const ReaderCommand(this.method, [this.args = const {}]);

  String? str(String k) {
    final v = args[k];
    if (v == null) return null;
    final s = v.toString().trim();
    return s.isEmpty ? null : s;
  }

  int? integer(String k) {
    final v = args[k];
    if (v == null) return null;
    if (v is int) return v;
    if (v is num) return v.round();
    return int.tryParse(v.toString().trim());
  }

  double? number(String k) {
    final v = args[k];
    if (v == null) return null;
    if (v is num) return v.toDouble();
    return double.tryParse(v.toString().trim());
  }
}

/// 阅读器需要实现的接口。每个方法都能失败（返回可读错误）。
abstract class ReaderOps {
  /// 当前实时状态；阅读器未就绪返回 null
  ReaderState? get state;

  /// 处理命令
  Future<OpResult> handle(ReaderCommand c);
}

/// 全局注册表
class ReaderBridge {
  ReaderBridge._();
  static final ReaderBridge instance = ReaderBridge._();

  ReaderOps? _ops;

  /// 是否已有阅读页打开
  bool get hasReader => _ops != null;

  ReaderState? get state => _ops?.state;

  void attach(ReaderOps ops) => _ops = ops;

  void detach(ReaderOps ops) {
    // 只有当前注册的就是它时才清空：避免旧页 dispose 把新页的注册清掉
    if (identical(_ops, ops)) _ops = null;
  }

  /// 分发命令。阅读器未打开时返回可读错误，不抛异常。
  Future<OpResult> dispatch(ReaderCommand c) async {
    final ops = _ops;
    if (ops == null) {
      return OpResult.fail('阅读器没有打开。请先在书架里点开一本书，再让我帮你翻页或调整设置。');
    }
    try {
      return await ops.handle(c);
    } catch (e) {
      return OpResult.fail('阅读器操作失败：$e');
    }
  }
}
