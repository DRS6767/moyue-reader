/// AI 网页下载入口探测原生预扫描绑定。
///
/// Rust 入口：`tool/hanmap_rs/src/download_probe.rs` 的 `han_download_probe`，输出二进制：
/// `str title` + `u32 elem_count` + elem_count×(`str tag` + `str href` + `str onclick` +
/// `u8 has_download` + `str label`) + `u32 form_count` +
/// form_count×(`str action` + `str method` + `str said`)，`str` 为 `u32 字节长度 + UTF-8`。
/// 仅 Android 惰性加载 `libhanmap.so`；不可用/旧 so/非法输出返回 null，由 Dart DOM 回落。
library;

import 'dart:convert' show utf8;
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;
import 'dart:typed_data' show ByteData, Endian, Uint8List;

import 'package:ffi/ffi.dart' show calloc;

typedef _AllocC = ffi.Pointer<ffi.Uint8> Function(ffi.Size);
typedef _AllocD = ffi.Pointer<ffi.Uint8> Function(int);
typedef _FreeC = ffi.Void Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _FreeD = void Function(ffi.Pointer<ffi.Uint8>, int);

typedef _ScanC = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Size>,
);
typedef _ScanD = ffi.Pointer<ffi.Uint8> Function(
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Size>,
);

typedef DownloadProbeNativeElement = ({
  String tag,
  String href,
  String onclick,
  bool hasDownload,
  String label,
});
typedef DownloadProbeNativeForm = ({
  String action,
  String method,
  String said,
});
typedef DownloadProbeNativeScan = ({
  String title,
  List<DownloadProbeNativeElement> elements,
  List<DownloadProbeNativeForm> forms,
});

class _BinReader {
  _BinReader(this.bytes) : data = ByteData.sublistView(bytes);

  final Uint8List bytes;
  final ByteData data;
  int pos = 0;

  void _need(int n) {
    if (n < 0 || pos + n > bytes.length) {
      throw const FormatException('download probe bin: short');
    }
  }

  int u8() {
    _need(1);
    return bytes[pos++];
  }

  int u32() {
    _need(4);
    final v = data.getUint32(pos, Endian.little);
    pos += 4;
    return v;
  }

  String str() {
    final n = u32();
    _need(n);
    final s = utf8.decode(Uint8List.sublistView(bytes, pos, pos + n));
    pos += n;
    return s;
  }
}

DownloadProbeNativeScan? _parseScanBytes(Uint8List bytes) {
  try {
    final r = _BinReader(bytes);
    final title = r.str();
    final elemCount = r.u32();
    // 每个元素最小 4 个空串长度字段 + 1B flag = 17B。
    if (elemCount > (bytes.length - r.pos) ~/ 17) return null;
    final elements = <DownloadProbeNativeElement>[];
    for (var i = 0; i < elemCount; i++) {
      final tag = r.str();
      final href = r.str();
      final onclick = r.str();
      final flag = r.u8();
      if (flag > 1) return null;
      final label = r.str();
      elements.add((
        tag: tag,
        href: href,
        onclick: onclick,
        hasDownload: flag == 1,
        label: label,
      ));
    }
    final formCount = r.u32();
    // 每个表单最小 3 个空串长度字段 = 12B。
    if (formCount > (bytes.length - r.pos) ~/ 12) return null;
    final forms = <DownloadProbeNativeForm>[];
    for (var i = 0; i < formCount; i++) {
      final action = r.str();
      final method = r.str();
      final said = r.str();
      forms.add((action: action, method: method, said: said));
    }
    if (r.pos != bytes.length) return null;
    return (title: title, elements: elements, forms: forms);
  } catch (_) {
    return null;
  }
}

class _DownloadProbeNativeLib {
  _DownloadProbeNativeLib(this.alloc, this.free, this.scan);

  final _AllocD alloc;
  final _FreeD free;
  final _ScanD scan;

  Uint8List? invoke(String input) {
    final hb = utf8.encode(input);
    final cap = hb.isEmpty ? 1 : hb.length;
    final hp = alloc(cap);
    if (hp == ffi.nullptr) return null;
    if (hb.isNotEmpty) hp.asTypedList(hb.length).setAll(0, hb);
    final lp = calloc<ffi.Size>(1);
    ffi.Pointer<ffi.Uint8> op = ffi.nullptr;
    var outLen = 0;
    try {
      op = scan(hp, hb.length, lp);
      if (op == ffi.nullptr) return null;
      outLen = lp.value;
      if (outLen == 0) return null;
      return Uint8List.fromList(op.asTypedList(outLen));
    } catch (_) {
      return null;
    } finally {
      free(hp, cap);
      if (op != ffi.nullptr) free(op, outLen == 0 ? 1 : outLen);
      calloc.free(lp);
    }
  }
}

_DownloadProbeNativeLib? _lib;
bool _tried = false;

bool _ensureLoaded() {
  if (_tried) return _lib != null;
  _tried = true;
  if (!Platform.isAndroid) return false;
  try {
    final dylib = ffi.DynamicLibrary.open('libhanmap.so');
    _lib = _DownloadProbeNativeLib(
      dylib.lookupFunction<_AllocC, _AllocD>('han_alloc'),
      dylib.lookupFunction<_FreeC, _FreeD>('han_free'),
      dylib.lookupFunction<_ScanC, _ScanD>('han_download_probe'),
    );
  } catch (_) {
    _lib = null;
  }
  return _lib != null;
}

/// 下载入口预扫描原生入口；不可用或输出异常返回 null，调用方走 Dart DOM 实现。
class DownloadProbeNative {
  DownloadProbeNative._();

  /// 仅测试注入：绕过 Android 动态库，验证 `probeDownloadPage` 的原生装配。
  static DownloadProbeNativeScan? Function(String html)? debugScanOverride;

  /// 仅测试/对拍入口：直接校验二进制载荷。
  static DownloadProbeNativeScan? debugParseBytes(Uint8List bytes) =>
      _parseScanBytes(bytes);

  static DownloadProbeNativeScan? scan(String html) {
    final ov = debugScanOverride;
    if (ov != null) return ov(html);
    if (!_ensureLoaded()) return null;
    final bytes = _lib!.invoke(html);
    if (bytes == null) return null;
    return _parseScanBytes(bytes);
  }
}