/// 听书音频拼接的 Rust 原生绑定（`han_audio_concat_mp3` / `han_audio_concat_wav`）。
///
/// Rust 内核见 `tool/hanmap_rs/src/audio_concat.rs`，与 Dart `ChapterAudioBuilder.build`
/// 逐字节等价：MP3 帧扫描 + 元数据帧过滤 + 静音帧裁剪 + 跨段格式不一致跳过；
/// WAV RIFF 解析 + 采样级静音裁剪 + 重算头拼 PCM。
///
/// 仅在 Android 惰性加载 `libhanmap.so`；非 Android / 缺符号 / 输入损坏 /
/// 返回格式不符合预期时返回 null，由 `ChapterAudioBuilder.build` 原 Dart 实现回落
/// （异常文案与行为保持一致）。
library;

import 'dart:ffi' as ffi;
import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:ffi/ffi.dart' show calloc;

typedef _AllocC = ffi.Pointer<ffi.Uint8> Function(ffi.Size);
typedef _AllocD = ffi.Pointer<ffi.Uint8> Function(int);
typedef _FreeC = ffi.Void Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _FreeD = void Function(ffi.Pointer<ffi.Uint8>, int);

typedef _ConcatC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _ConcatD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

const int _kMagic = 0x41434E31;
const int _kHeaderLen = 24;

/// 原生拼接结果（`audio` 为最终可直接写盘的文件字节）。
class AudioConcatNativeResult {
  const AudioConcatNativeResult({
    required this.audio,
    required this.sampleRate,
    required this.totalMs,
    required this.spans,
    required this.mismatched,
  });

  final Uint8List audio;
  final int sampleRate;
  final int totalMs;
  final List<({int segment, int startMs, int durationMs})> spans;
  final List<int> mismatched;
}

AudioConcatNativeResult? _parseResult(
  Uint8List out,
  int inputSegments,
) {
  if (out.length < _kHeaderLen) return null;
  final d = ByteData.view(out.buffer, out.offsetInBytes, out.length);
  if (d.getUint32(0, Endian.little) != _kMagic) return null;
  final sampleRate = d.getUint32(4, Endian.little);
  final totalMs = d.getUint32(12, Endian.little);
  final spanCount = d.getUint32(16, Endian.little);
  final misCount = d.getUint32(20, Endian.little);
  if (spanCount > inputSegments || misCount > inputSegments) return null;
  final spansBytes = spanCount * 12;
  final misBytes = misCount * 4;
  final audioOffset = _kHeaderLen + spansBytes + misBytes;
  if (audioOffset > out.length) return null;

  var off = _kHeaderLen;
  final spans = <({int segment, int startMs, int durationMs})>[];
  for (var i = 0; i < spanCount; i++) {
    final seg = d.getUint32(off, Endian.little);
    final start = d.getUint32(off + 4, Endian.little);
    final dur = d.getUint32(off + 8, Endian.little);
    off += 12;
    spans.add((segment: seg, startMs: start, durationMs: dur));
  }
  final mismatched = <int>[];
  for (var i = 0; i < misCount; i++) {
    mismatched.add(d.getUint32(off, Endian.little));
    off += 4;
  }
  if (off != audioOffset) return null;
  return AudioConcatNativeResult(
    audio: Uint8List.sublistView(out, audioOffset),
    sampleRate: sampleRate,
    totalMs: totalMs,
    spans: spans,
    mismatched: mismatched,
  );
}

void _putU32(Uint8List b, int off, int v) {
  b[off] = v & 0xFF;
  b[off + 1] = (v >> 8) & 0xFF;
  b[off + 2] = (v >> 16) & 0xFF;
  b[off + 3] = (v >> 24) & 0xFF;
}

class _AudioConcatNativeLib {
  _AudioConcatNativeLib(this._alloc, this._free, this._mp3, this._wav);

  final _AllocD _alloc;
  final _FreeD _free;
  final _ConcatD _mp3;
  final _ConcatD _wav;

  AudioConcatNativeResult? _invoke(
    _ConcatD fn,
    List<({int segment, Uint8List bytes})> parts,
  ) {
    if (parts.isEmpty || parts.length > 100000) return null;
    final n = parts.length;
    final headLen = 4 + n * 8;
    var totalLen = headLen;
    for (var i = 0; i < n; i++) {
      final seg = parts[i].segment;
      final len = parts[i].bytes.length;
      if (seg < 0 || seg > 0xFFFFFFFF || len > 0xFFFFFFFF) return null;
      totalLen += len;
      if (totalLen > 0xFFFFFFFF) return null;
    }
    final inPtr = _alloc(totalLen);
    if (inPtr == ffi.nullptr) return null;
    final outLenPtr = calloc<ffi.Size>(1);
    try {
      // 直接写入 FFI 输入缓冲区，省掉一次整章大小的中间拷贝
      final dst = inPtr.asTypedList(totalLen);
      _putU32(dst, 0, n);
      var off = 4;
      for (var i = 0; i < n; i++) {
        _putU32(dst, off, parts[i].segment);
        _putU32(dst, off + 4, parts[i].bytes.length);
        off += 8;
      }
      for (var i = 0; i < n; i++) {
        final b = parts[i].bytes;
        if (b.isNotEmpty) {
          dst.setAll(off, b);
          off += b.length;
        }
      }
      final op = fn(inPtr, totalLen, outLenPtr);
      if (op == ffi.nullptr) return null;
      final outLen = outLenPtr.value;
      try {
        if (outLen < _kHeaderLen || outLen > 0xFFFFFFFF) return null;
        final out = Uint8List.fromList(op.asTypedList(outLen));
        return _parseResult(out, parts.length);
      } finally {
        _free(op, outLen == 0 ? 1 : outLen);
      }
    } catch (_) {
      return null;
    } finally {
      _free(inPtr, totalLen);
      calloc.free(outLenPtr);
    }
  }

  AudioConcatNativeResult? concatMp3(
    List<({int segment, Uint8List bytes})> parts,
  ) =>
      _invoke(_mp3, parts);

  AudioConcatNativeResult? concatWav(
    List<({int segment, Uint8List bytes})> parts,
  ) =>
      _invoke(_wav, parts);
}

_AudioConcatNativeLib? _lib;
bool _tried = false;

bool _ensureLoaded() {
  if (_tried) return _lib != null;
  _tried = true;
  if (!Platform.isAndroid) return false;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _lib = _AudioConcatNativeLib(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_ConcatC, _ConcatD>('han_audio_concat_mp3'),
      dylib.lookupFunction<_ConcatC, _ConcatD>('han_audio_concat_wav'),
    );
  } catch (_) {
    _lib = null;
  }
  return _lib != null;
}

/// 测试用覆盖：非空时所有原生拼接调用先走它（返回 null / 抛异常验证回落）。
AudioConcatNativeResult? Function(
  List<({int segment, Uint8List bytes})> parts, {
  required bool wav,
})? debugAudioConcatOverride;

AudioConcatNativeResult? _dispatch(
  List<({int segment, Uint8List bytes})> parts, {
  required bool wav,
}) {
  final override = debugAudioConcatOverride;
  if (override != null) {
    try {
      return override(parts, wav: wav);
    } catch (_) {
      return null;
    }
  }
  if (!_ensureLoaded()) return null;
  try {
    return wav ? _lib!.concatWav(parts) : _lib!.concatMp3(parts);
  } catch (_) {
    return null;
  }
}

/// 原生 MP3 拼接。不可用或失败返回 null。
AudioConcatNativeResult? nativeConcatMp3(
  List<({int segment, Uint8List bytes})> parts,
) =>
    _dispatch(parts, wav: false);

/// 原生 WAV 拼接。不可用或失败返回 null。
AudioConcatNativeResult? nativeConcatWav(
  List<({int segment, Uint8List bytes})> parts,
) =>
    _dispatch(parts, wav: true);