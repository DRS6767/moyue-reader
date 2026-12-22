// 正文字形选择：简体 / 繁体（v1.26.41）。
//
// 这是「繁简」这件事唯一的方向判定点。以前只有一个「正文繁转简」开关，
// 关着的时候繁体书原样显示繁体；现在的语义是**选目标字形**：
//
//   - 默认（[traditional] = false）：显示简体。繁体书转简，简体书不动。
//   - 打开开关（[traditional] = true）：显示繁体。简体书转繁，繁体书不动。
//
// 所以「默认简体」不是靠开关开出来的，而是这个方向的缺省值 ——
// 台版轻小说 / 文库的繁体正文进来就是简体，用户什么都不用设。
//
// 为什么要先试 T2S 再决定方向：文字里可能混着两种字形（盗版站的正文
// 常被反复转码）。T2S 对纯繁体有命中、对纯简体没有，用它当探针最便宜 ——
// 命中了说明原文至少含繁体，那就按「原文已经是繁体侧」处理；
// 没命中才说明这是简体原文，方向该走 S2T。
// 一次探针 + 一次目标方向的转换，纯简体章只多付一次线性扫（约 0.6ms/5000 字）。
import 'dart:typed_data';

import 'han_native.dart' as native;
import 's2t.dart';
import 't2s.dart';

class TextVariant {
  TextVariant._();

  /// 预热两套词表。设置页 / 阅读页进来时调一次，避免首屏解析。
  ///
  /// 只热当前方向那一套会让切开关的瞬间掉帧（S2T 词表比 T2S 大 6 倍），
  /// 两套一起热，反正都在帧后。
  static void warmUp() {
    T2S.warmUp();
    S2T.warmUp();
  }

  /// 把 [raw] 转成目标字形。
  ///
  /// 没有可转换字符时返回**同一个对象**，调用方可用 `identical` 判断
  /// 「没变」，跳过重排 / 重新朗读 / 重算分页。
  static String toTarget(String raw, {required bool traditional}) {
    if (raw.isEmpty) return raw;
    final simplified = T2S.convert(raw);
    if (!traditional) return simplified;
    // T2S 动过它 → 原文是繁体侧，已经是目标字形，原样返回。
    if (!identical(simplified, raw)) return raw;
    return S2T.convert(raw);
  }

  /// 判定一段文字当前显示的是不是繁体（设置页 / 调试用）。
  ///
  /// 只看「T2S 有没有命中」，也就是原文含不含繁体字 —— 与 [toTarget]
  /// 同一套探针，不额外扫一遍。
  static bool looksTraditional(String raw) => !identical(T2S.convert(raw), raw);

  /// 整章行列表版 [toTarget]：结果与逐行调用完全一致，但把整章拼成一段
  /// 只过 1～2 次转换器（默认简体 1 次 T2S；繁体目标 1 次 T2S 探针 + 最多
  /// 1 次对简体行的 S2T），不再每段跨一次 FFI。
  ///
  /// - 逐行方向判定保持原样：繁体目标下某行只要被 T2S 动过就整行保留，
  ///   简体行才交给 S2T（混排章节与逐行 `toTarget` 结果一致）。
  /// - 转换表逐条等长、不跨换行，所以 join 后按 `\n` 拆回行数/长度不变；
  ///   若遇到含换行符的行等异常情况自动回落逐行实现。
  /// - 没有任何改动时返回原列表对象；[skip] 为 true 的行原样保留且不参与转换。
  static List<String> toTargetLines(
    List<String> lines, {
    required bool traditional,
    bool Function(String line)? skip,
  }) {
    if (lines.isEmpty) return lines;
    // 批 123：繁体目标下整章交给 Rust 一次处理（精确方向判定 + 只返回改动行）。
    // 旧实现要把整章 T2S 探针结果解码回 Dart 再 split 逐行比对，而纯繁体章
    // 的探针结果整章都被丢掉；default 简体路径实测原生打包解码略慢于原来的
    // 整章一次转换，因此只在繁体目标（或测试注入）走新路径。
    // 原生不可用 / 旧 so / 异常时回落旧实现。
    List<native.VariantLineEdit>? edits;
    if (traditional || native.debugVariantLinesOverride != null) {
      final skipMask = Uint8List(lines.length);
      if (skip != null) {
        for (var i = 0; i < lines.length; i++) {
          if (skip(lines[i])) skipMask[i] = 1;
        }
      }
      edits = native.nativeVariantLines(
        lines,
        traditional: traditional,
        skipMask: skipMask,
      );
    }
    if (edits != null) {
      if (edits.isEmpty) return lines;
      final out = List<String>.from(lines);
      for (final e in edits) {
        if (e.index < 0 || e.index >= out.length) {
          return _toTargetLinesDart(
            lines,
            traditional: traditional,
            skip: skip,
          );
        }
        out[e.index] = e.text;
      }
      return out;
    }
    return _toTargetLinesDart(lines, traditional: traditional, skip: skip);
  }

  /// 旧纯 Dart 路径（非 Android/旧 so/含换行异常行回落用），行为保持不变。
  static List<String> _toTargetLinesDart(
    List<String> lines, {
    required bool traditional,
    bool Function(String line)? skip,
  }) {
    final joined = lines.join('\n');
    if (joined.isEmpty) return lines;

    if (!traditional) {
      final converted = T2S.convert(joined);
      if (identical(converted, joined)) return lines;
      final rebuilt = _rebuildJoined(lines, joined, converted, skip);
      return rebuilt ??
          _fallbackLines(lines, traditional: traditional, skip: skip);
    }

    // 繁体目标：先用一次 T2S 探针找出哪些行没有繁体字（需要 S2T）。
    final probe = T2S.convert(joined);
    if (identical(probe, joined)) {
      // 整章都是简体侧：一次 S2T 转完整章。
      final converted = S2T.convert(joined);
      if (identical(converted, joined)) return lines;
      final rebuilt = _rebuildJoined(lines, joined, converted, skip);
      return rebuilt ??
          _fallbackLines(lines, traditional: traditional, skip: skip);
    }
    if (probe.length != joined.length) {
      return _fallbackLines(lines, traditional: traditional, skip: skip);
    }

    // 逐行比对探针结果：探针没动过的行才是简体行，其余（含繁体）保持原样。
    final simplifiedLines = <String>[];
    final simplifiedIdx = <int>[];
    var offset = 0;
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if ((skip == null || !skip(line)) &&
          line.isNotEmpty &&
          probe.startsWith(line, offset)) {
        simplifiedIdx.add(i);
        simplifiedLines.add(line);
      }
      offset += line.length + 1;
    }
    if (simplifiedLines.isEmpty) return lines;
    // 简体行之间用换行隔开，S2T 词组不会跨行误配；一次转换后按行拆回。
    final sub = simplifiedLines.join('\n');
    final converted = S2T.convert(sub);
    if (identical(converted, sub)) return lines;
    if (converted.length != sub.length) {
      return _fallbackLines(lines, traditional: traditional, skip: skip);
    }
    final parts = converted.split('\n');
    if (parts.length != simplifiedIdx.length) {
      return _fallbackLines(lines, traditional: traditional, skip: skip);
    }
    List<String>? out;
    for (var k = 0; k < parts.length; k++) {
      final i = simplifiedIdx[k];
      if (parts[k] != lines[i]) {
        out ??= List<String>.from(lines);
        out[i] = parts[k];
      }
    }
    return out ?? lines;
  }

  static List<String>? _rebuildJoined(
    List<String> lines,
    String joined,
    String converted,
    bool Function(String line)? skip,
  ) {
    if (converted.length != joined.length) return null;
    final parts = converted.split('\n');
    if (parts.length != lines.length) return null;
    List<String>? out;
    for (var i = 0; i < lines.length; i++) {
      if (skip != null && skip(lines[i])) continue;
      if (parts[i] != lines[i]) {
        out ??= List<String>.from(lines);
        out[i] = parts[i];
      }
    }
    return out ?? lines;
  }

  static List<String> _fallbackLines(
    List<String> lines, {
    required bool traditional,
    bool Function(String line)? skip,
  }) {
    List<String>? out;
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (skip != null && skip(line)) continue;
      final converted = toTarget(line, traditional: traditional);
      if (!identical(converted, line)) {
        out ??= List<String>.from(lines);
        out[i] = converted;
      }
    }
    return out ?? lines;
  }
}
