/// 「边听边读」脱离跟页的状态机（纯 Dart，不依赖 Flutter）。
///
/// 语义：用户边听边读时手动翻页，播放继续、正文不再被强行拉回朗读位置，
/// 底部浮出「原进度 / 从本页听」胶囊；用户选了其中一个按钮，或朗读停止，
/// 就恢复自动跟页。
class ListenDetach {
  bool _detached = false;

  bool get detached => _detached;

  /// 会话是否还「活着」：只认本书会话；停止后不算，暂停/合成中仍算。
  ///
  /// 注意：暂停本身**不算关闭听书** —— 用户可能只在面板里暂停一下，或
  /// 关掉面板但后台仍在播（边听边读）。胶囊的「收起」判据是
  /// 「暂停 **且** 面板已关」两个条件同时成立，见 reader_page 的
  /// `_detachBar()`。这里只判会话是否还存在，不要在这里收紧。
  static bool sessionAlive({
    required bool mine,
    required bool stopped,
    required bool playing,
    required bool building,
    required bool hasSession,
  }) {
    return mine && !stopped && (playing || building || hasSession);
  }

  /// 用户主动翻页 / 换章。返回是否发生了状态变化（调用方决定是否 setState）。
  ///
  /// 会话已经不在播时，翻页只是普通阅读，不该弹胶囊。
  bool onUserPaging(bool sessionAlive) {
    if (_detached || !sessionAlive) return false;
    _detached = true;
    return true;
  }

  /// 朗读停止，或用户点了「原进度」/「从本页听」：恢复自动跟页。
  void reset() => _detached = false;

  /// 胶囊是否该显示。
  bool shouldShow(bool sessionAlive) => _detached && sessionAlive;

  /// 用户是否「关闭了听书」—— 收起「原进度 / 从本页听」胶囊的判据。
  ///
  /// 两个条件必须**同时**成立：
  ///   * 朗读已暂停（不在播、也不在合成）—— `playing == false && building == false`；
  ///   * 听书面板已关 —— `sheetOpen == false`。
  ///
  /// 所以「关掉面板但后台还在播」（边听边读）不算关闭，胶囊继续显示；
  /// 「在面板里暂停一下、面板仍开着」也不算，用户马上会继续。
  /// 只有暂停 + 面板关，胶囊才收起，不再浮在正文上挡字。
  static bool closedForReading({
    required bool playing,
    required bool building,
    required bool sheetOpen,
  }) {
    return !playing && !building && !sheetOpen;
  }
}

/// 页起点的全文字符偏移 → 该页第一段的下标。
///
/// [lineStarts] 递增，每段起点是「2 字缩进 + 段长 + 换行」累加出来的。
/// 页可能从段落中间切开，此时返回包含该偏移的那一段（从本页听会从这段
/// 第一句开始，宁可多读半句也不跳过内容）。找不到就返回 0。
int firstLineAtOffset(List<int> lineStarts, int offset) {
  // 找最后一个不超过 offset 的起点。图片和空段会产生重复的语段下标。
  var lo = 0, hi = lineStarts.length - 1;
  while (lo < hi) {
    final mid = (lo + hi + 1) >> 1;
    if (lineStarts[mid] <= offset) {
      lo = mid;
    } else {
      hi = mid - 1;
    }
  }
  return lo;
}
