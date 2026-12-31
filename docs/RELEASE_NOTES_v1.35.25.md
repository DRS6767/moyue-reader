# 耄耋阅读 v1.35.25（versionCode 501）— Rust 原生加速「回退审计」

## 一、做了什么

按「**Rust 重写只保留 wasm 或实测收益的热路径**」这条原则，把两轮 Rust 化里**没有实测收益 / 反而更慢**的 4 组能力整条回退（Dart 调用点 + FFI 绑定 + Rust 导出 + `.so` 重建），其余保留。

### 回退清单（4 组 / 6 个导出符号）

| 能力 | 原导出符号 | 原实测（wasm vs 桌面 Dart VM） | 处理 |
|---|---|---|---|
| 多角色「判定链」 | `han_speaker_scan` | 0.895 vs 0.892 ms/章（**持平**；残差仅 3.2ms/章） | 删 `speaker_scan.rs`、`speaker_scan_native.dart`、`batch81_speaker_scan_test.dart`；`speaker_detect.dart` 直接走原 Dart `_runDart()`（仅保留 67× 的 `han_learn_names` 人名学习） |
| Base64 解码 / Gzip 解压 | `han_b64_decode`、`han_gzip_decompress` | 128KB B64 **2.44 vs 1.46ms（更慢）**；gzip **0.82 vs 0.27ms（更慢）** | 删 `codec_native.dart`；5 个调用点（`chapter_images` / `cwm_image` / `fanqie_crypto`×2 / `go_site_adapters`）回退 `dart:convert` / `dart:io`。`codec.rs` 只保留内部 `decode_b64`（被 `jm.rs`、`api_content.rs` 复用） |
| 文件名自然排序 | `han_natural_sort` | 1000 名 1.141 vs 1.613 ms（**1.4×，边缘**） | `importer.dart` 改回 Dart `_naturalCompare` 排序 |
| token 粗估 | `han_estimate_tokens` | **无对照数据** | 删 `estimate_tokens.rs`、`text_metrics_native.dart`；`context_compactor.estimateTokens` 回到纯 Dart 单遍码元扫描（口径不变） |
| 标签剥离 | `han_markup_text` | **无对照数据** | 删 `markup_text.rs`、`markup_text_native.dart`；`attachment_reader._stripHtml` 回到原正则实现（行为不变） |

### 有意保留（附理由）

- `han_variant_lines`（批 123）：复评后保留 —— 繁体目标下实测 **混排 1.61× / 纯繁 2.29×**，且只在繁体目标路径接入（默认简体路径本来就没走它，不存在变慢）。
- `han_speech_ranges`、`han_cover_thumb`：无对照数据但也不拖后腿（一个是听书切段的免拷贝路径，一个是封面缩略图的解码/缩小/重编码，回退会丢功能不是提速），暂留；如需进一步瘦身可作为下一批候选。
- 其余 116 个 `han_*` 导出（正文解析 8–11.7×、声线人名学习 67×、番茄签名 50–100×、JM/AES 解密 32–34×、packer 80–119×、逐章核对 20× 等）全部保留不动。

## 二、产物变化

| | v1.35.24（回退前） | v1.35.25（回退后） |
|---|---|---|
| `libhanmap.so` 体积 | 3,721,120 B | **3,679,112 B**（−42,008 B） |
| SHA-256 | `62a74b89…4fe42` | `0289e90879f6cb1173b66f93d0751594f378f2abbc7697dab33764f5e2c0bf66` |
| 导出 `han_*` 符号 | 122 | **116**（llvm-readelf 核验：6 个已移除符号均不存在） |

重建：`bash D:/NovelApp/tool/build_hanmap_android.sh`（NDK 28.2.13676358，`aarch64-linux-android` release，`llvm-strip --strip-unneeded`）；构建日志见 `.tmp/build_hanmap_rollback.log`。

## 三、改动文件

- Dart 业务：`lib/tts/speaker_detect.dart`、`lib/data/chapter_images.dart`、`lib/data/cwm_image.dart`、`lib/data/fanqie_crypto.dart`、`lib/data/go_site_adapters.dart`、`lib/data/importer.dart`、`lib/assistant/core/context_compactor.dart`、`lib/assistant/core/attachment_reader.dart`
- 删除：`lib/core/codec_native.dart`、`lib/tts/speaker_scan_native.dart`、`lib/data/text_metrics_native.dart`、`lib/data/markup_text_native.dart`、`test/codec_native_test.dart`、`test/batch81_speaker_scan_test.dart`
- Rust：`tool/hanmap_rs/src/lib.rs`（去掉 4 个 `pub mod`）、`codec.rs`（删 2 个导出与 gzip 解析链）；删除 `natural_sort.rs`、`speaker_scan.rs`、`estimate_tokens.rs`、`markup_text.rs`
- 产物：`android/app/src/main/jniLibs/arm64-v8a/libhanmap.so`（重建）
- 版本：`pubspec.yaml` / `lib/core/version.dart` / `android/local.properties` → `1.35.25+501`

## 四、验证

- `cargo build --release --target aarch64-linux-android`：成功（仅仓库既有 16 条 dead_code 警告，无新增 error）。
- `dart analyze lib test`：**0 error**（既有 warning/info 不变；改动文件无新增 warning）。
- 定向测试 14 个文件（speaker_detect / speaker_detect_isolate / speaker_names_native / speech_grouping / speech_lang / speech_params / importer / attachment / context_compact / fanqie_sign / chapter_images / go_site_adapters_helpers / edge_speech / import_write）：**202 项全过**。
- 未出 APK；真机未验证（`.so` 只在 ARM64 真机加载，Windows 测试机走 Dart 回落，行为与回退前一致）。
- 注：本地 `tool/hanmap_rs/verify_speaker_scan81.mjs` 与 `speaker_scan81_golden.json` 为未跟踪的历史对拍脚本，已随模块失效，可自行删除。
