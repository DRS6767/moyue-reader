import 'dart:convert';
import 'dart:io';

/// 原子落盘：先写临时文件，再 `rename` 到目标。
///
/// 直接 `writeAsString` / `writeAsBytes` 覆盖原文件时，写到一半被系统杀掉
/// （低内存、用户清后台、进程崩溃）就留下一个截断的文件 —— 半份 JSON、
/// 半章正文、半张图。同目录 `rename` 在同一分区上是原子的，所以正确做法
/// 永远是「写临时文件 + 改名」。
///
/// 但只做到这一步还不够，这个文件里的三重保险分别对付三种独立的病因：
///
/// **一、临时文件名必须唯一。**
/// 旧代码的临时名固定是 `'${f.path}.tmp'`。两个写者（比如两处 unawaited
/// 的 `save()`、阅读页预取和下载同一章）同时写同一个路径时，用的是**同一个
/// 临时文件**：A 先写完 rename 走了，B 接着 rename 时源文件已经不在了 ——
/// `PathNotFoundException: Cannot rename file ... .tmp`。崩溃之外，B 写进去
/// 的内容也被 A 的 rename 一起带走了，等于这次写直接丢了。所以临时名要带上
/// 单调递增的时间戳，让每个写者都有自己的临时文件。
///
/// **二、同一路径的写入必须串行。**
/// 光把临时名改唯一只是把崩溃换成了「内容错乱」：两个写者对同一目标做
/// read-modify-write，后 rename 的那个会覆盖前一个，而它读到的可能是
/// 旧状态。因此把同一个 `f.path` 的写排成一条链，前一个结束（成功或失败）
/// 才开始下一个。链尾用完就清掉表项，别让一张 Map 随着文件数量增长。
///
/// **三、`rename` 失败要能降级。**
/// Windows 上目标文件被别的进程（杀毒软件、还在读的句柄）握着时，覆盖式
/// `rename` 会失败。此时先删掉目标再 rename；再失败就放弃原子性，直接写
/// 目标 —— 宁可丢掉「断电不留半份」的保证，也不能让这次写彻底失败。
///
/// 注意降级方向：正常路径上**绝不**先删目标。旧实现里「先 `delete()` 再
/// `rename()`」是主路径，中间留了一个窗口 —— 删完、rename 之前进程被杀，
/// 配置就凭空没了。

/// 同一路径的写队列。
final Map<String, Future<void>> _writeQueues = {};

/// 把 [text] 按 UTF-8 原子写入 [f]。
Future<void> atomicWriteString(File f, String text) =>
    atomicWriteBytes(f, utf8.encode(text));

/// 把 [bytes] 原子写入 [f]。
Future<void> atomicWriteBytes(File f, List<int> bytes) {
  final key = f.path;
  final prev = _writeQueues[key] ?? Future<void>.value();
  final task = prev
      .then((_) {}, onError: (_) {})
      .then((_) => _writeNow(f, bytes));
  _writeQueues[key] = task;
  // 队列尾巴用完就收拾，别让一张表随着文件数量增长。
  task.then((_) {}, onError: (_) {}).whenComplete(() {
    if (identical(_writeQueues[key], task)) _writeQueues.remove(key);
  });
  return task;
}

/// 删除 [f]，排进与写入相同的队列：避免「先写完、紧接着删除」乱序，
/// 也避免删除与另一处写入交错时把刚想留下的文件删掉。
Future<void> atomicDelete(File f) {
  final key = f.path;
  final prev = _writeQueues[key] ?? Future<void>.value();
  final task = prev
      .then((_) {}, onError: (_) {})
      .then((_) async {
        try {
          if (await f.exists()) await f.delete();
        } catch (_) {}
      });
  _writeQueues[key] = task;
  task.then((_) {}, onError: (_) {}).whenComplete(() {
    if (identical(_writeQueues[key], task)) _writeQueues.remove(key);
  });
  return task;
}

Future<void> _writeNow(File f, List<int> bytes) async {
  // 父目录不在就先建出来。`writeAsBytes` 不会替你建目录，而目录可能本来是在
  // `init()` 里建的 —— 用户清过一次缓存、或升级迁移留下半残目录，写入就会
  // 以 `PathNotFoundException` 静默失败（调用方再吞掉异常就彻底无声了）。
  // 建一个空目录的代价是零，只差一个目录却写不成才是真的亏。
  try {
    final p = f.parent;
    if (!await p.exists()) await p.create(recursive: true);
  } catch (_) {}
  final tmp = File('${f.path}.${DateTime.now().microsecondsSinceEpoch}.tmp');
  try {
    await tmp.writeAsBytes(bytes, flush: true);
    try {
      await tmp.rename(f.path);
    } catch (_) {
      // 目标已存在且系统不肯直接覆盖（Windows 上偶发）：删掉再换。
      try {
        if (await f.exists()) await f.delete();
      } catch (_) {}
      await tmp.rename(f.path);
    }
  } catch (_) {
    try {
      if (await tmp.exists()) await tmp.delete();
    } catch (_) {}
    // 最后一条路：直接写目标。宁可放弃原子性，也不能让这次落盘失败。
    await f.writeAsBytes(bytes, flush: true);
  }
}
