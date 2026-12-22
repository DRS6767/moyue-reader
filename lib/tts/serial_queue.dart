/// 串行任务队列：同一时刻只跑一个任务，后来的排队等，不失败、不重试。
///
/// 原生 `TextToSpeech` 一次只能处理一个 `synthesizeToFile`：并发调用会被
/// 插件以 `TTS_BUSY` 打回，上层再走 300/900/1800ms 的退避重试——这正是
/// 系统朗读「播几句停 3~4 秒」的一个直接来源。Wenku8_Flutter 在
/// `SpeechAudioCache._nativeQueue` 里也是这么把所有原生 TTS 调用串起来的。
///
/// 队列错误隔离：某个任务抛错只影响它自己的 Future，[run] 的调用方能拿到
/// 异常，后续任务照常执行（尾巴用 `.then(onError:)` 吞掉错误）。
class SerialTaskQueue {
  Future<void> _tail = Future.value();

  Future<T> run<T>(Future<T> Function() body) {
    final next = _tail.then((_) => body());
    _tail = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }
}
