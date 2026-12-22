/// 兼容转发层。
///
/// 朗读实现已迁移到 `lib/tts/`（audio_service 前台服务 + flutter_tts），
/// 对外 API 保持不变，因此阅读页、听书面板里的 import 与调用都不用改。
///
/// 真正实现见 [package:moyue_reader/tts/tts_service.dart]。
library;

export '../tts/tts_events.dart';
export '../tts/tts_service.dart'
    show
        TtsService,
        TtsVoice,
        splitForSpeech,
        speechRanges,
        isSpeakable,
        withSpokenTitle,
        spokenTitlePrepended,
        spokenKey,
        firstLineIsTitle;
