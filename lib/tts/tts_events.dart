/// 朗读模块与界面之间的事件约定。
///
/// TTS 跑在 audio_service 的前台服务里，界面可能在任何时刻被销毁/重建。
/// 因此两边**只通过事件流通信**：服务不认识任何 Widget，界面也不直接调服务内部状态。
library;

import 'package:audio_service/audio_service.dart';

/// 语音来源。
/// - [edge]：在线合成（Edge read-aloud 协议）+ just_audio 播 MP3，
///   **不依赖设备是否装了 TTS 引擎**，默认走这条。
/// - [system]：Android 原生 TextToSpeech.synthesizeToFile → WAV 播放，完全离线，
///   但要求设备预装引擎与中文语音包（AndroidManifest 需声明 TTS_SERVICE 包可见性）。
enum SpeechSource { edge, system }

/// 服务 → 界面
sealed class TtsEvent {
  const TtsEvent();
}

/// 开始朗读某一章的某个段落
class TtsSegmentStarted extends TtsEvent {
  const TtsSegmentStarted(this.chapterIndex, this.segmentIndex);
  final int chapterIndex;
  final int segmentIndex;
}

/// 整章音频合成进度：把一章拼成一个文件时，界面要能看到「合成到第几段」。
///
/// 整章合成可能要走几十次请求，没有进度条用户会以为卡死了。
class TtsBuildProgress extends TtsEvent {
  const TtsBuildProgress(this.done, this.total);
  final int done;
  final int total;

  double get ratio => total <= 0 ? 0 : (done / total).clamp(0.0, 1.0);
}

/// 整章读完
class TtsChapterFinished extends TtsEvent {
  const TtsChapterFinished(this.chapterIndex);
  final int chapterIndex;
}

/// 系统控制栏点了「上一章」/「下一章」。
///
/// 服务自己会尝试通过 [TtsChapterLoader] 加载新章节；这个事件只是让界面
/// 同步高亮与翻页。界面不在时服务仍能继续读，不会因为没人监听而停住。
class TtsChapterChangeRequested extends TtsEvent {
  const TtsChapterChangeRequested(this.delta);
  final int delta; // -1 上一章，+1 下一章
}

/// 朗读被系统或用户停止
class TtsStopped extends TtsEvent {
  const TtsStopped({this.reason = ''});
  final String reason;
}

/// 朗读出错（引擎缺失、被系统打断等）
class TtsFailed extends TtsEvent {
  const TtsFailed(this.message);
  final String message;
}

/// 界面 → 服务：取第 delta 章的内容。
///
/// 由阅读页在挂载时注入。返回 null 表示没有上一章/下一章。
/// 这个回调**不操作 UI**，只负责取数据，符合「服务不碰界面」的约束。
typedef TtsChapterLoader = Future<TtsChapterData?> Function(int delta);

/// 一章的朗读数据
class TtsChapterData {
  const TtsChapterData({
    required this.chapterIndex,
    required this.chapterName,
    required this.segments,
    this.bookName = '',
    this.bookId = '',
    this.coverUri,
    this.segMap = const [],
  });

  final int chapterIndex;
  final String chapterName;
  final List<String> segments;
  final String bookName;

  /// 多角色朗读重切段之后的「细化下标 → 原始语段下标」对照表。
  ///
  /// 空 = 没有重切（[segments] 就是界面那份 `speechRanges` 切出来的原样）。
  /// 非空时 [segments] 是「换人处切一刀」的细段，`length` 与 [segments] 相同；
  /// 播放链路的 `segmentIndex` 一律换算回原始下标再往界面上报，阅读页的
  /// `_segStarts` 高亮因此不需要任何改动（见 `speaker_detect.dart` 的同名字段）。
  final List<int> segMap;

  /// 书的唯一标识（[Book.id]，即 `sourceUrl|bookUrl`）。
  ///
  /// 界面用它判断「正在播的是不是这一本书」：打开别的书的阅读页时，
  /// 不能被别的书的朗读事件把自己的正文翻走、也不能把换章回调劫走。
  final String bookId;
  final Uri? coverUri;

  /// [fallbackBook] / [fallbackTitle] 来自上一次装载的真实书名与章节名。
  /// 换语速、调音色、拖动进度条时会用「不带名字」的数据重新 publish 一次，
  /// 若不做兜底，通知栏标题会被刷成空白或「第 N 章」占位值。
  MediaItem toMediaItem(String fallbackBook, {String fallbackTitle = ''}) =>
      MediaItem(
        id: 'chapter-$chapterIndex',
        title: chapterName.isNotEmpty
            ? chapterName
            : (fallbackTitle.isNotEmpty
                  ? fallbackTitle
                  : '第 ${chapterIndex + 1} 章'),
        album: bookName.isEmpty ? fallbackBook : bookName,
        artist: bookName.isEmpty ? fallbackBook : bookName,
        artUri: coverUri,
      );
}
