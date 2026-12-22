/// 多角色朗读「判定链」的 Rust 原生绑定（`speaker_detect.dart` 的 `_Scanner`）。
///
/// `_learnNames` 已由 `speaker_names_native.dart`（`han_learn_names`）提供；
/// 本绑定搬剩下的逐段扫描：`_splitQuotes` / 子句扫描 / L0-L4 判定 / 交替换人，
/// 一次 FFI 返回整章全部 marks（UTF-16 偏移 + 说话人下标）。
///
/// Rust 侧入口：`tool/hanmap_rs/src/speaker_scan.rs` 的 `han_speaker_scan`。
/// 对拍：`tool/hanmap_rs/verify_speaker_scan81.mjs`（wasm + node，583 例）。
///
/// 非 Android、旧 so 无此符号、加载失败、非法入参、输出越界、任何异常
/// 一律返回 null，调用方回落原 Dart `_Scanner`，结果逐字段一致。
library;

import 'dart:convert' show utf8;
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;
import 'dart:typed_data' show ByteData, Endian, Uint8List;

import 'package:ffi/ffi.dart' show calloc;

import 'speaker.dart' show SpeakerMark;

typedef _AllocC = ffi.Pointer<ffi.Uint8> Function(ffi.Size);
typedef _AllocD = ffi.Pointer<ffi.Uint8> Function(int);
typedef _FreeC = ffi.Void Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _FreeD = void Function(ffi.Pointer<ffi.Uint8>, int);

typedef _ScanC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _ScanD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

/// 解析 `han_speaker_scan` 的输出缓冲。
///
/// 布局：`u32 count` + `count * 16` 字节，每条
/// `u32 start, u32 end, u32 flags, u32 speakerIdx`（小端）。
/// 任何长度/越界/下标异常都返回 null（调用方回落）。
List<SpeakerMark>? decodeSpeakerScanOutput(
  Uint8List raw,
  String text,
  List<String> names,
) {
  if (raw.length < 4) return null;
  final bd = ByteData.sublistView(raw);
  final count = bd.getUint32(0, Endian.little);
  // 每条 16 字节，先做长度一致性校验，防止越界读。
  if (count > (raw.length - 4) ~/ 16) return null;
  final textLen = text.length;
  final out = <SpeakerMark>[];
  var o = 4;
  for (var i = 0; i < count; i++) {
    final start = bd.getUint32(o, Endian.little);
    final end = bd.getUint32(o + 4, Endian.little);
    final flags = bd.getUint32(o + 8, Endian.little);
    final speakerIdx = bd.getUint32(o + 12, Endian.little);
    o += 16;
    // 区间必须合法且落在 UTF-16 正文内。
    if (start > end || end > textLen) return null;
    final String? speaker;
    if (speakerIdx == 0xFFFFFFFF) {
      speaker = null;
    } else {
      if (speakerIdx >= names.length) return null;
      speaker = names[speakerIdx];
    }
    out.add(SpeakerMark(
      start: start,
      end: end,
      // Rust 给的是 UTF-16 偏移，Dart substring 同一把尺子。
      text: text.substring(start, end),
      isDialog: (flags & 1) == 1,
      speaker: speaker,
    ));
  }
  return out;
}

class _SpeakerScanLib {
  _SpeakerScanLib(this._alloc, this._free, this._scan);

  final _AllocD _alloc;
  final _FreeD _free;
  final _ScanD _scan;

  List<SpeakerMark>? scan(String text, List<String> names) {
    final textBytes = utf8.encode(text);
    final namesBytes = SpeakerScanNative.encodeNames(names);
    final textCap = textBytes.isEmpty ? 1 : textBytes.length;
    final namesCap = namesBytes.isEmpty ? 1 : namesBytes.length;
    final tp = _alloc(textCap);
    final np = _alloc(namesCap);
    final lp = calloc<ffi.Size>(1);
    if (tp == ffi.nullptr || np == ffi.nullptr) {
      if (tp != ffi.nullptr) _free(tp, textCap);
      if (np != ffi.nullptr) _free(np, namesCap);
      calloc.free(lp);
      return null;
    }
    try {
      if (textBytes.isNotEmpty) {
        tp.asTypedList(textBytes.length).setAll(0, textBytes);
      }
      if (namesBytes.isNotEmpty) {
        np.asTypedList(namesBytes.length).setAll(0, namesBytes);
      }
      final op = _scan(tp, textBytes.length, np, namesBytes.length, lp);
      if (op == ffi.nullptr) return null;
      final outLen = lp.value;
      try {
        if (outLen < 4) return null;
        final raw = Uint8List.fromList(op.asTypedList(outLen));
        return decodeSpeakerScanOutput(raw, text, names);
      } finally {
        _free(op, outLen == 0 ? 1 : outLen);
      }
    } catch (_) {
      return null;
    } finally {
      _free(tp, textCap);
      _free(np, namesCap);
      calloc.free(lp);
    }
  }
}

_SpeakerScanLib? _lib;
bool _tried = false;

void _ensureLoaded() {
  if (_tried) return;
  _tried = true;
  if (!Platform.isAndroid) return;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _lib = _SpeakerScanLib(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_ScanC, _ScanD>('han_speaker_scan'),
    );
  } catch (_) {
    _lib = null;
  }
}

/// 原生库是否已成功加载（仅 Android 可能为 true）。
bool get speakerScanNativeReady {
  _ensureLoaded();
  return _lib != null;
}

/// 多角色判定链原生入口；不可用/失败/校验不过全部返回 null，
/// 由 `speaker_detect.dart` 回落原 Dart `_Scanner`。
class SpeakerScanNative {
  SpeakerScanNative._();

  /// 人名列表 → NUL 分隔的 UTF-8 字节。
  ///
  /// 注意 Dart 的 `'\0'` 是字符 `'0'`（码元 48）而非 NUL，必须用 `'\x00'`，
  /// 否则 Rust 侧按 0x00 切分只会得到一个错误的长名字。
  static Uint8List encodeNames(List<String> names) =>
      Uint8List.fromList(utf8.encode(names.join('\x00')));

  static List<SpeakerMark>? scan(String text, List<String> names) {
    _ensureLoaded();
    final lib = _lib;
    if (lib == null) return null;
    return lib.scan(text, names);
  }
}
