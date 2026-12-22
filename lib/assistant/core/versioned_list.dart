/// 带版本号的可变列表（性能卡 B4）。
///
/// 会话的「消息链」「分支列表」都是普通 `List`，写的地方分散在存储层各处。
/// 对话页要知道「这一轮自上次以来变没变」，只看条数不够 —— 原地替换一条、
/// 往旧消息后面回填工具结果，条数都可能不变。
///
/// 把列表换成这个类，任何一次改动（增、删、改下标、排序、清空）都让
/// [revision] 前进；没改动就不升。对读写双方它仍然是一个普通的 `List<E>`，
/// 调用处不用改。
///
/// 注意它只管**列表结构**：直接给元素的字段赋值（`m.content = ...`）
/// 不会被发现。要换内容请新建一条再替换下标。
library;

import 'dart:collection';
import 'dart:math';

/// 改动一次，[revision] 加一；只增不减。
///
/// 改动类方法一律**转给内层列表的原生实现**，不走 `ListBase` 的默认写法。
/// 后者用「先把长度加一再赋值」来实现 `add` / `insert`，而 Dart 3 的 VM
/// 不允许给非空类型的列表这样扩容（会抛类型错误）。
class VersionedList<E> extends ListBase<E> {
  /// 包住 [inner] 本身（不复制）：外面拿着同一个列表引用做的改动仍然看得见，
  /// 只是不会升级版本。
  VersionedList(this._inner);

  final List<E> _inner;
  int _revision = 0;

  /// 内容版本。只用来比较「变没变」，具体数值没有含义。
  int get revision => _revision;

  @override
  int get length => _inner.length;

  @override
  set length(int value) {
    if (value == _inner.length) return;
    _inner.length = value;
    _revision++;
  }

  @override
  E operator [](int index) => _inner[index];

  @override
  void operator []=(int index, E value) {
    // 换成同一个对象不算改动：排序算法没交换任何东西时不该白升一次版本。
    if (identical(_inner[index], value)) return;
    _inner[index] = value;
    _revision++;
  }

  @override
  void add(E element) {
    _inner.add(element);
    _revision++;
  }

  @override
  void addAll(Iterable<E> iterable) =>
      _ifLengthChanged(() => _inner.addAll(iterable));

  @override
  void insert(int index, E element) {
    _inner.insert(index, element);
    _revision++;
  }

  @override
  void insertAll(int index, Iterable<E> iterable) =>
      _ifLengthChanged(() => _inner.insertAll(index, iterable));

  @override
  bool remove(Object? element) {
    final removed = _inner.remove(element);
    if (removed) _revision++;
    return removed;
  }

  @override
  E removeAt(int index) {
    final value = _inner.removeAt(index);
    _revision++;
    return value;
  }

  @override
  E removeLast() {
    final value = _inner.removeLast();
    _revision++;
    return value;
  }

  @override
  void removeWhere(bool Function(E) test) =>
      _ifLengthChanged(() => _inner.removeWhere(test));

  @override
  void retainWhere(bool Function(E) test) =>
      _ifLengthChanged(() => _inner.retainWhere(test));

  @override
  void removeRange(int start, int end) {
    RangeError.checkValidRange(start, end, _inner.length);
    if (start == end) return;
    _inner.removeRange(start, end);
    _revision++;
  }

  @override
  void clear() {
    if (_inner.isEmpty) return;
    _inner.clear();
    _revision++;
  }

  @override
  void setAll(int index, Iterable<E> iterable) {
    // 先落成固定列表拿到范围长度；越界照常由内层抛出。
    final values = iterable.toList(growable: false);
    final snapshot = _snapshot(index, index + values.length);
    _inner.setAll(index, values);
    _bumpIfReplaced(snapshot, index);
  }

  @override
  void setRange(int start, int end, Iterable<E> iterable, [int skipCount = 0]) {
    RangeError.checkValidRange(start, end, _inner.length);
    if (start == end) return;
    final snapshot = _snapshot(start, end);
    // 传进来的可能是这个列表自己（区间重叠）：内层会先拷一份再写，这里
    // 的快照也是改动前取的，两头都安全。
    _inner.setRange(start, end, iterable, skipCount);
    _bumpIfReplaced(snapshot, start);
  }

  @override
  void fillRange(int start, int end, [E? fill]) {
    RangeError.checkValidRange(start, end, _inner.length);
    if (start == end) return;
    final snapshot = _snapshot(start, end);
    _inner.fillRange(start, end, fill);
    _bumpIfReplaced(snapshot, start);
  }

  @override
  void replaceRange(int start, int end, Iterable<E> newContents) {
    RangeError.checkValidRange(start, end, _inner.length);
    final snapshot = _snapshot(start, end);
    final length = _inner.length;
    _inner.replaceRange(start, end, newContents);
    if (_inner.length != length) {
      _revision++;
      return;
    }
    _bumpIfReplaced(snapshot, start);
  }

  @override
  void sort([int Function(E a, E b)? compare]) {
    final before = List<E>.of(_inner, growable: false);
    _inner.sort(compare);
    _bumpIfReplaced(before, 0);
  }

  @override
  void shuffle([Random? random]) {
    if (_inner.length < 2) return;
    _inner.shuffle(random);
    _revision++;
  }

  /// 条数变了才算改动。
  void _ifLengthChanged(void Function() mutate) {
    final before = _inner.length;
    mutate();
    if (_inner.length != before) _revision++;
  }

  List<E> _snapshot(int start, int end) => [
    for (var i = start; i < end; i++) _inner[i],
  ];

  /// 比较从 [start] 起的一段和改动前的快照：有任何一个位置换了对象才升版本。
  void _bumpIfReplaced(List<E> snapshot, int start) {
    for (var i = 0; i < snapshot.length; i++) {
      if (!identical(snapshot[i], _inner[start + i])) {
        _revision++;
        return;
      }
    }
  }
}
