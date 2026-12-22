# Quolune 朗读架构笔记（对照本项目落地）

来源：`https://github.com/88Lookingupatthestars88/Quolune`（原生 Kotlin/Android 听书应用，
包名 `com.pagefold.reader`，GPL-3.0）。下面只写**抓到源码证实过**的东西；
没逐行读的部分单独标注。本文件不参与编译。

## 1. 目录分层

| 目录 | 职责 |
| --- | --- |
| `book/` | 正文切段、角色识别、角色表（`Cast.kt` / `Speaker.kt` / `Block.kt` / `Lines.kt`） |
| `voice/` | 音色模型、厂商接入、克隆、音色包、LLM 辅助分派（`Voice.kt` / `Synth.kt` / `Speak.kt` / `MiMo.kt` / `Volc.kt` / `Bailian.kt` / `MiniMax.kt` / `CloneApi.kt` / `Pack.kt` / `Assign.kt` / `AiJob.kt`） |
| `play/` | 播放与预取（`Prep.kt` 里 `voiceFor` 决定一块用哪条音色） |
| `field/` | 设置与密钥（`Settings.kt` / `Vault.kt`） |
| `ui/` | `CastPage.kt` / `CastLines.kt`（逐句改派） |
| `res/xml/tts_engine.xml` | 可把自己注册成系统朗读引擎 |

## 2. 数据模型（`book/Cast.kt`）

```kotlin
data class Line(text, isDialog, speaker, voice, srcStart, srcEnd, style)
data class CastRule(character, pattern, afterDialog, enabled, slotVoice)
data class CastName(name, lines, on, sex, alt, sample)
data class CastRole(name, voice, style, alt, tag, members, label)
CastBook(v=5, name, narrator, dialog, narratorStyle, dialogStyle, roles, rules,
         pool, poolAt, packs, extraVerb, extraAdv, extraTitle, sex, off, pins, mark, prompt)
const NAME_VER = 12
const GROUP_DEFAULT = "众人"
CastBook.plan(text, p, chunk = 800, pins): List<Line>
CastProfile(narratorVoice, defaultVoice, narratorStyle, dialogStyle, rules, voices, styles, ban)
```

关键点：
- `Line.speaker` 是**角色名**（不是下标），`Line.voice` 是这一行最终的音色，都是**行级**。
- `CastRole.members/label` 支持「一群人共用一个音色」（`GROUP_DEFAULT = "众人"`）。
- `pins` 是单句改派（`book/Lines.kt`：`data class Pin(ch, at, who, text)`），`at` 是这一句在本章正文的起始字符位置。
- 内置模板 `Cast.TEMPLATE` 有三段正则，其中一条长这样：
  `([\u4e00-\u9fa5]{2,4})(说道|问道|答道|笑道|冷笑道|沉声道|低声道|怒道|喝道|叹道|开口)`

## 3. 角色识别（`book/Speaker.kt`）

`object Speaker { fun at(before, after, lead, b, quote): String? }` 是六层判定，从上往下第一个命中：

1. L0 引语自己报名（「草民地辰子拜见圣上」）
2. L1 引号前最后一个小句：`名字 + 状语 + 说类动词`
3. L1b 小句以说类动词收尾 → 回整句开头找主语
4. L1c 引号后第一个小句（`”赵高问。`）
5. L1d 第一人称「我」
6. L2 代词（他/她/那人）：先在同一句找已点过名的，按性别砍候选
7. L4 兜底：整段只提过一个人，且他在段首或分句首

之后是「靠推」的：纯对白段交替（A/B 轮）、上一段旁白刚点过名、短应答沿用上一句、只露过一个人。
配套：`class Ban(names, gender, packs, extraVerb, extraAdv, extraTitle, off, canon, self)` 与其正则
`spk/nameRx/titleRx/advVerb/speechTail/pron`；`object Look` 做人名统计；
`ACTOR_LIFE = 3`（主语寿命 3 段）、`ACTOR_FAR = 8`；`STOP` / `STOPMORE` 是数百条非人名黑名单。

> 未逐行读：`book/Lex.kt`（412KB 词表）、`ui/CastPage.kt` 的完整交互细节（只看了片段）。

## 4. 切块（`book/Block.kt`）

```kotlin
data class Block(from, to, text, voice, style, dialog)
const LEAD_CHARS = 160   // 引号前的短引导语最多并进后一块这么多字
const BLOCK_CHARS = 600
fun blocksOf(lines, lead, headFirst): List<Block>
```

**只有同音色的连续行才并进一块**，引号前的短引导语（「张三笑道：」）并进后一块。
这就是「一块 = 一个音频文件 = 一个音色」的来源。

## 5. 合成与缓存（`voice/Synth.kt`）

```kotlin
key(s, v, text, r, bakeSpeed, bakePitch, extra) =
  MD5(fingerprint + "|text" + "|r=$CLIP_REV|l=$LEVEL" + extra)
```

- `fingerprint` 含 `engine / kind / param / model`、`bakeSpeed`、`bakePitch`、`VoiceTune` 十几项、`Reading(pitch, volume, style)`；
- **语速不进指纹**：播放器 `setSpeed` 直接改，不重合成；
- `CLIP_REV = 3`、`LEVEL = 1` 用来「整批作废旧音频」；
- 磁盘：`DISK = "qla"`、`cacheDir = files/clips`、`pendingDir = files/pending`；
- 账本 `LedgerEntry(key, text, voice, at, ext, trial, pending)`。

## 6. 厂商接入

统一「OpenAI 标准口」（`voice/Speak.kt`）：
`POST {base}/v1/audio/speech`，payload
`{model, input, voice(默认 alloy), response_format:"mp3", speed(0.25~4), gain(硅基 -10..10dB), instructions(仅 gpt-4o 认)}`。
`endpoint()` 归一化地址（已带 `/audio/speech` 原样、带 `/v1` 补 `/audio/speech`、否则补 `/v1/audio/speech`）；
`modelLooksRight()` 校验地址与模型同源；`probe()` 验音。

其他：`MiMo.kt` 走 `POST /v1/chat/completions`（header `api-key`，
`messages:[{role:user, content:语气描述},{role:assistant, content:正文}]` + `audio:{format:"wav", voice}`；
`voicedesign` 不带 voice，`clone` 的 voice 是整串 `data:` URI）；
`Volc.kt` 走 `openspeech.bytedance.com`，`req_params{text, speaker, audio_params{format, sample_rate:24000, speech_rate(-50..100), loudness_rate}}`；
`Bailian.kt` 是 qwen3-tts，`MAX_CHARS = 580`（单次硬上限 600），超长自动分段串行；
`MiniMax.kt` 用 `speech-2.8-hd`，`emotionOf(style)` 把中文情绪映射成 `angry/sad/happy/fearful/surprised/disgusted/whisper/calm`。

## 7. 音色模型 / 克隆 / 音色包

```kotlin
Voice(id, name, kind = preset|design|clone|system, engine, param, desc, gender, age, tags, builtin, alias)
```
`modelId` → `mimo-v2.5-tts` / `-voicedesign` / `-voiceclone`；`VoiceBox` 落盘 `files/voices.json`。

`CloneApi.kt#shape(proto, base)` 判断能否克隆：
- 硅基流动：`POST {base}/v1/uploads/audio/voice`（multipart `model/customName/text/file`）→ `{"uri":"speech:名字"}`（`needsText = true`）
- MiniMax：两步，`POST /v1/files/upload`（`purpose=voice_clone`）→ `file.file_id`，再 `POST /v1/voice_clone {file_id, voice_id, model}`，业务码在 `base_resp.status_code`
- MiMo：`localOnly = true`（样本只存本地）

`Pack.kt`：`read` 容忍纯数组 / `{voices|items|list|cast|data|音色|音色包:[...]}` / 单对象；
`write` 输出 `{app:"Quolune", version:2, voices:[{name, kind, engine, param, desc, gender, age, tags, builtin, type, voiceParam, description, engineId, tagsText}]}`，按 `name/engine` 去重。

## 8. LLM 辅助分派（`voice/Assign.kt`）

- `SYSTEM`：「你是一位有声书的编导……只回一段 JSON，不要解释、不要寒暄、不要代码块围栏。名单里的人一个不少、一个不多」
- `ASK`：主角必须一人一副、两人以上共用必须用群体称呼、独用最多四十个、`drop` 只放明显不是人名的
- `SYSTEM2`：判每句对白是谁说的
- `prompt2(title, rows)`：例子 + `⟦ ⟧` 框目标句 + 每章名单 + 只回 JSON，回 `{i, who, add, drop}`
- `Group / Drop / Plan / Batch`、`Said / Ask / Judge`；`AiJob.kt`：`BATCH = 70`、`ROUND_ASKS = 300`

## 9. 逐句改派 UI（`ui/CastLines.kt`）

每一句后面「换个人说」→ `PickWho` 弹层；可多选「转给别人」；回调 `onPin(listOf(q), who)`，
最终落到 `CastBook.pins`。`play/Prep.kt#voiceFor(name, dialog, s, all, app)`：块上已有的 voice 优先，
空则按对白/旁白取默认。

## 10. 本项目对应的落地（本轮）

| Quolune | 本项目 |
| --- | --- |
| `CastBook.plan → List<Line>` | `lib/tts/speaker_detect.dart`：`detectCast` / `assignSpeakersToSegments` → `SpeakerLayout{segments, book, segMap}` |
| `Line.speaker`（行级） | `SpeakerMark{start,end,text,isDialog,speaker}`，区间与 `split.dart#speechRanges` 同一把尺子 |
| `CastRole`、`voiceMap()` | `lib/tts/speaker.dart`：`Speaker` / `SpeakerBook{assignment, voiceOf, voiceBySegment}` |
| `Block`（同音色连续行才并块） | 换人处切段（`splitRangesBySpeaker`），一段一个音色 |
| `voiceMap` 分配 | `lib/tts/voice_cast.dart`：`buildVoiceCast`，FNV-1a 稳定哈希、性别优先、不撞车 |
| `Synth.key` | `synthesizer.cacheKey(text, segment)` / `chunk_store._key`，**只在有分派时**把音色混进哈希 |
| `Pin(ch, at, who)` | `pins: Map<int,String>`（语段下标）已支持，UI 未接 |
| —— | `segMap`：细段下标 → 原始下标，阅读页高亮零改动 |

本轮**未做**：第三方厂商接入、音色克隆/设计、音色包导入导出、当系统朗读引擎、LLM 兜底、
别名/组（`CastRole.members`）、情绪/语气（`style`）、逐句改派 UI。